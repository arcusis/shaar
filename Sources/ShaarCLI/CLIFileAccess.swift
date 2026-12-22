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
  public static func canonicalizeUploadPath(
    _ rawPath: String,
    places: AgentFilePlaceRule = .currentUser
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

    // Judged before any lstat()/open(), so that the answer for a refused place is the same whether
    // the file exists or not.
    try refuseUpload(of: SafeFileWriter.absolutePath(rawPath), rawPath: rawPath, places: places)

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

    // The system reports only one of the names of a file. Another one may be in a refused place.
    guard fileStat.st_nlink == 1 else {
      throw CLIArgumentError(
        code: .fileAccessRefused,
        message: "Refusing a file that has more than one name (hard link): \(rawPath)")
    }

    guard let canonical = AgentFilePlaceRule.realPath(of: fd),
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

    try refuseUpload(of: canonical, rawPath: rawPath, places: places)
    return canonical
  }

  private static func refuseUpload(
    of path: String, rawPath: String, places: AgentFilePlaceRule
  ) throws {
    guard places.refuses(path, for: .upload) else { return }
    throw CLIArgumentError(
      code: .fileAccessRefused,
      message: "\(AgentFilePlaceRule.refusal(of: .upload)) Path: \(rawPath)")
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
      return "\(AgentFilePlaceRule.refusal(of: .write)) Path: \(path)"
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

/// Safe file writer: asks `AgentFilePlaceRule` for the given path and again for the opened file,
/// refuses symbolic links in the path, and creates with `O_CREAT | O_EXCL | O_NOFOLLOW` (`0600`).
public enum SafeFileWriter {
  /// Unicode-normalizes (NFC) and lowercases a path or component for case-insensitive APFS matching.
  public static func normalizePathForComparison(_ path: String) -> String {
    stripTrailingSlash(path)
      .precomposedStringWithCanonicalMapping
      .lowercased()
      .precomposedStringWithCanonicalMapping
  }

  /// Validates that `path` is outside restricted directories, has no non-system symlinked
  /// ancestors, and does not point to an existing file or symbolic link.
  public static func validateNewOutputPath(
    _ path: String,
    places: AgentFilePlaceRule = .currentUser
  ) throws {
    _ = try canonicalizeNewOutputPath(path, places: places)
  }

  /// Validates a new output path and returns its canonical absolute path (`<kernelParent>/<leaf>`).
  public static func canonicalizeNewOutputPath(
    _ path: String,
    places: AgentFilePlaceRule = .currentUser
  ) throws -> String {
    let (parentPath, leafName) = try splitAndValidatePathComponents(path)
    try refuseWriting(to: absolutePath(path), rawPath: path, places: places)

    let walkedParent = try validateNoNonSystemSymlinkAncestors(
      parentPath: parentPath, originalPath: path)
    let dirFD = try openSafeParentDirectory(walkedParent, originalPath: path)
    defer { _ = Darwin.close(dirFD) }

    let kernelParent = try requireVerifiedKernelParentPath(
      dirFD: dirFD, expectedWalkedParent: walkedParent, originalPath: path)
    try refuseWriting(to: "\(kernelParent)/\(leafName)", rawPath: path, places: places)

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
    places: AgentFilePlaceRule = .currentUser,
    applyQuarantine: Bool = false
  ) throws {
    let (parentPath, leafName) = try splitAndValidatePathComponents(path)
    try refuseWriting(to: absolutePath(path), rawPath: path, places: places)

    let walkedParent = try validateNoNonSystemSymlinkAncestors(
      parentPath: parentPath, originalPath: path)
    let dirFD = try openSafeParentDirectory(walkedParent, originalPath: path)
    defer { _ = Darwin.close(dirFD) }

    let kernelParent = try requireVerifiedKernelParentPath(
      dirFD: dirFD, expectedWalkedParent: walkedParent, originalPath: path)
    try refuseWriting(to: "\(kernelParent)/\(leafName)", rawPath: path, places: places)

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

    guard let createdPath = AgentFilePlaceRule.realPath(of: fd) else {
      throw mapFileIOError(errno, path: path)
    }
    try refuseWriting(to: createdPath, rawPath: path, places: places)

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
    let rawComponents = absolutePath(parentPath).split(
      separator: "/", omittingEmptySubsequences: true)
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
    guard let kernelParent = AgentFilePlaceRule.realPath(of: dirFD) else {
      throw mapFileIOError(errno, path: originalPath)
    }
    if normalizePathForComparison(kernelParent)
      != normalizePathForComparison(expectedWalkedParent)
    {
      throw SafeFileWriteError.symlinkRefused(originalPath)
    }
    return stripTrailingSlash(kernelParent)
  }

  internal static func absolutePath(_ path: String) -> String {
    path.hasPrefix("/") ? path : "\(FileManager.default.currentDirectoryPath)/\(path)"
  }

  private static func refuseWriting(
    to path: String, rawPath: String, places: AgentFilePlaceRule
  ) throws {
    guard places.refuses(path, for: .write) else { return }
    throw SafeFileWriteError.restrictedDirectoryRefused(rawPath)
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

  private static func stripTrailingSlash(_ path: String) -> String {
    var value = path
    while value.count > 1 && value.hasSuffix("/") {
      value.removeLast()
    }
    return value
  }
}
