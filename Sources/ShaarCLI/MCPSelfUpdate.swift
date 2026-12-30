// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation
import ShaarAgentProtocol
import Synchronization

/// State transferred from an older `shaar mcp` process to the newly installed binary across `execv`.
struct MCPHandoffState: Codable, Equatable, Sendable {
  var agent: String?
  var protocolVersion: String?
  var initialized: Bool
  var pendingStdinBytes: Data
}

/// On-disk identity of an executable binary.
struct BinaryIdentity: Equatable, Sendable {
  let device: dev_t
  let inode: ino_t
  let mtimeSeconds: Int
  let mtimeNanoseconds: Int
  let size: off_t
}

/// Bundle version metadata read directly from `Contents/Info.plist` (bypassing `Bundle` caching).
struct BinaryVersion: Equatable, Sendable {
  let shortVersion: String?
  let buildVersion: String?
}

/// Result of checking whether the executable on disk has been replaced by a valid newer binary.
enum BinaryUpdateStatus: Equatable, Sendable {
  case unchanged
  case missing
  case downgraded
  case updated(BinaryIdentity)
}

/// Watches the running executable (and its enclosing `.app` bundle, if any) for on-disk updates
/// using `EVFILT_VNODE` dispatch sources, with a deterministic `stat()` fallback.
final class BinaryUpdateMonitor: Sendable {
  let executablePath: String
  private let initialIdentity: BinaryIdentity?
  private let initialVersion: BinaryVersion?
  private let queue = DispatchQueue(label: "com.arcusis.shaar.binary-watch")
  private let onChange: @Sendable () -> Void
  private let sources = Mutex<[DispatchSourceFileSystemObject]>([])

  init(executablePath: String, onChange: @escaping @Sendable () -> Void) {
    self.executablePath = executablePath
    self.initialIdentity = Self.statIdentity(at: executablePath)
    self.initialVersion = Self.readBundleVersion(forExecutableAt: executablePath)
    self.onChange = onChange
  }

  deinit { stop() }

