// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation
import ShaarAgentProtocol

/// Path validation and kernel `F_GETPATH` canonicalization helpers for file upload arguments.
public enum CLIPathCanonicalizer {
  /// Validates a local upload path (rejecting empty, NUL, `..` parent traversal, symlinks,
  /// non-system symlinked ancestors, non-regular files, and restricted directories/dotfiles) and
  /// returns its canonical kernel path via `O_RDONLY | O_NOFOLLOW | O_CLOEXEC`, `fstat`, and
  /// `fcntl(fd, F_GETPATH, ...)`.
  public static func canonicalizeUploadPath(_ rawPath: String) throws -> String {
    try canonicalizeUploadPath(
      rawPath,
      homeDirectoryPath: FileManager.default.homeDirectoryForCurrentUser.path)
  }

  /// Validates a local upload path using `homeDirectoryPath` in addition to authoritative `getpwuid`
  /// home directories so tests can exercise restricted-directory enforcement deterministically.
  public static func canonicalizeUploadPath(
    _ rawPath: String,
    homeDirectoryPath: String
  ) throws -> String {
    guard !rawPath.isEmpty, !rawPath.hasSuffix("/") else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Upload path must be a non-empty file path.")
    }
    guard !rawPath.utf8.contains(0) else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Upload path must not contain NUL bytes.")
    }

    // Split and reject `..` traversal components upfront before any realpath()/lstat()/open()
    // so paths like `~/.ssh/id_rsa/x/../../../tmp/existing.txt` cannot act as an existence oracle.
    let (rawParent, leafName): (String, String)
    do {
      (rawParent, leafName) = try SafeFileWriter.splitAndValidatePathComponents(rawPath)
    } catch {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Invalid upload path: \(rawPath)")
    }

    // Check restricted-path denylist BEFORE any lstat()/open() so callers cannot distinguish
    // ENOENT vs fileAccessRefused as an existence oracle for sensitive paths.
    do {
      try SafeFileWriter.validateNotInRestrictedDirectory(
        rawPath: rawPath,
        parentPath: rawParent,
        leafName: leafName,
        homeDirectoryPath: homeDirectoryPath)
    } catch {
      throw CLIArgumentError(
        code: .fileAccessRefused,
        message: "Refusing upload from restricted path: \(rawPath)")
    }

    let walkedParent: String
    do {
      walkedParent = try SafeFileWriter.validateNoNonSystemSymlinkAncestors(
        parentPath: rawParent, originalPath: rawPath)
    } catch SafeFileWriteError.symlinkRefused {
      throw CLIArgumentError(
        code: .fileAccessRefused,
        message: "Refusing upload path with symbolic link ancestor: \(rawPath)")
    } catch {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Invalid upload path: \(rawPath)")
    }

    let openTarget = walkedParent == "/" ? "/\(leafName)" : "\(walkedParent)/\(leafName)"
    let fd = Darwin.open(openTarget, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    if fd < 0 {
      let err = errno
      switch err {
      case ELOOP:
        throw CLIArgumentError(
          code: .fileAccessRefused,
          message: "Refusing symbolic link for upload path: \(rawPath)")
      case ENOENT, ENOTDIR:
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Upload file does not exist: \(rawPath)")
      default:
        throw CLIArgumentError(
          code: .fileAccessRefused,
          message: "Cannot access upload path '\(rawPath)' (errno \(err)).")
      }
    }
    defer { _ = Darwin.close(fd) }

    var fileStat = stat()
    guard Darwin.fstat(fd, &fileStat) == 0 else {
      let err = errno
      throw CLIArgumentError(
        code: .fileAccessRefused,
        message: "Cannot inspect upload path '\(rawPath)' (errno \(err)).")
    }

    guard (fileStat.st_mode & S_IFMT) == S_IFREG else {
      throw CLIArgumentError(
        code: .fileAccessRefused,
        message: "Upload path must be a regular file: \(rawPath)")
    }

    guard let canonical = SafeFileWriter.kernelPath(for: fd),
      !canonical.isEmpty,
      canonical.hasPrefix("/"),
      !canonical.utf8.contains(0)
    else {
      throw CLIArgumentError(
        code: .fileAccessRefused,
        message: "Failed to resolve canonical kernel path for upload file: \(rawPath)")
    }

    // Detect any ancestor symlink race between component walk and open().
    if SafeFileWriter.normalizePathForComparison(canonical)
      != SafeFileWriter.normalizePathForComparison(openTarget)
    {
      throw CLIArgumentError(
        code: .fileAccessRefused,
        message: "Refusing upload path with symbolic link ancestor: \(rawPath)")
    }

    do {
      try SafeFileWriter.validateExistingPathNotRestricted(
        rawPath: rawPath,
        canonicalPath: canonical,
        homeDirectoryPath: homeDirectoryPath)
    } catch {
      throw CLIArgumentError(
        code: .fileAccessRefused,
        message: "Refusing upload from restricted path: \(rawPath)")
    }

    return canonical
  }
}

