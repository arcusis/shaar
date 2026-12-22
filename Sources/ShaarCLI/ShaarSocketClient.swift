// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Darwin.bsm.libbsm
import Dispatch
import Foundation
import ShaarAgentProtocol
import Synchronization

/// Transport abstraction for sending an `AgentRPCRequest` to the Shaar host and receiving a reply.
public protocol ShaarRPCClient: Sendable {
  func send(_ request: AgentRPCRequest, timeout: Duration) async throws -> AgentRPCResponse
}

/// Errors produced by `ShaarSocketClient` during endpoint resolution, verification, or IPC.
public enum ShaarSocketClientError: Error, Equatable, Sendable {
  case invalidSocketPath(String)
  case socketPathTooLong(byteCount: Int, maxByteCount: Int)
  case socketNotFound(String)
  case socketNotUnixSocket(String)
  case socketWrongOwner(expectedUID: UInt32, actualUID: UInt32)
  case socketInsecurePermissions(path: String, actualMode: UInt16, expectedMode: UInt16)
  case socketParentDirectoryUnsafe(String)
  case appNotRunning(String)
  case serverVerificationFailed(String)
  case serverClosedConnection
  case timeout
  case protocolMismatch(String)
  case frameTooLarge(actual: Int, max: Int)
  case ioError(errno: Int32)

  public var agentErrorCode: AgentErrorCode {
    switch self {
    case .invalidSocketPath, .socketPathTooLong:
      return .invalidArgument
    case .socketNotFound, .appNotRunning, .serverClosedConnection:
      return .appNotRunning
    case .socketNotUnixSocket, .socketWrongOwner, .socketInsecurePermissions,
      .socketParentDirectoryUnsafe:
      return .socketUnavailable
    case .serverVerificationFailed:
      return .serverVerificationFailed
    case .timeout:
      return .timeout
    case .protocolMismatch:
      return .protocolMismatch
    case .frameTooLarge:
      return .frameTooLarge
    case .ioError:
      return .socketUnavailable
    }
  }

  public var exitCode: AgentExitCode {
    agentErrorCode.exitCode
  }

  public var userMessage: String {
    switch self {
    case .invalidSocketPath(let path):
      return "Invalid Unix socket path: \(path)"
    case .socketPathTooLong(let actual, let max):
      return "Unix socket path length \(actual) exceeds maximum \(max) bytes."
    case .socketNotFound(let path):
      return "Shaar control socket not found at \(path)."
    case .socketNotUnixSocket(let path):
      return "Refusing non-socket path for control endpoint: \(path)"
    case .socketWrongOwner(let expectedUID, let actualUID):
      return "Refusing control socket owned by UID \(actualUID) (expected UID \(expectedUID))."
    case .socketInsecurePermissions(let path, let actualMode, let expectedMode):
      let actualOctal = String(actualMode, radix: 8)
      let expectedOctal = String(expectedMode, radix: 8)
      return
        "Refusing control endpoint \(path) with mode 0\(actualOctal) (expected 0\(expectedOctal))."
    case .socketParentDirectoryUnsafe(let detail):
      return "Refusing unsafe control socket parent directory: \(detail)"
    case .appNotRunning(let detail):
      return "Shaar is not running or not accepting control connections: \(detail)"
    case .serverVerificationFailed(let reason):
      return "Server identity verification failed: \(reason)"
    case .serverClosedConnection:
      return "Shaar closed the control connection before completing the response."
    case .timeout:
      return "Timed out waiting for a response from Shaar."
    case .protocolMismatch(let reason):
      return "Protocol mismatch communicating with Shaar: \(reason)"
    case .frameTooLarge(let actual, let max):
      return "RPC frame size \(actual) bytes exceeds maximum \(max) bytes."
    case .ioError(let code):
      return "Unix socket I/O error (errno \(code))."
    }
  }

  public var hint: String? {
    switch self {
    case .socketNotFound, .appNotRunning, .serverClosedConnection:
      return "Launch Shaar and verify the local agent control socket is available."
    case .serverVerificationFailed:
      return "Verify that the target socket belongs to a signed Shaar process for this channel."
    case .timeout:
      return "Retry with a larger --timeout duration."
    default:
      return nil
    }
  }
}

