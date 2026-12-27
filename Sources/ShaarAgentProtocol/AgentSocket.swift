// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation
import Synchronization

/// The place where Shaar and its tool meet, and one connection between them. A message is one line
/// of JSON. Only programs of the same user get in: the folder is theirs alone, and both ends ask the
/// system who the other one is.
public final class AgentSocket: Sendable {
  public static let longestLine = 64 * 1024 * 1024

  /// `nil` if the system names no folder for this user.
  public static func path(isPreview: Bool = false) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    guard confstr(_CS_DARWIN_USER_CACHE_DIR, &buffer, buffer.count) > 0 else { return nil }
    let folder = String(
      decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    return folder + (isPreview ? "shaar-preview" : "shaar") + "/control.sock"
  }

  public let descriptor: Int32

  /// Takes over a connection that is open already. `nil` if it is from another user, or if the
  /// other end has gone: the system does not set the option then, and a word to it would end Shaar.
  public init?(connected descriptor: Int32) {
    var user = uid_t.max
    var group = gid_t.max
    guard getpeereid(descriptor, &user, &group) == 0, user == geteuid(),
      fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0, Self.makeNonblocking(descriptor)
    else { return nil }
    var isOn: Int32 = 1
    let size = socklen_t(MemoryLayout<Int32>.size)
    guard setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &isOn, size) == 0 else { return nil }
    var capacity: Int32 = 256 * 1024
    for option in [SO_SNDBUF, SO_RCVBUF] {
      _ = setsockopt(descriptor, SOL_SOCKET, option, &capacity, size)
    }
    self.descriptor = descriptor
  }

  package static func makeNonblocking(_ descriptor: Int32) -> Bool {
    let flags = fcntl(descriptor, F_GETFL)
    return flags >= 0 && fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0
  }

  /// `nil` if nobody listens there.
  public static func connect(to path: String) -> AgentSocket? { try? open(path) }

  /// Says why there is no connection.
  public static func open(_ path: String) throws(POSIXError) -> AgentSocket {
    errno = 0
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    let cloexecOK = descriptor >= 0 && fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0
    let isThere =
      cloexecOK && makeNonblocking(descriptor)
      && withAddress(path) { Darwin.connect(descriptor, $0, $1) } == 0
    let problem = POSIXErrorCode(rawValue: errno) ?? .ENOENT
    if isThere, let connection = AgentSocket(connected: descriptor) { return connection }
    if descriptor >= 0 { Darwin.close(descriptor) }
    throw POSIXError(problem)
  }

  /// The descriptor that takes callers. `nil` if another Shaar listens there or it cannot be made.
  public static func listen(at path: String) -> Int32? {
    let folder = URL(filePath: path).deletingLastPathComponent().path
    guard mkdir(folder, 0o700) == 0 || errno == EEXIST else { return nil }
    var st = stat()
    guard lstat(folder, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, chmod(folder, 0o700) == 0
    else {
      return nil
    }
    if let other = connect(to: path) {
      other.close()
      return nil
    }
    unlink(path)
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { return nil }
    guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0,
      withAddress(path, { bind(descriptor, $0, $1) }) == 0,
      chmod(path, 0o600) == 0,
      Darwin.listen(descriptor, 64) == 0
    else {
      Darwin.close(descriptor)
      return nil
    }
    return descriptor
  }

  /// -1 for a path that is too long.
  private static func withAddress(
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

  // MARK: - Lines

  /// The limit includes the terminating newline on both ends.
  public func send(_ message: some Encodable) -> Bool {
    send(message, limit: Self.longestLine)
  }

  func send(_ message: some Encodable, limit: Int) -> Bool {
    guard let frame = Self.encode(message, limit: limit) else { return false }
    return withOpenSocket(or: false) {
      var offset = 0
      while offset < frame.count {
        let count = write(frame, at: offset)
        if count > 0 {
          offset += count
        } else if count == 0 || !wait(for: POLLOUT) {
          return false
        }
      }
      return true
    }
  }

  package enum SendResult { case sent, invalid, disconnected }

  package static func encode(_ message: some Encodable, limit: Int = longestLine) -> Data? {
    guard var line = try? JSONEncoder().encode(message), line.count < min(limit, longestLine)
    else { return nil }
    line.append(UInt8(ascii: "\n"))
    return line
  }

  /// The synchronous helpers are for standalone callers. AgentStream never waits in poll.
  private func wait(for event: Int32) -> Bool {
    var state = pollfd(fd: descriptor, events: Int16(event), revents: 0)
    while poll(&state, 1, -1) < 0 {
      if errno != EINTR { return false }
    }
    return true
  }

  /// True when the peer has already shut down or reset the connection and no unread bytes remain.
  fileprivate var isPeerClosed: Bool {
    var byte: UInt8 = 0
    while true {
      let count = Darwin.recv(descriptor, &byte, 1, MSG_PEEK | MSG_DONTWAIT)
      if count == 0 { return true }
      if count > 0 { return false }
      if errno == EINTR { continue }
      return errno != EAGAIN && errno != EWOULDBLOCK
    }
  }

  /// Positive for progress, -1 for backpressure, zero for a broken connection.
  fileprivate func write(_ frame: Data, at offset: Int) -> Int {
    frame.withUnsafeBytes { bytes in
      while true {
        let count = Darwin.write(
          descriptor, bytes.baseAddress?.advanced(by: offset), bytes.count - offset)
        if count >= 0 { return count }
        if errno != EINTR { return errno == EAGAIN || errno == EWOULDBLOCK ? -1 : 0 }
      }
    }
  }

  private struct Reader {
    var bytes = [UInt8](repeating: 0, count: 64 * 1024)
    var unread = 0..<0
    var line = Data()
    var ended = false
  }

  private let reader = Mutex(Reader())
  package var hasBufferedInput: Bool { reader.withLock { !$0.unread.isEmpty } }

  public func readLine() -> Data? { readLine(limit: Self.longestLine) }

  func readLine(limit: Int) -> Data? {
    withOpenSocket(or: nil) {
      while true {
        switch next(limit: limit) {
        case .line(let data): return data
        case .partial: continue
        case .waiting: if !wait(for: POLLIN) { return nil }
        case .end: return nil
        }
      }
    }
  }

  fileprivate enum Input {
    case line(Data)
    case partial, waiting, end
  }

  /// Consume at most one scratch buffer per turn. Retain both the incomplete frame and any
  /// coalesced tail. A rejected line poisons the stream, including bytes already in memory.
  fileprivate func next(limit: Int = longestLine) -> Input {
    reader.withLock { reader in
      guard !reader.ended, limit > 0, limit <= Self.longestLine else { return .end }
      if reader.unread.isEmpty {
        let size = reader.bytes.count
        var count: Int
        repeat {
          count = Darwin.read(descriptor, &reader.bytes, size)
        } while count < 0 && errno == EINTR
        if count < 0, errno == EAGAIN || errno == EWOULDBLOCK { return .waiting }
        guard count > 0 else {
          reader.ended = true
          return .end
        }
        reader.unread = 0..<count
      }
      let remaining = limit - reader.line.count
      let part = reader.bytes[reader.unread].prefix(remaining)
      let length = part.withUnsafeBufferPointer { bytes -> Int? in
        guard let start = bytes.baseAddress,
          let newline = memchr(start, Int32(UInt8(ascii: "\n")), bytes.count)
        else { return nil }
        return UnsafeRawPointer(start).distance(to: newline) + 1
      }
      if let length {
        reader.line.append(contentsOf: part.prefix(length))
        reader.unread = reader.unread.dropFirst(length)
        defer { reader.line = Data() }
        return .line(reader.line)
      }
      guard part.count < remaining else {
        reader.ended = true
        return .end
      }
      reader.line.append(contentsOf: part)
      reader.unread = 0..<0
      return .partial
    }
  }

  /// Whether the other end is still there. Waits up to this long to find out that it is not.
  public func isOpen(after milliseconds: Int32) -> Bool {
    withOpenSocket(or: false) {
      var state = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
      let count = poll(&state, 1, milliseconds)
      if count <= 0 { return count == 0 || errno == EINTR }
      var byte: UInt8 = 0
      return recv(descriptor, &byte, 1, MSG_PEEK | MSG_DONTWAIT) > 0
    }
  }

  // MARK: - Lifetime

  private struct State {
    var closing = false
    var users = 0
  }

  private let state = Mutex(State())

  /// Keep the descriptor reserved across blocking system calls without holding the lock.
  private func withOpenSocket<Result>(or fallback: Result, _ work: () -> Result) -> Result {
    let open = state.withLock { state in
      guard !state.closing else { return false }
      state.users += 1
      return true
    }
    guard open else { return fallback }
    defer {
      state.withLock { state in
        state.users -= 1
        if state.closing && state.users == 0 { Darwin.close(descriptor) }
      }
    }
    return work()
  }

  /// Wakes whoever waits for a line.
  public func hangUp() { withOpenSocket(or: ()) { _ = shutdown(descriptor, SHUT_RDWR) } }

  /// Does the same, but the other end can still be told something.
  public func stopReading() { withOpenSocket(or: ()) { _ = shutdown(descriptor, SHUT_RD) } }

  public func close() {
    state.withLock { state in
      guard !state.closing else { return }
      state.closing = true
      if state.users == 0 {
        Darwin.close(descriptor)
      } else {
        shutdown(descriptor, SHUT_RDWR)
      }
    }
  }
}

/// Takes exclusive ownership of a connected socket. All mutable state and descriptor access
/// are confined to io. Only arm a source while someone is waiting for that direction.
package final class AgentStream: @unchecked Sendable {
  private let io = DispatchQueue(label: "com.arcusis.agent.io", qos: .userInitiated)
  private let socket: AgentSocket
  private let input: any DispatchSourceRead
  private let output: any DispatchSourceWrite
  private let timer: any DispatchSourceTimer
  private let timeout: DispatchTimeInterval
  private let byteLimit: Int
  private var readDeadline: DispatchTime = .distantFuture
  private var writeDeadline: DispatchTime = .distantFuture
  private var reader: CheckedContinuation<Data?, Never>?
  private var reading = false
  private var stopped = false
  private var finishing = false

  private struct Pending {
    let bytes: Data
    let completion: CheckedContinuation<AgentSocket.SendResult, Never>?
  }

  private var pending: [Pending] = []
  private var offset = 0
  private var queuedBytes = 0
  private var writing = false

  package init(
    _ socket: AgentSocket, timeout: DispatchTimeInterval = .seconds(60),
    byteLimit: Int = AgentSocket.longestLine, onClose: @escaping @Sendable () -> Void = {}
  ) {
    self.socket = socket
    self.timeout = timeout
    self.byteLimit = byteLimit
    input = DispatchSource.makeReadSource(fileDescriptor: socket.descriptor, queue: io)
    output = DispatchSource.makeWriteSource(fileDescriptor: socket.descriptor, queue: io)
    timer = DispatchSource.makeTimerSource(queue: io)
    // A descriptor cannot be reused until both sources have relinquished it.
    let sources = DispatchGroup()
    sources.enter()
    sources.enter()
    input.setCancelHandler { sources.leave() }
    output.setCancelHandler { sources.leave() }
    sources.notify(queue: io) {
      socket.close()
      onClose()
    }
    input.setEventHandler { [weak self] in self?.readAvailable() }
    // Keep the stream alive through a deferred close until cancellation releases this handler.
    output.setEventHandler { [self] in flush() }
    timer.setEventHandler { [weak self] in
      guard let self else { return }
      if min(readDeadline, writeDeadline) <= .now() { terminate() }
    }
    timer.activate()
  }

  /// One outstanding read. Established sessions may be idle indefinitely between frames.
  package func readLine(initial: Bool = false) async -> Data? {
    await withCheckedContinuation { continuation in
      io.async { [self] in
        guard !stopped else { return continuation.resume(returning: nil) }
        precondition(reader == nil)
        reader = continuation
        if initial {
          readDeadline = .now() + timeout
          scheduleTimeout()
        }
        readAvailable()
      }
    }
  }

  private func readAvailable() {
    guard let reader else { return }
    switch socket.next() {
    case .end: return terminate()
    case .line(let data):
      if reading {
        input.suspend()
        reading = false
      }
      self.reader = nil
      if readDeadline != .distantFuture {
        readDeadline = .distantFuture
        scheduleTimeout()
      }
      return reader.resume(returning: data)
    case .partial:
      readDeadline = .now() + timeout
      scheduleTimeout()
    case .waiting: break
    }
    if !reading {
      reading = true
      input.resume()
    }
  }

  /// Server replies never wait for the recipient to make room.
  package func enqueue(_ frame: Data) {
    io.async { [self] in append(Pending(bytes: frame, completion: nil)) }
  }

  /// Clients need to know whether the terminating newline was sent before deciding to retry.
  package func send(_ message: some Encodable & Sendable) async -> AgentSocket.SendResult {
    guard let frame = AgentSocket.encode(message) else { return .invalid }
    return await withCheckedContinuation { continuation in
      io.async { [self] in append(Pending(bytes: frame, completion: continuation)) }
    }
  }

  private func append(_ frame: Pending) {
    guard !finishing, frame.bytes.count <= byteLimit - queuedBytes, pending.count < 4096 else {
      frame.completion?.resume(returning: .disconnected)
      return terminate()
    }
    pending.append(frame)
    queuedBytes += frame.bytes.count
    if !writing { flush() }
  }

  private func flush() {
    guard let frame = pending.first else { return }
    if offset == 0, frame.completion != nil, socket.isPeerClosed { return terminate() }
    let count = socket.write(frame.bytes, at: offset)
    guard count != 0 else { return terminate() }
    if count > 0 {
      offset += count
      if offset == frame.bytes.count {
        queuedBytes -= frame.bytes.count
        pending.removeFirst().completion?.resume(returning: .sent)
        offset = 0
      }
    }
    if pending.isEmpty {
      if writing {
        output.suspend()
        writing = false
      }
      if finishing { return terminate() }
      guard writeDeadline != .distantFuture else { return }
      writeDeadline = .distantFuture
    } else {
      if !writing || count > 0 { writeDeadline = .now() + timeout }
      if !writing {
        writing = true
        output.resume()
      }
    }
    scheduleTimeout()
  }

  private func scheduleTimeout() {
    timer.schedule(deadline: min(readDeadline, writeDeadline))
  }

  package func stopReading() { io.async { [self] in stopInput() } }

  private func stopInput() {
    stopped = true
    if !input.isCancelled {
      input.cancel()
      if !reading { input.resume() }
    }
    readDeadline = .distantFuture
    reader?.resume(returning: nil)
    reader = nil
  }

  package func close(afterWriting: Bool = false) {
    if !afterWriting { socket.hangUp() }
    io.async { [self] in
      stopInput()
      finishing = true
      if !afterWriting || pending.isEmpty { terminate() }
    }
  }

  private func terminate() {
    guard !output.isCancelled else { return }
    finishing = true
    stopInput()
    timer.cancel()
    output.cancel()
    if !writing { output.resume() }
    for frame in pending { frame.completion?.resume(returning: .disconnected) }
    pending.removeAll()
  }
}
