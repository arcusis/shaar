// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation
import Security
import ShaarAgentProtocol
import Synchronization

/// State transferred from an older `shaar mcp` process to the newly installed binary across `execv`.
struct MCPHandoffState: Codable, Equatable, Sendable {
  static let currentFormatVersion = 1

  var formatVersion: Int
  var agent: String?
  var protocolVersion: String?
  var initialized: Bool
  var pendingStdinBytes: Data

  init(
    formatVersion: Int = Self.currentFormatVersion,
    agent: String? = nil,
    protocolVersion: String? = nil,
    initialized: Bool = false,
    pendingStdinBytes: Data = Data()
  ) {
    self.formatVersion = formatVersion
    self.agent = agent
    self.protocolVersion = protocolVersion
    self.initialized = initialized
    self.pendingStdinBytes = pendingStdinBytes
  }

  private enum CodingKeys: String, CodingKey {
    case formatVersion
    case agent
    case protocolVersion
    case initialized
    case pendingStdinBytes
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    formatVersion = try container.decodeIfPresent(Int.self, forKey: .formatVersion) ?? 1
    agent = try container.decodeIfPresent(String.self, forKey: .agent)
    protocolVersion = try container.decodeIfPresent(String.self, forKey: .protocolVersion)
    initialized = try container.decodeIfPresent(Bool.self, forKey: .initialized) ?? false
    pendingStdinBytes =
      try container.decodeIfPresent(Data.self, forKey: .pendingStdinBytes) ?? Data()
  }
}

/// Retry backoff state for a candidate binary identity that failed a handoff attempt.
struct HandoffBackoff: Equatable, Sendable {
  var identity: BinaryIdentity
  var failedAt: ContinuousClock.Instant
  var attempts: Int

  var retryDelay: Duration {
    switch attempts {
    case 1: .seconds(30)
    case 2: .seconds(120)
    default: .seconds(600)
    }
  }

  func canRetry(for candidate: BinaryIdentity, at now: ContinuousClock.Instant) -> Bool {
    guard candidate == identity else { return true }
    return now - failedAt >= retryDelay
  }

  static func recordFailure(
    previous: HandoffBackoff?,
    for candidate: BinaryIdentity,
    at now: ContinuousClock.Instant
  ) -> HandoffBackoff {
    if let previous, previous.identity == candidate {
      return HandoffBackoff(
        identity: candidate, failedAt: now, attempts: previous.attempts + 1)
    }
    return HandoffBackoff(identity: candidate, failedAt: now, attempts: 1)
  }
}

/// Code signature metadata captured from the running executable at startup.
struct CodeSignatureIdentity: Equatable, Sendable {
  let teamIdentifier: String?
  let signingIdentifier: String?
  let isAdHoc: Bool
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
  private let initialBundleIdentifier: String?
  private let initialSignature: CodeSignatureIdentity?
  private let queue = DispatchQueue(label: "com.arcusis.shaar.binary-watch")
  private let onChange: @Sendable () -> Void
  private let sources = Mutex<[DispatchSourceFileSystemObject]>([])

  init(executablePath: String, onChange: @escaping @Sendable () -> Void) {
    self.executablePath = executablePath
    self.initialIdentity = Self.statIdentity(at: executablePath)
    self.initialVersion = Self.readBundleVersion(forExecutableAt: executablePath)
    self.initialBundleIdentifier = Self.readBundleIdentifier(forExecutableAt: executablePath)
    self.initialSignature = Self.readCodeSignature(at: executablePath)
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

  /// Verifies that the candidate binary at `executablePath` matches the running binary's
  /// code signature identity and bundle identifier.
  func verifyCandidateSignature() -> Bool {
    Self.verifyCandidateSignature(
      at: executablePath,
      matching: initialSignature,
      expectedBundleIdentifier: initialBundleIdentifier)
  }

  static func readBundleIdentifier(forExecutableAt path: String) -> String? {
    guard let bundleRoot = appBundleRoot(forExecutableAt: path) else { return nil }
    let plistURL = bundleRoot.appending(path: "Contents/Info.plist")
    guard let data = try? Data(contentsOf: plistURL),
      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any]
    else { return nil }
    return plist["CFBundleIdentifier"] as? String
  }

