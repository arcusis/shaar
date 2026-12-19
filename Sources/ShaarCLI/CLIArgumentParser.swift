// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation
import ShaarAgentProtocol

/// Global CLI options parsed from command-line flags and environment fallbacks.
public struct CLIGlobalOptions: Equatable, Sendable {
  public let profileSelector: String?
  public let timeout: Duration?
  public let socketPath: String?
  public let channel: AgentReleaseChannel
  public let jsonOutput: Bool
  public let pretty: Bool
  public let noPrompt: Bool
  public let verbose: Bool

  public init(
    profileSelector: String? = nil,
    timeout: Duration? = nil,
    socketPath: String? = nil,
    channel: AgentReleaseChannel = .stable,
    jsonOutput: Bool = true,
    pretty: Bool = false,
    noPrompt: Bool = false,
    verbose: Bool = false
  ) {
    self.profileSelector = profileSelector
    self.timeout = timeout
    self.socketPath = socketPath
    self.channel = channel
    self.jsonOutput = jsonOutput
    self.pretty = pretty
    self.noPrompt = noPrompt
    self.verbose = verbose
  }
}

/// Mouse button accepted by `shaar click`.
public enum CLIClickButton: String, CaseIterable, Equatable, Sendable {
  case left
  case right
  case middle
}

/// Scroll directions accepted by `shaar scroll`.
public enum CLIScrollDirection: String, CaseIterable, Equatable, Sendable {
  case up
  case down
  case left
  case right
  case top
  case bottom
}

/// Target passed to `shaar scroll`: either a named direction or an element ref with snapshot gen.
public enum CLIScrollTarget: Equatable, Sendable {
  case direction(CLIScrollDirection)
  case ref(String, snapshotGen: String)
}

/// Image format accepted by `shaar screenshot`.
public enum CLIScreenshotFormat: String, CaseIterable, Equatable, Sendable {
  case png
  case jpeg
}

/// Load states accepted by `shaar open --wait-until` and `shaar wait --load-state`.
public enum CLILoadState: String, CaseIterable, Equatable, Sendable {
  case none
  case commit
  case domcontentloaded
  case load
  case networkidle
}

/// Element visibility states accepted by `shaar wait --state`.
public enum CLIWaitElementState: String, CaseIterable, Equatable, Sendable {
  case attached
  case detached
  case visible
  case hidden
}

/// Sub-actions for `shaar windows`.
public enum CLIWindowsAction: Equatable, Sendable {
  case list
  case create(url: String?, width: Int?, height: Int?)
  case focus(windowId: String)
  case close(windowId: String, force: Bool)
}

/// Source of the text value supplied to `shaar fill`.
public enum CLIFillValueSource: Equatable, Sendable {
  case inline(String)
  case stdin
  case clearOnly
}

/// Sub-actions for `shaar download`.
public enum CLIDownloadAction: Equatable, Sendable {
  case list(tabId: String?, limit: Int?)
  case get(downloadId: String)
  case wait(tabId: String, saveAs: String?)
}

/// Options parsed for `shaar mcp`.
public struct CLIMCPOptions: Equatable, Sendable {
  public let profileSelector: String?
  public let readOnly: Bool
  public let socketPath: String?
  public let channel: AgentReleaseChannel
  public let verbose: Bool

  public init(
    profileSelector: String? = nil,
    readOnly: Bool = false,
    socketPath: String? = nil,
    channel: AgentReleaseChannel = .stable,
    verbose: Bool = false
  ) {
    self.profileSelector = profileSelector
    self.readOnly = readOnly
    self.socketPath = socketPath
    self.channel = channel
    self.verbose = verbose
  }
}

/// Parsed CLI subcommand and its validated arguments.
public enum CLICommand: Equatable, Sendable {
  case help
  case version
  case status
  case profiles
  case tabs(windowId: String?, agentOwnedOnly: Bool)
  case windows(CLIWindowsAction)
  case open(
    url: String,
    tabId: String?,
    newWindow: Bool,
    windowId: String?,
    spaceId: String?,
    background: Bool,
    waitUntil: CLILoadState?
  )
  case snapshot(
    tabId: String,
    maxBytes: Int?,
    interactiveOnly: Bool,
    includeIframes: Bool
  )
  case click(
    ref: String,
    tabId: String,
    snapshotGen: String,
    button: CLIClickButton?,
    doubleClick: Bool,
    modifiers: [String]
  )
  case fill(
    ref: String,
    tabId: String,
    snapshotGen: String,
    valueSource: CLIFillValueSource,
    append: Bool
  )
  case press(
    key: String,
    tabId: String,
    modifiers: [String],
    ref: String?,
    snapshotGen: String?
  )
  case scroll(
    target: CLIScrollTarget,
    tabId: String,
    amountPx: Int?
  )
  case wait(
    tabId: String,
    selector: String?,
    text: String?,
    url: String?,
    loadState: CLILoadState?,
    state: CLIWaitElementState?,
    timeout: Duration?
  )
  case upload(
    ref: String,
    tabId: String,
    snapshotGen: String,
    canonicalPaths: [String]
  )
  case screenshot(
    tabId: String,
    outPath: String?,
    fullPage: Bool,
    ref: String?,
    snapshotGen: String?,
    format: CLIScreenshotFormat?,
    quality: Int?,
    inline: Bool
  )
  case download(CLIDownloadAction)
  case close(tabId: String, force: Bool)
  case mcp(CLIMCPOptions)
}

/// Complete parsed command-line invocation combining global options and subcommand.
public struct CLIParsedInvocation: Equatable, Sendable {
  public let global: CLIGlobalOptions
  public let command: CLICommand

  public init(global: CLIGlobalOptions, command: CLICommand) {
    self.global = global
    self.command = command
  }
}

/// Error produced during CLI argument parsing or local input validation.
public struct CLIArgumentError: Error, Equatable, Sendable {
  public let code: AgentErrorCode
  public let message: String
  public let hint: String?

  public init(code: AgentErrorCode, message: String, hint: String? = nil) {
    self.code = code
    self.message = message
    self.hint = hint
  }

  public var exitCode: AgentExitCode {
    code.exitCode
  }
}

/// Duration parsing helpers for `--timeout` and `SHAAR_TIMEOUT` (`1500ms`, `5s`, `2m`).
public enum CLIDurationParser {
  /// Maximum accepted timeout duration (24 hours) to prevent integer overflow in milliseconds.
  public static let maxDurationMilliseconds: Int64 = 86_400_000