/// Configuration describing how `ShaarSocketClient` locates the Shaar Unix socket.
public struct SocketEndpointConfiguration: Equatable, Sendable {
  public let explicitSocketPath: String?
  public let channel: AgentReleaseChannel
  public let applicationSupportBaseURL: URL?
  public let cacheDirectoryOverride: String?

  public init(
    explicitSocketPath: String? = nil,
    channel: AgentReleaseChannel = .stable,
    applicationSupportBaseURL: URL? = nil,
    cacheDirectoryOverride: String? = nil
  ) {
    self.explicitSocketPath = explicitSocketPath
    self.channel = channel
    self.applicationSupportBaseURL = applicationSupportBaseURL
    self.cacheDirectoryOverride = cacheDirectoryOverride
  }

  /// Resolves the Unix domain socket path for this configuration.
  ///
  /// When `endpoint.json` is missing, unreadable, corrupt, symlinked, or reports a channel
  /// other than `self.channel`, discovery falls back safely to the deterministic socket path
  /// under `_CS_DARWIN_USER_CACHE_DIR`.
  public func resolveSocketPath(expectedUID: uid_t = Darwin.geteuid()) throws -> String {
    if let explicit = explicitSocketPath {
      try Self.validateSocketPath(explicit)
      return explicit
    }

    let expectedCacheRoot =
      cacheDirectoryOverride ?? AgentEndpointDiscovery.darwinUserCacheDirectory()
    if let appSupport = applicationSupportDirectoryURL(),
      let expectedCacheRoot
    {
      let discoveryURL = AgentEndpointDiscovery.discoveryFileURL(appSupportDirectory: appSupport)
      if let descriptor = try? AgentEndpointDiscovery.readDescriptor(
        at: discoveryURL, expectedUID: expectedUID),
        descriptor.channel == channel.rawValue,
        AgentEndpointDiscovery.isValidSocketPath(descriptor.socketPath),
        Self.isSocketPathConfined(
          descriptor.socketPath,
          cacheRoot: expectedCacheRoot,
          channel: channel)
      {
        return descriptor.socketPath
      }
    }

    do {
      return try AgentEndpointDiscovery.defaultSocketPath(
        channel: channel, cacheDirectory: cacheDirectoryOverride)
    } catch AgentEndpointDiscoveryError.socketPathTooLong(let actual, let max) {
      throw ShaarSocketClientError.socketPathTooLong(byteCount: actual, maxByteCount: max)
    } catch {
      throw ShaarSocketClientError.appNotRunning("Unable to resolve default control socket path.")
    }
  }

  /// Verifies that a discovered `endpoint.json` `socketPath` resides strictly under the
  /// expected per-channel cache directory (`<cacheRoot>/<channel.socketSubdirectory>/...`).
  public static func isSocketPathConfined(
    _ socketPath: String,
    cacheRoot: String,
    channel: AgentReleaseChannel
  ) -> Bool {
    guard AgentEndpointDiscovery.isValidSocketPath(socketPath) else { return false }
    let trimmedCacheRoot = stripTrailingSlashes(cacheRoot)
    guard !trimmedCacheRoot.isEmpty, trimmedCacheRoot.hasPrefix("/") else { return false }

    let expectedSubdir = "\(trimmedCacheRoot)/\(channel.socketSubdirectory)"
    let normalizedExpectedDirs = Set(
      [
        normalizeSystemPrefix(expectedSubdir),
        canonicalRealPath(expectedSubdir),
      ].compactMap { $0 }.map(SafeFileWriter.normalizePathForComparison))

    let nsSocket = socketPath as NSString
    let socketParent = nsSocket.deletingLastPathComponent
    let normalizedCandidateParents = [
      normalizeSystemPrefix(socketParent),
      canonicalRealPath(socketParent),
    ].compactMap { $0 }.map(SafeFileWriter.normalizePathForComparison)

    guard !normalizedCandidateParents.isEmpty else { return false }
    // Every resolved representation of the candidate parent must stay within the expected dir.
    for candidateParent in normalizedCandidateParents {
      let confined = normalizedExpectedDirs.contains { expectedDir in
        candidateParent == expectedDir || candidateParent.hasPrefix(expectedDir + "/")
      }
      if !confined {
        return false
      }
    }
    return true
  }

  private static func normalizeSystemPrefix(_ path: String) -> String {
    let cleaned = stripTrailingSlashes(path)
    if cleaned == "/tmp" || cleaned.hasPrefix("/tmp/") {
      return "/private" + cleaned
    }
    if cleaned == "/var" || cleaned.hasPrefix("/var/") {
      return "/private" + cleaned
    }
    return cleaned
  }

