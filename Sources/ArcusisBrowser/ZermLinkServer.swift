// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import Darwin
  import Foundation
  import Synchronization

  /// Unix-domain socket server for the Direct-edition Shaar <-> Zerm local link (#4631).
  ///
  /// Completely independent of AI control (`AgentServer` / `AgentControl`).
  /// Each accepted connection is verified ONCE off the main thread via `ZermPeerVerifier` before
  /// reading or writing a single byte; unauthorized peers are closed silently with 0 bytes written.
  /// Verified connections stay open and serve sequential NDJSON v1 requests (1 waiting request at
  /// a time) until EOF, protocol error, write stall, or server shutdown.
  final class ZermLinkServer: Sendable {
    typealias Handler = @Sendable (ZermLinkRequest) async -> ZermLinkResponse
    typealias ConnectionHandler = @Sendable (ZermLinkRequest, Int) async -> ZermLinkResponse
    typealias DisconnectHandler = @Sendable (Int) async -> Void

    static let partialReadTimeout: Duration = .milliseconds(500)
    static let writeTimeout: Duration = .milliseconds(500)

    /// `<DARWIN_USER_CACHE_DIR>/shaar/zerm-link.sock` (or `shaar-preview` for engine preview).
    static func defaultSocketPath(isPreview: Bool = ProductIdentity.isEnginePreviewBundle)
      -> String?
    {
      var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
      guard confstr(_CS_DARWIN_USER_CACHE_DIR, &buffer, buffer.count) > 0 else { return nil }
      let folder = String(
        decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
      return folder + (isPreview ? "shaar-preview" : "shaar") + "/zerm-link.sock"
    }

    private struct AcceptState {
      var stopped = false
      var suspended = false
    }

    static let acceptBackoffMilliseconds = 100
    private static let maxOverflowVerifications = 4

    private let acceptQueue = DispatchQueue(
      label: "com.arcusis.browser.zerm-link.accept", qos: .userInitiated)
    private let acceptSource: any DispatchSourceRead
    private let connections: ZermLinkConnections
    private let overflowInFlight = Mutex(0)
    private let path: String
    private let acceptState = Mutex(AcceptState())

    convenience init?(
      path: String,
      verifier: ZermPeerVerifier = .live,
      maxConnections: Int = ZermLinkProtocol.maxConnections,
      maxLineBytes: Int = ZermLinkProtocol.maxLineBytes,
      partialReadTimeout: Duration = ZermLinkServer.partialReadTimeout,
      writeTimeout: Duration = ZermLinkServer.writeTimeout,
      handler: @escaping Handler
    ) {
      self.init(
        path: path,
        verifier: verifier,
        maxConnections: maxConnections,
        maxLineBytes: maxLineBytes,
        partialReadTimeout: partialReadTimeout,
        writeTimeout: writeTimeout,
        onDisconnect: { _ in },
        connectionHandler: { request, _ in await handler(request) })
    }

    init?(
      path: String,
      verifier: ZermPeerVerifier = .live,
      maxConnections: Int = ZermLinkProtocol.maxConnections,
      maxLineBytes: Int = ZermLinkProtocol.maxLineBytes,
      partialReadTimeout: Duration = ZermLinkServer.partialReadTimeout,
      writeTimeout: Duration = ZermLinkServer.writeTimeout,
      onDisconnect: @escaping DisconnectHandler = { _ in },
      connectionHandler: @escaping ConnectionHandler
    ) {
      guard let listener = Self.listen(at: path) else { return nil }
      self.path = path
      let connections = ZermLinkConnections(maxConnections: maxConnections)
      self.connections = connections
      let source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: acceptQueue)
      self.acceptSource = source
      let acceptQueue = self.acceptQueue
      source.setEventHandler { [weak self, connections] in
        guard let self else { return }
        while true {
          let client = accept(listener, nil, nil)
          if client < 0 {
            let err = errno
            if err == EINTR { continue }
            if err == EAGAIN || err == EWOULDBLOCK { return }
            // Serialized exclusively on acceptQueue so stop() cannot race suspend()/resume().
            let shouldSuspend = self.acceptState.withLock { state -> Bool in
              guard !state.stopped, !state.suspended else { return false }
              state.suspended = true
              return true
            }
            if shouldSuspend {
              source.suspend()
              acceptQueue.asyncAfter(
                deadline: .now() + .milliseconds(Self.acceptBackoffMilliseconds)
              ) {
                let shouldResume = self.acceptState.withLock { state -> Bool in
                  guard !state.stopped, state.suspended else { return false }
                  state.suspended = false
                  return true
                }
                if shouldResume { source.resume() }
              }
            }
            return
          }
          guard Self.configureAcceptedSocket(client) else {
            close(client)
            continue
          }
          switch connections.register(fileDescriptor: client) {
          case .stopped:
            close(client)
          case .busy:
            let admitted = self.overflowInFlight.withLock { count -> Bool in
              guard count < Self.maxOverflowVerifications else { return false }
              count += 1
              return true
            }
            guard admitted else {
              close(client)
              continue
            }
            Task.detached(priority: .userInitiated) {
              defer {
                close(client)
                self.overflowInFlight.withLock { $0 -= 1 }
              }
              let verification = await verifier.verify(fileDescriptor: client)
              guard verification.isAllowed else { return }
              let response = ZermLinkResponse.failure(
                id: nil, code: .busy, message: "Too many concurrent connections.")
              guard let frame = Self.encodeLine(response, using: JSONEncoder()) else { return }
              let io = ZermLinkConnectionIO(
                fileDescriptor: client,
                maxLineBytes: maxLineBytes,
                partialReadTimeout: partialReadTimeout,
                writeTimeout: writeTimeout)
              _ = await io.writeAll(frame)
            }
          case .registered(let token):
            Task.detached(priority: .userInitiated) {
              await Self.serve(
                fileDescriptor: client,
                token: token,
                connections: connections,
                verifier: verifier,
                maxLineBytes: maxLineBytes,
                partialReadTimeout: partialReadTimeout,
                writeTimeout: writeTimeout,
                onDisconnect: onDisconnect,
                connectionHandler: connectionHandler)
            }
          }
        }
      }
      source.setCancelHandler { close(listener) }
      source.activate()
    }

    deinit { stop() }

    func stop() {
      let shouldStop = acceptQueue.sync { () -> Bool in
        let action = acceptState.withLock { state -> (shouldStop: Bool, wasSuspended: Bool) in
          guard !state.stopped else { return (false, false) }
          state.stopped = true
          let wasSuspended = state.suspended
          state.suspended = false
          return (true, wasSuspended)
        }
        guard action.shouldStop else { return false }
        if action.wasSuspended { acceptSource.resume() }
        acceptSource.cancel()
        return true
      }
      guard shouldStop else { return }
      connections.closeAll()
      unlink(path)
    }

    private static func serve(
      fileDescriptor: Int32,
      token: Int,
      connections: ZermLinkConnections,
      verifier: ZermPeerVerifier,
      maxLineBytes: Int,
      partialReadTimeout: Duration,
      writeTimeout: Duration,
      onDisconnect: @escaping DisconnectHandler,
      connectionHandler: @escaping ConnectionHandler
    ) async {
      defer { connections.finish(token: token) }

      // Verify peer ONCE off main thread before reading or writing any byte.
      let verification = await verifier.verify(fileDescriptor: fileDescriptor)
      guard verification.isAllowed else {
        return
      }

      await serveVerified(
        fileDescriptor: fileDescriptor,
        token: token,
        connections: connections,
        maxLineBytes: maxLineBytes,
        partialReadTimeout: partialReadTimeout,
        writeTimeout: writeTimeout,
        connectionHandler: connectionHandler)
      await onDisconnect(token)
    }

    private static func serveVerified(
      fileDescriptor: Int32,
      token: Int,
      connections: ZermLinkConnections,
      maxLineBytes: Int,
      partialReadTimeout: Duration,
      writeTimeout: Duration,
      connectionHandler: @escaping ConnectionHandler
    ) async {
      let io = ZermLinkConnectionIO(
        fileDescriptor: fileDescriptor,
        maxLineBytes: maxLineBytes,
        partialReadTimeout: partialReadTimeout,
        writeTimeout: writeTimeout)
      let decoder = JSONDecoder()
      let encoder = JSONEncoder()

      while !connections.isStopped {
        switch await io.readLine() {
        case .eof, .timedOut:
          return
        case .frameTooLarge:
          let response = ZermLinkResponse.failure(
            id: nil, code: .frameTooLarge, message: "Request exceeds maximum line size.")
          if let data = encodeLine(response, using: encoder) {
            _ = await io.writeAll(data)
          }
          return
        case .line(let lineData):
          let response: ZermLinkResponse
          if let request = try? decoder.decode(ZermLinkRequest.self, from: lineData) {
            response = await connectionHandler(request, token)
          } else {
            let headerID = (try? decoder.decode(ZermLinkRequestHeader.self, from: lineData))?.id
            response = ZermLinkResponse.failure(
              id: headerID, code: .invalidJSON, message: "Malformed JSON request.")
          }
          guard let frame = encodeLine(response, using: encoder) else { return }
          guard await io.writeAll(frame) else { return }
        }
      }
    }

    private static func encodeLine(_ response: ZermLinkResponse, using encoder: JSONEncoder)
      -> Data?
    {
      guard var data = try? encoder.encode(response) else { return nil }
      data.append(UInt8(ascii: "\n"))
      return data
    }

    // MARK: - Socket Setup

    private static func configureAcceptedSocket(_ fd: Int32) -> Bool {
      var noSigPipe: Int32 = 1
      let size = socklen_t(MemoryLayout<Int32>.size)
      let flags = fcntl(fd, F_GETFL)
      return flags >= 0
        && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0
        && fcntl(fd, F_SETFD, FD_CLOEXEC) == 0
        && setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, size) == 0
    }

    private static func listen(at path: String) -> Int32? {
      let folder = URL(filePath: path).deletingLastPathComponent().path
      guard mkdir(folder, 0o700) == 0 || errno == EEXIST else { return nil }
      var st = stat()
      guard lstat(folder, &st) == 0,
        (st.st_mode & S_IFMT) == S_IFDIR,
        chmod(folder, 0o700) == 0
      else { return nil }

      // Do not unlink a live socket owned by another running Shaar instance.
      if isActiveListener(at: path) { return nil }
      unlink(path)

      let fd = socket(AF_UNIX, SOCK_STREAM, 0)
      guard fd >= 0 else { return nil }
      let flags = fcntl(fd, F_GETFL)
      guard flags >= 0,
        fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0,
        fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
        withUnixAddress(path, { bind(fd, $0, $1) }) == 0,
        chmod(path, 0o600) == 0,
        Darwin.listen(fd, 16) == 0
      else {
        close(fd)
        return nil
      }
      return fd
    }

    private static func isActiveListener(at path: String) -> Bool {
      let probe = socket(AF_UNIX, SOCK_STREAM, 0)
      guard probe >= 0 else { return false }
      defer { close(probe) }
      _ = fcntl(probe, F_SETFD, FD_CLOEXEC)
      let flags = fcntl(probe, F_GETFL)
      if flags >= 0 { _ = fcntl(probe, F_SETFL, flags | O_NONBLOCK) }
      return withUnixAddress(path) { Darwin.connect(probe, $0, $1) } == 0
    }

    private static func withUnixAddress(
      _ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32
    ) -> Int32 {
      var address = sockaddr_un()
      address.sun_family = sa_family_t(AF_UNIX)
      let bytes = Array(path.utf8) + [0]
      guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return -1 }
      withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
      return withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
      }
    }
  }

  /// Tracks active connections so server shutdown closes every open descriptor promptly.
  private final class ZermLinkConnections: Sendable {
    private struct State {
      var stopped = false
      var nextToken = 0
      var active: [Int: Int32] = [:]
    }

    private let maxConnections: Int
    private let state = Mutex(State())

    init(maxConnections: Int) { self.maxConnections = maxConnections }

    var isStopped: Bool { state.withLock(\.stopped) }

    enum Registration {
      case registered(Int)
      case busy
      case stopped
    }

    func register(fileDescriptor: Int32) -> Registration {
      state.withLock { state in
        guard !state.stopped else { return .stopped }
        guard state.active.count < maxConnections else { return .busy }
        state.nextToken += 1
        let token = state.nextToken
        state.active[token] = fileDescriptor
        return .registered(token)
      }
    }

    func finish(token: Int) {
      let fd = state.withLock { $0.active.removeValue(forKey: token) }
      if let fd { close(fd) }
    }

    func closeAll() {
      let fds = state.withLock { state -> [Int32] in
        state.stopped = true
        return Array(state.active.values)
      }
      for fd in fds { _ = shutdown(fd, SHUT_RDWR) }
    }
  }

  /// Sequential, non-blocking line reader and writer for a single verified Zerm connection.
  /// Never times out while idle between requests; enforces timeouts on partial lines and write stalls.
  private final class ZermLinkConnectionIO: @unchecked Sendable {
    enum ReadOutcome: Sendable {
      case line(Data)
      case frameTooLarge
      case timedOut
      case eof
    }

    private let queue = DispatchQueue(
      label: "com.arcusis.browser.zerm-link.io", qos: .userInitiated)
    private let fd: Int32
    private let maxLineBytes: Int
    private let partialReadTimeout: Duration
    private let writeTimeout: Duration
    private var buffered = Data()

    init(
      fileDescriptor: Int32, maxLineBytes: Int, partialReadTimeout: Duration, writeTimeout: Duration
    ) {
      self.fd = fileDescriptor
      self.maxLineBytes = maxLineBytes
      self.partialReadTimeout = partialReadTimeout
      self.writeTimeout = writeTimeout
    }

    func readLine() async -> ReadOutcome {
      if let ready = extractLineFromBuffer() { return ready }
      var deadline: ContinuousClock.Instant? = buffered.isEmpty ? nil : .now + partialReadTimeout

      while true {
        let ready = await waitForEvent(isWrite: false, deadline: deadline)
        switch ready {
        case .timedOut: return .timedOut
        case .closed: return .eof
        case .ready: break
        }

        var chunk = [UInt8](repeating: 0, count: 4096)
        var count: Int
        repeat {
          count = Darwin.read(fd, &chunk, chunk.count)
        } while count < 0 && errno == EINTR

        if count < 0, errno == EAGAIN || errno == EWOULDBLOCK { continue }
        guard count > 0 else { return .eof }

        buffered.append(contentsOf: chunk.prefix(count))
        if let outcome = extractLineFromBuffer() { return outcome }
        if deadline == nil { deadline = .now + partialReadTimeout }
      }
    }

    private func extractLineFromBuffer() -> ReadOutcome? {
      if let newlineIndex = buffered.firstIndex(of: UInt8(ascii: "\n")) {
        let lineLength = buffered.distance(from: buffered.startIndex, to: newlineIndex)
        let frameLength = lineLength + 1
        guard frameLength <= maxLineBytes else {
          buffered.removeAll(keepingCapacity: false)
          return .frameTooLarge
        }
        let line = Data(buffered[buffered.startIndex..<newlineIndex])
        buffered.removeFirst(frameLength)
        if buffered.isEmpty { buffered = Data() }
        return .line(line)
      }
      if buffered.count >= maxLineBytes {
        buffered.removeAll(keepingCapacity: false)
        return .frameTooLarge
      }
      return nil
    }

    func writeAll(_ data: Data) async -> Bool {
      var offset = 0
      let deadline = ContinuousClock.Instant.now + writeTimeout
      while offset < data.count {
        let written: Int = data.withUnsafeBytes { raw in
          guard let base = raw.baseAddress else { return 0 }
          while true {
            let n = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
            if n >= 0 { return n }
            if errno == EINTR { continue }
            return (errno == EAGAIN || errno == EWOULDBLOCK) ? -1 : 0
          }
        }
        if written > 0 {
          offset += written
          continue
        }
        if written == 0 { return false }
        let status = await waitForEvent(isWrite: true, deadline: deadline)
        if status != .ready { return false }
      }
      return true
    }

    private enum WaitStatus: Sendable { case ready, timedOut, closed }

    private func waitForEvent(isWrite: Bool, deadline: ContinuousClock.Instant?) async -> WaitStatus
    {
      await withCheckedContinuation { (continuation: CheckedContinuation<WaitStatus, Never>) in
        queue.async { [fd, queue] in
          let winner = Mutex<WaitStatus?>(nil)
          let source: any DispatchSourceProtocol =
            isWrite
            ? (DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
              as any DispatchSourceProtocol)
            : (DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
              as any DispatchSourceProtocol)
          let timer: (any DispatchSourceTimer)? =
            deadline != nil ? DispatchSource.makeTimerSource(queue: queue) : nil

          let finish: (WaitStatus) -> Void = { status in
            let shouldCancel = winner.withLock { current -> Bool in
              guard current == nil else { return false }
              current = status
              return true
            }
            guard shouldCancel else { return }
            timer?.cancel()
            source.cancel()
          }

          // Resume ONLY after DispatchSource has released the file descriptor.
          source.setCancelHandler {
            let status = winner.withLock { $0 ?? .closed }
            continuation.resume(returning: status)
          }
          source.setEventHandler { finish(.ready) }
          source.activate()

          if let deadline, let timer {
            let remaining = max(Duration.zero, ContinuousClock.Instant.now.duration(to: deadline))
            let ns = Self.nanoseconds(for: remaining)
            timer.schedule(deadline: DispatchTime.now() + .nanoseconds(ns))
            timer.setEventHandler { finish(.timedOut) }
            timer.activate()
          }
        }
      }
    }

    private static func nanoseconds(for duration: Duration) -> Int {
      let components = duration.components
      let seconds = max(0, components.seconds)
      let attoseconds = max(0, components.attoseconds)
      let total =
        seconds.multipliedReportingOverflow(by: 1_000_000_000).partialValue
        + (attoseconds / 1_000_000_000)
      return Int(min(total, Int64(Int.max)))
    }
  }
#endif