  /// Parses a positive duration string with `ms`, `s`, or `m` suffix.
  public static func parse(_ raw: String) throws -> Duration {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Duration value must not be empty.",
        hint: "Use a positive duration such as 500ms, 5s, or 2m.")
    }

    let unitMultiplierMilliseconds: Double
    let numberSubstring: Substring
    if trimmed.hasSuffix("ms") {
      unitMultiplierMilliseconds = 1
      numberSubstring = trimmed.dropLast(2)
    } else if trimmed.hasSuffix("s") {
      unitMultiplierMilliseconds = 1_000
      numberSubstring = trimmed.dropLast(1)
    } else if trimmed.hasSuffix("m") {
      unitMultiplierMilliseconds = 60_000
      numberSubstring = trimmed.dropLast(1)
    } else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Invalid duration '\(raw)'.",
        hint: "Specify a unit suffix: ms, s, or m (for example, 1500ms, 5s, or 2m).")
    }

    let numberString = String(numberSubstring)
    guard isStrictDecimalNumber(numberString),
      let scalar = Double(numberString),
      scalar.isFinite,
      scalar > 0
    else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Duration '\(raw)' must be a positive decimal number.",
        hint: "Use a positive duration such as 1500ms, 5s, or 2m.")
    }

    let totalMilliseconds = scalar * unitMultiplierMilliseconds
    guard totalMilliseconds.isFinite,
      totalMilliseconds >= 1,
      totalMilliseconds <= Double(maxDurationMilliseconds)
    else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Duration '\(raw)' is out of supported range (1ms to 24h).")
    }

    let roundedMilliseconds = Int64(totalMilliseconds.rounded())
    return .milliseconds(roundedMilliseconds)
  }

  /// Accepts strictly decimal ASCII digits with an optional single fractional part (`^[0-9]+(\.[0-9]+)?$`).
  private static func isStrictDecimalNumber(_ value: String) -> Bool {
    let bytes = Array(value.utf8)
    guard !bytes.isEmpty else { return false }
    if bytes.first == 0x2E || bytes.last == 0x2E {
      return false
    }
    var seenDot = false
    for byte in bytes {
      if byte == 0x2E {
        if seenDot { return false }
        seenDot = true
      } else if byte < 0x30 || byte > 0x39 {
        return false
      }
    }
    return true
  }

  /// Converts a `Duration` to positive whole milliseconds (clamping sub-millisecond values to 1ms).
  public static func milliseconds(of duration: Duration) -> Int64 {
    let components = duration.components
    let secondsPart = components.seconds.multipliedReportingOverflow(by: 1_000)
    if secondsPart.overflow {
      return maxDurationMilliseconds
    }
    let millisFromAtto = components.attoseconds / 1_000_000_000_000_000
    let sum = secondsPart.partialValue.addingReportingOverflow(millisFromAtto)
    if sum.overflow {
      return maxDurationMilliseconds
    }
    return max(1, min(maxDurationMilliseconds, sum.partialValue))
  }
}

/// Path validation and kernel `F_GETPATH` canonicalization helpers for file upload arguments.
public enum CLIPathCanonicalizer {
  /// Validates a local upload path (rejecting empty, NUL, symlinks, non-system symlinked
  /// ancestors, non-regular files, and restricted directories/dotfiles) and returns its canonical
  /// kernel path via `O_RDONLY | O_NOFOLLOW | O_CLOEXEC`, `fstat`, and `fcntl(fd, F_GETPATH, ...)`.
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

    let (rawParent, leafName): (String, String)
    do {
      (rawParent, leafName) = try SafeFileWriter.splitAndValidatePathComponents(rawPath)
    } catch {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Invalid upload path: \(rawPath)")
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
    "Library/Safari",
  ].map(normalizePathForComparison)