  static func readCodeSignature(at path: String) -> CodeSignatureIdentity? {
    var staticCode: SecStaticCode?
    guard
      SecStaticCodeCreateWithPath(URL(filePath: path) as CFURL, [], &staticCode) == errSecSuccess,
      let staticCode
    else { return nil }
    var infoCF: CFDictionary?
    guard
      SecCodeCopySigningInformation(
        staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF) == errSecSuccess,
      let info = infoCF as? [String: Any]
    else { return nil }
    let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String
    let signingID = info[kSecCodeInfoIdentifier as String] as? String
    let flags = info[kSecCodeInfoFlags as String] as? UInt32 ?? 0
    let isAdHoc = (flags & SecCodeSignatureFlags.adhoc.rawValue) != 0
    if teamID == nil, signingID == nil, flags == 0 { return nil }
    return CodeSignatureIdentity(
      teamIdentifier: teamID, signingIdentifier: signingID, isAdHoc: isAdHoc)
  }

  private static let releasedBundleIdentifiers: Set<String> = [
    "com.arcusis.browser",
    "com.arcusis.browser.engine-preview",
    "com.arcusis.shaar",
    "com.arcusis.shaar.engine-preview",
  ]

  static func verifyCandidateSignature(
    at candidatePath: String,
    matching expected: CodeSignatureIdentity?,
    expectedBundleIdentifier: String?
  ) -> Bool {
    if let expectedBundleIdentifier {
      guard readBundleIdentifier(forExecutableAt: candidatePath) == expectedBundleIdentifier else {
        return false
      }
    }
    guard let expected else {
      if let expectedBundleIdentifier,
        releasedBundleIdentifiers.contains(expectedBundleIdentifier)
      {
        return false
      }
      return true
    }

    var candidateCode: SecStaticCode?
    guard
      SecStaticCodeCreateWithPath(
        URL(filePath: candidatePath) as CFURL, [], &candidateCode) == errSecSuccess,
      let candidateCode
    else { return false }

    if let teamID = expected.teamIdentifier, !teamID.isEmpty, !expected.isAdHoc {
      guard
        let requirement = makeTeamRequirement(teamID: teamID, signingID: expected.signingIdentifier)
      else { return false }
      return SecStaticCodeCheckValidity(
        candidateCode, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), requirement)
        == errSecSuccess
    }

    guard SecStaticCodeCheckValidity(candidateCode, [], nil) == errSecSuccess else {
      return false
    }
    if let expectedID = expected.signingIdentifier, !expectedID.isEmpty {
      guard readCodeSignature(at: candidatePath)?.signingIdentifier == expectedID else {
        return false
      }
    }
    return true
  }

  private static func makeTeamRequirement(teamID: String, signingID: String?) -> SecRequirement? {
    func escape(_ value: String) -> String {
      value.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"")
    }
    var expression =
      "anchor apple generic and certificate leaf[subject.OU] = \"\(escape(teamID))\""
    if let signingID, !signingID.isEmpty {
      expression += " and identifier \"\(escape(signingID))\""
    }
    var requirement: SecRequirement?
    guard SecRequirementCreateWithString(expression as CFString, [], &requirement) == errSecSuccess
    else { return nil }
    return requirement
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

