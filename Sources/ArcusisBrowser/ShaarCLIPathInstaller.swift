// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The Mac App Store sandbox forbids local CLI/MCP socket control, so this installer
// compiles to nothing when SHAAR_APPSTORE is defined. See DistributionChannel.
#if !SHAAR_APPSTORE
  import Darwin
  import Foundation

  enum ShaarCLIMoveReason: Equatable, Sendable {
    case appTranslocation
    case diskImageVolume
    case temporaryLocation
  }

  enum ShaarCLIPathStatus: Equatable, Sendable {
    case installed(path: String)
    case outdated(path: String, currentTarget: String)
    case conflict(path: String)
    case notInstalled
    case bundleUnavailable
    case moveToApplicationsRequired(path: String, reason: ShaarCLIMoveReason)
  }

  enum ShaarCLIPathEntry: Equatable, Sendable {
    case missing
    case symlink(target: String)
    case other
  }

  enum ShaarCLIPathInstallerError: Error, Equatable, Sendable {
    case directoryNotWritable(String)
    case symlinkDirectoryRefused(String)
    case unsafeDirectoryPermissions(String)
    case symlinkCreationFailed(path: String, errnoCode: Int32)
    case renameFailed(from: String, to: String, errnoCode: Int32)
    case unlinkFailed(path: String, errnoCode: Int32)
    case directoryCreationFailed(path: String, errnoCode: Int32)
  }

  struct ShaarCLIPathCandidate: Equatable, Sendable {
    let path: String
    let requiresExistingDirectory: Bool
    /// When `requiresExistingDirectory == false`, step safely component-by-component beneath
    /// `homeDirectoryURL` using `O_NOFOLLOW` instead of trusting symlinks in the path.
    let relativeDirectoryComponents: [String]?

    init(
      path: String,
      requiresExistingDirectory: Bool,
      relativeDirectoryComponents: [String]? = nil
    ) {
      self.path = URL(fileURLWithPath: path).standardizedFileURL.path
      self.requiresExistingDirectory = requiresExistingDirectory
      self.relativeDirectoryComponents = relativeDirectoryComponents
    }

    var directoryPath: String {
      URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL.path
    }

    var fileName: String {
      URL(fileURLWithPath: path).lastPathComponent
    }
  }

  struct ShaarCLIInspection: Equatable, Sendable {
    let status: ShaarCLIPathStatus
    let bundleCLIPath: String
    let localBinDirectory: String
    let localBinOnPATH: Bool
    let hasRemovableShaarSymlink: Bool
    let shellPathSnippet: String
    let mcpConfigJSON: String

    var installedPath: String? {
      if case .installed(let path) = status { return path }
      return nil
    }

    var needsLocalBinPathHint: Bool {
      guard case .installed(let path) = status else { return false }
      let parent = URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL.path
      let localBin = URL(fileURLWithPath: localBinDirectory).standardizedFileURL.path
      return parent == localBin && !localBinOnPATH
    }
  }

  /// Operations executed against an open, pinned directory file descriptor (`dirfd`).
  protocol ShaarCLIDirectoryOperations: Sendable {
    var directoryPath: String { get }
    func entry(named name: String) -> ShaarCLIPathEntry
    func createSymlink(named name: String, toDestination target: String) throws
    func renameItem(from sourceName: String, to destinationName: String) throws
    func unlinkItem(named name: String) throws
  }

  /// Low-level filesystem operations used by `ShaarCLIPathInstaller`, injectable for temp-dir tests.
  protocol ShaarCLIFileSystem: Sendable {
    func entry(atPath path: String) -> ShaarCLIPathEntry
    func isExecutableRegularFile(atPath path: String) -> Bool
    func isWritableDirectory(atPath path: String) -> Bool
    func withExistingDirectory<T>(
      atPath directoryPath: String,
      requireWritable: Bool,
      _ body: (any ShaarCLIDirectoryOperations) throws -> T
    ) throws -> T
    func withOwnedSubdirectory<T>(
      under baseDirectoryPath: String,
      components: [String],
      createIfMissing: Bool,
      requireWritable: Bool,
      _ body: (any ShaarCLIDirectoryOperations) throws -> T
    ) throws -> T
    func readRegularFile(atPath path: String, maxBytes: Int) -> String?
    func listDirectory(atPath path: String) -> [String]
  }

  private struct POSIXPinnedDirectory: ShaarCLIDirectoryOperations {
    let fd: Int32
    let directoryPath: String

    func entry(named name: String) -> ShaarCLIPathEntry {
      var st = stat()
      if Darwin.fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) != 0 {
        let code = errno
        if code == ENOENT || code == ENOTDIR {
          return .missing
        }
        return .other
      }
      if (st.st_mode & mode_t(S_IFMT)) == mode_t(S_IFLNK) {
        guard let target = readSymlinkTarget(named: name) else {
          return .other
        }
        return .symlink(target: target)
      }
      return .other
    }

    func createSymlink(named name: String, toDestination target: String) throws {
      if Darwin.symlinkat(target, fd, name) != 0 {
        let fullPath = URL(fileURLWithPath: directoryPath).appending(path: name).path
        throw ShaarCLIPathInstallerError.symlinkCreationFailed(path: fullPath, errnoCode: errno)
      }
    }

    func renameItem(from sourceName: String, to destinationName: String) throws {
      if Darwin.renameat(fd, sourceName, fd, destinationName) != 0 {
        let fromPath = URL(fileURLWithPath: directoryPath).appending(path: sourceName).path
        let toPath = URL(fileURLWithPath: directoryPath).appending(path: destinationName).path
        throw ShaarCLIPathInstallerError.renameFailed(
          from: fromPath, to: toPath, errnoCode: errno)
      }
    }

    func unlinkItem(named name: String) throws {
      if Darwin.unlinkat(fd, name, 0) != 0 {
        let fullPath = URL(fileURLWithPath: directoryPath).appending(path: name).path
        throw ShaarCLIPathInstallerError.unlinkFailed(path: fullPath, errnoCode: errno)
      }
    }

    private func readSymlinkTarget(named name: String) -> String? {
      var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
      let length = Darwin.readlinkat(fd, name, &buffer, buffer.count - 1)
      guard length > 0, length < buffer.count - 1 else { return nil }
      let bytes = buffer.prefix(length).map { UInt8(bitPattern: $0) }
      return String(bytes: bytes, encoding: .utf8)
    }
  }

  struct POSIXShaarCLIFileSystem: ShaarCLIFileSystem {
    func entry(atPath path: String) -> ShaarCLIPathEntry {
      let url = URL(fileURLWithPath: path).standardizedFileURL
      let directoryPath = url.deletingLastPathComponent().path
      let fileName = url.lastPathComponent
      let fd = Darwin.open(directoryPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard fd >= 0 else {
        let code = errno
        return (code == ENOENT || code == ENOTDIR) ? .missing : .other
      }
      defer { _ = Darwin.close(fd) }
      return POSIXPinnedDirectory(fd: fd, directoryPath: directoryPath).entry(named: fileName)
    }

    func isExecutableRegularFile(atPath path: String) -> Bool {
      var st = stat()
      guard Darwin.lstat(path, &st) == 0 else { return false }
      guard (st.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else { return false }
      return Darwin.access(path, X_OK) == 0
    }

    func isWritableDirectory(atPath path: String) -> Bool {
      let fd = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard fd >= 0 else { return false }
      defer { _ = Darwin.close(fd) }
      var st = stat()
      guard Darwin.fstat(fd, &st) == 0,
        (st.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
        (st.st_mode & mode_t(S_IWOTH)) == 0
      else { return false }
      guard let actualPath = Self.canonicalPath(forFileDescriptor: fd),
        Self.fdPathMatchesDirectory(actualPath, expectedDirectoryPath: path)
      else { return false }
      return Darwin.faccessat(fd, ".", W_OK, 0) == 0
    }

    func withExistingDirectory<T>(
      atPath directoryPath: String,
      requireWritable: Bool,
      _ body: (any ShaarCLIDirectoryOperations) throws -> T
    ) throws -> T {
      let openFlags =
        requireWritable
        ? (O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        : (O_RDONLY | O_DIRECTORY | O_CLOEXEC)
      let fd = Darwin.open(directoryPath, openFlags)
      guard fd >= 0 else {
        let code = errno
        if requireWritable, code == ELOOP || code == ENOTDIR {
          throw ShaarCLIPathInstallerError.symlinkDirectoryRefused(directoryPath)
        }
        throw ShaarCLIPathInstallerError.directoryNotWritable(directoryPath)
      }
      defer { _ = Darwin.close(fd) }
      var st = stat()
      guard Darwin.fstat(fd, &st) == 0,
        (st.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR)
      else {
        throw ShaarCLIPathInstallerError.directoryNotWritable(directoryPath)
      }
      if requireWritable {
        guard let actualPath = Self.canonicalPath(forFileDescriptor: fd),
          Self.fdPathMatchesDirectory(actualPath, expectedDirectoryPath: directoryPath)
        else {
          throw ShaarCLIPathInstallerError.symlinkDirectoryRefused(directoryPath)
        }
        guard (st.st_mode & mode_t(S_IWOTH)) == 0 else {
          throw ShaarCLIPathInstallerError.unsafeDirectoryPermissions(directoryPath)
        }
        if Darwin.faccessat(fd, ".", W_OK, 0) != 0 {
          throw ShaarCLIPathInstallerError.directoryNotWritable(directoryPath)
        }
      }
      return try body(POSIXPinnedDirectory(fd: fd, directoryPath: directoryPath))
    }

    private static func canonicalPath(forFileDescriptor fd: Int32) -> String? {
      var pathBuffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
      let rc: Int32 = pathBuffer.withUnsafeMutableBytes { rawBuffer in
        guard let base = rawBuffer.baseAddress else { return -1 }
        return Darwin.fcntl(fd, F_GETPATH, base)
      }
      guard rc == 0 else { return nil }
      let nulIndex = pathBuffer.firstIndex(of: 0) ?? pathBuffer.count
      return String(decoding: pathBuffer[..<nulIndex], as: UTF8.self)
    }

    private static func fdPathMatchesDirectory(
      _ actualPath: String,
      expectedDirectoryPath: String
    ) -> Bool {
      let standardized = URL(fileURLWithPath: expectedDirectoryPath).standardizedFileURL.path
      if actualPath == standardized {
        return true
      }
      if standardized == "/var" || standardized.hasPrefix("/var/")
        || standardized == "/tmp" || standardized.hasPrefix("/tmp/")
        || standardized == "/etc" || standardized.hasPrefix("/etc/"),
        actualPath == "/private" + standardized
      {
        return true
      }
      return false
    }

    func withOwnedSubdirectory<T>(
      under baseDirectoryPath: String,
      components: [String],
      createIfMissing: Bool,
      requireWritable: Bool,
      _ body: (any ShaarCLIDirectoryOperations) throws -> T
    ) throws -> T {
      var currentPath = URL(fileURLWithPath: baseDirectoryPath).standardizedFileURL.path
      var currentFD = Darwin.open(currentPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
      guard currentFD >= 0 else {
        throw ShaarCLIPathInstallerError.directoryNotWritable(currentPath)
      }
      defer {
        if currentFD >= 0 { _ = Darwin.close(currentFD) }
      }

      let expectedUID = Darwin.geteuid()
      for component in components {
        let nextPath = URL(fileURLWithPath: currentPath).appending(path: component)
          .standardizedFileURL.path
        if createIfMissing {
          if Darwin.mkdirat(currentFD, component, mode_t(0o755)) != 0 {
            let code = errno
            if code != EEXIST {
              throw ShaarCLIPathInstallerError.directoryCreationFailed(
                path: nextPath, errnoCode: code)
            }
          }
        }
        let nextFD = Darwin.openat(
          currentFD, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard nextFD >= 0 else {
          let code = errno
          if code == ELOOP || code == ENOTDIR {
            throw ShaarCLIPathInstallerError.symlinkDirectoryRefused(nextPath)
          }
          throw ShaarCLIPathInstallerError.directoryNotWritable(nextPath)
        }
        var st = stat()
        guard Darwin.fstat(nextFD, &st) == 0,
          (st.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR)
        else {
          _ = Darwin.close(nextFD)
          throw ShaarCLIPathInstallerError.symlinkDirectoryRefused(nextPath)
        }
        guard st.st_uid == expectedUID,
          (st.st_mode & mode_t(S_IWOTH)) == 0
        else {
          _ = Darwin.close(nextFD)
          throw ShaarCLIPathInstallerError.unsafeDirectoryPermissions(nextPath)
        }
        if requireWritable, (st.st_mode & mode_t(S_IWUSR)) == 0 {
          _ = Darwin.close(nextFD)
          throw ShaarCLIPathInstallerError.directoryNotWritable(nextPath)
        }
        _ = Darwin.close(currentFD)
        currentFD = nextFD
        currentPath = nextPath
      }

      return try body(POSIXPinnedDirectory(fd: currentFD, directoryPath: currentPath))
    }

    func readRegularFile(atPath path: String, maxBytes: Int) -> String? {
      let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
      guard fd >= 0 else { return nil }
      defer { _ = Darwin.close(fd) }
      var st = stat()
      guard Darwin.fstat(fd, &st) == 0,
        (st.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
        st.st_size >= 0,
        st.st_size <= Int64(maxBytes)
      else { return nil }

      var data = Data()
      data.reserveCapacity(min(Int(st.st_size), maxBytes))
      var chunk = [UInt8](repeating: 0, count: 16_384)
      let limit = maxBytes + 1
      while true {
        let remaining = limit - data.count
        guard remaining > 0 else { return nil }
        let count = Darwin.read(fd, &chunk, min(chunk.count, remaining))
        if count == 0 { break }
        if count < 0 {
          if errno == EINTR { continue }
          return nil
        }
        data.append(contentsOf: chunk[..<count])
        if data.count > maxBytes { return nil }
      }
      return String(data: data, encoding: .utf8)
    }

    func listDirectory(atPath path: String) -> [String] {
      guard let entries = try? FileManager.default.contentsOfDirectory(atPath: path) else {
        return []
      }
      return entries.sorted()
    }
  }

  /// Async interface for inspecting, installing, and removing the `shaar` CLI symlink.
  protocol ShaarCLIPathInstalling: Sendable {
    func inspect() async -> ShaarCLIInspection
    func install() async throws -> ShaarCLIInspection
    func remove() async throws -> ShaarCLIInspection
  }

  /// Side-effect-free installer used by visual and layout tests when no live model is supplied.
  struct PassiveShaarCLIPathInstaller: ShaarCLIPathInstalling {
    let inspection: ShaarCLIInspection

    init(
      inspection: ShaarCLIInspection = ShaarCLIPathInstaller.passiveInspection()
    ) {
      self.inspection = inspection
    }

    func inspect() async -> ShaarCLIInspection { inspection }
    func install() async throws -> ShaarCLIInspection { inspection }
    func remove() async throws -> ShaarCLIInspection { inspection }
  }

  /// Non-root PATH symlink installer for the bundled `shaar` CLI binary.
  ///
  /// Uses pinned `dirfd` POSIX `*at` syscalls (`fstatat`, `readlinkat`, `symlinkat`, `renameat`,
  /// `unlinkat`, `openat(..., O_NOFOLLOW)`). Never requests administrator privileges, never invokes
  /// `osascript`, never mutates shell dotfiles, and never overwrites or removes foreign entries.
  struct ShaarCLIPathInstaller: ShaarCLIPathInstalling, Sendable {
    static let cliBinaryRelativePath = "Contents/MacOS/shaar"
    static let cliBinarySuffix = "/Contents/MacOS/shaar"
    static let localBinShellSnippet = #"export PATH="$HOME/.local/bin:$PATH""#
    private static let temporaryPathPrefixes = [
      "/tmp/",
      "/private/tmp/",
      "/var/tmp/",
      "/private/var/tmp/",
      "/var/folders/",
      "/private/var/folders/",
    ]

    let bundleURL: URL
    let homeDirectoryURL: URL
    let candidates: [ShaarCLIPathCandidate]
    let environmentPATH: String?
    let etcPathsFile: String
    let etcPathsDirectory: String
    let shellDotfiles: [String]
    let allowTemporaryBundlePathForTesting: Bool
    let fileSystem: any ShaarCLIFileSystem

    init(
      bundleURL: URL = Bundle.main.bundleURL,
      homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser,
      candidates: [ShaarCLIPathCandidate]? = nil,
      environmentPATH: String? = ProcessInfo.processInfo.environment["PATH"],
      etcPathsFile: String = "/etc/paths",
      etcPathsDirectory: String = "/etc/paths.d",
      loginShell: String? = nil,
      shellDotfiles: [String]? = nil,
      allowTemporaryBundlePathForTesting: Bool = false,
      fileSystem: any ShaarCLIFileSystem = POSIXShaarCLIFileSystem()
    ) {
      self.bundleURL = bundleURL.standardizedFileURL
      self.homeDirectoryURL = homeDirectoryURL.standardizedFileURL
      self.candidates =
        candidates
        ?? Self.defaultCandidates(homeDirectoryURL: self.homeDirectoryURL)
      self.environmentPATH = environmentPATH
      self.etcPathsFile = etcPathsFile
      self.etcPathsDirectory = etcPathsDirectory
      self.shellDotfiles =
        shellDotfiles
        ?? Self.dotfiles(forLoginShell: loginShell ?? Self.currentLoginShell())
      self.allowTemporaryBundlePathForTesting = allowTemporaryBundlePathForTesting
      self.fileSystem = fileSystem
    }

    static func loginShellFromPasswd(uid: uid_t = Darwin.geteuid()) -> String? {
      let suggested = Darwin.sysconf(_SC_GETPW_R_SIZE_MAX)
      var bufferSize = suggested > 0 ? max(1024, min(Int(suggested), 65_536)) : 16_384
      while bufferSize <= 65_536 {
        var pwd = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: bufferSize)
        var status: Int32 = 0
        let shell: String? = buffer.withUnsafeMutableBufferPointer { rawBuffer in
          guard let baseAddress = rawBuffer.baseAddress else {
            status = ENOMEM
            return nil
          }
          status = Darwin.getpwuid_r(uid, &pwd, baseAddress, rawBuffer.count, &result)
          guard status == 0, let entry = result, let shellPtr = entry.pointee.pw_shell else {
            return nil
          }
          let copied = String(cString: shellPtr).trimmingCharacters(in: .whitespacesAndNewlines)
          return copied.isEmpty ? nil : copied
        }
        if status == ERANGE {
          bufferSize *= 2
          continue
        }
        return shell
      }
      return nil
    }

    static func currentLoginShell(
      uid: uid_t = Darwin.geteuid(),
      environmentShell: String? = ProcessInfo.processInfo.environment["SHELL"]
    ) -> String {
      if let shell = loginShellFromPasswd(uid: uid) {
        return shell
      }
      if let environmentShell {
        let trimmed = environmentShell.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
          return trimmed
        }
      }
      return "/bin/zsh"
    }

    static func dotfiles(forLoginShell loginShell: String) -> [String] {
      switch URL(fileURLWithPath: loginShell).lastPathComponent.lowercased() {
      case "zsh":
        [".zshrc", ".zprofile", ".zshenv"]
      case "bash":
        [".bash_profile", ".bashrc", ".profile"]
      case "fish":
        [".config/fish/config.fish"]
      default:
        [".profile"]
      }
    }

    var sourceBinaryURL: URL {
      bundleURL.appending(path: Self.cliBinaryRelativePath).standardizedFileURL
    }

    var sourceBinaryPath: String {
      sourceBinaryURL.path
    }

    var localBinDirectoryPath: String {
      homeDirectoryURL.appending(path: ".local/bin").standardizedFileURL.path
    }

    static func defaultCandidates(homeDirectoryURL: URL) -> [ShaarCLIPathCandidate] {
      let localBin = homeDirectoryURL.standardizedFileURL
        .appending(path: ".local/bin/shaar").standardizedFileURL.path
      return [
        ShaarCLIPathCandidate(path: "/usr/local/bin/shaar", requiresExistingDirectory: true),
        ShaarCLIPathCandidate(path: "/opt/homebrew/bin/shaar", requiresExistingDirectory: true),
        ShaarCLIPathCandidate(
          path: localBin, requiresExistingDirectory: false,
          relativeDirectoryComponents: [".local", "bin"]),
      ]
    }

    static func passiveInspection(
      bundleURL: URL = URL(fileURLWithPath: "/Applications/Shaar.app"),
      homeDirectoryURL: URL = URL(fileURLWithPath: "/var/empty")
    ) -> ShaarCLIInspection {
      let cliPath = bundleURL.appending(path: cliBinaryRelativePath).standardizedFileURL.path
      let localBin = homeDirectoryURL.appending(path: ".local/bin").standardizedFileURL.path
      return ShaarCLIInspection(
        status: .notInstalled,
        bundleCLIPath: cliPath,
        localBinDirectory: localBin,
        localBinOnPATH: false,
        hasRemovableShaarSymlink: false,
        shellPathSnippet: localBinShellSnippet,
        mcpConfigJSON: mcpConfigJSON(executablePath: cliPath))
    }

    /// Synchronous, side-effect-free initial inspection for live models using the actual app
    /// bundle path so translocated/DMG/temp launches immediately report `moveToApplicationsRequired`.
    static func initialLiveInspection(
      bundleURL: URL = Bundle.main.bundleURL,
      homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser,
      allowTemporaryBundlePathForTesting: Bool = false
    ) -> ShaarCLIInspection {
      let standardizedBundle = bundleURL.standardizedFileURL
      let cliPath = standardizedBundle.appending(path: cliBinaryRelativePath)
        .standardizedFileURL.path
      let localBin = homeDirectoryURL.appending(path: ".local/bin").standardizedFileURL.path
      let status: ShaarCLIPathStatus
      if let reason = moveRequiredReason(
        forBundlePath: standardizedBundle.path,
        allowTemporaryBundlePathForTesting: allowTemporaryBundlePathForTesting)
      {
        status = .moveToApplicationsRequired(path: standardizedBundle.path, reason: reason)
      } else {
        status = .notInstalled
      }
      return ShaarCLIInspection(
        status: status,
        bundleCLIPath: cliPath,
        localBinDirectory: localBin,
        localBinOnPATH: false,
        hasRemovableShaarSymlink: false,
        shellPathSnippet: localBinShellSnippet,
        mcpConfigJSON: mcpConfigJSON(executablePath: cliPath))
    }

    private static func realpathString(_ path: String) -> (path: String?, errnoCode: Int32) {
      guard let resolved = Darwin.realpath(path, nil) else {
        return (nil, errno)
      }
      defer { Darwin.free(resolved) }
      return (String(cString: resolved), 0)
    }

    private static func readSymlinkTarget(atPath path: String) -> (
      target: String?, errnoCode: Int32
    ) {
      var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
      let length = Darwin.readlink(path, &buffer, buffer.count - 1)
      if length < 0 {
        return (nil, errno)
      }
      guard length > 0, length < buffer.count - 1 else {
        return (nil, ENAMETOOLONG)
      }
      let bytes = buffer.prefix(length).map { UInt8(bitPattern: $0) }
      guard let target = String(bytes: bytes, encoding: .utf8) else {
        return (nil, EILSEQ)
      }
      return (target, 0)
    }

    /// Resolves `path` via `Darwin.realpath`, walking up on `ENOENT`/`ENOTDIR` to the deepest
    /// existing ancestor and following dangling symlinks via `Darwin.readlink` so symlinked
    /// prefixes and dangling targets are resolved even when the leaf does not exist yet.
    /// Returns `nil` on symlink loops (`ELOOP`) or other non-missing errors so callers fail closed.
    static func resolveCanonicalPath(_ path: String) -> String? {
      let maxSymlinkHops = 40
      var symlinkHops = 0
      var currentURL = URL(fileURLWithPath: path).standardizedFileURL
      var trailingComponents: [String] = []
      while true {
        let result = realpathString(currentURL.path)
        if let resolved = result.path {
          var rebuilt = URL(fileURLWithPath: resolved)
          for component in trailingComponents.reversed() {
            rebuilt = rebuilt.appendingPathComponent(component)
          }
          return rebuilt.standardizedFileURL.path
        }
        guard result.errnoCode == ENOENT || result.errnoCode == ENOTDIR else {
          return nil
        }

        let link = readSymlinkTarget(atPath: currentURL.path)
        if let target = link.target {
          symlinkHops += 1
          guard symlinkHops <= maxSymlinkHops else { return nil }
          var expandedURL: URL
          if target.hasPrefix("/") {
            expandedURL = URL(fileURLWithPath: target)
          } else {
            let parentPath = currentURL.deletingLastPathComponent().standardizedFileURL.path
            let parentResolved = realpathString(parentPath).path ?? parentPath
            expandedURL = URL(fileURLWithPath: parentResolved).appendingPathComponent(target)
          }
          for component in trailingComponents.reversed() {
            expandedURL = expandedURL.appendingPathComponent(component)
          }
          currentURL = expandedURL.standardizedFileURL
          trailingComponents = []
          continue
        }
        guard link.errnoCode == ENOENT || link.errnoCode == ENOTDIR || link.errnoCode == EINVAL
        else {
          return nil
        }

        let parent = currentURL.deletingLastPathComponent().standardizedFileURL
        if parent.path == currentURL.path {
          var rebuilt = currentURL
          for component in trailingComponents.reversed() {
            rebuilt = rebuilt.appendingPathComponent(component)
          }
          return rebuilt.standardizedFileURL.path
        }
        trailingComponents.append(currentURL.lastPathComponent)
        currentURL = parent
      }
    }

    static func moveRequiredReason(
      forBundlePath path: String,
      allowTemporaryBundlePathForTesting: Bool = false
    ) -> ShaarCLIMoveReason? {
      let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
      var rawCandidates = [standardized]
      var resolutionFailed = false
      if let resolvedBundle = resolveCanonicalPath(standardized) {
        rawCandidates.append(resolvedBundle)
      } else {
        resolutionFailed = true
      }
      if !standardized.hasSuffix(cliBinarySuffix) {
        let fullBinaryPath = URL(fileURLWithPath: standardized)
          .appending(path: cliBinaryRelativePath).standardizedFileURL.path
        rawCandidates.append(fullBinaryPath)
        if let resolvedBinary = resolveCanonicalPath(fullBinaryPath) {
          rawCandidates.append(resolvedBinary)
        } else {
          resolutionFailed = true
        }
      }

      let lowercasedCandidates = rawCandidates.map { $0.lowercased() }
      if lowercasedCandidates.contains(where: { $0.contains("/apptranslocation/") }) {
        return .appTranslocation
      }
      if lowercasedCandidates.contains(where: {
        $0.hasPrefix("/volumes/") || $0.hasPrefix("/private/volumes/")
      }) {
        return .diskImageVolume
      }
      if !allowTemporaryBundlePathForTesting,
        lowercasedCandidates.contains(where: isTemporaryLocation)
      {
        return .temporaryLocation
      }
      if resolutionFailed {
        return .temporaryLocation
      }
      return nil
    }

    static func isTemporaryLocation(_ lowercasedPath: String) -> Bool {
      temporaryPathPrefixes.contains { lowercasedPath.hasPrefix($0) }
    }

    /// Strict verification that a symlink target belongs to a Shaar `.app` bundle.
    /// Rejects relative paths, trailing slashes, `..` traversal, non-`.app` directories,
    /// `/Volumes/`, `/AppTranslocation/`, and temporary locations (`/tmp`, `/var/tmp`, `/var/folders`).
    static func isShaarManagedTarget(
      _ rawTarget: String,
      allowTemporaryBundlePathForTesting: Bool = false
    ) -> Bool {
      guard rawTarget.hasPrefix("/"), !rawTarget.hasSuffix("/") else { return false }
      let segments = rawTarget.split(separator: "/")
      guard !segments.contains(".."), !segments.contains(".") else { return false }
      guard rawTarget.hasSuffix(cliBinarySuffix) else { return false }

      let standardized = URL(fileURLWithPath: rawTarget).standardizedFileURL.path
      guard standardized.hasSuffix(cliBinarySuffix) else { return false }

      let bundlePath = String(standardized.dropLast(cliBinarySuffix.count))
      guard bundlePath.hasPrefix("/") else { return false }
      let bundleName = URL(fileURLWithPath: bundlePath).lastPathComponent
      guard bundleName.count > 4, bundleName.lowercased().hasSuffix(".app") else {
        return false
      }

      guard let resolvedBundle = resolveCanonicalPath(bundlePath),
        let resolvedTarget = resolveCanonicalPath(standardized)
      else {
        return false
      }
      guard resolvedTarget.hasSuffix(cliBinarySuffix) else {
        return false
      }
      let resolvedTargetBundlePath = String(resolvedTarget.dropLast(cliBinarySuffix.count))
      let resolvedTargetBundleName = URL(fileURLWithPath: resolvedTargetBundlePath)
        .lastPathComponent
      guard resolvedTargetBundlePath.hasPrefix("/"),
        resolvedTargetBundleName.count > 4,
        resolvedTargetBundleName.lowercased().hasSuffix(".app")
      else {
        return false
      }

      for candidate in [
        bundlePath.lowercased(),
        resolvedBundle.lowercased(),
        standardized.lowercased(),
        resolvedTarget.lowercased(),
      ] {
        if candidate.contains("/apptranslocation/") {
          return false
        }
        if candidate.hasPrefix("/volumes/") || candidate.hasPrefix("/private/volumes/") {
          return false
        }
        if !allowTemporaryBundlePathForTesting, isTemporaryLocation(candidate) {
          return false
        }
      }
      return true
    }

    static func mcpConfigJSON(executablePath: String) -> String {
      let payload: [String: Any] = [
        "mcpServers": [
          "shaar": [
            "command": executablePath,
            "args": ["mcp"],
          ]
        ]
      ]
      guard
        let data = try? JSONSerialization.data(
          withJSONObject: payload,
          options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
        let text = String(data: data, encoding: .utf8)
      else {
        return ""
      }
      return text
    }

    // MARK: - Async API (runs off @MainActor)

    func inspect() async -> ShaarCLIInspection {
      await Task.detached(priority: .userInitiated) {
        self.inspectSync()
      }.value
    }

    func install() async throws -> ShaarCLIInspection {
      try await Task.detached(priority: .userInitiated) {
        try self.installSync()
      }.value
    }

    func remove() async throws -> ShaarCLIInspection {
      try await Task.detached(priority: .userInitiated) {
        try self.removeSync()
      }.value
    }

    // MARK: - Synchronous implementation

    func inspectSync() -> ShaarCLIInspection {
      let status = inspectStatusSync()
      let hasRemovable = hasAnyRemovableShaarSymlinkSync()
      return ShaarCLIInspection(
        status: status,
        bundleCLIPath: sourceBinaryPath,
        localBinDirectory: localBinDirectoryPath,
        localBinOnPATH: isLocalBinOnPATH(),
        hasRemovableShaarSymlink: hasRemovable,
        shellPathSnippet: Self.localBinShellSnippet,
        mcpConfigJSON: Self.mcpConfigJSON(executablePath: sourceBinaryPath))
    }

    func installSync() throws -> ShaarCLIInspection {
      let current = inspectStatusSync()
      switch current {
      case .moveToApplicationsRequired, .bundleUnavailable, .conflict, .installed:
        return inspectSync()
      case .outdated(let existingPath, _):
        guard let candidate = candidates.first(where: { $0.path == existingPath }) else {
          return inspectSync()
        }
        try installInCandidate(candidate, replacingOutdated: true)
        return inspectSync()
      case .notInstalled:
        guard let target = selectInstallCandidate() else {
          let fallbackDir = candidates.last?.directoryPath ?? localBinDirectoryPath
          throw ShaarCLIPathInstallerError.directoryNotWritable(fallbackDir)
        }
        try installInCandidate(target, replacingOutdated: false)
        return inspectSync()
      }
    }

    func removeSync() throws -> ShaarCLIInspection {
      var firstError: (any Error)?
      for candidate in candidates {
        do {
          try removeCandidateIfShaarSymlink(candidate)
        } catch {
          if firstError == nil {
            firstError = error
          }
        }
      }
      if let firstError {
        throw firstError
      }
      return inspectSync()
    }

    // MARK: - Shell PATH detection (strictly read-only)

    func isLocalBinOnPATH() -> Bool {
      let target = URL(fileURLWithPath: localBinDirectoryPath).standardizedFileURL.path
      if let environmentPATH {
        for rawEntry in environmentPATH.split(separator: ":") {
          if normalizePathEntry(String(rawEntry), expandHome: false) == target {
            return true
          }
        }
      }
      if pathFileContains(etcPathsFile, directory: target) {
        return true
      }
      for filename in fileSystem.listDirectory(atPath: etcPathsDirectory) {
        let entryPath = URL(fileURLWithPath: etcPathsDirectory)
          .appending(path: filename).standardizedFileURL.path
        if pathFileContains(entryPath, directory: target) {
          return true
        }
      }
      for relativeDotfile in shellDotfiles {
        let dotfilePath = homeDirectoryURL.appending(path: relativeDotfile).standardizedFileURL.path
        if dotfileConfiguresLocalBin(atPath: dotfilePath, targetDirectory: target) {
          return true
        }
      }
      return false
    }

    // MARK: - Private helpers

    private func inspectStatusSync() -> ShaarCLIPathStatus {
      if let reason = Self.moveRequiredReason(
        forBundlePath: bundleURL.path,
        allowTemporaryBundlePathForTesting: allowTemporaryBundlePathForTesting)
      {
        return .moveToApplicationsRequired(path: bundleURL.path, reason: reason)
      }
      guard fileSystem.isExecutableRegularFile(atPath: sourceBinaryPath) else {
        return .bundleUnavailable
      }
      for candidate in candidates {
        switch inspectCandidateEntry(candidate) {
        case .missing:
          continue
        case .other:
          return .conflict(path: candidate.path)
        case .symlink(let rawTarget):
          guard isManagedTarget(rawTarget) else {
            return .conflict(path: candidate.path)
          }
          let standardized = URL(fileURLWithPath: rawTarget).standardizedFileURL.path
          if standardized == sourceBinaryPath {
            return .installed(path: candidate.path)
          }
          return .outdated(path: candidate.path, currentTarget: rawTarget)
        }
      }
      return .notInstalled
    }

    private func hasAnyRemovableShaarSymlinkSync() -> Bool {
      for candidate in candidates {
        if case .symlink(let rawTarget) = inspectCandidateEntry(candidate),
          isManagedTarget(rawTarget)
        {
          return true
        }
      }
      return false
    }

    private func inspectCandidateEntry(_ candidate: ShaarCLIPathCandidate) -> ShaarCLIPathEntry {
      do {
        return try withPinnedCandidateDirectory(
          candidate, createIfMissing: false, requireWritable: false
        ) { dir in
          dir.entry(named: candidate.fileName)
        }
      } catch ShaarCLIPathInstallerError.symlinkDirectoryRefused,
        ShaarCLIPathInstallerError.unsafeDirectoryPermissions
      {
        return .other
      } catch {
        return .missing
      }
    }

    private func isManagedTarget(_ rawTarget: String) -> Bool {
      Self.isShaarManagedTarget(
        rawTarget,
        allowTemporaryBundlePathForTesting: allowTemporaryBundlePathForTesting)
    }

    private func selectInstallCandidate() -> ShaarCLIPathCandidate? {
      for candidate in candidates {
        if candidate.requiresExistingDirectory {
          if fileSystem.isWritableDirectory(atPath: candidate.directoryPath) {
            return candidate
          }
        } else {
          return candidate
        }
      }
      return nil
    }

    private func installInCandidate(
      _ candidate: ShaarCLIPathCandidate,
      replacingOutdated: Bool
    ) throws {
      try withPinnedCandidateDirectory(
        candidate,
        createIfMissing: !candidate.requiresExistingDirectory,
        requireWritable: true
      ) { dir in
        let name = candidate.fileName
        if !replacingOutdated {
          // For initial .missing installs, use symlinkat directly so a racing foreign file fails
          // atomically with EEXIST rather than being clobbered by renameat.
          do {
            try dir.createSymlink(named: name, toDestination: sourceBinaryPath)
            return
          } catch ShaarCLIPathInstallerError.symlinkCreationFailed(_, let code)
            where code == EEXIST
          {
            // Fall through only if the existing entry is a verified Shaar-managed symlink.
            guard case .symlink(let existingTarget) = dir.entry(named: name),
              isManagedTarget(existingTarget)
            else {
              return
            }
          }
        } else {
          guard case .symlink(let existingTarget) = dir.entry(named: name),
            isManagedTarget(existingTarget)
          else {
            return
          }
        }

        let tempName = ".shaar.\(UUID().uuidString).tmp"
        try dir.createSymlink(named: tempName, toDestination: sourceBinaryPath)
        do {
          guard case .symlink(let existingTarget) = dir.entry(named: name),
            isManagedTarget(existingTarget)
          else {
            try? dir.unlinkItem(named: tempName)
            return
          }
          try dir.renameItem(from: tempName, to: name)
        } catch {
          try? dir.unlinkItem(named: tempName)
          throw error
        }
      }
    }

    private func removeCandidateIfShaarSymlink(_ candidate: ShaarCLIPathCandidate) throws {
      let existingEntry = inspectCandidateEntry(candidate)
      guard case .symlink(let initialTarget) = existingEntry,
        isManagedTarget(initialTarget)
      else {
        return
      }
      try withPinnedCandidateDirectory(candidate, createIfMissing: false, requireWritable: true) {
        dir in
        guard case .symlink(let verifiedTarget) = dir.entry(named: candidate.fileName),
          isManagedTarget(verifiedTarget)
        else {
          return
        }
        try dir.unlinkItem(named: candidate.fileName)
      }
    }

    private func withPinnedCandidateDirectory<T>(
      _ candidate: ShaarCLIPathCandidate,
      createIfMissing: Bool,
      requireWritable: Bool,
      _ body: (any ShaarCLIDirectoryOperations) throws -> T
    ) throws -> T {
      if let relativeComponents = candidate.relativeDirectoryComponents {
        return try fileSystem.withOwnedSubdirectory(
          under: homeDirectoryURL.path,
          components: relativeComponents,
          createIfMissing: createIfMissing,
          requireWritable: requireWritable,
          body)
      }
      return try fileSystem.withExistingDirectory(
        atPath: candidate.directoryPath,
        requireWritable: requireWritable,
        body)
    }

    private func pathFileContains(_ filePath: String, directory target: String) -> Bool {
      guard let contents = fileSystem.readRegularFile(atPath: filePath, maxBytes: 65_536) else {
        return false
      }
      for rawLine in contents.split(whereSeparator: \.isNewline) {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
        // macOS path_helper reads literal absolute paths from /etc/paths and /etc/paths.d/*.
        if normalizePathEntry(trimmed, expandHome: false) == target {
          return true
        }
      }
      return false
    }

    private func dotfileConfiguresLocalBin(atPath filePath: String, targetDirectory: String) -> Bool
    {
      guard let contents = fileSystem.readRegularFile(atPath: filePath, maxBytes: 262_144) else {
        return false
      }
      let markers = [
        "$HOME/.local/bin",
        "${HOME}/.local/bin",
        "~/.local/bin",
        targetDirectory,
      ]
      for rawLine in contents.split(whereSeparator: \.isNewline) {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
        let codePart = trimmed.split(separator: "#", maxSplits: 1).first.map(String.init) ?? trimmed
        if Self.isOutputOnlyShellLine(codePart) { continue }
        guard Self.lineUpdatesShellPATH(codePart) else { continue }
        if markers.contains(where: { Self.lineContainsPathMarker(codePart, marker: $0) }) {
          return true
        }
      }
      return false
    }

    private static func isOutputOnlyShellLine(_ line: String) -> Bool {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      let firstWord = trimmed.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
      return firstWord == "echo" || firstWord == "printf"
    }

    private static func lineUpdatesShellPATH(_ line: String) -> Bool {
      // Match word-bounded PATH= / PATH+= / path= / path+= / fish_add_path / fish set PATH.
      let patterns = [
        #"(?<![A-Za-z0-9_])PATH\s*(\+?=)"#,
        #"(?<![A-Za-z0-9_])path\s*(\+?=)"#,
        #"(?<![A-Za-z0-9_])fish_add_path(?![A-Za-z0-9_])"#,
        #"(?<![A-Za-z0-9_])set\s+[^;]*?(?<![A-Za-z0-9_])(?:PATH|fish_user_paths)(?![A-Za-z0-9_])"#,
      ]
      for pattern in patterns {
        if line.range(of: pattern, options: .regularExpression) != nil {
          return true
        }
      }
      return false
    }

    private static func lineContainsPathMarker(_ line: String, marker: String) -> Bool {
      var searchStart = line.startIndex
      while let range = line.range(of: marker, range: searchStart..<line.endIndex) {
        let validAfter: Bool
        if range.upperBound == line.endIndex {
          validAfter = true
        } else {
          let next = line[range.upperBound]
          validAfter =
            next == ":" || next == "\"" || next == "'" || next == ")" || next == ";"
            || next.isWhitespace
        }
        if validAfter {
          return true
        }
        searchStart = range.upperBound
      }
      return false
    }

    private func normalizePathEntry(_ raw: String, expandHome: Bool) -> String? {
      let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return nil }
      let home = homeDirectoryURL.path
      let expanded: String
      if expandHome {
        if trimmed == "~" {
          expanded = home
        } else if trimmed.hasPrefix("~/") {
          expanded = home + "/" + trimmed.dropFirst(2)
        } else if trimmed.hasPrefix("$HOME/") {
          expanded = home + "/" + trimmed.dropFirst(6)
        } else if trimmed.hasPrefix("${HOME}/") {
          expanded = home + "/" + trimmed.dropFirst(8)
        } else if trimmed == "$HOME" || trimmed == "${HOME}" {
          expanded = home
        } else {
          expanded = trimmed
        }
      } else {
        expanded = trimmed
      }
      guard expanded.hasPrefix("/") else { return nil }
      return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }
  }
#endif
