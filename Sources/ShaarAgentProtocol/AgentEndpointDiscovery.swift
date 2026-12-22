// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation

/// Release channel for socket and endpoint isolation between stable and preview builds.
public enum AgentReleaseChannel: String, Codable, CaseIterable, Equatable, Sendable {
  case stable
  case preview

  /// Subdirectory name under `_CS_DARWIN_USER_CACHE_DIR` holding the control socket.
  public var socketSubdirectory: String {
    switch self {
    case .stable:
      return "shaar"
    case .preview:
      return "shaar-preview"
    }
  }

  /// Directory name under `~/Library/Application Support/` holding profile data and `ai-control`.
  public var applicationSupportDirectoryName: String {
    switch self {
    case .stable:
      return "Arcusis Browser"
    case .preview:
      return "Shaar Engine Preview"
    }
  }
}

/// Discovery metadata published by the running browser host so local clients can locate its socket.
public struct AgentEndpointDescriptor: Codable, Equatable, Sendable {
  public let schemaVersion: Int
  public let socketPath: String
  public let pid: Int32
  public let startedAt: String
  public let channel: String

  public init(
    schemaVersion: Int = AgentProtocolConstants.schemaVersion,
    socketPath: String,
    pid: Int32,
    startedAt: String,
    channel: String
  ) {
    self.schemaVersion = schemaVersion
    self.socketPath = socketPath
    self.pid = pid
    self.startedAt = startedAt
    self.channel = channel
  }
}

/// Errors produced when computing socket paths or safely reading endpoint discovery files.
public enum AgentEndpointDiscoveryError: Error, Equatable, Sendable {
  case cacheDirectoryUnavailable
  case invalidSocketPath(String)
  case socketPathTooLong(byteCount: Int, maxByteCount: Int)
  case discoveryFileNotFound(String)
  case discoveryFileSymlink(String)
  case discoveryFileNotRegular(String)
  case discoveryFileWrongOwner(expectedUID: UInt32, actualUID: UInt32)
  case discoveryFileInsecurePermissions(path: String, mode: UInt16)
  case discoveryFileTooLarge(byteCount: Int, maxByteCount: Int)
  case discoveryFileReadFailed(errno: Int32)
  case invalidDescriptor(String)
}

/// Pure helpers for socket path sizing, default cache socket placement, and safe descriptor reads.
public enum AgentEndpointDiscovery {
  public static let maxDiscoveryFileBytes: Int = 16_384
  public static let socketFileName: String = "ctl.sock"
  public static let discoveryDirectoryName: String = "ai-control"
  public static let discoveryFileName: String = "endpoint.json"

  /// Returns `true` when `path` is a canonical absolute socket path fitting in `sun_path`.
  public static func isValidSocketPath(_ path: String) -> Bool {
    do {
      try validateSocketPath(path)
      return true
    } catch {
      return false
    }
  }

  /// Validates that `path` is a canonical absolute Unix domain socket path of at most 103 UTF-8
  /// bytes, with no trailing slash, no ASCII control bytes, and no empty, `.`, or `..` segments.
  public static func validateSocketPath(_ path: String) throws {
    guard !path.isEmpty, path.hasPrefix("/"), !path.hasSuffix("/") else {
      throw AgentEndpointDiscoveryError.invalidSocketPath(path)
    }
    for byte in path.utf8 {
      if byte < 0x20 || byte == 0x7F {
        throw AgentEndpointDiscoveryError.invalidSocketPath(path)
      }
    }
    let segments = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
    guard !segments.isEmpty else {
      throw AgentEndpointDiscoveryError.invalidSocketPath(path)
    }
    for segment in segments where segment.isEmpty || segment == "." || segment == ".." {
      throw AgentEndpointDiscoveryError.invalidSocketPath(path)
    }
    let byteCount = path.utf8.count
    guard byteCount <= AgentProtocolConstants.maxSunPathLength else {
      throw AgentEndpointDiscoveryError.socketPathTooLong(
        byteCount: byteCount, maxByteCount: AgentProtocolConstants.maxSunPathLength)
    }
  }