  func start() {
    let paths = watchedPaths()
    var created: [DispatchSourceFileSystemObject] = []
    for path in paths {
      let fd = Darwin.open(path, O_EVTONLY | O_CLOEXEC)
      guard fd >= 0 else { continue }
      let source = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: fd,
        eventMask: [.delete, .rename, .write, .extend, .attrib, .revoke],
        queue: queue)
      source.setEventHandler { [onChange] in onChange() }
      source.setCancelHandler { Darwin.close(fd) }
      source.resume()
      created.append(source)
    }
    let old = sources.withLock { current -> [DispatchSourceFileSystemObject] in
      let previous = current
      current = created
      return previous
    }
    for source in old { source.cancel() }
  }

  func stop() {
    let old = sources.withLock { current -> [DispatchSourceFileSystemObject] in
      let previous = current
      current = []
      return previous
    }
    for source in old { source.cancel() }
  }

  /// Checks whether the binary on disk was replaced by a valid non-downgraded executable.
  func check() -> BinaryUpdateStatus {
    guard let candidate = Self.statIdentity(at: executablePath) else { return .missing }
    if let initialIdentity, candidate == initialIdentity { return .unchanged }
    if let initialVersion {
      guard let candidateVersion = Self.readBundleVersion(forExecutableAt: executablePath) else {
        return .missing
      }
      if Self.isDowngrade(from: initialVersion, to: candidateVersion) {
        return .downgraded
      }
    }
    return .updated(candidate)
  }

  private func watchedPaths() -> [String] {
    var paths = [executablePath]
    if let bundleRoot = Self.appBundleRoot(forExecutableAt: executablePath) {
      paths.append(bundleRoot.path)
    }
    return paths
  }

  static func statIdentity(at path: String) -> BinaryIdentity? {
    var info = stat()
    guard stat(path, &info) == 0 else { return nil }
    guard (info.st_mode & S_IFMT) == S_IFREG else { return nil }
    guard Darwin.access(path, X_OK) == 0 else { return nil }
    return BinaryIdentity(
      device: info.st_dev,
      inode: info.st_ino,
      mtimeSeconds: info.st_mtimespec.tv_sec,
      mtimeNanoseconds: info.st_mtimespec.tv_nsec,
      size: info.st_size)
  }

  static func appBundleRoot(forExecutableAt path: String) -> URL? {
    let url = URL(filePath: path)
    let macOSDir = url.deletingLastPathComponent()
    let contentsDir = macOSDir.deletingLastPathComponent()
    let bundleDir = contentsDir.deletingLastPathComponent()
    guard macOSDir.lastPathComponent == "MacOS",
      contentsDir.lastPathComponent == "Contents",
      bundleDir.pathExtension == "app"
    else { return nil }
    return bundleDir
  }

  static func readBundleVersion(forExecutableAt path: String) -> BinaryVersion? {
    guard let bundleRoot = appBundleRoot(forExecutableAt: path) else { return nil }
    let plistURL = bundleRoot.appending(path: "Contents/Info.plist")
    guard let data = try? Data(contentsOf: plistURL),
      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any]
    else { return nil }
    let short = plist["CFBundleShortVersionString"] as? String
    let build = plist["CFBundleVersion"] as? String
    guard short != nil || build != nil else { return nil }
    return BinaryVersion(shortVersion: short, buildVersion: build)
  }

  static func isDowngrade(from current: BinaryVersion, to candidate: BinaryVersion) -> Bool {
    if let currentBuild = current.buildVersion, let candidateBuild = candidate.buildVersion {
      let order = compareVersionStrings(candidateBuild, currentBuild)
      if order != .orderedSame { return order == .orderedAscending }
    }
    if let currentShort = current.shortVersion, let candidateShort = candidate.shortVersion {
      return compareVersionStrings(candidateShort, currentShort) == .orderedAscending
    }
    return false
  }

  static func compareVersionStrings(_ lhs: String, _ rhs: String) -> ComparisonResult {
    let leftParts = lhs.split(separator: ".")
    let rightParts = rhs.split(separator: ".")
    let count = max(leftParts.count, rightParts.count)
    for index in 0..<count {
      let left = index < leftParts.count ? String(leftParts[index]) : "0"
      let right = index < rightParts.count ? String(rightParts[index]) : "0"
      if let leftNum = Int(left), let rightNum = Int(right) {
        if leftNum < rightNum { return .orderedAscending }
        if leftNum > rightNum { return .orderedDescending }
      } else {
        let cmp = left.compare(right, options: .numeric)
        if cmp != .orderedSame { return cmp }
      }
    }
    return .orderedSame
  }
}

/// Raw non-blocking line reader over a file descriptor using `DispatchSourceRead`.
/// Preserves partial lines verbatim so no bytes are lost across an `execv` handoff.
final class MCPStdinStream: Sendable {
  enum Event: Sendable {
    case line(Data)
    case updateSignaled
    case eof
  }

  private struct State {
    var buffer: Data
    var eof = false
    var closed = false
    var suspended = false
    var updatePending = false
    var waiter: CheckedContinuation<Event, Never>?
    var sourceSuspended = false
  }

  private let fd: Int32
  private let originalFlags: Int32
  private let queue = DispatchQueue(label: "com.arcusis.shaar.stdin")
  private let state: Mutex<State>
  private let source: DispatchSourceRead
  private let cancelled = DispatchSemaphore(value: 0)

  init(fd: Int32, initialBytes: Data = Data()) {
    self.fd = fd
    let flags = Darwin.fcntl(fd, F_GETFL)
    self.originalFlags = flags
    if flags >= 0 {
      _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
    }
    self.state = Mutex(State(buffer: initialBytes))
    let readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    self.source = readSource
    let cancelled = self.cancelled
    readSource.setEventHandler { [weak self] in
      self?.handleReadable()
    }
    readSource.setCancelHandler {
      cancelled.signal()
    }
    readSource.resume()
  }

  deinit { close() }