/// Raw line reader over a file descriptor using `DispatchSourceRead`.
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
  private let queue = DispatchQueue(label: "com.arcusis.shaar.stdin")
  private let state: Mutex<State>
  private let source: DispatchSourceRead
  private let cancelled = DispatchSemaphore(value: 0)

  init(fd: Int32, initialBytes: Data = Data()) {
    self.fd = fd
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
        break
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
  typealias Probe =
    @Sendable (_ executablePath: String, _ expectedVersion: String?, _ timeout: Duration) async ->
    Bool
  typealias WriteHandoff = @Sendable (_ state: MCPHandoffState) -> Int32?
  typealias Clock = @Sendable () -> ContinuousClock.Instant

  private enum HandoffOutcome {
    case handedOff
    case timedOut
    case aborted
    case failed(BinaryIdentity)
  }

  private struct ProbeState {
    var result: Bool?
    var exited = false
    var continuation: CheckedContinuation<Bool, Never>?
  }

  private let version: String
  private let instructions: String
  private let guide: String
  private let executablePath: String?
  private let handoffFD: Int32?
  private let stdinFD: Int32
  private let stdoutFile: FileHandle
  private let execute: AgentMCPServer.Execute
  private let closeSession: @Sendable () async -> Void
  private let drainTimeout: Duration
  private let probeTimeout: Duration
  private let now: Clock
  private let probe: Probe
  private let writeHandoff: WriteHandoff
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
    drainTimeout: Duration = .seconds(10),
    probeTimeout: Duration = .seconds(5),
    now: @escaping Clock = { ContinuousClock.now },
    probe: @escaping Probe = MCPServerRunner.probeCandidate,
    writeHandoff: @escaping WriteHandoff = MCPServerRunner.writeHandoffFile,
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
    self.drainTimeout = drainTimeout
    self.probeTimeout = probeTimeout
    self.now = now
    self.probe = probe
    self.writeHandoff = writeHandoff
    self.handoff = handoff
  }

  private enum HandoffReadResult {
    case restored(MCPHandoffState)
    case unreadable(heldRequestIDs: [JSONValue])
  }

  func run() async {
    let handoffResult = handoffFD.map(Self.readHandoff(fd:))
    let restored: MCPHandoffState?
    switch handoffResult {
    case .restored(let state):
      restored = state
    case .unreadable(let heldRequestIDs):
      let writer = CLIWriter(stdoutFile)
      let server = AgentMCPServer(
        version: version, instructions: instructions, guide: guide,
        send: writer.send, execute: execute)
      let message = "Session handoff state could not be restored; please retry."
      if heldRequestIDs.isEmpty {
        await server.reportInternalError(id: nil, message: message)
      } else {
        for requestID in heldRequestIDs {
          await server.reportInternalError(id: requestID, message: message)
        }
      }
      await writer.drain()
      return
    case nil:
      restored = nil
    }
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

    if restored?.initialized == true {
      await server.notifyToolsListChanged()
    }

    let monitor = executablePath.map { path in
      BinaryUpdateMonitor(executablePath: path) { stdinStream.signalUpdate() }
    }
    monitor?.start()

    let deferredUpdate = Mutex(false)
    await server.setOnIdle {
      if deferredUpdate.withLock({ $0 }) {
        stdinStream.signalUpdate()
      }
    }

    var backoff: HandoffBackoff?
    var waitingForIdle = false
    var handedOff = false

    loop: while true {
      let event = await stdinStream.nextEvent()
      switch event {
      case .eof:
        break loop
      case .updateSignaled:
        if waitingForIdle {
          if await server.hasActiveCalls { continue loop }
          waitingForIdle = false
          deferredUpdate.withLock { $0 = false }
        }
        if let monitor, case .updated(let candidate) = monitor.check(),
          backoff?.canRetry(for: candidate, at: now()) ?? true
        {
          switch await attemptHandoff(
            candidate: candidate, prepending: nil, stdinStream: stdinStream, server: server,
            writer: writer, monitor: monitor)
          {
          case .handedOff:
            handedOff = true
            break loop
          case .timedOut:
            waitingForIdle = true
            deferredUpdate.withLock { $0 = true }
            if await !server.hasActiveCalls { stdinStream.signalUpdate() }
          case .aborted:
            break
          case .failed(let failed):
            backoff = HandoffBackoff.recordFailure(previous: backoff, for: failed, at: now())
          }
        }
      case .line(let line):
        if line.isEmpty { continue loop }
        if waitingForIdle {
          if await server.hasActiveCalls {
            await server.receive(line)
            continue loop
          }
          waitingForIdle = false
          deferredUpdate.withLock { $0 = false }
        }
        if let monitor,
          let method = AgentMCPServer.method(in: line),
          method == "tools/list" || method == "tools/call",
          case .updated(let candidate) = monitor.check(),
          backoff?.canRetry(for: candidate, at: now()) ?? true
        {
          switch await attemptHandoff(
            candidate: candidate, prepending: line, stdinStream: stdinStream, server: server,
            writer: writer, monitor: monitor)
          {
          case .handedOff:
            handedOff = true
            break loop
          case .timedOut:
            waitingForIdle = true
            deferredUpdate.withLock { $0 = true }
            if await !server.hasActiveCalls { stdinStream.signalUpdate() }
            continue loop
          case .aborted:
            continue loop
          case .failed(let failed):
            backoff = HandoffBackoff.recordFailure(previous: backoff, for: failed, at: now())
            continue loop
          }
        }
        await server.receive(line)
      }
    }

    await server.setOnIdle(nil)
    monitor?.stop()
    stdinStream.close()
    if !handedOff {
      await server.cancelCalls()
      await closeSession()
      await server.waitForCalls()
      await writer.drain()
    }
  }

  /// Pre-flight probes `candidate` before suspending stdin, then drains and hands off if valid.
  /// Always leaves `line` re-queued on `stdinStream` whenever a non-`.handedOff` outcome occurs
  /// and `line` was provided, so the caller can simply `continue` the event loop.
  private func attemptHandoff(
    candidate: BinaryIdentity,
    prepending line: Data?,
    stdinStream: MCPStdinStream,
    server: AgentMCPServer,
    writer: CLIWriter,
    monitor: BinaryUpdateMonitor
  ) async -> HandoffOutcome {
    let expectedVersion = BinaryUpdateMonitor.readBundleVersion(
      forExecutableAt: monitor.executablePath)?.shortVersion
    guard monitor.verifyCandidateSignature(),
      await probe(monitor.executablePath, expectedVersion, probeTimeout)
    else {
      if let line {
        var requeued = line
        requeued.append(0x0A)
        stdinStream.resume(with: requeued)
      }
      return .failed(candidate)
    }
    return await performHandoff(
      candidate: candidate, prepending: line, stdinStream: stdinStream, server: server,
      writer: writer, monitor: monitor)
  }

  private func performHandoff(
    candidate: BinaryIdentity,
    prepending line: Data?,
    stdinStream: MCPStdinStream,
    server: AgentMCPServer,
    writer: CLIWriter,
    monitor: BinaryUpdateMonitor
  ) async -> HandoffOutcome {
    let pendingBytes = stdinStream.suspendAndSnapshot(prepending: line)
    let drained = await server.waitForCalls(timeout: drainTimeout)
    guard drained else {
      stdinStream.resume(with: pendingBytes)
      return .timedOut
    }
    await writer.drain()
    await closeSession()

    guard case .updated(let finalCandidate) = monitor.check() else {
      stdinStream.resume(with: pendingBytes)
      return .aborted
    }
    if finalCandidate != candidate {
      let expectedVersion = BinaryUpdateMonitor.readBundleVersion(
        forExecutableAt: monitor.executablePath)?.shortVersion
      guard monitor.verifyCandidateSignature(),
        await probe(monitor.executablePath, expectedVersion, probeTimeout)
      else {
        stdinStream.resume(with: pendingBytes)
        return .failed(finalCandidate)
      }
    }

    let serverState = await server.handoffState
    let state = MCPHandoffState(
      agent: serverState.agent,
      protocolVersion: serverState.protocolVersion,
      initialized: serverState.initialized,
      pendingStdinBytes: pendingBytes)
    guard let fd = writeHandoff(state) else {
      stdinStream.resume(with: pendingBytes)
      return .failed(finalCandidate)
    }

    monitor.stop()
    if handoff(monitor.executablePath, fd) {
      return .handedOff
    }

    Darwin.close(fd)
    monitor.start()
    stdinStream.resume(with: pendingBytes)
    return .failed(finalCandidate)
  }

  /// Spawns the candidate executable with `"version"` and verifies it exits `0` with stdout
  /// matching `expectedVersion` (from `Contents/Info.plist`) within `timeout`.
  static func probeCandidate(
    executablePath: String,
    expectedVersion: String?,
    timeout: Duration = .seconds(5)
  ) async -> Bool {
    let process = Process()
    process.executableURL = URL(filePath: executablePath)
    process.arguments = ["version"]
    process.standardInput = FileHandle.nullDevice
    let stdoutPipe = Pipe()
    Self.setCloseOnExec(stdoutPipe.fileHandleForReading.fileDescriptor)
    Self.setCloseOnExec(stdoutPipe.fileHandleForWriting.fileDescriptor)
    process.standardOutput = stdoutPipe
    process.standardError = FileHandle.nullDevice

    let state = Mutex(ProbeState())
    process.terminationHandler = { proc in
      let ok = proc.terminationReason == .exit && proc.terminationStatus == 0
      let cont = state.withLock { s -> CheckedContinuation<Bool, Never>? in
        s.exited = true
        guard s.result == nil else { return nil }
        s.result = ok
        let c = s.continuation
        s.continuation = nil
        return c
      }
      cont?.resume(returning: ok)
    }

    do {
      try process.run()
    } catch {
      return false
    }

    let pid = process.processIdentifier
    try? stdoutPipe.fileHandleForWriting.close()
    let readFD = Darwin.fcntl(stdoutPipe.fileHandleForReading.fileDescriptor, F_DUPFD_CLOEXEC, 0)
    try? stdoutPipe.fileHandleForReading.close()
    guard readFD >= 0 else {
      _ = Darwin.kill(pid, SIGKILL)
      return false
    }

    let deadline = ContinuousClock.now + timeout
    let readerTask = Task<Data, Never> {
      await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
          defer { Darwin.close(readFD) }
          var collected = Data()
          var chunk = [UInt8](repeating: 0, count: 1024)
          while collected.count < 4096 {
            let remaining = deadline - ContinuousClock.now
            let remainingMs = Int32(
              max(
                0,
                min(
                  Int64(Int32.max),
                  remaining.components.seconds * 1000
                    + remaining.components.attoseconds / 1_000_000_000_000_000)))
            if remainingMs <= 0 { break }
            var pfd = pollfd(fd: readFD, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pfd, 1, remainingMs)
            if ready < 0, errno == EINTR { continue }
            guard ready > 0 else { break }
            let count = Darwin.read(readFD, &chunk, min(chunk.count, 4096 - collected.count))
            if count > 0 {
              collected.append(contentsOf: chunk[0..<count])
            } else if count < 0, errno == EINTR {
              continue
            } else {
              break
            }
          }
          continuation.resume(returning: collected)
        }
      }
    }

    let timeoutTask = Task {
      try? await Task.sleep(for: timeout)
      let shouldKill = state.withLock { s -> Bool in
        guard s.result == nil else { return false }
        s.result = false
        return true
      }
      if shouldKill {
        if !state.withLock({ $0.exited }) {
          _ = Darwin.kill(pid, SIGTERM)
          try? await Task.sleep(for: .milliseconds(100))
          if !state.withLock({ $0.exited }) {
            _ = Darwin.kill(pid, SIGKILL)
          }
        }
        let cont = state.withLock { s -> CheckedContinuation<Bool, Never>? in
          let c = s.continuation
          s.continuation = nil
          return c
        }
        cont?.resume(returning: false)
      }
    }

    let exitedOK = await withCheckedContinuation { continuation in
      let immediate = state.withLock { s -> Bool? in
        if let result = s.result { return result }
        s.continuation = continuation
        return nil
      }
      if let immediate { continuation.resume(returning: immediate) }
    }
    timeoutTask.cancel()

    guard exitedOK else { return false }

    let rawOutput = await readerTask.value
    let actual = String(decoding: rawOutput, as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if let expectedVersion {
      return actual == expectedVersion
    }
    return !actual.isEmpty
  }

  private static func setCloseOnExec(_ fd: Int32) {
    let flags = Darwin.fcntl(fd, F_GETFD)
    if flags >= 0 {
      _ = Darwin.fcntl(fd, F_SETFD, flags | FD_CLOEXEC)
    }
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
    if case .restored(let state) = readHandoff(fd: fd) {
      return state
    }
    return nil
  }

  private static func readHandoff(fd: Int32) -> HandoffReadResult {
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
    guard let state = try? JSONDecoder().decode(MCPHandoffState.self, from: data) else {
      return .unreadable(heldRequestIDs: extractHeldRequestIDs(fromRawHandoff: data))
    }
    guard state.formatVersion >= 1, state.formatVersion <= MCPHandoffState.currentFormatVersion
    else {
      return .unreadable(
        heldRequestIDs: extractRequestIDs(fromPendingStdin: state.pendingStdinBytes))
    }
    return .restored(state)
  }

  private static func extractHeldRequestIDs(fromRawHandoff data: Data) -> [JSONValue] {
    guard let json = try? JSONDecoder().decode(JSONValue.self, from: data),
      let base64 = json["pendingStdinBytes"]?.stringValue,
      let pending = Data(base64Encoded: base64)
    else { return [] }
    return extractRequestIDs(fromPendingStdin: pending)
  }

  private static func extractRequestIDs(fromPendingStdin pending: Data) -> [JSONValue] {
    var ids: [JSONValue] = []
    for rawLine in pending.split(separator: 0x0A) {
      var line = Data(rawLine)
      if line.last == 0x0D { line.removeLast() }
      guard !line.isEmpty,
        let message = try? JSONDecoder().decode(JSONValue.self, from: line),
        let id = message["id"],
        id != .null
      else { continue }
      ids.append(id)
    }
    return ids
  }

  static func execSelf(executablePath: String, handoffFD: Int32) -> Bool {
    let arguments = ["shaar", "mcp", "--handoff-fd", String(handoffFD)]
    var cArgs: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
    cArgs.append(nil)
    defer {
      for ptr in cArgs where ptr != nil { free(ptr) }
    }
    var empty = sigset_t()
    sigemptyset(&empty)
    var saved = sigset_t()
    let masked = pthread_sigmask(SIG_SETMASK, &empty, &saved) == 0
    _ = executablePath.withCString { path in
      cArgs.withUnsafeMutableBufferPointer { argv in
        Darwin.execv(path, argv.baseAddress)
      }
    }
    if masked {
      _ = pthread_sigmask(SIG_SETMASK, &saved, nil)
    }
    return false
  }
}