/// Errors raised when writing CLI output files safely without following symbolic links.
public enum SafeFileWriteError: Error, Equatable, Sendable {
  case invalidPath(String)
  case symlinkRefused(String)
  case restrictedDirectoryRefused(String)
  case fileAlreadyExists(String)
  case notRegularFile(String)
  case permissionDenied(String)
  case ioFailure(errno: Int32)

  public var agentErrorCode: AgentErrorCode {
    switch self {
    case .invalidPath:
      return .invalidArgument
    case .symlinkRefused, .restrictedDirectoryRefused, .fileAlreadyExists, .notRegularFile,
      .permissionDenied:
      return .fileAccessRefused
    case .ioFailure:
      return .internalError
    }
  }

  public var message: String {
    switch self {
    case .invalidPath(let path):
      return "Invalid output file path: \(path)"
    case .symlinkRefused(let path):
      return "Refusing to write output through symbolic link: \(path)"
    case .restrictedDirectoryRefused(let path):
      return "Refusing to write output into restricted directory: \(path)"
    case .fileAlreadyExists(let path):
      return "Refusing to overwrite existing output file: \(path)"
    case .notRegularFile(let path):
      return "Output path is not a regular file target: \(path)"
    case .permissionDenied(let path):
      return "Permission denied accessing output file path: \(path)"
    case .ioFailure(let code):
      return "Failed to write output file (errno \(code))."
    }
  }
}

/// Safe file writer enforcing case/Unicode-normalized restricted-directory denylist,
/// ancestor symlink checks, kernel `F_GETPATH` TOCTOU re-validation, and
/// `O_CREAT | O_EXCL | O_NOFOLLOW` (`0600`).
public enum SafeFileWriter {
  private static let restrictedSystemRoots: [String] = [
    "/System",
    "/Library",
    "/Applications",
    "/usr",
    "/bin",
    "/sbin",
    "/etc",
    "/private/etc",
    "/var/db",
    "/private/var/db",
    "/var/at",
    "/private/var/at",
    "/dev",
  ].map(normalizePathForComparison)

  private static let restrictedHomeRelativeDirectories: [String] = [
    ".ssh",
    ".gnupg",
    ".aws",
    ".kube",
    ".docker",
    ".config",
    "Library/LaunchAgents",
    "Library/LaunchDaemons",
    "Library/Keychains",
    "Library/Cookies",
    "Library/Preferences",
    "Library/Application Scripts",
    "Library/Containers",
    "Library/Group Containers",
    "Library/Caches",
    "Library/ScriptingAdditions",
    "Library/Services",
    "Library/Application Support/Arcusis Browser",
    "Library/Application Support/Shaar Engine Preview",
    "Library/Application Support/Google/Chrome",
    "Library/Application Support/Firefox",
    "Library/Application Support/1Password",
    "Library/Application Support/1Password 4",
    "Library/Application Support/1Password 7",
    "Library/Safari",
    "Library/Mail",
    "Library/Messages",
  ].map(normalizePathForComparison)