  private static func canonicalRealPath(_ path: String) -> String? {
    guard !path.isEmpty, !path.utf8.contains(0) else { return nil }
    guard let ptr = Darwin.realpath(path, nil) else { return nil }
    defer { Darwin.free(ptr) }
    let resolved = stripTrailingSlashes(String(cString: ptr))
    return resolved.isEmpty ? nil : resolved
  }

  private static func stripTrailingSlashes(_ path: String) -> String {
    var result = path
    while result.count > 1 && result.hasSuffix("/") {
      result.removeLast()
    }
    return result
  }

  private func applicationSupportDirectoryURL() -> URL? {
    let base =
      applicationSupportBaseURL
      ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    guard let base else { return nil }
    let folderName: String
    switch channel {
    case .stable:
      folderName = "Arcusis Browser"
    case .preview:
      folderName = "Shaar Engine Preview"
    }
    return base.appendingPathComponent(folderName, isDirectory: true)
  }

  private static func validateSocketPath(_ path: String) throws {
    do {
      try AgentEndpointDiscovery.validateSocketPath(path)
    } catch AgentEndpointDiscoveryError.socketPathTooLong(let actual, let max) {
      throw ShaarSocketClientError.socketPathTooLong(byteCount: actual, maxByteCount: max)
    } catch {
      throw ShaarSocketClientError.invalidSocketPath(path)
    }
  }
}

/// Thread-safe cancellation token with an internal self-pipe to wake blocking `poll()` calls.
private final class SocketCancellationToken: Sendable {
  private struct State {
    var isCancelled: Bool = false
    var wakeReadFD: Int32 = -1
    var wakeWriteFD: Int32 = -1
  }

  private let state: Mutex<State>

  init() {
    var fds: [Int32] = [-1, -1]
    if Darwin.pipe(&fds) == 0 {
      Self.configureNonBlockingCloExec(fds[0])
      Self.configureNonBlockingCloExec(fds[1])
      self.state = Mutex(State(isCancelled: false, wakeReadFD: fds[0], wakeWriteFD: fds[1]))
    } else {
      self.state = Mutex(State())
    }
  }

  deinit {
    close()
  }

  var isCancelled: Bool {
    state.withLock { $0.isCancelled }
  }

  var wakeReadFD: Int32 {
    state.withLock { $0.wakeReadFD }
  }

  func cancel() {
    state.withLock { current in
      current.isCancelled = true
      if current.wakeWriteFD >= 0 {
        var byte: UInt8 = 1
        _ = Darwin.write(current.wakeWriteFD, &byte, 1)
      }
    }
  }

  func close() {
    state.withLock { current in
      if current.wakeReadFD >= 0 {
        _ = Darwin.close(current.wakeReadFD)
        current.wakeReadFD = -1
      }
      if current.wakeWriteFD >= 0 {
        _ = Darwin.close(current.wakeWriteFD)
        current.wakeWriteFD = -1
      }
    }
  }

  private static func configureNonBlockingCloExec(_ fd: Int32) {
    let statusFlags = Darwin.fcntl(fd, F_GETFL, 0)
    if statusFlags >= 0 {
      _ = Darwin.fcntl(fd, F_SETFL, statusFlags | O_NONBLOCK)
    }
    _ = Darwin.fcntl(fd, F_SETFD, FD_CLOEXEC)
  }
}

/// Zero-dependency Unix domain socket RPC client with pre-send mutual server verification.
public struct ShaarSocketClient: ShaarRPCClient, Sendable {
  public static let defaultTimeout: Duration = .seconds(30)
  /// Fast cap on Unix socket `connect()` so long interactive RPC timeouts do not stall connect.
  public static let defaultConnectTimeout: Duration = .seconds(5)
  /// Default interactive timeout covering the 120s approval window plus transport margin.
  public static let defaultInteractiveApprovalTimeout: Duration = .seconds(125)

  public let endpoint: SocketEndpointConfiguration
  public let peerVerifier: any ServerPeerVerifier
  public let expectedSocketUID: uid_t
  public let maxFrameBytes: Int
  public let connectTimeout: Duration
  private let ioQueue: DispatchQueue