  /// Returns the current user's per-user Darwin cache directory from `_CS_DARWIN_USER_CACHE_DIR`.
  public static func darwinUserCacheDirectory() -> String? {
    let required = confstr(_CS_DARWIN_USER_CACHE_DIR, nil, 0)
    guard required > 0 else { return nil }
    var buffer = [CChar](repeating: 0, count: required)
    let written = confstr(_CS_DARWIN_USER_CACHE_DIR, &buffer, required)
    guard written > 0, written <= required else { return nil }
    let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
    guard let rawPath = String(bytes: bytes, encoding: .utf8), !rawPath.isEmpty else {
      return nil
    }
    return rawPath
  }

  /// Computes the default Unix socket path under `_CS_DARWIN_USER_CACHE_DIR` (`shaar/ctl.sock` or
  /// `shaar-preview/ctl.sock`), validating that it fits within the 103-byte `sun_path` limit.
  public static func defaultSocketPath(
    channel: AgentReleaseChannel = .stable,
    cacheDirectory: String? = nil
  ) throws -> String {
    guard let rawBase = cacheDirectory ?? darwinUserCacheDirectory(), !rawBase.isEmpty else {
      throw AgentEndpointDiscoveryError.cacheDirectoryUnavailable
    }
    let normalizedBase = stripTrailingSlashes(rawBase)
    let path =
      normalizedBase == "/"
      ? "/\(channel.socketSubdirectory)/\(socketFileName)"
      : "\(normalizedBase)/\(channel.socketSubdirectory)/\(socketFileName)"
    try validateSocketPath(path)
    return path
  }

  /// Computes `<appSupportDir>/ai-control/endpoint.json`.
  public static func discoveryFileURL(appSupportDirectory: URL) -> URL {
    appSupportDirectory
      .appendingPathComponent(discoveryDirectoryName, isDirectory: true)
      .appendingPathComponent(discoveryFileName, isDirectory: false)
  }

  /// Safely reads and validates an `AgentEndpointDescriptor` using `openDirectoryNoFollow` on the
  /// parent directory and `openat(..., O_NOFOLLOW)` on the leaf file, verifying directory/file
  /// types, ownership (`st_uid == expectedUID`), private permissions (`0o077 == 0`), bounded reads,
  /// and descriptor invariants.
  public static func readDescriptor(
    at url: URL,
    expectedUID: uid_t = geteuid(),
    maxBytes: Int = maxDiscoveryFileBytes
  ) throws -> AgentEndpointDescriptor {
    try readDescriptor(at: url.path, expectedUID: expectedUID, maxBytes: maxBytes)
  }