  func nextEvent() async -> Event {
    await withCheckedContinuation { continuation in
      let immediate = state.withLock { state -> Event? in
        if let event = Self.popEventLocked(&state) { return event }
        state.waiter = continuation
        return nil
      }
      if let immediate { continuation.resume(returning: immediate) }
    }
  }

  func signalUpdate() {
    let waiter = state.withLock { state -> CheckedContinuation<Event, Never>? in
      guard !state.closed else { return nil }
      state.updatePending = true
      guard let current = state.waiter else { return nil }
      state.updatePending = false
      state.waiter = nil
      return current
    }
    waiter?.resume(returning: .updateSignaled)
  }

  /// Suspends stdin reads, drains any in-flight read callback, and returns all undispatched bytes
  /// (including an optional triggering line and any partial trailing line without a newline).
  func suspendAndSnapshot(prepending line: Data?) -> Data {
    state.withLock { state in
      state.suspended = true
      state.updatePending = false
      if !state.sourceSuspended, !state.closed {
        source.suspend()
        state.sourceSuspended = true
      }
    }
    // Wait for any already-running handleReadable() on `queue` to finish appending its read bytes.
    queue.sync {}
    return state.withLock { state in
      var pending = Data()
      if let line {
        pending.append(line)
        pending.append(0x0A)
      }
      pending.append(state.buffer)
      state.buffer.removeAll()
      return pending
    }
  }

  /// Resumes reading after a failed or aborted handoff, restoring `pendingBytes` at the front.
  func resume(with pendingBytes: Data) {
    if originalFlags >= 0 {
      _ = Darwin.fcntl(fd, F_SETFL, originalFlags | O_NONBLOCK)
    }
    let delivery = state.withLock { state -> (CheckedContinuation<Event, Never>, Event)? in
      state.buffer = pendingBytes + state.buffer
      state.suspended = false
      if !state.eof, !state.closed, state.sourceSuspended {
        source.resume()
        state.sourceSuspended = false
      }
      guard let waiter = state.waiter, let event = Self.popEventLocked(&state) else { return nil }
      state.waiter = nil
      return (waiter, event)
    }
    if let (waiter, event) = delivery { waiter.resume(returning: event) }
  }

  func restoreBlockingFlags() {
    if originalFlags >= 0 {
      _ = Darwin.fcntl(fd, F_SETFL, originalFlags)
    }
  }

  func close() {
    let (shouldCancel, waiter) = state.withLock {
      state -> (Bool, CheckedContinuation<Event, Never>?) in
      guard !state.closed else { return (false, nil) }
      state.closed = true
      if state.sourceSuspended {
        source.resume()
        state.sourceSuspended = false
      }
      let current = state.waiter
      state.waiter = nil
      return (true, current)
    }
    guard shouldCancel else { return }
    source.cancel()
    cancelled.wait()
    restoreBlockingFlags()
    waiter?.resume(returning: .eof)
  }

  private func handleReadable() {
    let shouldRead = state.withLock { !$0.closed && !$0.suspended && !$0.eof }
    guard shouldRead else { return }

    var received = Data()
    var reachedEOF = false
    var chunk = [UInt8](repeating: 0, count: 4096)
    while true {
      let count = Darwin.read(fd, &chunk, chunk.count)
      if count > 0 {
        received.append(contentsOf: chunk[0..<count])
      } else if count == 0 {
        reachedEOF = true
        break
      } else if errno == EINTR {
        continue
      } else if errno == EAGAIN || errno == EWOULDBLOCK {
        break
      } else {
        reachedEOF = true
        break
      }
    }

    let delivery = state.withLock { state -> (CheckedContinuation<Event, Never>, Event)? in
      if !received.isEmpty { state.buffer.append(received) }
      if reachedEOF {
        state.eof = true
        if !state.sourceSuspended, !state.closed {
          source.suspend()
          state.sourceSuspended = true
        }
      }
      guard let waiter = state.waiter, let event = Self.popEventLocked(&state) else { return nil }
      state.waiter = nil
      return (waiter, event)
    }
    if let (waiter, event) = delivery { waiter.resume(returning: event) }
  }