  public init(
    endpoint: SocketEndpointConfiguration = SocketEndpointConfiguration(),
    peerVerifier: (any ServerPeerVerifier)? = nil,
    expectedSocketUID: uid_t = Darwin.geteuid(),
    maxFrameBytes: Int = AgentProtocolConstants.maxFrameBytes,
    connectTimeout: Duration = ShaarSocketClient.defaultConnectTimeout
  ) {
    self.endpoint = endpoint
    let defaultRUID = expectedSocketUID == Darwin.geteuid() ? Darwin.getuid() : expectedSocketUID
    self.peerVerifier =
      peerVerifier
      ?? ShaarServerIdentityVerifier(
        policy: .defaultForChannel(endpoint.channel),
        expectedEUID: expectedSocketUID,
        expectedRUID: defaultRUID)
    self.expectedSocketUID = expectedSocketUID
    self.maxFrameBytes = maxFrameBytes
    self.connectTimeout = connectTimeout
    // Every call has its own connection. One that waits for the user must not hold up the others.
    self.ioQueue = DispatchQueue(
      label: "com.arcusis.shaar.cli.socket", qos: .userInitiated, attributes: .concurrent)
  }

  /// Sends one framed `AgentRPCRequest` and waits for the matching `AgentRPCResponse`.
  public func send(
    _ request: AgentRPCRequest,
    timeout: Duration = ShaarSocketClient.defaultTimeout
  ) async throws -> AgentRPCResponse {
    try Task.checkCancellation()
    let cancelToken = SocketCancellationToken()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        ioQueue.async {
          defer { cancelToken.close() }
          do {
            if cancelToken.isCancelled {
              throw CancellationError()
            }
            let response = try sendBlocking(
              request, timeout: timeout, cancellationToken: cancelToken)
            continuation.resume(returning: response)
          } catch {
            continuation.resume(throwing: error)
          }
        }
      }
    } onCancel: {
      cancelToken.cancel()
    }
  }

  /// Synchronous implementation executed on `ioQueue` so cooperative Swift threads never block.
  public func sendBlocking(
    _ request: AgentRPCRequest,
    timeout: Duration = ShaarSocketClient.defaultTimeout
  ) throws -> AgentRPCResponse {
    try sendBlocking(request, timeout: timeout, cancellationToken: nil)
  }

  private func sendBlocking(
    _ request: AgentRPCRequest,
    timeout: Duration,
    cancellationToken: SocketCancellationToken?
  ) throws -> AgentRPCResponse {
    try checkNotCancelled(cancellationToken)
    let socketPath = try endpoint.resolveSocketPath(expectedUID: expectedSocketUID)
    try validateSocketFilesystemEntry(at: socketPath)

    let now = ContinuousClock.now
    let deadline = now.advanced(by: timeout)
    let connectDeadline = now.advanced(by: min(timeout, connectTimeout))
    let fd = try openAndConnectSocket(
      path: socketPath, deadline: connectDeadline, cancellationToken: cancellationToken)
    defer { _ = Darwin.close(fd) }

    try checkNotCancelled(cancellationToken)

    // Nothing of the request is written before the other side is known.
    let shaar = try peerVerifier.verifyConnectedServer(socketFD: fd)
    let greeting: AgentGreeting = try message(
      from: fd, deadline: deadline, cancellationToken: cancellationToken)
    let question = AgentRPCRequest(id: .string(UUID().uuidString), method: .status)
    let proof = try exchange(
      question.answering(greeting), with: shaar, over: fd, deadline: deadline,
      cancellationToken: cancellationToken)
    guard proof.ok else {
      return AgentRPCResponse(id: request.id, ok: false, error: proof.error)
    }
    return try exchange(
      request.answering(greeting), with: shaar, over: fd, deadline: deadline,
      cancellationToken: cancellationToken)
  }

  /// Sends a request and takes the answer only from the process that was checked.
  ///
  /// The system names the process that used the other end last, as it is now. Several processes can
  /// hold that end, so a program could show Shaar there and answer itself. The first request is
  /// therefore a harmless question with an id nobody can know before: whoever answers it becomes the
  /// last user and is found out. Bytes that are still waiting would mean that somebody wrote after
  /// the answer, to look like the one who gave it.
  private func exchange(
    _ request: AgentRPCRequest, with shaar: audit_token_t, over fd: Int32,
    deadline: ContinuousClock.Instant, cancellationToken: SocketCancellationToken?
  ) throws -> AgentRPCResponse {
    let response = try answer(
      to: request, over: fd, deadline: deadline, cancellationToken: cancellationToken)
    let lastUser = try ShaarServerIdentityVerifier.extractPeerAuditToken(socketFD: fd)
    guard Self.isSameProcess(shaar, lastUser), !Self.hasWaitingBytes(fd) else {
      throw ShaarSocketClientError.serverVerificationFailed(
        "Another process answered in place of Shaar.")
    }
    return response
  }

  /// Compares the whole token. It also holds a number that changes when a process becomes another
  /// program or its process number is used again.
  private static func isSameProcess(_ first: audit_token_t, _ second: audit_token_t) -> Bool {
    withUnsafeBytes(of: first) { first in
      withUnsafeBytes(of: second) { second in first.elementsEqual(second) }
    }
  }

  private static func hasWaitingBytes(_ fd: Int32) -> Bool {
    var byte: UInt8 = 0
    return Darwin.recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT) > 0
  }

  private func answer(
    to request: AgentRPCRequest, over fd: Int32, deadline: ContinuousClock.Instant,
    cancellationToken: SocketCancellationToken?
  ) throws -> AgentRPCResponse {
    let framedRequest: Data
    do {
      framedRequest = try AgentIPCFrame.encodeJSON(request, maxBytes: maxFrameBytes)
    } catch AgentIPCFrameError.frameTooLarge(let actual, let max) {
      throw ShaarSocketClientError.frameTooLarge(actual: actual, max: max)
    } catch {
      throw ShaarSocketClientError.protocolMismatch("Failed to encode RPC request frame.")
    }

    try writeAll(
      framedRequest, to: fd, deadline: deadline, cancellationToken: cancellationToken)
    let response: AgentRPCResponse = try message(
      from: fd, deadline: deadline, cancellationToken: cancellationToken)

    guard response.schemaVersion == AgentProtocolConstants.schemaVersion else {
      throw ShaarSocketClientError.protocolMismatch(
        "Unsupported response schema version \(response.schemaVersion).")
    }
    guard response.id == request.id else {
      throw ShaarSocketClientError.protocolMismatch(
        "Response id did not match request id.")
    }
    return response
  }

  private func message<Message: Decodable>(
    from fd: Int32, deadline: ContinuousClock.Instant, cancellationToken: SocketCancellationToken?
  ) throws -> Message {
    let payload = try readOneFrame(
      from: fd, deadline: deadline, cancellationToken: cancellationToken)
    do {
      return try AgentIPCFrame.decodeJSON(Message.self, from: payload)
    } catch {
      throw ShaarSocketClientError.protocolMismatch("Malformed RPC response JSON.")
    }
  }

  // MARK: - Low-Level Socket Operations

  private func validateSocketFilesystemEntry(at path: String) throws {
    do {
      try AgentEndpointDiscovery.validateSocketPath(path)
    } catch AgentEndpointDiscoveryError.socketPathTooLong(let actual, let max) {
      throw ShaarSocketClientError.socketPathTooLong(byteCount: actual, maxByteCount: max)
    } catch {
      throw ShaarSocketClientError.invalidSocketPath(path)
    }

    let nsPath = path as NSString
    let parentPath = nsPath.deletingLastPathComponent
    let leafName = nsPath.lastPathComponent
    guard !parentPath.isEmpty, !leafName.isEmpty, leafName != ".", leafName != ".." else {
      throw ShaarSocketClientError.invalidSocketPath(path)
    }

    // Verify ancestor components with lstat (allowing only macOS /tmp, /var, /etc system symlinks),
    // open parent directory via O_NOFOLLOW, verify F_GETPATH matches canonical path, and enforce
    // ownership and exact 0700 mode.
    let parentFD: Int32
    do {
      parentFD = try AgentEndpointDiscovery.openDirectoryNoFollow(
        at: parentPath, expectedUID: expectedSocketUID, requirePrivateMode: true)
    } catch AgentEndpointDiscoveryError.discoveryFileSymlink {
      throw ShaarSocketClientError.socketParentDirectoryUnsafe(
        "Parent directory '\(parentPath)' contains a symbolic link.")
    } catch AgentEndpointDiscoveryError.discoveryFileNotFound {
      throw ShaarSocketClientError.socketNotFound(path)
    } catch AgentEndpointDiscoveryError.discoveryFileNotRegular {
      throw ShaarSocketClientError.socketParentDirectoryUnsafe(
        "Parent path '\(parentPath)' is not a directory.")
    } catch AgentEndpointDiscoveryError.discoveryFileWrongOwner(let expected, let actual) {
      throw ShaarSocketClientError.socketWrongOwner(expectedUID: expected, actualUID: actual)
    } catch AgentEndpointDiscoveryError.discoveryFileInsecurePermissions(let dir, let mode) {
      throw ShaarSocketClientError.socketInsecurePermissions(
        path: dir, actualMode: mode, expectedMode: 0o700)
    } catch AgentEndpointDiscoveryError.discoveryFileReadFailed(let err) {
      throw ShaarSocketClientError.ioError(errno: err)
    } catch {
      throw ShaarSocketClientError.invalidSocketPath(path)
    }
    defer { _ = Darwin.close(parentFD) }

    var parentStat = stat()
    guard Darwin.fstat(parentFD, &parentStat) == 0 else {
      throw ShaarSocketClientError.ioError(errno: errno)
    }
    guard (parentStat.st_mode & S_IFMT) == S_IFDIR else {
      throw ShaarSocketClientError.socketParentDirectoryUnsafe(
        "Parent path '\(parentPath)' is not a directory.")
    }
    guard parentStat.st_uid == expectedSocketUID else {
      throw ShaarSocketClientError.socketWrongOwner(
        expectedUID: UInt32(expectedSocketUID), actualUID: UInt32(parentStat.st_uid))
    }
    let parentMode = UInt16(parentStat.st_mode & 0o777)
    guard parentMode == 0o700 else {
      throw ShaarSocketClientError.socketInsecurePermissions(
        path: parentPath, actualMode: parentMode, expectedMode: 0o700)
    }

    // Verify socket leaf relative to parentFD with AT_SYMLINK_NOFOLLOW: S_IFSOCK, UID, and 0600.
    var fileStat = stat()
    guard Darwin.fstatat(parentFD, leafName, &fileStat, AT_SYMLINK_NOFOLLOW) == 0 else {
      let err = errno
      if err == ENOENT || err == ENOTDIR {
        throw ShaarSocketClientError.socketNotFound(path)
      }
      throw ShaarSocketClientError.ioError(errno: err)
    }

    guard (fileStat.st_mode & S_IFMT) == S_IFSOCK else {
      throw ShaarSocketClientError.socketNotUnixSocket(path)
    }

    guard fileStat.st_uid == expectedSocketUID else {
      throw ShaarSocketClientError.socketWrongOwner(
        expectedUID: UInt32(expectedSocketUID), actualUID: UInt32(fileStat.st_uid))
    }

    let socketMode = UInt16(fileStat.st_mode & 0o777)
    guard socketMode == 0o600 else {
      throw ShaarSocketClientError.socketInsecurePermissions(
        path: path, actualMode: socketMode, expectedMode: 0o600)
    }
  }

  private func openAndConnectSocket(
    path: String,
    deadline: ContinuousClock.Instant,
    cancellationToken: SocketCancellationToken?
  ) throws -> Int32 {
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else {
      throw ShaarSocketClientError.ioError(errno: errno)
    }

    var connected = false
    defer {
      if !connected {
        _ = Darwin.close(fd)
      }
    }

    // Prevent fd inheritance across exec and suppress SIGPIPE on writes.
    guard Darwin.fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else {
      throw ShaarSocketClientError.ioError(errno: errno)
    }

    var noSigPipe: Int32 = 1
    guard
      Darwin.setsockopt(
        fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size)) == 0
    else {
      throw ShaarSocketClientError.ioError(errno: errno)
    }

    let currentFlags = Darwin.fcntl(fd, F_GETFL, 0)
    guard currentFlags >= 0, Darwin.fcntl(fd, F_SETFL, currentFlags | O_NONBLOCK) == 0 else {
      throw ShaarSocketClientError.ioError(errno: errno)
    }

    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(path.utf8)
    let sunPathOffset = MemoryLayout<sockaddr_un>.offset(of: \.sun_path) ?? 2
    let addressLength = socklen_t(sunPathOffset + pathBytes.count + 1)
    address.sun_len = UInt8(addressLength)
    withUnsafeMutableBytes(of: &address.sun_path) { rawBuffer in
      for (index, byte) in pathBytes.enumerated() {
        rawBuffer[index] = byte
      }
      rawBuffer[pathBytes.count] = 0
    }

    var backoffMs: Int32 = 5
    while true {
      try checkNotCancelled(cancellationToken)
      if ContinuousClock.now >= deadline {
        throw ShaarSocketClientError.timeout
      }

      let connectResult = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddrPointer in
          Darwin.connect(fd, sockAddrPointer, addressLength)
        }
      }

      if connectResult == 0 {
        break
      }

      let err = errno
      if err == EINPROGRESS || err == EINTR {
        // POSIX: after EINPROGRESS or EINTR on connect(), wait for POLLOUT and check SO_ERROR.
        try waitForSocketEvent(
          fd: fd, events: Int16(POLLOUT), deadline: deadline, cancellationToken: cancellationToken)
        var socketError: Int32 = 0
        var errorLength = socklen_t(MemoryLayout<Int32>.size)
        guard
          Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &errorLength) == 0
        else {
          throw ShaarSocketClientError.ioError(errno: errno)
        }
        if socketError != 0 {
          throw mapConnectError(socketError, path: path)
        }
        break
      }

      if err == EAGAIN {
        // BSD/macOS AF_UNIX returns EAGAIN when the listen backlog is transiently full.
        let remainingMs = Self.remainingMilliseconds(until: deadline)
        if remainingMs <= 0 {
          throw ShaarSocketClientError.timeout
        }
        let sleepMs = min(backoffMs, remainingMs)
        try sleepInterruptible(milliseconds: sleepMs, cancellationToken: cancellationToken)
        backoffMs = min(50, backoffMs * 2)
        continue
      }

      throw mapConnectError(err, path: path)
    }

    connected = true
    return fd
  }

  private func writeAll(
    _ data: Data,
    to fd: Int32,
    deadline: ContinuousClock.Instant,
    cancellationToken: SocketCancellationToken?
  ) throws {
    try data.withUnsafeBytes { rawBuffer in
      guard let baseAddress = rawBuffer.baseAddress else { return }
      var offset = 0
      while offset < rawBuffer.count {
        try checkNotCancelled(cancellationToken)
        if ContinuousClock.now >= deadline {
          throw ShaarSocketClientError.timeout
        }
        let written = Darwin.write(
          fd, baseAddress.advanced(by: offset), rawBuffer.count - offset)
        if written > 0 {
          offset += written
          continue
        }
        if written == 0 {
          throw ShaarSocketClientError.serverClosedConnection
        }
        let err = errno
        if err == EINTR {
          if ContinuousClock.now >= deadline {
            throw ShaarSocketClientError.timeout
          }
          continue
        }
        if err == EAGAIN || err == EWOULDBLOCK {
          try waitForSocketEvent(
            fd: fd, events: Int16(POLLOUT), deadline: deadline,
            cancellationToken: cancellationToken)
          continue
        }
        if err == EPIPE || err == ECONNRESET {
          throw ShaarSocketClientError.serverClosedConnection
        }
        throw ShaarSocketClientError.ioError(errno: err)
      }
    }
  }

  private func readOneFrame(
    from fd: Int32,
    deadline: ContinuousClock.Instant,
    cancellationToken: SocketCancellationToken?
  ) throws -> Data {
    var reader = AgentFrameReader(maxFrameBytes: maxFrameBytes)
    var buffer = [UInt8](repeating: 0, count: 16_384)

    while true {
      try checkNotCancelled(cancellationToken)
      if ContinuousClock.now >= deadline {
        throw ShaarSocketClientError.timeout
      }
      // Never more than this frame, so that anything sent after it stays visible in the connection.
      let wanted = min(buffer.count, reader.missingByteCount)
      let bytesRead = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
        guard let baseAddress = rawBuffer.baseAddress else { return -1 }
        return Darwin.read(fd, baseAddress, wanted)
      }

      if bytesRead > 0 {
        let chunk = Data(buffer.prefix(bytesRead))
        do {
          let frames = try reader.append(chunk)
          if let first = frames.first {
            return first
          }
        } catch AgentIPCFrameError.frameTooLarge(let actual, let max) {
          throw ShaarSocketClientError.frameTooLarge(actual: actual, max: max)
        } catch {
          throw ShaarSocketClientError.protocolMismatch("Invalid RPC response frame from server.")
        }
        continue
      }

      if bytesRead == 0 {
        throw ShaarSocketClientError.serverClosedConnection
      }

      let err = errno
      if err == EINTR {
        if ContinuousClock.now >= deadline {
          throw ShaarSocketClientError.timeout
        }
        continue
      }
      if err == EAGAIN || err == EWOULDBLOCK {
        try waitForSocketEvent(
          fd: fd, events: Int16(POLLIN), deadline: deadline, cancellationToken: cancellationToken)
        continue
      }
      if err == ECONNRESET || err == EPIPE {
        throw ShaarSocketClientError.serverClosedConnection
      }
      throw ShaarSocketClientError.ioError(errno: err)
    }
  }

  private func waitForSocketEvent(
    fd: Int32,
    events: Int16,
    deadline: ContinuousClock.Instant,
    cancellationToken: SocketCancellationToken?
  ) throws {
    while true {
      try checkNotCancelled(cancellationToken)
      let remainingMs = Self.remainingMilliseconds(until: deadline)
      if remainingMs <= 0 {
        throw ShaarSocketClientError.timeout
      }

      let wakeFD = cancellationToken?.wakeReadFD ?? -1
      let rc: Int32
      var revents: Int16 = 0
      var wakeTriggered = false

      if wakeFD >= 0 {
        var pollFDs = [
          pollfd(fd: fd, events: events, revents: 0),
          pollfd(fd: wakeFD, events: Int16(POLLIN), revents: 0),
        ]
        rc = Darwin.poll(&pollFDs, nfds_t(pollFDs.count), remainingMs)
        revents = pollFDs[0].revents
        wakeTriggered = (pollFDs[1].revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0
      } else {
        let sliceMs = cancellationToken != nil ? min(remainingMs, 50) : remainingMs
        var pollFD = pollfd(fd: fd, events: events, revents: 0)
        rc = Darwin.poll(&pollFD, 1, sliceMs)
        revents = pollFD.revents
      }

      if wakeTriggered || (cancellationToken?.isCancelled ?? false) {
        throw CancellationError()
      }

      if rc > 0 {
        if (revents & Int16(POLLNVAL)) != 0 {
          throw ShaarSocketClientError.serverClosedConnection
        }
        return
      }
      if rc == 0 {
        if ContinuousClock.now >= deadline {
          throw ShaarSocketClientError.timeout
        }
        continue
      }
      let err = errno
      if err == EINTR {
        if ContinuousClock.now >= deadline {
          throw ShaarSocketClientError.timeout
        }
        continue
      }
      throw ShaarSocketClientError.ioError(errno: err)
    }
  }

  private func sleepInterruptible(
    milliseconds: Int32,
    cancellationToken: SocketCancellationToken?
  ) throws {
    let wakeFD = cancellationToken?.wakeReadFD ?? -1
    if wakeFD >= 0 {
      var pollFD = pollfd(fd: wakeFD, events: Int16(POLLIN), revents: 0)
      _ = Darwin.poll(&pollFD, 1, milliseconds)
      try checkNotCancelled(cancellationToken)
      return
    }
    var req = timespec(
      tv_sec: Int(milliseconds / 1000),
      tv_nsec: Int(milliseconds % 1000) * 1_000_000)
    _ = Darwin.nanosleep(&req, nil)
    try checkNotCancelled(cancellationToken)
  }

  private func checkNotCancelled(_ cancellationToken: SocketCancellationToken?) throws {
    if cancellationToken?.isCancelled == true {
      throw CancellationError()
    }
  }

  private static func remainingMilliseconds(until deadline: ContinuousClock.Instant) -> Int32 {
    let remaining = ContinuousClock.now.duration(to: deadline)
    if remaining <= .zero {
      return 0
    }
    let ms = CLIDurationParser.milliseconds(of: remaining)
    return Int32(min(Int64(Int32.max), ms))
  }

  private func mapConnectError(_ err: Int32, path: String) -> ShaarSocketClientError {
    switch err {
    case ENOENT, ECONNREFUSED, ENOTCONN, ECONNRESET, EPIPE:
      return .appNotRunning("Could not connect to \(path) (errno \(err)).")
    case ETIMEDOUT:
      return .timeout
    default:
      return .ioError(errno: err)
    }
  }
}