  /// Safely reads and validates an `AgentEndpointDescriptor` from a POSIX path.
  public static func readDescriptor(
    at path: String,
    expectedUID: uid_t = geteuid(),
    maxBytes: Int = maxDiscoveryFileBytes
  ) throws -> AgentEndpointDescriptor {
    guard !path.isEmpty, path.hasPrefix("/"), !path.hasSuffix("/"), !path.utf8.contains(0),
      let lastSlash = path.lastIndex(of: "/")
    else {
      throw AgentEndpointDiscoveryError.invalidDescriptor(
        "Discovery path must be a non-empty canonical absolute file path.")
    }
    let pathSegments = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
    guard !pathSegments.isEmpty,
      pathSegments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
    else {
      throw AgentEndpointDiscoveryError.invalidDescriptor(
        "Discovery path must not contain empty, '.', or '..' segments.")
    }
    let leafName = String(path[path.index(after: lastSlash)...])
    guard !leafName.isEmpty, leafName != ".", leafName != ".." else {
      throw AgentEndpointDiscoveryError.invalidDescriptor("Invalid discovery file name.")
    }
    let parentDirectory = lastSlash == path.startIndex ? "/" : String(path[..<lastSlash])
    let effectiveMax = max(1, maxBytes)

    // Open and verify parent directory without following a leaf symlink.
    let dirFD = try openDirectoryNoFollow(
      at: parentDirectory, expectedUID: expectedUID, requirePrivateMode: true)
    defer { _ = Darwin.close(dirFD) }

    // Open leaf relative to verified parent dir; O_NOFOLLOW refuses symlink, O_NONBLOCK avoids FIFOs.
    let fd = Darwin.openat(dirFD, leafName, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    if fd < 0 {
      let err = errno
      switch err {
      case ELOOP:
        throw AgentEndpointDiscoveryError.discoveryFileSymlink(path)
      case ENOTDIR:
        throw AgentEndpointDiscoveryError.discoveryFileNotRegular(path)
      case ENOENT:
        throw AgentEndpointDiscoveryError.discoveryFileNotFound(path)
      default:
        throw AgentEndpointDiscoveryError.discoveryFileReadFailed(errno: err)
      }
    }
    defer { _ = Darwin.close(fd) }

    var fileStat = stat()
    guard fstat(fd, &fileStat) == 0 else {
      throw AgentEndpointDiscoveryError.discoveryFileReadFailed(errno: errno)
    }

    guard (fileStat.st_mode & S_IFMT) == S_IFREG else {
      throw AgentEndpointDiscoveryError.discoveryFileNotRegular(path)
    }

    guard fileStat.st_nlink == 1 else {
      throw AgentEndpointDiscoveryError.discoveryFileNotRegular(path)
    }

    guard fileStat.st_uid == expectedUID else {
      throw AgentEndpointDiscoveryError.discoveryFileWrongOwner(
        expectedUID: UInt32(expectedUID), actualUID: UInt32(fileStat.st_uid))
    }

    guard (fileStat.st_mode & 0o077) == 0 else {
      throw AgentEndpointDiscoveryError.discoveryFileInsecurePermissions(
        path: path, mode: UInt16(fileStat.st_mode & 0o777))
    }

    if fileStat.st_size < 0 || fileStat.st_size > off_t(effectiveMax) {
      throw AgentEndpointDiscoveryError.discoveryFileTooLarge(
        byteCount: Int(clamping: fileStat.st_size), maxByteCount: effectiveMax)
    }

    let data = try readBoundedBytes(from: fd, maxBytes: effectiveMax)
    switch validateJSONStructureAndNoDuplicateKeys(
      data, maxDepth: AgentProtocolConstants.maxNestingDepth)
    {
    case .valid:
      break
    case .nestingTooDeep, .structuralNodeBudgetExceeded:
      throw AgentEndpointDiscoveryError.invalidDescriptor("Discovery file JSON nesting too deep.")
    case .duplicateObjectKey(let key):
      throw AgentEndpointDiscoveryError.invalidDescriptor(
        "Discovery file JSON contains duplicate object key '\(key)'.")
    case .empty, .invalidUTF8, .malformedJSON:
      throw AgentEndpointDiscoveryError.invalidDescriptor("Malformed endpoint descriptor JSON.")
    }

    let descriptor: AgentEndpointDescriptor
    do {
      descriptor = try JSONDecoder().decode(AgentEndpointDescriptor.self, from: data)
    } catch {
      throw AgentEndpointDiscoveryError.invalidDescriptor("Malformed endpoint descriptor JSON.")
    }

    guard descriptor.schemaVersion == AgentProtocolConstants.schemaVersion else {
      throw AgentEndpointDiscoveryError.invalidDescriptor(
        "Unsupported discovery schema version \(descriptor.schemaVersion).")
    }
    guard descriptor.pid > 0 else {
      throw AgentEndpointDiscoveryError.invalidDescriptor("Invalid host PID \(descriptor.pid).")
    }
    guard AgentReleaseChannel(rawValue: descriptor.channel) != nil else {
      throw AgentEndpointDiscoveryError.invalidDescriptor(
        "Unsupported release channel '\(descriptor.channel)'.")
    }
    try validateSocketPath(descriptor.socketPath)
    return descriptor
  }

  /// Opens a directory without following a leaf symlink (`O_RDONLY | O_DIRECTORY | O_NOFOLLOW`),
  /// verifying directory file type, ownership (`st_uid == expectedUID`), and optionally private
  /// permissions (`(st_mode & 0o077) == 0`).
  ///
  /// On Darwin, opening a symlink with `O_DIRECTORY | O_NOFOLLOW` may fail with either `ELOOP`
  /// or `ENOTDIR`; both cases are mapped cleanly to `discoveryFileSymlink` or
  /// `discoveryFileNotRegular`. The caller is responsible for closing the returned descriptor.
  public static func openDirectoryNoFollow(
    at path: String,
    expectedUID: uid_t = geteuid(),
    requirePrivateMode: Bool = true
  ) throws -> Int32 {
    guard !path.isEmpty, !path.utf8.contains(0) else {
      throw AgentEndpointDiscoveryError.invalidDescriptor("Empty or NUL-containing directory path.")
    }
    let expectedCanonical = try verifyAncestorDirectoriesAndExpectedPath(at: path)
    let fd = Darwin.open(expectedCanonical, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    if fd < 0 {
      let err = errno
      switch err {
      case ELOOP:
        throw AgentEndpointDiscoveryError.discoveryFileSymlink(path)
      case ENOTDIR:
        var linkStat = stat()
        if lstat(expectedCanonical, &linkStat) == 0 && (linkStat.st_mode & S_IFMT) == S_IFLNK {
          throw AgentEndpointDiscoveryError.discoveryFileSymlink(path)
        }
        throw AgentEndpointDiscoveryError.discoveryFileNotRegular(path)
      case ENOENT:
        throw AgentEndpointDiscoveryError.discoveryFileNotFound(path)
      default:
        throw AgentEndpointDiscoveryError.discoveryFileReadFailed(errno: err)
      }
    }

    guard let kernelPath = kernelPath(for: fd),
      stripTrailingSlashes(kernelPath) == stripTrailingSlashes(expectedCanonical)
    else {
      _ = Darwin.close(fd)
      throw AgentEndpointDiscoveryError.discoveryFileSymlink(path)
    }

    var dirStat = stat()
    guard fstat(fd, &dirStat) == 0 else {
      let err = errno
      _ = Darwin.close(fd)
      throw AgentEndpointDiscoveryError.discoveryFileReadFailed(errno: err)
    }

    guard (dirStat.st_mode & S_IFMT) == S_IFDIR else {
      _ = Darwin.close(fd)
      throw AgentEndpointDiscoveryError.discoveryFileNotRegular(path)
    }

    guard dirStat.st_uid == expectedUID else {
      _ = Darwin.close(fd)
      throw AgentEndpointDiscoveryError.discoveryFileWrongOwner(
        expectedUID: UInt32(expectedUID), actualUID: UInt32(dirStat.st_uid))
    }

    if requirePrivateMode && (dirStat.st_mode & 0o077) != 0 {
      _ = Darwin.close(fd)
      throw AgentEndpointDiscoveryError.discoveryFileInsecurePermissions(
        path: path, mode: UInt16(dirStat.st_mode & 0o777))
    }

    return fd
  }

  /// Verifies every directory component with `lstat`, permitting only standard macOS system
  /// symlinks (`/tmp` -> `/private/tmp`, `/var` -> `/private/var`, `/etc` -> `/private/etc`),
  /// and returns the canonical absolute directory path to open.
  public static func verifyAncestorDirectoriesAndExpectedPath(at path: String) throws -> String {
    guard !path.isEmpty, path.hasPrefix("/"), !path.utf8.contains(0) else {
      throw AgentEndpointDiscoveryError.invalidDescriptor(
        "Directory path must be a non-empty canonical absolute path.")
    }
    let normalizedInput = stripTrailingSlashes(path)
    if normalizedInput == "/" {
      return "/"
    }
    let rawSegments = normalizedInput.dropFirst().split(
      separator: "/", omittingEmptySubsequences: false)
    guard !rawSegments.isEmpty,
      rawSegments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
    else {
      throw AgentEndpointDiscoveryError.invalidDescriptor(
        "Directory path must not contain empty, '.', or '..' segments.")
    }

    var resolvedComponents: [String] = []
    for segmentSub in rawSegments {
      let component = String(segmentSub)
      resolvedComponents.append(component)
      let currentPath = "/" + resolvedComponents.joined(separator: "/")

      var st = stat()
      guard Darwin.lstat(currentPath, &st) == 0 else {
        let err = errno
        switch err {
        case ENOENT:
          throw AgentEndpointDiscoveryError.discoveryFileNotFound(path)
        case ELOOP:
          throw AgentEndpointDiscoveryError.discoveryFileSymlink(currentPath)
        case ENOTDIR:
          throw AgentEndpointDiscoveryError.discoveryFileNotRegular(currentPath)
        default:
          throw AgentEndpointDiscoveryError.discoveryFileReadFailed(errno: err)
        }
      }

      let fileType = st.st_mode & S_IFMT
      if fileType == S_IFLNK {
        guard resolvedComponents.count == 1,
          let name = resolvedComponents.first,
          name == "tmp" || name == "var" || name == "etc",
          let target = readSymlinkTarget(at: currentPath),
          target == "private/\(name)" || target == "/private/\(name)"
        else {
          throw AgentEndpointDiscoveryError.discoveryFileSymlink(currentPath)
        }
        resolvedComponents = ["private", name]
        var targetStat = stat()
        let privatePath = "/private/\(name)"
        guard Darwin.lstat(privatePath, &targetStat) == 0,
          (targetStat.st_mode & S_IFMT) == S_IFDIR
        else {
          throw AgentEndpointDiscoveryError.discoveryFileSymlink(currentPath)
        }
      } else if fileType != S_IFDIR {
        throw AgentEndpointDiscoveryError.discoveryFileNotRegular(currentPath)
      }
    }

    return "/" + resolvedComponents.joined(separator: "/")
  }

  private static func readSymlinkTarget(at path: String) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    let length = Darwin.readlink(path, &buffer, buffer.count - 1)
    guard length > 0 else { return nil }
    buffer[length] = 0
    return String(cString: buffer)
  }

  private static func kernelPath(for fd: Int32) -> String? {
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

  private static func stripTrailingSlashes(_ path: String) -> String {
    var result = path
    while result.count > 1 && result.hasSuffix("/") {
      result.removeLast()
    }
    return result
  }

  private static func readBoundedBytes(from fd: Int32, maxBytes: Int) throws -> Data {
    var data = Data()
    var chunk = [UInt8](repeating: 0, count: 4096)

    while true {
      let remaining = maxBytes - data.count
      let toRead = remaining >= chunk.count ? chunk.count : (remaining + 1)
      let bytesRead = chunk.withUnsafeMutableBytes { rawBuffer -> Int in
        guard let baseAddress = rawBuffer.baseAddress else { return -1 }
        return Darwin.read(fd, baseAddress, toRead)
      }

      if bytesRead < 0 {
        let err = errno
        if err == EINTR { continue }
        throw AgentEndpointDiscoveryError.discoveryFileReadFailed(errno: err)
      }
      if bytesRead == 0 {
        break
      }

      data.append(contentsOf: chunk.prefix(bytesRead))
      if data.count > maxBytes {
        throw AgentEndpointDiscoveryError.discoveryFileTooLarge(
          byteCount: data.count, maxByteCount: maxBytes)
      }
    }

    return data
  }
}