  private static func popEventLocked(_ state: inout State) -> Event? {
    if state.closed { return .eof }
    if state.updatePending {
      state.updatePending = false
      return .updateSignaled
    }
    guard !state.suspended else { return nil }
    if let newline = state.buffer.firstIndex(of: 0x0A) {
      var line = Data(state.buffer[..<newline])
      if line.last == 0x0D { line.removeLast() }
      state.buffer.removeSubrange(...newline)
      return .line(line)
    }
    if state.eof {
      if !state.buffer.isEmpty {
        var line = state.buffer
        if line.last == 0x0D { line.removeLast() }
        state.buffer.removeAll()
        return .line(line)
      }
      return .eof
    }
    return nil
  }
}

/// Runs an MCP server session with live self-update handoff across `execv`.
final class MCPServerRunner: @unchecked Sendable {
  typealias Handoff = @Sendable (_ executablePath: String, _ handoffFD: Int32) -> Bool

  private let version: String
  private let instructions: String
  private let guide: String
  private let executablePath: String?
  private let handoffFD: Int32?
  private let stdinFD: Int32
  private let stdoutFile: FileHandle
  private let execute: AgentMCPServer.Execute
  private let closeSession: @Sendable () async -> Void
  private let handoff: Handoff

  init(
    version: String,
    instructions: String,
    guide: String,
    executablePath: String?,
    handoffFD: Int32?,
    stdinFD: Int32,
    stdoutFile: FileHandle,
    execute: @escaping AgentMCPServer.Execute,
    closeSession: @escaping @Sendable () async -> Void,
    handoff: @escaping Handoff = MCPServerRunner.execSelf
  ) {
    self.version = version
    self.instructions = instructions
    self.guide = guide
    self.executablePath = executablePath
    self.handoffFD = handoffFD
    self.stdinFD = stdinFD
    self.stdoutFile = stdoutFile
    self.execute = execute
    self.closeSession = closeSession
    self.handoff = handoff
  }

  func run() async {
    let restored = handoffFD.flatMap(Self.readHandoffFile(fd:))
    let initialBytes = restored?.pendingStdinBytes ?? Data()
    let stdinStream = MCPStdinStream(fd: stdinFD, initialBytes: initialBytes)
    let writer = CLIWriter(stdoutFile) { stdinStream.close() }
    let server = AgentMCPServer(
      version: version,
      instructions: instructions,
      guide: guide,
      send: writer.send,
      execute: execute,
      handoff: restored.map {
        AgentMCPServer.HandoffState(
          agent: $0.agent, protocolVersion: $0.protocolVersion, initialized: $0.initialized)
      })

    if restored != nil {
      await server.notifyToolsListChanged()
    }

    let monitor = executablePath.map { path in
      BinaryUpdateMonitor(executablePath: path) { stdinStream.signalUpdate() }
    }
    monitor?.start()

    var failedIdentity: BinaryIdentity?
    var handedOff = false

    while true {
      let event = await stdinStream.nextEvent()
      switch event {
      case .eof:
        break
      case .updateSignaled:
        if let monitor, case .updated(let candidate) = monitor.check(),
          candidate != failedIdentity
        {
          if await performHandoff(
            prepending: nil, stdinStream: stdinStream, server: server, writer: writer,
            monitor: monitor)
          {
            handedOff = true
            break
          }
          failedIdentity = candidate
        }
        continue
      case .line(let line):
        if line.isEmpty { continue }
        if let monitor,
          let method = AgentMCPServer.method(in: line),
          method == "tools/list" || method == "tools/call",
          case .updated(let candidate) = monitor.check(),
          candidate != failedIdentity
        {
          if await performHandoff(
            prepending: line, stdinStream: stdinStream, server: server, writer: writer,
            monitor: monitor)
          {
            handedOff = true
            break
          }
          failedIdentity = candidate
          continue
        }
        await server.receive(line)
        continue
      }
      break
    }

    monitor?.stop()
    stdinStream.close()
    if !handedOff {
      await server.cancelCalls()
      await closeSession()
      await server.waitForCalls()
      await writer.drain()
    }
  }