  private static let restrictedHomeDotfiles: Set<String> = Set(
    [
      ".zshrc",
      ".zshenv",
      ".zprofile",
      ".zlogin",
      ".zlogout",
      ".zsh_history",
      ".bashrc",
      ".bash_profile",
      ".bash_login",
      ".bash_logout",
      ".bash_history",
      ".python_history",
      ".profile",
      ".netrc",
      ".npmrc",
      ".gitconfig",
      ".git-credentials",
    ].map(normalizePathForComparison))

  private static let restrictedPathComponents: Set<String> = Set(
    [
      ".ssh",
      ".gnupg",
      ".aws",
      ".kube",
      ".docker",
      ".git",
      "LaunchAgents",
      "LaunchDaemons",
      "Keychains",
      "Cookies",
      "ScriptingAdditions",
      "Arcusis Browser",
      "Shaar Engine Preview",
    ].map(normalizePathForComparison))

  /// Unicode-normalizes (NFC) and lowercases a path or component for case-insensitive APFS matching.
  public static func normalizePathForComparison(_ path: String) -> String {
    stripTrailingSlash(path)
      .precomposedStringWithCanonicalMapping
      .lowercased()
      .precomposedStringWithCanonicalMapping
  }

  /// Resolves the kernel canonical path of an open file descriptor via `fcntl(fd, F_GETPATH, ...)`.
  public static func kernelPath(for fd: Int32) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    guard Darwin.fcntl(fd, F_GETPATH, &buffer) == 0 else {
      return nil
    }
    return buffer.withUnsafeBufferPointer { ptr -> String? in
      guard let base = ptr.baseAddress else { return nil }
      let path = String(cString: base)
      return path.isEmpty ? nil : path
    }
  }

  /// Collects authoritative home directories from re-entrant `getpwuid_r(getuid())`, `FileManager`,
  /// and an optional explicit test path so `HOME` environment spoofing cannot bypass home denylists.
  public static func authoritativeHomeDirectories(
    additionalHomePath: String? = nil
  ) -> [String] {
    var rawHomes: [String] = []
    if let passwdHome = passwdHomeDirectory() {
      rawHomes.append(passwdHome)
    }
    let fmHome = FileManager.default.homeDirectoryForCurrentUser.path
    if !fmHome.isEmpty {
      rawHomes.append(fmHome)
    }
    if let additionalHomePath, !additionalHomePath.isEmpty {
      rawHomes.append(additionalHomePath)
    }

    var normalizedHomes: [String] = []
    var seen: Set<String> = []
    for home in rawHomes {
      let candidates: [String] = [
        stripTrailingSlash((home as NSString).standardizingPath),
        resolveCanonicalDirectory(home).map(stripTrailingSlash),
      ].compactMap { $0 }
      for candidate in candidates {
        let normalized = normalizePathForComparison(candidate)
        if !normalized.isEmpty && seen.insert(normalized).inserted {
          normalizedHomes.append(normalized)
        }
      }
    }
    return normalizedHomes
  }

  private static func passwdHomeDirectory() -> String? {
    let uid = Darwin.getuid()
    let suggestedSize = Darwin.sysconf(_SC_GETPW_R_SIZE_MAX)
    var bufferSize = suggestedSize > 0 ? min(max(Int(suggestedSize), 1024), 65_536) : 4096
    while bufferSize <= 65_536 {
      var pwd = passwd()
      var result: UnsafeMutablePointer<passwd>?
      var buffer = [CChar](repeating: 0, count: bufferSize)
      let (rc, home): (Int32, String?) = buffer.withUnsafeMutableBufferPointer { bufPtr in
        let status = Darwin.getpwuid_r(uid, &pwd, bufPtr.baseAddress, bufPtr.count, &result)
        guard status == 0, result != nil, let dirPtr = pwd.pw_dir else {
          return (status, nil)
        }
        let value = String(cString: dirPtr)
        return (0, value.isEmpty ? nil : value)
      }
      if rc == 0 {
        return home
      }
      if rc == ERANGE {
        bufferSize *= 2
        continue
      }
      return nil
    }
    return nil
  }

  /// Validates an existing path (such as an upload source) against the shared restricted-directory
  /// and sensitive-dotfile denylist.
  public static func validateExistingPathNotRestricted(
    rawPath: String,
    canonicalPath: String,
    homeDirectoryPath: String = FileManager.default.homeDirectoryForCurrentUser.path
  ) throws {
    let (rawParent, rawLeaf) = try splitAndValidatePathComponents(rawPath)
    let (canonicalParent, canonicalLeaf) = try splitAndValidatePathComponents(canonicalPath)
    try validateNotInRestrictedDirectory(
      rawPath: rawPath,
      parentPath: rawParent,
      leafName: rawLeaf,
      homeDirectoryPath: homeDirectoryPath)
    try validateNotInRestrictedDirectory(
      rawPath: rawPath,
      parentPath: canonicalParent,
      leafName: canonicalLeaf,
      homeDirectoryPath: homeDirectoryPath)
  }

  /// Validates that `path` is outside restricted directories, has no non-system symlinked
  /// ancestors, and does not point to an existing file or symbolic link.
  public static func validateNewOutputPath(
    _ path: String,
    homeDirectoryPath: String = FileManager.default.homeDirectoryForCurrentUser.path
  ) throws {
    _ = try canonicalizeNewOutputPath(path, homeDirectoryPath: homeDirectoryPath)
  }

  /// Validates a new output path and returns its canonical absolute path (`<kernelParent>/<leaf>`).
  public static func canonicalizeNewOutputPath(
    _ path: String,
    homeDirectoryPath: String = FileManager.default.homeDirectoryForCurrentUser.path
  ) throws -> String {
    let (parentPath, leafName) = try splitAndValidatePathComponents(path)
    try validateNotInRestrictedDirectory(
      rawPath: path,
      parentPath: parentPath,
      leafName: leafName,
      homeDirectoryPath: homeDirectoryPath)

    let walkedParent = try validateNoNonSystemSymlinkAncestors(
      parentPath: parentPath, originalPath: path)
    let dirFD = try openSafeParentDirectory(walkedParent, originalPath: path)
    defer { _ = Darwin.close(dirFD) }

    let kernelParent = try requireVerifiedKernelParentPath(
      dirFD: dirFD, expectedWalkedParent: walkedParent, originalPath: path)
    try validateNotInRestrictedDirectory(
      rawPath: path,
      parentPath: kernelParent,
      leafName: leafName,
      homeDirectoryPath: homeDirectoryPath)

    var leafStat = stat()
    if Darwin.fstatat(dirFD, leafName, &leafStat, AT_SYMLINK_NOFOLLOW) == 0 {
      let fileType = leafStat.st_mode & S_IFMT
      if fileType == S_IFLNK {
        throw SafeFileWriteError.symlinkRefused(path)
      }
      if fileType == S_IFREG {
        throw SafeFileWriteError.fileAlreadyExists(path)
      }
      throw SafeFileWriteError.notRegularFile(path)
    }

    let err = errno
    if err == ELOOP {
      throw SafeFileWriteError.symlinkRefused(path)
    }
    if err != ENOENT {
      throw mapFileIOError(err, path: path)
    }

    return kernelParent == "/" ? "/\(leafName)" : "\(kernelParent)/\(leafName)"
  }

  /// Atomically creates a new private (`0600`) file at `path` via `openat` without following
  /// symbolic links on either ancestor directories or the target file.
  public static func writeNewFile(
    _ data: Data,
    to path: String,
    homeDirectoryPath: String = FileManager.default.homeDirectoryForCurrentUser.path,
    applyQuarantine: Bool = false
  ) throws {
    let (parentPath, leafName) = try splitAndValidatePathComponents(path)
    try validateNotInRestrictedDirectory(
      rawPath: path,
      parentPath: parentPath,
      leafName: leafName,
      homeDirectoryPath: homeDirectoryPath)

    let walkedParent = try validateNoNonSystemSymlinkAncestors(
      parentPath: parentPath, originalPath: path)
    let dirFD = try openSafeParentDirectory(walkedParent, originalPath: path)
    defer { _ = Darwin.close(dirFD) }

    let kernelParent = try requireVerifiedKernelParentPath(
      dirFD: dirFD, expectedWalkedParent: walkedParent, originalPath: path)
    try validateNotInRestrictedDirectory(
      rawPath: path,
      parentPath: kernelParent,
      leafName: leafName,
      homeDirectoryPath: homeDirectoryPath)

    var existingStat = stat()
    if Darwin.fstatat(dirFD, leafName, &existingStat, AT_SYMLINK_NOFOLLOW) == 0 {
      let fileType = existingStat.st_mode & S_IFMT
      if fileType == S_IFLNK {
        throw SafeFileWriteError.symlinkRefused(path)
      }
      if fileType == S_IFREG {
        throw SafeFileWriteError.fileAlreadyExists(path)
      }
      throw SafeFileWriteError.notRegularFile(path)
    } else {
      let statErr = errno
      if statErr == ELOOP {
        throw SafeFileWriteError.symlinkRefused(path)
      }
      if statErr != ENOENT {
        throw mapFileIOError(statErr, path: path)
      }
    }

    let fd = Darwin.openat(
      dirFD, leafName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
    if fd < 0 {
      let err = errno
      if err == ELOOP {
        throw SafeFileWriteError.symlinkRefused(path)
      }
      if err == EEXIST {
        var raceStat = stat()
        if Darwin.fstatat(dirFD, leafName, &raceStat, AT_SYMLINK_NOFOLLOW) == 0,
          (raceStat.st_mode & S_IFMT) == S_IFLNK
        {
          throw SafeFileWriteError.symlinkRefused(path)
        }
        throw SafeFileWriteError.fileAlreadyExists(path)
      }
      throw mapFileIOError(err, path: path)
    }

    var fdClosed = false
    var committed = false
    defer {
      if !fdClosed {
        _ = Darwin.close(fd)
      }
      if !committed {
        _ = Darwin.unlinkat(dirFD, leafName, 0)
      }
    }

    try data.withUnsafeBytes { rawBuffer in
      guard let baseAddress = rawBuffer.baseAddress else { return }
      var totalWritten = 0
      while totalWritten < rawBuffer.count {
        let written = Darwin.write(
          fd, baseAddress.advanced(by: totalWritten), rawBuffer.count - totalWritten)
        if written < 0 {
          let err = errno
          if err == EINTR { continue }
          throw mapFileIOError(err, path: path)
        }
        if written == 0 {
          throw SafeFileWriteError.ioFailure(errno: EIO)
        }
        totalWritten += written
      }
    }

    if applyQuarantine {
      try applyQuarantineAttribute(toFileDescriptor: fd, path: path)
    }

    let closeResult = Darwin.close(fd)
    fdClosed = true
    guard closeResult == 0 else {
      throw mapFileIOError(errno, path: path)
    }
    committed = true
  }

  /// Applies macOS `com.apple.quarantine` directly on an open file descriptor (no symlink race).
  public static func applyQuarantineAttribute(
    toFileDescriptor fd: Int32,
    path: String = "",
    agentName: String = "Shaar"
  ) throws {
    let timestampHex = String(Int64(Date().timeIntervalSince1970), radix: 16)
    let value = "0081;\(timestampHex);\(agentName);\(UUID().uuidString)"
    let result: Int32 = value.utf8CString.withUnsafeBufferPointer { buffer in
      guard let base = buffer.baseAddress else { return -1 }
      return Darwin.fsetxattr(fd, "com.apple.quarantine", base, max(0, buffer.count - 1), 0, 0)
    }
    if result != 0 {
      throw mapFileIOError(errno, path: path)
    }
  }

  internal static func splitAndValidatePathComponents(_ path: String) throws -> (String, String) {
    guard !path.isEmpty, !path.utf8.contains(0), !path.hasSuffix("/") else {
      throw SafeFileWriteError.invalidPath(path)
    }
    let rawComponents = path.split(separator: "/", omittingEmptySubsequences: true)
    guard !rawComponents.contains("..") else {
      throw SafeFileWriteError.invalidPath(path)
    }
    let nsPath = path as NSString
    let leafName = nsPath.lastPathComponent
    guard !leafName.isEmpty, leafName != ".", leafName != "..", !leafName.contains("/") else {
      throw SafeFileWriteError.invalidPath(path)
    }
    let rawParent = nsPath.deletingLastPathComponent
    let parentPath = rawParent.isEmpty ? "." : rawParent
    return (parentPath, leafName)
  }

  /// Walks every ancestor directory component with `lstat`, allowing only macOS root system
  /// symlinks (`/tmp` -> `/private/tmp`, `/var` -> `/private/var`) and refusing all other symlinks.
  internal static func validateNoNonSystemSymlinkAncestors(
    parentPath: String,
    originalPath: String
  ) throws -> String {
    let absoluteParent: String
    if parentPath.hasPrefix("/") {
      absoluteParent = parentPath
    } else {
      let cwd = FileManager.default.currentDirectoryPath
      absoluteParent = parentPath == "." ? cwd : "\(cwd)/\(parentPath)"
    }

    let rawComponents = absoluteParent.split(separator: "/", omittingEmptySubsequences: true)
    var resolvedComponents: [String] = []

    for componentSub in rawComponents {
      let component = String(componentSub)
      if component == "." {
        continue
      }
      if component == ".." {
        throw SafeFileWriteError.invalidPath(originalPath)
      }

      resolvedComponents.append(component)
      let currentPath = "/" + resolvedComponents.joined(separator: "/")

      var st = stat()
      if Darwin.lstat(currentPath, &st) == 0 {
        if (st.st_mode & S_IFMT) == S_IFLNK {
          // Permit ONLY standard macOS root system symlinks (/tmp -> /private/tmp, /var -> /private/var).
          if resolvedComponents == ["tmp"] {
            resolvedComponents = ["private", "tmp"]
          } else if resolvedComponents == ["var"] {
            resolvedComponents = ["private", "var"]
          } else {
            throw SafeFileWriteError.symlinkRefused(originalPath)
          }
        }
      } else {
        let err = errno
        if err == ELOOP {
          throw SafeFileWriteError.symlinkRefused(originalPath)
        }
        if err == ENOENT {
          // Non-existent parent will fail cleanly when opening the parent directory.
          continue
        }
        if err == ENOTDIR {
          throw SafeFileWriteError.notRegularFile(originalPath)
        }
        throw mapFileIOError(err, path: originalPath)
      }
    }

    return resolvedComponents.isEmpty ? "/" : "/" + resolvedComponents.joined(separator: "/")
  }

  private static func openSafeParentDirectory(
    _ parentPath: String, originalPath: String
  ) throws -> Int32 {
    let openTarget = parentPath == "/tmp" ? "/private/tmp" : parentPath
    let dirFD = Darwin.open(openTarget, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    if dirFD < 0 {
      let err = errno
      if err == ELOOP {
        throw SafeFileWriteError.symlinkRefused(originalPath)
      }
      if err == ENOTDIR {
        var linkStat = stat()
        if Darwin.lstat(openTarget, &linkStat) == 0 && (linkStat.st_mode & S_IFMT) == S_IFLNK {
          throw SafeFileWriteError.symlinkRefused(originalPath)
        }
        throw SafeFileWriteError.notRegularFile(originalPath)
      }
      throw mapFileIOError(err, path: originalPath)
    }
    return dirFD
  }

  private static func requireVerifiedKernelParentPath(
    dirFD: Int32,
    expectedWalkedParent: String,
    originalPath: String
  ) throws -> String {
    guard let kernelParent = kernelPath(for: dirFD) else {
      throw mapFileIOError(errno, path: originalPath)
    }
    if normalizePathForComparison(kernelParent)
      != normalizePathForComparison(expectedWalkedParent)
    {
      throw SafeFileWriteError.symlinkRefused(originalPath)
    }
    return stripTrailingSlash(kernelParent)
  }

  internal static func validateNotInRestrictedDirectory(
    rawPath: String,
    parentPath: String,
    leafName: String,
    homeDirectoryPath: String
  ) throws {
    let canonicalParent = resolveCanonicalDirectory(parentPath)
    let normalizedLeaf = normalizePathForComparison(leafName)
    let authoritativeHomes = authoritativeHomeDirectories(additionalHomePath: homeDirectoryPath)

    let absoluteParent: String
    if parentPath.hasPrefix("/") {
      absoluteParent = parentPath
    } else {
      let cwd = FileManager.default.currentDirectoryPath
      absoluteParent = parentPath == "." ? cwd : "\(cwd)/\(parentPath)"
    }

    let candidateParents: [String] = [
      normalizePathForComparison((absoluteParent as NSString).standardizingPath),
      canonicalParent.map(normalizePathForComparison),
    ].compactMap { $0 }

    for candidateParent in candidateParents {
      let candidateFullPath =
        candidateParent == "/" ? "/\(normalizedLeaf)" : "\(candidateParent)/\(normalizedLeaf)"

      for systemRoot in restrictedSystemRoots {
        if isSameOrDescendant(path: candidateParent, of: systemRoot)
          || isSameOrDescendant(path: candidateFullPath, of: systemRoot)
        {
          throw SafeFileWriteError.restrictedDirectoryRefused(rawPath)
        }
      }

      for component in candidateParent.split(separator: "/") {
        let normalizedComponent = normalizePathForComparison(String(component))
        if restrictedPathComponents.contains(normalizedComponent)
          || isRestrictedEnvComponent(normalizedComponent)
        {
          throw SafeFileWriteError.restrictedDirectoryRefused(rawPath)
        }
      }
      if restrictedPathComponents.contains(normalizedLeaf)
        || isRestrictedEnvComponent(normalizedLeaf)
      {
        throw SafeFileWriteError.restrictedDirectoryRefused(rawPath)
      }

      for normalizedHome in authoritativeHomes {
        for dotfile in restrictedHomeDotfiles {
          let restrictedDotfile =
            normalizedHome == "/" ? "/\(dotfile)" : "\(normalizedHome)/\(dotfile)"
          if isSameOrDescendant(path: candidateParent, of: restrictedDotfile)
            || isSameOrDescendant(path: candidateFullPath, of: restrictedDotfile)
          {
            throw SafeFileWriteError.restrictedDirectoryRefused(rawPath)
          }
        }
        for relative in restrictedHomeRelativeDirectories {
          let restrictedDir =
            normalizedHome == "/" ? "/\(relative)" : "\(normalizedHome)/\(relative)"
          if isSameOrDescendant(path: candidateParent, of: restrictedDir)
            || isSameOrDescendant(path: candidateFullPath, of: restrictedDir)
          {
            throw SafeFileWriteError.restrictedDirectoryRefused(rawPath)
          }
        }
      }
    }
  }

  private static func isRestrictedEnvComponent(_ normalizedComponent: String) -> Bool {
    normalizedComponent == ".env"
      || normalizedComponent == ".envrc"
      || normalizedComponent.hasPrefix(".env.")
      || normalizedComponent.hasPrefix(".envrc.")
  }

  private static func mapFileIOError(_ err: Int32, path: String) -> SafeFileWriteError {
    switch err {
    case ENOENT:
      return .invalidPath(path)
    case EACCES, EPERM, EROFS:
      return .permissionDenied(path)
    case ELOOP:
      return .symlinkRefused(path)
    case ENOTDIR:
      return .notRegularFile(path)
    default:
      return .ioFailure(errno: err)
    }
  }

  private static func resolveCanonicalDirectory(_ path: String) -> String? {
    guard let pointer = Darwin.realpath(path, nil) else { return nil }
    defer { Darwin.free(pointer) }
    return String(cString: pointer)
  }

  private static func stripTrailingSlash(_ path: String) -> String {
    var value = path
    while value.count > 1 && value.hasSuffix("/") {
      value.removeLast()
    }
    return value
  }

  private static func isSameOrDescendant(path: String, of root: String) -> Bool {
    path == root || path.hasPrefix(root + "/")
  }
}