  private static let restrictedHomeDotfiles: Set<String> = Set(
    [
      ".zshrc",
      ".zshenv",
      ".zprofile",
      ".zlogin",
      ".zlogout",
      ".bashrc",
      ".bash_profile",
      ".bash_login",
      ".bash_logout",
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
        if !resolvedComponents.isEmpty {
          resolvedComponents.removeLast()
        }
        continue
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

  private static func validateNotInRestrictedDirectory(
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
        if restrictedPathComponents.contains(normalizePathForComparison(String(component))) {
          throw SafeFileWriteError.restrictedDirectoryRefused(rawPath)
        }
      }
      if restrictedPathComponents.contains(normalizedLeaf) {
        throw SafeFileWriteError.restrictedDirectoryRefused(rawPath)
      }

      for normalizedHome in authoritativeHomes {
        if candidateParent == normalizedHome, restrictedHomeDotfiles.contains(normalizedLeaf) {
          throw SafeFileWriteError.restrictedDirectoryRefused(rawPath)
        }
        for relative in restrictedHomeRelativeDirectories {
          let restrictedDir = "\(normalizedHome)/\(relative)"
          if isSameOrDescendant(path: candidateParent, of: restrictedDir)
            || isSameOrDescendant(path: candidateFullPath, of: restrictedDir)
          {
            throw SafeFileWriteError.restrictedDirectoryRefused(rawPath)
          }
        }
      }
    }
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

/// Deterministic JSON output formatter for CLI stdout envelopes.
public enum CLIOutputFormatter {
  private struct SuccessEnvelope: Encodable {
    let ok: Bool
    let schemaVersion: Int
    let data: JSONValue
    let untrusted: JSONValue?

    enum CodingKeys: String, CodingKey {
      case ok
      case schemaVersion
      case data
      case untrusted
    }

    func encode(to encoder: Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encode(ok, forKey: .ok)
      try container.encode(schemaVersion, forKey: .schemaVersion)
      try container.encode(data, forKey: .data)
      if let untrusted {
        try container.encode(untrusted, forKey: .untrusted)
      }
    }
  }

  private struct ErrorEnvelope: Encodable {
    let ok: Bool
    let schemaVersion: Int
    let error: AgentRPCError
  }

  /// Formats an `AgentRPCResponse` as a UTF-8 JSON envelope suitable for CLI stdout.
  public static func formatResponse(_ response: AgentRPCResponse, pretty: Bool) throws -> Data {
    if response.ok {
      let envelope = SuccessEnvelope(
        ok: true,
        schemaVersion: response.schemaVersion,
        data: response.data ?? .object([:]),
        untrusted: response.untrusted)
      return try encode(envelope, pretty: pretty)
    }

    let rpcError =
      response.error
      ?? AgentRPCError(
        code: .internalError,
        message: "Server returned an unsuccessful response without error details.")
    return try formatError(rpcError, schemaVersion: response.schemaVersion, pretty: pretty)
  }

  /// Formats a structured error as a UTF-8 JSON error envelope suitable for CLI stdout.
  public static func formatError(
    _ error: AgentRPCError,
    schemaVersion: Int = AgentProtocolConstants.schemaVersion,
    pretty: Bool
  ) throws -> Data {
    let envelope = ErrorEnvelope(
      ok: false,
      schemaVersion: schemaVersion,
      error: error)
    return try encode(envelope, pretty: pretty)
  }

  /// Formats a success payload directly as a UTF-8 JSON envelope.
  public static func formatSuccess(
    data: JSONValue,
    untrusted: JSONValue? = nil,
    schemaVersion: Int = AgentProtocolConstants.schemaVersion,
    pretty: Bool
  ) throws -> Data {
    let envelope = SuccessEnvelope(
      ok: true,
      schemaVersion: schemaVersion,
      data: data,
      untrusted: untrusted)
    return try encode(envelope, pretty: pretty)
  }

  private static func encode<T: Encodable>(_ value: T, pretty: Bool) throws -> Data {
    let encoder = JSONEncoder()
    var formatting: JSONEncoder.OutputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    if pretty {
      formatting.insert(.prettyPrinted)
    }
    encoder.outputFormatting = formatting
    return try encoder.encode(value)
  }
}

/// Pure, zero-dependency parser for the `shaar` CLI and RPC request builder.
public struct CLIArgumentParser: Sendable {
  /// Sanity upper bounds for positive integer CLI flags.
  public static let maxSnapshotBytesLimit: Int = AgentProtocolConstants.maxFrameBytes
  public static let maxWindowDimensionLimit: Int = 16_384
  public static let maxScrollAmountLimit: Int = 100_000
  public static let maxDownloadsListLimit: Int = 1_000

  private let environment: [String: String]
  private let pathCanonicalizer: @Sendable (String) throws -> String

  private static let allowedModifiers: Set<String> = [
    "shift", "control", "ctrl", "alt", "option", "meta", "command", "cmd",
  ]
  private static let commandModifiers: Set<String> = ["meta", "command", "cmd"]

  private enum ScannerControlFlow: Error {
    case helpRequested
  }

  public init(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    pathCanonicalizer: @escaping @Sendable (String) throws -> String =
      CLIPathCanonicalizer.canonicalizeUploadPath
  ) {
    self.environment = environment
    self.pathCanonicalizer = pathCanonicalizer
  }

  /// Human-readable usage summary printed for `--help` / `-h`.
  public static let usageText: String = """
    Usage: shaar [global-flags] <command> [command-flags] [args...]

    Global flags:
      --profile <selector>      Target browser profile (env: SHAAR_PROFILE)
      --timeout <duration>      Command timeout, e.g. 500ms, 5s, 2m (env: SHAAR_TIMEOUT)
      --socket <path>           Explicit Unix socket path (env: SHAAR_SOCKET)
      --channel <stable|preview> Release channel (env: SHAAR_CHANNEL)
      --json                    Emit JSON output (default)
      --pretty                  Pretty-print JSON output
      --no-prompt               Fail instead of presenting an interactive approval sheet
      --verbose                 Write diagnostic messages to stderr
      --version                 Print CLI version metadata as JSON
      -h, --help                Show this help text

    Commands:
      status                    Show Shaar host metadata (no --profile required)
      profiles                  List profiles (no --profile required)
      tabs                      List tabs in a profile
      windows [list|create|focus|close]  Inspect or control windows
      open <url>                Open a URL in a tab or window
      snapshot                  Capture an accessibility snapshot of a tab
      click <ref>               Click an element reference
      fill <ref> [<value>]      Fill an input (prefer --value-stdin for sensitive text)
      press <key>               Press a keyboard key
      scroll <target>           Scroll a direction or to an @ref
      wait                      Wait for a selector, text, URL, or load state
      upload <ref> <path...>    Attach local files to a file input
      screenshot                Capture a tab or element screenshot
      download                  List, inspect, or wait for downloads
      close                     Close a tab
      mcp                       Run the MCP stdio server
    """

  /// Parses raw CLI arguments (excluding `argv[0]`) into a validated invocation.
  public func parse(_ arguments: [String]) throws -> CLIParsedInvocation {
    if arguments.isEmpty {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Missing command.",
        hint: "Run 'shaar --help' to list available commands.")
    }

    var globalBuilder = try GlobalOptionBuilder(environment: environment)
    var index = 0
    var subcommandName: String?
    var sawEndOfOptionsBeforeCommand = false

    // Consume global flags appearing before the subcommand.
    while index < arguments.count {
      let token = arguments[index]
      if token == "--help" || token == "-h" {
        return CLIParsedInvocation(global: try globalBuilder.build(), command: .help)
      }
      if token == "--version" {
        return CLIParsedInvocation(global: try globalBuilder.build(), command: .version)
      }
      if token == "--" {
        sawEndOfOptionsBeforeCommand = true
        index += 1
        if index < arguments.count {
          subcommandName = arguments[index]
          index += 1
        }
        break
      }
      if token.hasPrefix("-") {
        let consumed = try globalBuilder.consumeFlag(at: index, in: arguments)
        if consumed > 0 {
          index += consumed
          continue
        }
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Unknown global flag '\(flagName(of: token))'.",
          hint: "Run 'shaar --help' to inspect supported flags.")
      }
      subcommandName = token
      index += 1
      break
    }

    guard let commandName = subcommandName else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Missing command.",
        hint: "Run 'shaar --help' to list available commands.")
    }

    let remaining = Array(arguments[index...])

    let command: CLICommand
    do {
      switch commandName {
      case "status":
        command = try parseStatus(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "profiles":
        command = try parseProfiles(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "tabs":
        command = try parseTabs(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "windows":
        command = try parseWindows(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "open":
        command = try parseOpen(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "snapshot":
        command = try parseSnapshot(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "click":
        command = try parseClick(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "fill":
        command = try parseFill(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "press":
        command = try parsePress(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "scroll":
        command = try parseScroll(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "wait":
        command = try parseWait(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "upload":
        command = try parseUpload(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "screenshot":
        command = try parseScreenshot(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "download":
        command = try parseDownload(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "close":
        command = try parseClose(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      case "mcp":
        command = try parseMCP(
          remaining, global: &globalBuilder, endOfOptions: sawEndOfOptionsBeforeCommand)
      default:
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Unknown command '\(commandName)'.",
          hint: "Run 'shaar --help' to list available commands.")
      }
    } catch ScannerControlFlow.helpRequested {
      return CLIParsedInvocation(global: try globalBuilder.build(), command: .help)
    }

    let global = try globalBuilder.build()
    if commandRequiresProfile(command) {
      guard let profile = global.profileSelector,
        !profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else {
        throw CLIArgumentError(
          code: .profileRequired,
          message: "Command '\(commandName)' requires a profile selector.",
          hint: "Pass --profile <selector> or set SHAAR_PROFILE.")
      }
    }

    return CLIParsedInvocation(global: global, command: command)
  }

  /// Maps a parsed CLI invocation (excluding `.help`, `.version`, and `.mcp`) to an `AgentRPCRequest`.
  public static func buildRPCRequest(
    from invocation: CLIParsedInvocation,
    id: JSONRPCID = .int(1),
    stdinValue: String? = nil,
    clientHint: String? = "shaar-cli"
  ) throws -> AgentRPCRequest {
    var params: [String: JSONValue] = [:]
    if invocation.global.noPrompt {
      params["noPrompt"] = .bool(true)
    }

    let method: AgentMethod
    switch invocation.command {
    case .help, .version, .mcp:
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Local CLI mode does not map to a single RPC request.")

    case .status:
      method = .status

    case .profiles:
      method = .profiles

    case .tabs(let windowId, let agentOwnedOnly):
      method = .tabs
      if let windowId { params["windowId"] = .string(windowId) }
      if agentOwnedOnly { params["agentOwnedOnly"] = .bool(true) }

    case .windows(let action):
      switch action {
      case .list:
        method = .windowsList
      case .create(let url, let width, let height):
        method = .windowsCreate
        if let url { params["url"] = .string(url) }
        if let width { params["width"] = .int(Int64(width)) }
        if let height { params["height"] = .int(Int64(height)) }
      case .focus(let windowId):
        method = .windowsFocus
        params["windowId"] = .string(windowId)
      case .close(let windowId, let force):
        method = .windowsClose
        params["windowId"] = .string(windowId)
        if force { params["force"] = .bool(true) }
      }

    case .open(
      let url, let tabId, let newWindow, let windowId, let spaceId, let background, let waitUntil):
      method = .open
      params["url"] = .string(url)
      if let tabId { params["tabId"] = .string(tabId) }
      if newWindow { params["newWindow"] = .bool(true) }
      if let windowId { params["windowId"] = .string(windowId) }
      if let spaceId { params["spaceId"] = .string(spaceId) }
      if background { params["background"] = .bool(true) }
      if let waitUntil { params["waitUntil"] = .string(waitUntil.rawValue) }
      if let timeout = invocation.global.timeout {
        params["timeoutMs"] = .int(CLIDurationParser.milliseconds(of: timeout))
      }

    case .snapshot(let tabId, let maxBytes, let interactiveOnly, let includeIframes):
      method = .snapshot
      params["tabId"] = .string(tabId)
      if let maxBytes { params["maxBytes"] = .int(Int64(maxBytes)) }
      if interactiveOnly { params["interactiveOnly"] = .bool(true) }
      if includeIframes { params["includeIframes"] = .bool(true) }

    case .click(let ref, let tabId, let snapshotGen, let button, let doubleClick, let modifiers):
      method = .click
      params["ref"] = .string(ref)
      params["tabId"] = .string(tabId)
      params["snapshotGen"] = .string(snapshotGen)
      if let button { params["button"] = .string(button.rawValue) }
      if doubleClick { params["doubleClick"] = .bool(true) }
      if !modifiers.isEmpty {
        params["modifiers"] = .array(modifiers.map(JSONValue.string))
      }
      if let timeout = invocation.global.timeout {
        params["timeoutMs"] = .int(CLIDurationParser.milliseconds(of: timeout))
      }

    case .fill(let ref, let tabId, let snapshotGen, let valueSource, let append):
      method = .fill
      params["ref"] = .string(ref)
      params["tabId"] = .string(tabId)
      params["snapshotGen"] = .string(snapshotGen)
      if append { params["append"] = .bool(true) }
      switch valueSource {
      case .inline(let value):
        guard !value.utf8.contains(0) else {
          throw CLIArgumentError(
            code: .invalidArgument,
            message: "Fill value must not contain NUL bytes.")
        }
        params["value"] = .string(value)
      case .stdin:
        guard let stdinValue else {
          throw CLIArgumentError(
            code: .invalidArgument,
            message: "Expected fill value from stdin when --value-stdin is set.")
        }
        guard !stdinValue.utf8.contains(0) else {
          throw CLIArgumentError(
            code: .invalidArgument,
            message: "Fill value must not contain NUL bytes.")
        }
        params["value"] = .string(stdinValue)
      case .clearOnly:
        params["clearOnly"] = .bool(true)
        params["value"] = .string("")
      }

    case .press(let key, let tabId, let modifiers, let ref, let snapshotGen):
      method = .press
      params["key"] = .string(key)
      params["tabId"] = .string(tabId)
      if !modifiers.isEmpty {
        params["modifiers"] = .array(modifiers.map(JSONValue.string))
      }
      if let ref { params["ref"] = .string(ref) }
      if let snapshotGen { params["snapshotGen"] = .string(snapshotGen) }

    case .scroll(let target, let tabId, let amountPx):
      method = .scroll
      params["tabId"] = .string(tabId)
      switch target {
      case .direction(let direction):
        params["direction"] = .string(direction.rawValue)
      case .ref(let ref, let snapshotGen):
        params["ref"] = .string(ref)
        params["snapshotGen"] = .string(snapshotGen)
      }
      if let amountPx { params["amountPx"] = .int(Int64(amountPx)) }

    case .wait(let tabId, let selector, let text, let url, let loadState, let state, let timeout):
      method = .wait
      params["tabId"] = .string(tabId)
      if let selector { params["selector"] = .string(selector) }
      if let text { params["text"] = .string(text) }
      if let url { params["url"] = .string(url) }
      if let loadState { params["loadState"] = .string(loadState.rawValue) }
      if let state { params["state"] = .string(state.rawValue) }
      if let effectiveTimeout = timeout ?? invocation.global.timeout {
        params["timeoutMs"] = .int(CLIDurationParser.milliseconds(of: effectiveTimeout))
      }

    case .upload(let ref, let tabId, let snapshotGen, let canonicalPaths):
      method = .upload
      params["ref"] = .string(ref)
      params["tabId"] = .string(tabId)
      params["snapshotGen"] = .string(snapshotGen)
      params["paths"] = .array(canonicalPaths.map(JSONValue.string))

    case .screenshot(
      let tabId, let outPath, let fullPage, let ref, let snapshotGen, let format, let quality,
      let inline):
      // Single-writer ownership: CLI writes `--out` locally from returned base64; never send
      // `outPath` to the browser host, and always request `inline: true` when `--out` is set
      // so the host returns base64 image bytes for local materialization.
      method = .screenshot
      params["tabId"] = .string(tabId)
      if fullPage { params["fullPage"] = .bool(true) }
      if let ref { params["ref"] = .string(ref) }
      if let snapshotGen { params["snapshotGen"] = .string(snapshotGen) }
      if let format { params["format"] = .string(format.rawValue) }
      if let quality { params["quality"] = .int(Int64(quality)) }
      if inline || outPath != nil { params["inline"] = .bool(true) }

    case .download(let action):
      switch action {
      case .list(let tabId, let limit):
        method = .downloadsList
        if let tabId { params["tabId"] = .string(tabId) }
        if let limit { params["limit"] = .int(Int64(limit)) }
      case .get(let downloadId):
        method = .downloadGet
        params["downloadId"] = .string(downloadId)
      case .wait(let tabId, let saveAs):
        method = .downloadWait
        params["tabId"] = .string(tabId)
        if let saveAs {
          let absoluteSaveAs: String
          if saveAs.hasPrefix("/") {
            absoluteSaveAs = saveAs
          } else {
            let cwd = FileManager.default.currentDirectoryPath
            absoluteSaveAs =
              ((cwd as NSString).appendingPathComponent(saveAs) as NSString)
              .standardizingPath
          }
          params["saveAs"] = .string(absoluteSaveAs)
        }
        if let timeout = invocation.global.timeout {
          params["timeoutMs"] = .int(CLIDurationParser.milliseconds(of: timeout))
        }
      }

    case .close(let tabId, let force):
      method = .closeTab
      params["tabId"] = .string(tabId)
      if force { params["force"] = .bool(true) }
    }

    let profileSelector: String?
    if method.requiresProfile {
      guard let profile = invocation.global.profileSelector,
        !profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else {
        throw CLIArgumentError(
          code: .profileRequired,
          message: "Method '\(method.rawValue)' requires a profile selector.",
          hint: "Pass --profile <selector> or set SHAAR_PROFILE.")
      }
      profileSelector = profile
    } else {
      profileSelector = nil
    }

    return AgentRPCRequest(
      schemaVersion: AgentProtocolConstants.schemaVersion,
      id: id,
      method: method,
      profileSelector: profileSelector,
      params: params,
      clientHint: clientHint)
  }

  // MARK: - Subcommand Parsers

  private func parseStatus(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args, boolFlags: [], valueFlags: [], global: &global, initialEndOfOptions: endOfOptions)
    try ensureNoExtraPositionals(parsed.positionals, command: "status")
    return .status
  }

  private func parseProfiles(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args, boolFlags: [], valueFlags: [], global: &global, initialEndOfOptions: endOfOptions)
    try ensureNoExtraPositionals(parsed.positionals, command: "profiles")
    return .profiles
  }

  private func parseTabs(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: ["--agent-owned"],
      valueFlags: ["--window"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    try ensureNoExtraPositionals(parsed.positionals, command: "tabs")
    return .tabs(
      windowId: try nonEmptyOptional(parsed.value(for: "--window"), flag: "--window"),
      agentOwnedOnly: parsed.hasFlag("--agent-owned"))
  }

  private func parseWindows(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: ["--force"],
      valueFlags: ["--url", "--window", "--width", "--height"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    if parsed.positionals.count > 1 {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Unexpected argument '\(parsed.positionals[1])' for 'windows'.")
    }

    let actionName = parsed.positionals.first ?? "list"
    switch actionName {
    case "list":
      try rejectUnusedFlags(
        parsed, disallowed: ["--url", "--window", "--width", "--height", "--force"],
        context: "windows list")
      return .windows(.list)

    case "create":
      try rejectUnusedFlags(parsed, disallowed: ["--window", "--force"], context: "windows create")
      let url = try nonEmptyOptional(parsed.value(for: "--url"), flag: "--url")
      let width = try parsePositiveInt(
        parsed.value(for: "--width"), flag: "--width", maxValue: Self.maxWindowDimensionLimit)
      let height = try parsePositiveInt(
        parsed.value(for: "--height"), flag: "--height", maxValue: Self.maxWindowDimensionLimit)
      return .windows(.create(url: url, width: width, height: height))

    case "focus":
      try rejectUnusedFlags(
        parsed, disallowed: ["--url", "--width", "--height", "--force"], context: "windows focus")
      let windowId = try requireNonEmptyValue(
        parsed.value(for: "--window"), flag: "--window", command: "windows focus")
      return .windows(.focus(windowId: windowId))

    case "close":
      try rejectUnusedFlags(
        parsed, disallowed: ["--url", "--width", "--height"], context: "windows close")
      let windowId = try requireNonEmptyValue(
        parsed.value(for: "--window"), flag: "--window", command: "windows close")
      return .windows(.close(windowId: windowId, force: parsed.hasFlag("--force")))

    default:
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Unknown windows action '\(actionName)'.",
        hint: "Expected one of: list, create, focus, close.")
    }
  }

  private func parseOpen(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: ["--new-window", "--background"],
      valueFlags: ["--tab", "--window", "--space", "--wait-until"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    guard parsed.positionals.count == 1 else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: parsed.positionals.isEmpty
          ? "Command 'open' requires a <url> argument."
          : "Unexpected argument '\(parsed.positionals[1])' for 'open'.")
    }

    let url = parsed.positionals[0]
    guard !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !url.utf8.contains(0) else {
      throw CLIArgumentError(code: .invalidArgument, message: "URL argument must not be empty.")
    }

    let tabId = try nonEmptyOptional(parsed.value(for: "--tab"), flag: "--tab")
    let newWindow = parsed.hasFlag("--new-window")
    if tabId != nil && newWindow {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Flags --tab and --new-window are mutually exclusive.")
    }

    let waitUntil: CLILoadState?
    if let rawWait = parsed.value(for: "--wait-until") {
      guard let state = CLILoadState(rawValue: rawWait.lowercased()) else {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Invalid --wait-until value '\(rawWait)'.",
          hint: "Allowed values: none, commit, domcontentloaded, load, networkidle.")
      }
      waitUntil = state
    } else {
      waitUntil = nil
    }

    return .open(
      url: url,
      tabId: tabId,
      newWindow: newWindow,
      windowId: try nonEmptyOptional(parsed.value(for: "--window"), flag: "--window"),
      spaceId: try nonEmptyOptional(parsed.value(for: "--space"), flag: "--space"),
      background: parsed.hasFlag("--background"),
      waitUntil: waitUntil)
  }

  private func parseSnapshot(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: ["--interactive-only", "--include-iframes"],
      valueFlags: ["--tab", "--max-bytes"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    try ensureNoExtraPositionals(parsed.positionals, command: "snapshot")
    let tabId = try requireNonEmptyValue(
      parsed.value(for: "--tab"), flag: "--tab", command: "snapshot")
    let maxBytes = try parsePositiveInt(
      parsed.value(for: "--max-bytes"),
      flag: "--max-bytes",
      maxValue: Self.maxSnapshotBytesLimit)
    return .snapshot(
      tabId: tabId,
      maxBytes: maxBytes,
      interactiveOnly: parsed.hasFlag("--interactive-only"),
      includeIframes: parsed.hasFlag("--include-iframes"))
  }

  private func parseClick(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: ["--double"],
      valueFlags: ["--tab", "--snapshot-gen", "--button", "--modifiers"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    guard parsed.positionals.count == 1 else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: parsed.positionals.isEmpty
          ? "Command 'click' requires a <ref> argument."
          : "Unexpected argument '\(parsed.positionals[1])' for 'click'.")
    }

    let ref = try requireNonEmptyRef(parsed.positionals[0], command: "click")
    let tabId = try requireNonEmptyValue(
      parsed.value(for: "--tab"), flag: "--tab", command: "click")
    let snapshotGen = try requireNonEmptyValue(
      parsed.value(for: "--snapshot-gen"), flag: "--snapshot-gen", command: "click")

    let button: CLIClickButton?
    if let rawButton = parsed.value(for: "--button") {
      guard let parsedButton = CLIClickButton(rawValue: rawButton.lowercased()) else {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Invalid --button value '\(rawButton)'.",
          hint: "Allowed values: left, right, middle.")
      }
      button = parsedButton
    } else {
      button = nil
    }

    let modifiers = try parseModifiers(parsed.value(for: "--modifiers"))
    return .click(
      ref: ref,
      tabId: tabId,
      snapshotGen: snapshotGen,
      button: button,
      doubleClick: parsed.hasFlag("--double"),
      modifiers: modifiers)
  }

  private func parseFill(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: ["--value-stdin", "--append", "--clear-only"],
      valueFlags: ["--tab", "--snapshot-gen"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    guard !parsed.positionals.isEmpty else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Command 'fill' requires a <ref> argument.")
    }
    if parsed.positionals.count > 2 {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Unexpected argument '\(parsed.positionals[2])' for 'fill'.")
    }

    let ref = try requireNonEmptyRef(parsed.positionals[0], command: "fill")
    let tabId = try requireNonEmptyValue(
      parsed.value(for: "--tab"), flag: "--tab", command: "fill")
    let snapshotGen = try requireNonEmptyValue(
      parsed.value(for: "--snapshot-gen"), flag: "--snapshot-gen", command: "fill")

    let useStdin = parsed.hasFlag("--value-stdin")
    let clearOnly = parsed.hasFlag("--clear-only")
    let append = parsed.hasFlag("--append")
    let positionalValue: String? = parsed.positionals.count == 2 ? parsed.positionals[1] : nil

    if clearOnly && append {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Flags --clear-only and --append are mutually exclusive.")
    }

    let valueSource: CLIFillValueSource
    if clearOnly {
      if useStdin || positionalValue != nil {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Flag --clear-only cannot be combined with a value or --value-stdin.")
      }
      valueSource = .clearOnly
    } else if useStdin {
      if let positionalValue, positionalValue != "-" {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Cannot pass both an inline value and --value-stdin.",
          hint: "Omit the value argument or pass '-' when using --value-stdin.")
      }
      valueSource = .stdin
    } else if let positionalValue {
      guard !positionalValue.utf8.contains(0) else {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Fill value must not contain NUL bytes.")
      }
      valueSource = .inline(positionalValue)
    } else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Command 'fill' requires a value, --value-stdin, or --clear-only.",
        hint: "Pipe text via --value-stdin so sensitive inputs do not appear in process arguments.")
    }

    return .fill(
      ref: ref,
      tabId: tabId,
      snapshotGen: snapshotGen,
      valueSource: valueSource,
      append: append)
  }

  private func parsePress(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: [],
      valueFlags: ["--tab", "--modifiers", "--ref", "--snapshot-gen"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    guard parsed.positionals.count == 1 else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: parsed.positionals.isEmpty
          ? "Command 'press' requires a <key> argument."
          : "Unexpected argument '\(parsed.positionals[1])' for 'press'.")
    }

    let key = parsed.positionals[0]
    guard !key.isEmpty, !key.utf8.contains(0) else {
      throw CLIArgumentError(code: .invalidArgument, message: "Key argument must not be empty.")
    }
    let loweredKey = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if Self.commandModifiers.contains(loweredKey)
      || loweredKey.hasPrefix("cmd+") || loweredKey.hasPrefix("command+")
      || loweredKey.hasPrefix("meta+")
      || loweredKey.split(separator: "+").dropLast().contains(where: {
        Self.commandModifiers.contains(String($0).trimmingCharacters(in: .whitespacesAndNewlines))
      })
    {
      throw CLIArgumentError(
        code: .invalidArgument,
        message:
          "Command/Meta modifier key events are not supported; click the target button instead.",
        hint: "Use 'shaar click' on the target control (such as the Send button).")
    }
    let tabId = try requireNonEmptyValue(
      parsed.value(for: "--tab"), flag: "--tab", command: "press")
    let modifiers = try parseModifiers(parsed.value(for: "--modifiers"))
    if modifiers.contains(where: { Self.commandModifiers.contains($0) }) {
      throw CLIArgumentError(
        code: .invalidArgument,
        message:
          "Command/Meta modifier key events are not supported; click the target button instead.",
        hint: "Use 'shaar click' on the target control (such as the Send button).")
    }
    let (ref, snapshotGen) = try parseOptionalRefAndGeneration(
      rawRef: parsed.value(for: "--ref"),
      rawGen: parsed.value(for: "--snapshot-gen"),
      command: "press")

    return .press(
      key: key,
      tabId: tabId,
      modifiers: modifiers,
      ref: ref,
      snapshotGen: snapshotGen)
  }

  private func parseScroll(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: [],
      valueFlags: ["--tab", "--amount", "--snapshot-gen"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    guard parsed.positionals.count == 1 else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: parsed.positionals.isEmpty
          ? "Command 'scroll' requires a <target> argument (direction or @ref)."
          : "Unexpected argument '\(parsed.positionals[1])' for 'scroll'.")
    }

    let rawTarget = parsed.positionals[0]
    let tabId = try requireNonEmptyValue(
      parsed.value(for: "--tab"), flag: "--tab", command: "scroll")
    let amountPx = try parsePositiveInt(
      parsed.value(for: "--amount"), flag: "--amount", maxValue: Self.maxScrollAmountLimit)
    let rawGen = try nonEmptyOptional(parsed.value(for: "--snapshot-gen"), flag: "--snapshot-gen")

    let target: CLIScrollTarget
    if rawTarget.hasPrefix("@") {
      let ref = try requireNonEmptyRef(rawTarget, command: "scroll")
      guard let snapshotGen = rawGen else {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Scrolling to an element reference requires --snapshot-gen <gen>.")
      }
      target = .ref(ref, snapshotGen: snapshotGen)
    } else if let direction = CLIScrollDirection(rawValue: rawTarget.lowercased()) {
      if rawGen != nil {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Flag --snapshot-gen is only valid when scrolling to an @ref target.")
      }
      target = .direction(direction)
    } else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Invalid scroll target '\(rawTarget)'.",
        hint: "Expected up, down, left, right, top, bottom, or an @ref.")
    }

    return .scroll(target: target, tabId: tabId, amountPx: amountPx)
  }

  private func parseWait(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: [],
      valueFlags: ["--tab", "--selector", "--text", "--url", "--load-state", "--state"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    try ensureNoExtraPositionals(parsed.positionals, command: "wait")

    let tabId = try requireNonEmptyValue(
      parsed.value(for: "--tab"), flag: "--tab", command: "wait")
    let selector = try nonEmptyOptional(parsed.value(for: "--selector"), flag: "--selector")
    let text = try nonEmptyOptional(parsed.value(for: "--text"), flag: "--text")
    let url = try nonEmptyOptional(parsed.value(for: "--url"), flag: "--url")

    let loadState: CLILoadState?
    if let rawLoadState = parsed.value(for: "--load-state") {
      guard let state = CLILoadState(rawValue: rawLoadState.lowercased()), state != .none else {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Invalid --load-state value '\(rawLoadState)'.",
          hint: "Allowed values: commit, domcontentloaded, load, networkidle.")
      }
      loadState = state
    } else {
      loadState = nil
    }

    let elementState: CLIWaitElementState?
    if let rawState = parsed.value(for: "--state") {
      guard let state = CLIWaitElementState(rawValue: rawState.lowercased()) else {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Invalid --state value '\(rawState)'.",
          hint: "Allowed values: attached, detached, visible, hidden.")
      }
      elementState = state
    } else {
      elementState = nil
    }

    guard selector != nil || text != nil || url != nil || loadState != nil else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Command 'wait' requires at least one condition.",
        hint: "Pass --selector, --text, --url, or --load-state.")
    }

    return .wait(
      tabId: tabId,
      selector: selector,
      text: text,
      url: url,
      loadState: loadState,
      state: elementState,
      timeout: try global.currentTimeout())
  }

  private func parseUpload(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: [],
      valueFlags: ["--tab", "--snapshot-gen"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    guard parsed.positionals.count >= 2 else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Command 'upload' requires <ref> and at least one <path>.")
    }

    let ref = try requireNonEmptyRef(parsed.positionals[0], command: "upload")
    let tabId = try requireNonEmptyValue(
      parsed.value(for: "--tab"), flag: "--tab", command: "upload")
    let snapshotGen = try requireNonEmptyValue(
      parsed.value(for: "--snapshot-gen"), flag: "--snapshot-gen", command: "upload")

    // Enforce profile requirement BEFORE touching the local filesystem for upload paths.
    let validatedGlobal = try global.build()
    guard let profile = validatedGlobal.profileSelector,
      !profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      throw CLIArgumentError(
        code: .profileRequired,
        message: "Command 'upload' requires a profile selector.",
        hint: "Pass --profile <selector> or set SHAAR_PROFILE.")
    }

    let rawPaths = Array(parsed.positionals.dropFirst())
    var canonicalPaths: [String] = []
    canonicalPaths.reserveCapacity(rawPaths.count)
    for rawPath in rawPaths {
      guard !rawPath.isEmpty else {
        throw CLIArgumentError(code: .invalidArgument, message: "Upload path must not be empty.")
      }
      guard !rawPath.utf8.contains(0) else {
        throw CLIArgumentError(
          code: .invalidArgument, message: "Upload path must not contain NUL bytes.")
      }
      canonicalPaths.append(try pathCanonicalizer(rawPath))
    }

    return .upload(
      ref: ref,
      tabId: tabId,
      snapshotGen: snapshotGen,
      canonicalPaths: canonicalPaths)
  }

  private func parseScreenshot(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: ["--full-page", "--inline"],
      valueFlags: ["--tab", "--out", "--ref", "--snapshot-gen", "--format", "--quality"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    try ensureNoExtraPositionals(parsed.positionals, command: "screenshot")

    let tabId = try requireNonEmptyValue(
      parsed.value(for: "--tab"), flag: "--tab", command: "screenshot")
    let outPath = try nonEmptyOptional(parsed.value(for: "--out"), flag: "--out")
    if let outPath, outPath.utf8.contains(0) {
      throw CLIArgumentError(
        code: .invalidArgument, message: "Flag --out must not contain NUL bytes.")
    }

    let (ref, snapshotGen) = try parseOptionalRefAndGeneration(
      rawRef: parsed.value(for: "--ref"),
      rawGen: parsed.value(for: "--snapshot-gen"),
      command: "screenshot")

    let format: CLIScreenshotFormat?
    if let rawFormat = parsed.value(for: "--format") {
      guard let parsedFormat = CLIScreenshotFormat(rawValue: rawFormat.lowercased()) else {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Invalid --format value '\(rawFormat)'.",
          hint: "Allowed values: png, jpeg.")
      }
      format = parsedFormat
    } else {
      format = nil
    }

    let quality: Int?
    if let rawQuality = parsed.value(for: "--quality") {
      guard isASCIIUnsignedInteger(rawQuality),
        let parsedQuality = Int(rawQuality),
        (1...100).contains(parsedQuality)
      else {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Flag --quality must be an integer between 1 and 100.")
      }
      quality = parsedQuality
    } else {
      quality = nil
    }

    return .screenshot(
      tabId: tabId,
      outPath: outPath,
      fullPage: parsed.hasFlag("--full-page"),
      ref: ref,
      snapshotGen: snapshotGen,
      format: format,
      quality: quality,
      inline: parsed.hasFlag("--inline"))
  }

  private func parseDownload(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: ["--list", "--wait"],
      valueFlags: ["--tab", "--id", "--save-as", "--limit"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    try ensureNoExtraPositionals(parsed.positionals, command: "download")

    let isList = parsed.hasFlag("--list")
    let isWait = parsed.hasFlag("--wait")
    let downloadId = try nonEmptyOptional(parsed.value(for: "--id"), flag: "--id")
    let modeCount = (isList ? 1 : 0) + (isWait ? 1 : 0) + (downloadId != nil ? 1 : 0)

    guard modeCount == 1 else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Command 'download' requires exactly one mode: --list, --id <id>, or --wait.",
        hint: "Use --list [--tab <id>], --id <id>, or --tab <id> --wait [--save-as <path>].")
    }

    let tabId = try nonEmptyOptional(parsed.value(for: "--tab"), flag: "--tab")
    let saveAs = try nonEmptyOptional(parsed.value(for: "--save-as"), flag: "--save-as")
    if let saveAs, saveAs.utf8.contains(0) {
      throw CLIArgumentError(
        code: .invalidArgument, message: "Flag --save-as must not contain NUL bytes.")
    }
    let limit = try parsePositiveInt(
      parsed.value(for: "--limit"), flag: "--limit", maxValue: Self.maxDownloadsListLimit)

    if isList {
      if saveAs != nil {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Flag --save-as is only valid with --wait.")
      }
      return .download(.list(tabId: tabId, limit: limit))
    }

    if let downloadId {
      if tabId != nil || saveAs != nil || limit != nil {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Flag --id cannot be combined with --tab, --save-as, or --limit.")
      }
      return .download(.get(downloadId: downloadId))
    }

    if limit != nil {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Flag --limit is only valid with --list.")
    }
    guard let waitTabId = tabId else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Flag --wait requires --tab <id>.")
    }
    return .download(.wait(tabId: waitTabId, saveAs: saveAs))
  }

  private func parseClose(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: ["--force"],
      valueFlags: ["--tab"],
      global: &global,
      initialEndOfOptions: endOfOptions)
    try ensureNoExtraPositionals(parsed.positionals, command: "close")
    let tabId = try requireNonEmptyValue(
      parsed.value(for: "--tab"), flag: "--tab", command: "close")
    return .close(tabId: tabId, force: parsed.hasFlag("--force"))
  }

  private func parseMCP(
    _ args: [String], global: inout GlobalOptionBuilder, endOfOptions: Bool
  ) throws -> CLICommand {
    let parsed = try scanTokens(
      args,
      boolFlags: ["--read-only"],
      valueFlags: [],
      global: &global,
      initialEndOfOptions: endOfOptions)
    try ensureNoExtraPositionals(parsed.positionals, command: "mcp")
    let builtGlobal = try global.build()
    return .mcp(
      CLIMCPOptions(
        profileSelector: builtGlobal.profileSelector,
        readOnly: parsed.hasFlag("--read-only"),
        socketPath: builtGlobal.socketPath,
        channel: builtGlobal.channel,
        verbose: builtGlobal.verbose))
  }

  // MARK: - Token Scanner & Validation Helpers

  private struct ScannedTokens {
    var boolFlags: Set<String> = []
    var valueFlags: [String: String] = [:]
    var positionals: [String] = []

    func hasFlag(_ name: String) -> Bool {
      boolFlags.contains(name)
    }

    func value(for name: String) -> String? {
      valueFlags[name]
    }
  }

  private func scanTokens(
    _ args: [String],
    boolFlags: Set<String>,
    valueFlags: Set<String>,
    global: inout GlobalOptionBuilder,
    initialEndOfOptions: Bool
  ) throws -> ScannedTokens {
    var result = ScannedTokens()
    var index = 0
    var endOfOptions = initialEndOfOptions

    while index < args.count {
      let token = args[index]
      if endOfOptions {
        result.positionals.append(token)
        index += 1
        continue
      }
      if token == "--" {
        endOfOptions = true
        index += 1
        continue
      }
      if token == "--help" || token == "-h" {
        throw ScannerControlFlow.helpRequested
      }
      // Single "-" is treated as a positional argument (for example, `fill @e1 - --value-stdin`).
      if token == "-" || !token.hasPrefix("-") {
        result.positionals.append(token)
        index += 1
        continue
      }

      let globalConsumed = try global.consumeFlag(at: index, in: args)
      if globalConsumed > 0 {
        index += globalConsumed
        continue
      }

      let (name, inlineValue) = splitFlagToken(token)
      if boolFlags.contains(name) {
        if inlineValue != nil {
          throw CLIArgumentError(
            code: .invalidArgument,
            message: "Flag '\(name)' does not accept a value.")
        }
        result.boolFlags.insert(name)
        index += 1
        continue
      }

      if valueFlags.contains(name) {
        guard result.valueFlags[name] == nil else {
          throw CLIArgumentError(
            code: .invalidArgument,
            message: "Duplicate flag '\(name)' is not allowed.")
        }
        if let inlineValue {
          result.valueFlags[name] = inlineValue
          index += 1
        } else {
          guard index + 1 < args.count else {
            throw CLIArgumentError(
              code: .invalidArgument,
              message: "Flag '\(name)' requires a value.")
          }
          let nextValue = args[index + 1]
          try Self.validateSpaceSeparatedFlagValue(nextValue, flag: name)
          result.valueFlags[name] = nextValue
          index += 2
        }
        continue
      }

      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Unknown flag '\(name)'.",
        hint: "Run 'shaar --help' to inspect supported flags.")
    }

    return result
  }

  private static func validateSpaceSeparatedFlagValue(_ value: String, flag: String) throws {
    if value == "--" || value.hasPrefix("-") {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Flag '\(flag)' requires a value (got '\(value)').",
        hint: "Use '\(flag)=\(value)' if the value intentionally starts with '-'.")
    }
  }

  private func commandRequiresProfile(_ command: CLICommand) -> Bool {
    switch command {
    case .help, .version, .status, .profiles, .mcp:
      return false
    case .tabs, .windows, .open, .snapshot, .click, .fill, .press, .scroll, .wait, .upload,
      .screenshot, .download, .close:
      return true
    }
  }

  private func ensureNoExtraPositionals(_ positionals: [String], command: String) throws {
    if let extra = positionals.first {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Unexpected argument '\(extra)' for '\(command)'.")
    }
  }

  private func rejectUnusedFlags(
    _ scanned: ScannedTokens, disallowed: [String], context: String
  ) throws {
    for flag in disallowed {
      if scanned.boolFlags.contains(flag) || scanned.valueFlags[flag] != nil {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Flag '\(flag)' is not valid for '\(context)'.")
      }
    }
  }

  private func nonEmptyOptional(_ value: String?, flag: String) throws -> String? {
    guard let value else { return nil }
    guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Flag '\(flag)' must not be empty.")
    }
    guard !value.utf8.contains(0) else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Flag '\(flag)' must not contain NUL bytes.")
    }
    return value
  }

  private func requireNonEmptyValue(
    _ value: String?, flag: String, command: String
  ) throws -> String {
    guard let checked = try nonEmptyOptional(value, flag: flag) else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Command '\(command)' requires \(flag) <value>.")
    }
    return checked
  }

  private func requireNonEmptyRef(_ raw: String, command: String) throws -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.utf8.contains(0) else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Command '\(command)' requires a non-empty element reference.")
    }
    return trimmed
  }

  private func parsePositiveInt(
    _ raw: String?, flag: String, maxValue: Int
  ) throws -> Int? {
    guard let raw else { return nil }
    guard isASCIIUnsignedInteger(raw), let value = Int(raw), value > 0 else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Flag '\(flag)' requires a positive integer, got '\(raw)'.")
    }
    guard value <= maxValue else {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Flag '\(flag)' value \(value) exceeds maximum allowed \(maxValue).")
    }
    return value
  }

  private func isASCIIUnsignedInteger(_ value: String) -> Bool {
    guard !value.isEmpty else { return false }
    for byte in value.utf8 {
      if byte < 0x30 || byte > 0x39 {
        return false
      }
    }
    return true
  }

  private func parseModifiers(_ raw: String?) throws -> [String] {
    guard let raw else { return [] }
    let parts = raw.split(separator: ",", omittingEmptySubsequences: false).map {
      $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
    guard !parts.isEmpty else { return [] }
    for part in parts {
      guard !part.isEmpty, Self.allowedModifiers.contains(part) else {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Invalid modifier '\(part)'.",
          hint: "Allowed modifiers: shift, control, ctrl, alt, option, meta, command, cmd.")
      }
    }
    return parts
  }

  private func parseOptionalRefAndGeneration(
    rawRef: String?, rawGen: String?, command: String
  ) throws -> (String?, String?) {
    let ref = try nonEmptyOptional(rawRef, flag: "--ref")
    let gen = try nonEmptyOptional(rawGen, flag: "--snapshot-gen")
    if ref != nil && gen == nil {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Flag --ref requires --snapshot-gen <gen> on '\(command)'.")
    }
    if ref == nil && gen != nil {
      throw CLIArgumentError(
        code: .invalidArgument,
        message: "Flag --snapshot-gen requires --ref <ref> on '\(command)'.")
    }
    return (ref, gen)
  }

  private func splitFlagToken(_ token: String) -> (String, String?) {
    if let equalsIndex = token.firstIndex(of: "=") {
      return (String(token[..<equalsIndex]), String(token[token.index(after: equalsIndex)...]))
    }
    return (token, nil)
  }

  private func flagName(of token: String) -> String {
    splitFlagToken(token).0
  }

  private struct GlobalOptionBuilder {
    var profileSelector: String?
    var rawTimeout: String?
    var socketPath: String?
    var rawChannel: String?
    var jsonOutput: Bool = true
    var pretty: Bool = false
    var noPrompt: Bool = false
    var verbose: Bool = false
    private var explicitValueFlags: Set<String> = []

    init(environment: [String: String]) throws {
      if let envProfile = environment["SHAAR_PROFILE"], !envProfile.isEmpty {
        guard !envProfile.utf8.contains(0) else {
          throw CLIArgumentError(
            code: .invalidArgument,
            message: "SHAAR_PROFILE must not contain NUL bytes.")
        }
        if !envProfile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          profileSelector = envProfile
        }
      }
      if let envTimeout = environment["SHAAR_TIMEOUT"], !envTimeout.isEmpty {
        rawTimeout = envTimeout
      }
      if let envSocket = environment["SHAAR_SOCKET"], !envSocket.isEmpty {
        socketPath = envSocket
      }
      if let envChannel = environment["SHAAR_CHANNEL"], !envChannel.isEmpty {
        rawChannel = envChannel
      }
    }

    mutating func consumeFlag(at index: Int, in args: [String]) throws -> Int {
      let token = args[index]
      let name: String
      let inlineValue: String?
      if let equalsIndex = token.firstIndex(of: "=") {
        name = String(token[..<equalsIndex])
        inlineValue = String(token[token.index(after: equalsIndex)...])
      } else {
        name = token
        inlineValue = nil
      }

      switch name {
      case "--json":
        try ensureNoInlineValue(inlineValue, flag: name)
        jsonOutput = true
        return 1
      case "--pretty":
        try ensureNoInlineValue(inlineValue, flag: name)
        pretty = true
        return 1
      case "--no-prompt":
        try ensureNoInlineValue(inlineValue, flag: name)
        noPrompt = true
        return 1
      case "--verbose":
        try ensureNoInlineValue(inlineValue, flag: name)
        verbose = true
        return 1
      case "--profile":
        try recordExplicitValueFlag(name)
        let (value, consumed) = try takeValue(
          inlineValue: inlineValue, at: index, in: args, flag: name)
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          !value.utf8.contains(0)
        else {
          throw CLIArgumentError(
            code: .invalidArgument,
            message: "Flag '--profile' must be a non-empty value without NUL bytes.")
        }
        profileSelector = value
        return consumed
      case "--timeout":
        try recordExplicitValueFlag(name)
        let (value, consumed) = try takeValue(
          inlineValue: inlineValue, at: index, in: args, flag: name)
        rawTimeout = value
        return consumed
      case "--socket":
        try recordExplicitValueFlag(name)
        let (value, consumed) = try takeValue(
          inlineValue: inlineValue, at: index, in: args, flag: name)
        socketPath = value
        return consumed
      case "--channel":
        try recordExplicitValueFlag(name)
        let (value, consumed) = try takeValue(
          inlineValue: inlineValue, at: index, in: args, flag: name)
        rawChannel = value
        return consumed
      default:
        return 0
      }
    }

    func currentTimeout() throws -> Duration? {
      guard let rawTimeout else { return nil }
      return try CLIDurationParser.parse(rawTimeout)
    }

    func build() throws -> CLIGlobalOptions {
      let timeout = try currentTimeout()
      let channel: AgentReleaseChannel
      if let rawChannel {
        guard let parsed = AgentReleaseChannel(rawValue: rawChannel.lowercased()) else {
          throw CLIArgumentError(
            code: .invalidArgument,
            message: "Invalid --channel value '\(rawChannel)'.",
            hint: "Allowed values: stable, preview.")
        }
        channel = parsed
      } else {
        channel = .stable
      }

      if let profileSelector {
        guard !profileSelector.utf8.contains(0) else {
          throw CLIArgumentError(
            code: .invalidArgument,
            message: "Profile selector must not contain NUL bytes.")
        }
      }

      if let socketPath {
        guard !socketPath.isEmpty, !socketPath.utf8.contains(0) else {
          throw CLIArgumentError(
            code: .invalidArgument,
            message: "Flag --socket must be a non-empty path without NUL bytes.")
        }
      }

      return CLIGlobalOptions(
        profileSelector: profileSelector,
        timeout: timeout,
        socketPath: socketPath,
        channel: channel,
        jsonOutput: jsonOutput,
        pretty: pretty,
        noPrompt: noPrompt,
        verbose: verbose)
    }

    private mutating func recordExplicitValueFlag(_ flag: String) throws {
      guard explicitValueFlags.insert(flag).inserted else {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Duplicate flag '\(flag)' is not allowed.")
      }
    }

    private func ensureNoInlineValue(_ inlineValue: String?, flag: String) throws {
      if inlineValue != nil {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Flag '\(flag)' does not accept a value.")
      }
    }

    private func takeValue(
      inlineValue: String?, at index: Int, in args: [String], flag: String
    ) throws -> (String, Int) {
      if let inlineValue {
        return (inlineValue, 1)
      }
      guard index + 1 < args.count else {
        throw CLIArgumentError(
          code: .invalidArgument,
          message: "Flag '\(flag)' requires a value.")
      }
      let nextValue = args[index + 1]
      try CLIArgumentParser.validateSpaceSeparatedFlagValue(nextValue, flag: flag)
      return (nextValue, 2)
    }
  }
}