  private func performHandoff(
    prepending line: Data?,
    stdinStream: MCPStdinStream,
    server: AgentMCPServer,
    writer: CLIWriter,
    monitor: BinaryUpdateMonitor
  ) async -> Bool {
    let pendingBytes = stdinStream.suspendAndSnapshot(prepending: line)
    await server.waitForCalls()
    await writer.drain()
    await closeSession()

    guard case .updated = monitor.check() else {
      stdinStream.resume(with: pendingBytes)
      return false
    }

    let serverState = await server.handoffState
    let state = MCPHandoffState(
      agent: serverState.agent,
      protocolVersion: serverState.protocolVersion,
      initialized: serverState.initialized,
      pendingStdinBytes: pendingBytes)
    guard let fd = Self.writeHandoffFile(state) else {
      stdinStream.resume(with: pendingBytes)
      return false
    }

    monitor.stop()
    stdinStream.restoreBlockingFlags()
    if handoff(monitor.executablePath, fd) {
      return true
    }

    Darwin.close(fd)
    monitor.start()
    stdinStream.resume(with: pendingBytes)
    return false
  }

  static func writeHandoffFile(_ state: MCPHandoffState) -> Int32? {
    guard let data = try? JSONEncoder().encode(state) else { return nil }
    let template = FileManager.default.temporaryDirectory
      .appending(path: "shaar-mcp-handoff-XXXXXX").path
    var bytes = Array(template.utf8CString)
    let fd = bytes.withUnsafeMutableBufferPointer { buffer -> Int32 in
      guard let base = buffer.baseAddress else { return -1 }
      return Darwin.mkstemp(base)
    }
    guard fd >= 0 else { return nil }
    let createdPath = bytes.withUnsafeBufferPointer { buffer in
      String(cString: buffer.baseAddress!)
    }
    _ = Darwin.unlink(createdPath)

    var written = 0
    let ok = data.withUnsafeBytes { raw -> Bool in
      guard let base = raw.baseAddress else { return data.isEmpty }
      while written < raw.count {
        let count = Darwin.write(fd, base.advanced(by: written), raw.count - written)
        if count < 0, errno == EINTR { continue }
        guard count > 0 else { return false }
        written += count
      }
      return true
    }
    guard ok, Darwin.lseek(fd, 0, SEEK_SET) == 0 else {
      Darwin.close(fd)
      return nil
    }
    let flags = Darwin.fcntl(fd, F_GETFD)
    guard flags >= 0, Darwin.fcntl(fd, F_SETFD, flags & ~FD_CLOEXEC) == 0 else {
      Darwin.close(fd)
      return nil
    }
    return fd
  }

  static func readHandoffFile(fd: Int32) -> MCPHandoffState? {
    defer { Darwin.close(fd) }
    _ = Darwin.lseek(fd, 0, SEEK_SET)
    var data = Data()
    var chunk = [UInt8](repeating: 0, count: 4096)
    while true {
      let count = Darwin.read(fd, &chunk, chunk.count)
      if count < 0, errno == EINTR { continue }
      guard count > 0 else { break }
      data.append(contentsOf: chunk[0..<count])
    }
    return try? JSONDecoder().decode(MCPHandoffState.self, from: data)
  }

  static func execSelf(executablePath: String, handoffFD: Int32) -> Bool {
    let arguments = ["shaar", "mcp", "--handoff-fd", String(handoffFD)]
    var cArgs: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
    cArgs.append(nil)
    defer {
      for ptr in cArgs where ptr != nil { free(ptr) }
    }
    _ = executablePath.withCString { path in
      cArgs.withUnsafeMutableBufferPointer { argv in
        Darwin.execv(path, argv.baseAddress)
      }
    }
    return false
  }
}
