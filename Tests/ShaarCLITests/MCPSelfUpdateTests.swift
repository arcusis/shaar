// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation
import ShaarAgentProtocol
import Synchronization
import Testing

@testable import ShaarCLI

@Suite struct MCPSelfUpdateTests {
  /// Creates a temporary `.app` bundle with `Contents/Info.plist` and an executable `shaar` file.
  private static func makeAppBundle(
    root: URL, shortVersion: String, buildVersion: String, binarySource: URL? = nil,
    scriptContents: String? = nil
  ) throws -> URL {
    let macOS = root.appending(path: "Contents/MacOS", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
    let plist: [String: Any] = [
      "CFBundleIdentifier": "com.arcusis.shaar.test",
      "CFBundleShortVersionString": shortVersion,
      "CFBundleVersion": buildVersion,
    ]
    let plistData = try PropertyListSerialization.data(
      fromPropertyList: plist, format: .xml, options: 0)
    try plistData.write(to: root.appending(path: "Contents/Info.plist"))
    let executable = macOS.appending(path: "shaar")
    if let binarySource {
      try FileManager.default.copyItem(at: binarySource, to: executable)
    } else if let scriptContents {
      try Data(scriptContents.utf8).write(to: executable)
      chmod(executable.path, 0o755)
    } else {
      try Data("#!/bin/sh\necho \(shortVersion)\n".utf8).write(to: executable)
      chmod(executable.path, 0o755)
    }
    return executable
  }

  /// Atomically replaces `appRoot` with a newly staged bundle (mirroring Sparkle's swap).
  private static func swapAppBundle(
    at appRoot: URL, shortVersion: String, buildVersion: String, binarySource: URL? = nil,
    scriptContents: String? = nil
  ) throws {
    let parent = appRoot.deletingLastPathComponent()
    let staged = parent.appending(path: "Staged-\(UUID().uuidString).app")
    let backup = parent.appending(path: "Backup-\(UUID().uuidString).app")
    _ = try makeAppBundle(
      root: staged, shortVersion: shortVersion, buildVersion: buildVersion,
      binarySource: binarySource, scriptContents: scriptContents)
    try FileManager.default.moveItem(at: appRoot, to: backup)
    try FileManager.default.moveItem(at: staged, to: appRoot)
    try? FileManager.default.removeItem(at: backup)
  }

  /// An OS pipe whose ends are closed at most once.
  private final class TestPipe: Sendable {
    let readFD: Int32
    let writeFD: Int32
    private let closed = Mutex<(Bool, Bool)>((false, false))

    init() throws {
      var fds: [Int32] = [-1, -1]
      guard Darwin.pipe(&fds) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
      }
      for fd in fds {
        let flags = Darwin.fcntl(fd, F_GETFD)
        if flags >= 0 { _ = Darwin.fcntl(fd, F_SETFD, flags | FD_CLOEXEC) }
      }
      readFD = fds[0]
      writeFD = fds[1]
    }

    func closeWrite() {
      let shouldClose = closed.withLock { state -> Bool in
        guard !state.1 else { return false }
        state.1 = true
        return true
      }
      if shouldClose { Darwin.close(writeFD) }
    }

    func closeAll() {
      let (closeR, closeW) = closed.withLock { state -> (Bool, Bool) in
        let result = (!state.0, !state.1)
        state = (true, true)
        return result
      }
      if closeR { Darwin.close(readFD) }
      if closeW { Darwin.close(writeFD) }
    }

    deinit { closeAll() }
  }

  /// Writes all UTF-8 bytes to a file descriptor.
  private static func writeAll(_ text: String, to fd: Int32) {
    let data = Data(text.utf8)
    data.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return }
      var offset = 0
      while offset < raw.count {
        let count = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
        if count < 0, errno == EINTR { continue }
        guard count > 0 else { return }
        offset += count
      }
    }
  }

  /// Reads one newline-delimited JSON object from `fd` with a timeout.
  private static func readJSONLine(
    from fd: Int32, buffer: inout Data, timeout: Duration = .seconds(5)
  ) async -> JSONValue? {
    let deadline = ContinuousClock.now + timeout
    let flags = Darwin.fcntl(fd, F_GETFL)
    if flags >= 0 { _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
    var chunk = [UInt8](repeating: 0, count: 4096)
    while ContinuousClock.now < deadline {
      if let newline = buffer.firstIndex(of: 0x0A) {
        let line = Data(buffer[..<newline])
        buffer.removeSubrange(...newline)
        return try? JSONDecoder().decode(JSONValue.self, from: line)
      }
      let count = Darwin.read(fd, &chunk, chunk.count)
      if count > 0 {
        buffer.append(contentsOf: chunk[0..<count])
        continue
      }
      if count == 0 {
        if !buffer.isEmpty {
          let line = buffer
          buffer.removeAll()
          return try? JSONDecoder().decode(JSONValue.self, from: line)
        }
        return nil
      }
      if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
        try? await Task.sleep(for: .milliseconds(5))
        continue
      }
      return nil
    }
    return nil
  }

  /// Locates the built `shaar` executable alongside the `ShaarCLITests.xctest` bundle.
  private static func builtShaarExecutable() -> URL? {
    let testBundle = Bundle(for: TestPipe.self)
    let candidates =
      [testBundle.bundleURL.deletingLastPathComponent().appending(path: "shaar")]
      + Bundle.allBundles.map { $0.bundleURL.deletingLastPathComponent().appending(path: "shaar") }
    return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
  }

  @Test func handoffFileRoundTripsWithoutLeavingFilesOnDisk() throws {
    let original = MCPHandoffState(
      agent: "Claude Code",
      protocolVersion: "2025-11-25",
      initialized: true,
      pendingStdinBytes: Data(#"{"id":9,"meth"#.utf8))
    let fd = try #require(MCPServerRunner.writeHandoffFile(original))
    let flags = Darwin.fcntl(fd, F_GETFD)
    #expect((flags & FD_CLOEXEC) == 0)
    let restored = MCPServerRunner.readHandoffFile(fd: fd)
    #expect(restored == original)
  }

  @Test func swapsBinaryUnderOpenSessionAndNotifiesToolsListChanged() async throws {
    let workDir = FileManager.default.temporaryDirectory
      .appending(path: "shaar-4591-swap-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: workDir) }
    let appRoot = workDir.appending(path: "Shaar.app")
    let executable = try Self.makeAppBundle(
      root: appRoot, shortVersion: "0.3.7", buildVersion: "1")

    let stdinPipe = try TestPipe()
    let stdoutPipe = try TestPipe()
    defer {
      stdinPipe.closeAll()
      stdoutPipe.closeAll()
    }
    let stdinRead = stdinPipe.readFD
    let stdinWrite = stdinPipe.writeFD
    let stdoutRead = stdoutPipe.readFD
    let stdoutWrite = stdoutPipe.writeFD
    let stdoutHandle = FileHandle(fileDescriptor: stdoutWrite, closeOnDealloc: false)
    let handoffBox = Mutex<Int32?>(nil)

    let runnerV1 = MCPServerRunner(
      version: "0.3.7", instructions: "Short", guide: "Guide",
      executablePath: executable.path, handoffFD: nil,
      stdinFD: stdinRead, stdoutFile: stdoutHandle,
      execute: { AgentResponse(["version": "0.3.7", "agent": .string($0.agent ?? "")]) },
      closeSession: {},
      handoff: { _, fd in
        handoffBox.withLock { $0 = fd }
        return true
      })
    let v1Task = Task { await runnerV1.run() }

    var outBuf = Data()
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"Codex"}}}"#
        + "\n",
      to: stdinWrite)
    let initReply = try #require(await Self.readJSONLine(from: stdoutRead, buffer: &outBuf))
    #expect(initReply["result"]?["serverInfo"]?["version"] == "0.3.7")
    #expect(initReply["result"]?["capabilities"] == ["tools": ["listChanged": true]])
    // Verify MCPStdinStream leaves stdin blocking flags untouched (no O_NONBLOCK).
    #expect((Darwin.fcntl(stdinRead, F_GETFL) & O_NONBLOCK) == 0)

    // Swap bundle on disk to 0.3.8 (build 2).
    try Self.swapAppBundle(at: appRoot, shortVersion: "0.3.8", buildVersion: "2")

    // Send next call; v1 hands off to v2 without executing it in v1.
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"shaar_status"}}"# + "\n",
      to: stdinWrite)
    await v1Task.value
    let handoffFD = try #require(handoffBox.withLock { $0 })

    // Boot v2 with the handoff FD on the exact same stdin/stdout pipes.
    let runnerV2 = MCPServerRunner(
      version: "0.3.8", instructions: "Short", guide: "Guide",
      executablePath: executable.path, handoffFD: handoffFD,
      stdinFD: stdinRead, stdoutFile: stdoutHandle,
      execute: { AgentResponse(["version": "0.3.8", "agent": .string($0.agent ?? "")]) },
      closeSession: {})
    let v2Task = Task { await runnerV2.run() }

    let notification = try #require(await Self.readJSONLine(from: stdoutRead, buffer: &outBuf))
    #expect(notification == ["jsonrpc": "2.0", "method": "notifications/tools/list_changed"])

    let callReply = try #require(await Self.readJSONLine(from: stdoutRead, buffer: &outBuf))
    #expect(callReply["id"] == 2)
    let text = callReply["result"]?["content"]?[0]?["text"]?.stringValue ?? ""
    #expect(text.contains("version: 0.3.8"))
    #expect(text.contains("agent: Codex"))

    Self.writeAll(#"{"jsonrpc":"2.0","id":3,"method":"tools/list"}"# + "\n", to: stdinWrite)
    let listReply = try #require(await Self.readJSONLine(from: stdoutRead, buffer: &outBuf))
    #expect(listReply["id"] == 3)
    #expect((listReply["result"]?["tools"]?.arrayValue?.count ?? 0) > 10)

    stdinPipe.closeWrite()
    await v2Task.value
  }

  @Test func preservesHalfSentLineAcrossBinarySwap() async throws {
    let workDir = FileManager.default.temporaryDirectory
      .appending(path: "shaar-4591-half-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: workDir) }
    let appRoot = workDir.appending(path: "Shaar.app")
    let executable = try Self.makeAppBundle(
      root: appRoot, shortVersion: "0.3.7", buildVersion: "1")

    let stdinPipe = try TestPipe()
    let stdoutPipe = try TestPipe()
    defer {
      stdinPipe.closeAll()
      stdoutPipe.closeAll()
    }
    let stdinRead = stdinPipe.readFD
    let stdinWrite = stdinPipe.writeFD
    let stdoutRead = stdoutPipe.readFD
    let stdoutWrite = stdoutPipe.writeFD
    let stdoutHandle = FileHandle(fileDescriptor: stdoutWrite, closeOnDealloc: false)
    let handoffBox = Mutex<Int32?>(nil)

    let runnerV1 = MCPServerRunner(
      version: "0.3.7", instructions: "Short", guide: "Guide",
      executablePath: executable.path, handoffFD: nil,
      stdinFD: stdinRead, stdoutFile: stdoutHandle,
      execute: { _ in AgentResponse("v1") },
      closeSession: {},
      handoff: { _, fd in
        handoffBox.withLock { $0 = fd }
        return true
      })
    let v1Task = Task { await runnerV1.run() }

    var outBuf = Data()
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"Antigravity"}}}"#
        + "\n",
      to: stdinWrite)
    _ = try #require(await Self.readJSONLine(from: stdoutRead, buffer: &outBuf))

    // Write ONLY the first half of line 2 (no newline yet).
    Self.writeAll(#"{"jsonrpc":"2.0","id":2,"meth"#, to: stdinWrite)
    // Give DispatchSourceRead a moment to pull the partial bytes into v1's buffer.
    try await Task.sleep(for: .milliseconds(40))

    // Swap binary while v1 holds the partial line; EVFILT_VNODE triggers handoff.
    try Self.swapAppBundle(at: appRoot, shortVersion: "0.3.8", buildVersion: "2")
    await v1Task.value
    let handoffFD = try #require(handoffBox.withLock { $0 })

    // Boot v2 on the same pipes.
    let runnerV2 = MCPServerRunner(
      version: "0.3.8", instructions: "Short", guide: "Guide",
      executablePath: executable.path, handoffFD: handoffFD,
      stdinFD: stdinRead, stdoutFile: stdoutHandle,
      execute: { AgentResponse(["from": "v2", "agent": .string($0.agent ?? "")]) },
      closeSession: {})
    let v2Task = Task { await runnerV2.run() }

    let notification = try #require(await Self.readJSONLine(from: stdoutRead, buffer: &outBuf))
    #expect(notification["method"] == "notifications/tools/list_changed")

    // Now write the SECOND half of line 2.
    Self.writeAll(#"od":"tools/call","params":{"name":"shaar_status"}}"# + "\n", to: stdinWrite)

    let reply = try #require(await Self.readJSONLine(from: stdoutRead, buffer: &outBuf))
    #expect(reply["id"] == 2)
    let text = reply["result"]?["content"]?[0]?["text"]?.stringValue ?? ""
    #expect(text.contains("from: v2"))
    #expect(text.contains("agent: Antigravity"))

    stdinPipe.closeWrite()
    await v2Task.value
  }

  @Test func drainsTwoRunningCallsBeforeHandoffWithoutReplay() async throws {
    let workDir = FileManager.default.temporaryDirectory
      .appending(path: "shaar-4591-drain-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: workDir) }
    let appRoot = workDir.appending(path: "Shaar.app")
    let executable = try Self.makeAppBundle(
      root: appRoot, shortVersion: "0.3.7", buildVersion: "1")

    let stdinPipe = try TestPipe()
    let stdoutPipe = try TestPipe()
    defer {
      stdinPipe.closeAll()
      stdoutPipe.closeAll()
    }
    let stdinRead = stdinPipe.readFD
    let stdinWrite = stdinPipe.writeFD
    let stdoutRead = stdoutPipe.readFD
    let stdoutWrite = stdoutPipe.writeFD
    let stdoutHandle = FileHandle(fileDescriptor: stdoutWrite, closeOnDealloc: false)

    let started = Mutex<[String]>([])
    let releaseCalls = Mutex(false)
    let v1Executed = Mutex<[String]>([])
    let v2Executed = Mutex<[String]>([])
    let handoffHappened = Mutex<Int32?>(nil)

    let runnerV1 = MCPServerRunner(
      version: "0.3.7", instructions: "Short", guide: "Guide",
      executablePath: executable.path, handoffFD: nil,
      stdinFD: stdinRead, stdoutFile: stdoutHandle,
      execute: { request in
        let tab = request.text("tab") ?? "none"
        started.withLock { $0.append(tab) }
        while !releaseCalls.withLock({ $0 }) {
          try? await Task.sleep(for: .milliseconds(5))
        }
        v1Executed.withLock { $0.append(tab) }
        if tab == "tab-b" {
          // Simulate Shaar.app closing mid-update on one in-flight call: clear notRunning error.
          return AgentResponse(AgentError(.notRunning, "Shaar closed the connection."))
        }
        return AgentResponse(["tab": .string(tab), "version": "0.3.7"])
      },
      closeSession: {},
      handoff: { _, fd in
        handoffHappened.withLock { $0 = fd }
        return true
      })
    let v1Task = Task { await runnerV1.run() }

    var outBuf = Data()
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"Codex"}}}"#
        + "\n",
      to: stdinWrite)
    _ = try #require(await Self.readJSONLine(from: stdoutRead, buffer: &outBuf))

    // Start TWO concurrent running calls on different tabs.
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"shaar_back","arguments":{"tab":"tab-a"}}}"#
        + "\n",
      to: stdinWrite)
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"shaar_back","arguments":{"tab":"tab-b"}}}"#
        + "\n",
      to: stdinWrite)

    let waitDeadline = ContinuousClock.now + .seconds(3)
    while started.withLock({ $0.count }) < 2, ContinuousClock.now < waitDeadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(Set(started.withLock { $0 }) == ["tab-a", "tab-b"])

    // Swap binary AND send Call 3 while BOTH Call 1 and Call 2 are still running.
    try Self.swapAppBundle(at: appRoot, shortVersion: "0.3.8", buildVersion: "2")
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"shaar_back","arguments":{"tab":"tab-c"}}}"#
        + "\n",
      to: stdinWrite)

    // Handoff MUST wait until both running calls finish.
    try await Task.sleep(for: .milliseconds(60))
    #expect(handoffHappened.withLock { $0 } == nil)

    // Release both in-flight calls.
    releaseCalls.withLock { $0 = true }
    await v1Task.value
    let handoffFD = try #require(handoffHappened.withLock { $0 })

    // Verify both Call 1 and Call 2 replied cleanly from v1 before handoff.
    let replyA = try #require(await Self.readJSONLine(from: stdoutRead, buffer: &outBuf))
    let replyB = try #require(await Self.readJSONLine(from: stdoutRead, buffer: &outBuf))
    let pairs: [(Int64, JSONValue)] = [replyA, replyB].compactMap { msg in
      guard let id = msg["id"]?.intValue else { return nil }
      return (id, msg)
    }
    let byID = Dictionary(uniqueKeysWithValues: pairs)
    #expect(byID[1]?["result"]?["isError"] == nil)
    #expect(byID[1]?["result"]?["content"]?[0]?["text"]?.stringValue?.contains("tab-a") == true)
    #expect(byID[2]?["result"]?["isError"] == true)
    let errorText = byID[2]?["result"]?["content"]?[0]?["text"]?.stringValue
    #expect(errorText?.contains("notRunning") == true)
    #expect(Set(v1Executed.withLock { $0 }) == ["tab-a", "tab-b"])

    // Boot v2: emits list_changed and answers Call 3 (and NEVER replays Call 1 or Call 2).
    let runnerV2 = MCPServerRunner(
      version: "0.3.8", instructions: "Short", guide: "Guide",
      executablePath: executable.path, handoffFD: handoffFD,
      stdinFD: stdinRead, stdoutFile: stdoutHandle,
      execute: { request in
        let tab = request.text("tab") ?? "none"
        v2Executed.withLock { $0.append(tab) }
        return AgentResponse(["tab": .string(tab), "version": "0.3.8"])
      },
      closeSession: {})
    let v2Task = Task { await runnerV2.run() }

    let notification = try #require(await Self.readJSONLine(from: stdoutRead, buffer: &outBuf))
    #expect(notification["method"] == "notifications/tools/list_changed")
    let reply3 = try #require(await Self.readJSONLine(from: stdoutRead, buffer: &outBuf))
    #expect(reply3["id"] == 3)
    let reply3Text = reply3["result"]?["content"]?[0]?["text"]?.stringValue
    #expect(reply3Text?.contains("version: 0.3.8") == true)
    #expect(v2Executed.withLock { $0 } == ["tab-c"])

    stdinPipe.closeWrite()
    await v2Task.value
  }

  @Test func ignoresMissingAndDowngradedBinaryAndRecoversFromExecFailure() async throws {
    let workDir = FileManager.default.temporaryDirectory
      .appending(path: "shaar-4591-edge-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: workDir) }
    let appRoot = workDir.appending(path: "Shaar.app")
    let executable = try Self.makeAppBundle(
      root: appRoot, shortVersion: "0.3.8", buildVersion: "46")

    // Unit-check BinaryUpdateMonitor directly for missing & downgraded states.
    let monitor = BinaryUpdateMonitor(executablePath: executable.path) {}
    #expect(monitor.check() == .unchanged)

    // 1. Downgrade to 0.3.7 (build 45) -> must refuse swap.
    try Self.swapAppBundle(at: appRoot, shortVersion: "0.3.7", buildVersion: "45")
    #expect(monitor.check() == .downgraded)

    // 2. Delete binary -> ENOENT / missing -> must refuse swap.
    try FileManager.default.removeItem(at: appRoot)
    #expect(monitor.check() == .missing)

    // 3. Open session stays alive through missing binary, downgraded binary, and failed execv.
    let appRoot2 = workDir.appending(path: "Shaar2.app")
    let exec2 = try Self.makeAppBundle(
      root: appRoot2, shortVersion: "0.3.8", buildVersion: "46")
    let stdinPipe = try TestPipe()
    let stdoutPipe = try TestPipe()
    defer {
      stdinPipe.closeAll()
      stdoutPipe.closeAll()
    }
    let stdinRead = stdinPipe.readFD
    let stdinWrite = stdinPipe.writeFD
    let stdoutRead = stdoutPipe.readFD
    let stdoutWrite = stdoutPipe.writeFD
    let stdoutHandle = FileHandle(fileDescriptor: stdoutWrite, closeOnDealloc: false)
    let handoffAttempts = Mutex(0)

    let runner = MCPServerRunner(
      version: "0.3.8", instructions: "Short", guide: "Guide",
      executablePath: exec2.path, handoffFD: nil,
      stdinFD: stdinRead, stdoutFile: stdoutHandle,
      execute: { _ in AgentResponse("still-serving-0.3.8") },
      closeSession: {},
      handoff: { _, _ in
        handoffAttempts.withLock { $0 += 1 }
        return false  // Simulate transient execv failure.
      })
    let task = Task { await runner.run() }

    var outBuf = Data()
    // Synchronize so BinaryUpdateMonitor captures 0.3.8 before we swap the bundle on disk.
    Self.writeAll(#"{"jsonrpc":"2.0","id":0,"method":"ping"}"# + "\n", to: stdinWrite)
    _ = try #require(await Self.readJSONLine(from: stdoutRead, buffer: &outBuf))

    // Downgrade on disk: should NOT attempt handoff, should keep serving.
    try Self.swapAppBundle(at: appRoot2, shortVersion: "0.3.7", buildVersion: "45")
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"shaar_status"}}"# + "\n",
      to: stdinWrite)
    let downgradeReply = try #require(await Self.readJSONLine(from: stdoutRead, buffer: &outBuf))
    #expect(downgradeReply["id"] == 1)
    #expect(downgradeReply["result"]?["content"]?[0]?["text"] == "still-serving-0.3.8")
    #expect(handoffAttempts.withLock { $0 } == 0)

    // Delete binary (ENOENT): should NOT crash or attempt handoff, should keep serving.
    try FileManager.default.removeItem(at: appRoot2)
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"shaar_status"}}"# + "\n",
      to: stdinWrite)
    let missingReply = try #require(await Self.readJSONLine(from: stdoutRead, buffer: &outBuf))
    #expect(missingReply["id"] == 2)
    #expect(missingReply["result"]?["content"]?[0]?["text"] == "still-serving-0.3.8")
    #expect(handoffAttempts.withLock { $0 } == 0)

    // Upgrade to 0.3.9 (build 47) where execv fails transiently: must resume and answer without looping.
    _ = try Self.makeAppBundle(root: appRoot2, shortVersion: "0.3.9", buildVersion: "47")
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"shaar_status"}}"# + "\n",
      to: stdinWrite)
    let recoveredReply = try #require(await Self.readJSONLine(from: stdoutRead, buffer: &outBuf))
    #expect(recoveredReply["id"] == 3)
    #expect(recoveredReply["result"]?["content"]?[0]?["text"] == "still-serving-0.3.8")
    #expect(handoffAttempts.withLock { $0 } == 1)

    stdinPipe.closeWrite()
    await task.value
  }

  @Test func realExecvSwapsProcessInPlaceWithPreservedPID() async throws {
    let shaarBinary = try #require(Self.builtShaarExecutable())
    let workDir = FileManager.default.temporaryDirectory
      .appending(path: "shaar-4591-execv-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: workDir) }
    let appRoot = workDir.appending(path: "Shaar.app")
    let executable = try Self.makeAppBundle(
      root: appRoot, shortVersion: "0.3.7", buildVersion: "1", binarySource: shaarBinary)

    // Fake Shaar Unix socket (short path to stay well under the 104-byte sun_path limit).
    let socketDir = FileManager.default.temporaryDirectory
      .appending(path: "s\(UUID().uuidString.prefix(8))")
    defer { try? FileManager.default.removeItem(at: socketDir) }
    let socketPath = socketDir.appending(path: "c.sock").path
    let listener = try #require(AgentSocket.listen(at: socketPath))
    defer { Darwin.close(listener) }
    Thread.detachNewThread {
      while let client = AgentSocket(connected: accept(listener, nil, nil)) {
        while let line = client.readLine(),
          let request = try? JSONDecoder().decode(AgentRequest.self, from: line)
        {
          var reply = AgentResponse(["agent": .string(request.agent ?? "")])
          reply.id = request.id
          _ = client.send(reply)
        }
        client.close()
      }
    }

    let stdinPipe = Pipe()
    let stdoutPipe = Pipe()
    for fd in [
      stdinPipe.fileHandleForReading.fileDescriptor,
      stdinPipe.fileHandleForWriting.fileDescriptor,
      stdoutPipe.fileHandleForReading.fileDescriptor,
      stdoutPipe.fileHandleForWriting.fileDescriptor,
    ] {
      let flags = Darwin.fcntl(fd, F_GETFD)
      if flags >= 0 { _ = Darwin.fcntl(fd, F_SETFD, flags | FD_CLOEXEC) }
    }
    let process = Process()
    process.executableURL = executable
    process.arguments = ["mcp"]
    var env = ProcessInfo.processInfo.environment
    env["SHAAR_SOCKET"] = socketPath
    process.environment = env
    process.standardInput = stdinPipe
    process.standardOutput = stdoutPipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    let originalPID = process.processIdentifier
    defer {
      if process.isRunning { process.terminate() }
    }

    var outBuf = Data()
    let outFD = stdoutPipe.fileHandleForReading.fileDescriptor
    let inFD = stdinPipe.fileHandleForWriting.fileDescriptor

    Self.writeAll(
      #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"Claude"}}}"#
        + "\n",
      to: inFD)
    let initReply = try #require(await Self.readJSONLine(from: outFD, buffer: &outBuf))
    #expect(initReply["result"]?["serverInfo"]?["version"] == "0.3.7")
    #expect(initReply["result"]?["capabilities"] == ["tools": ["listChanged": true]])

    // Swap the real .app bundle to 0.3.8 (build 2) with a fresh copy of the binary (new inode).
    try Self.swapAppBundle(
      at: appRoot, shortVersion: "0.3.8", buildVersion: "2", binarySource: shaarBinary)

    // Triggering call should be answered by the execv'd 0.3.8 process with the same PID.
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"shaar_status"}}"# + "\n",
      to: inFD)

    let notification = try #require(await Self.readJSONLine(from: outFD, buffer: &outBuf))
    #expect(notification == ["jsonrpc": "2.0", "method": "notifications/tools/list_changed"])

    let callReply = try #require(await Self.readJSONLine(from: outFD, buffer: &outBuf))
    #expect(callReply["id"] == 2)
    #expect(callReply["result"]?["content"]?[0]?["text"] == "agent: Claude")
    #expect(process.processIdentifier == originalPID)

    // Confirm the running process now reports 0.3.8 from the new Info.plist.
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":3,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#
        + "\n",
      to: inFD)
    let reinitReply = try #require(await Self.readJSONLine(from: outFD, buffer: &outBuf))
    #expect(reinitReply["result"]?["serverInfo"]?["version"] == "0.3.8")

    // Confirm SIGTERM cleanly terminates the execv'd process (signal mask was reset before execv).
    _ = Darwin.kill(process.processIdentifier, SIGTERM)
    let exitDeadline = ContinuousClock.now + .seconds(3)
    while process.isRunning, ContinuousClock.now < exitDeadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(!process.isRunning)
    #expect(process.terminationReason == .uncaughtSignal)
    #expect(process.terminationStatus == SIGTERM)
    try? stdinPipe.fileHandleForWriting.close()
  }

  @Test func rejectsBrokenCandidateBinaryThenAcceptsLaterValidBinary() async throws {
    let workDir = FileManager.default.temporaryDirectory
      .appending(path: "shaar-4591-probe-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: workDir) }
    let appRoot = workDir.appending(path: "Shaar.app")
    let executable = try Self.makeAppBundle(
      root: appRoot, shortVersion: "0.3.7", buildVersion: "1")

    let stdinPipe = try TestPipe()
    let stdoutPipe = try TestPipe()
    defer {
      stdinPipe.closeAll()
      stdoutPipe.closeAll()
    }
    let stdoutHandle = FileHandle(fileDescriptor: stdoutPipe.writeFD, closeOnDealloc: false)
    let handoffBox = Mutex<Int32?>(nil)

    let runnerV1 = MCPServerRunner(
      version: "0.3.7", instructions: "Short", guide: "Guide",
      executablePath: executable.path, handoffFD: nil,
      stdinFD: stdinPipe.readFD, stdoutFile: stdoutHandle,
      execute: { _ in AgentResponse("still-v1") },
      closeSession: {},
      handoff: { _, fd in
        handoffBox.withLock { $0 = fd }
        return true
      })
    let v1Task = Task { await runnerV1.run() }

    var outBuf = Data()
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#
        + "\n",
      to: stdinPipe.writeFD)
    _ = try #require(await Self.readJSONLine(from: stdoutPipe.readFD, buffer: &outBuf))

    // 1. Candidate exits non-zero -> probe fails, old session stays working.
    try Self.swapAppBundle(
      at: appRoot, shortVersion: "0.3.8", buildVersion: "2", scriptContents: "#!/bin/sh\nexit 1\n")
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"shaar_status"}}"# + "\n",
      to: stdinPipe.writeFD)
    let r2 = try #require(await Self.readJSONLine(from: stdoutPipe.readFD, buffer: &outBuf))
    #expect(r2["id"] == 2)
    #expect(r2["result"]?["content"]?[0]?["text"] == "still-v1")
    #expect(handoffBox.withLock { $0 } == nil)

    // 2. Candidate prints wrong version -> probe fails, old session stays working.
    try Self.swapAppBundle(
      at: appRoot, shortVersion: "0.3.8", buildVersion: "3",
      scriptContents: "#!/bin/sh\necho 0.3.7\n")
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"shaar_status"}}"# + "\n",
      to: stdinPipe.writeFD)
    let r3 = try #require(await Self.readJSONLine(from: stdoutPipe.readFD, buffer: &outBuf))
    #expect(r3["id"] == 3)
    #expect(r3["result"]?["content"]?[0]?["text"] == "still-v1")
    #expect(handoffBox.withLock { $0 } == nil)

    // 3. Truncated / empty executable -> probe fails, old session stays working.
    try Self.swapAppBundle(
      at: appRoot, shortVersion: "0.3.8", buildVersion: "4", scriptContents: "")
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"shaar_status"}}"# + "\n",
      to: stdinPipe.writeFD)
    let r4 = try #require(await Self.readJSONLine(from: stdoutPipe.readFD, buffer: &outBuf))
    #expect(r4["id"] == 4)
    #expect(r4["result"]?["content"]?[0]?["text"] == "still-v1")
    #expect(handoffBox.withLock { $0 } == nil)

    // 4. Later complete valid binary -> probe succeeds and handoff is taken.
    try Self.swapAppBundle(at: appRoot, shortVersion: "0.3.8", buildVersion: "5")
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"shaar_status"}}"# + "\n",
      to: stdinPipe.writeFD)
    await v1Task.value
    let handoffFD = try #require(handoffBox.withLock { $0 })
    Darwin.close(handoffFD)
  }

  @Test func omitsToolsListChangedBeforeInitializeAndEmitsAfterInitialize() async throws {
    let workDir = FileManager.default.temporaryDirectory
      .appending(path: "shaar-4591-init-gate-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: workDir) }

    // Case A: handoff BEFORE initialize -> must NOT emit notifications/tools/list_changed.
    let appA = workDir.appending(path: "ShaarA.app")
    let execA = try Self.makeAppBundle(root: appA, shortVersion: "0.3.7", buildVersion: "1")
    let stdinA = try TestPipe()
    let stdoutA = try TestPipe()
    defer {
      stdinA.closeAll()
      stdoutA.closeAll()
    }
    let handleA = FileHandle(fileDescriptor: stdoutA.writeFD, closeOnDealloc: false)
    let handoffA = Mutex<Int32?>(nil)

    let v1A = MCPServerRunner(
      version: "0.3.7", instructions: "Short", guide: "Guide",
      executablePath: execA.path, handoffFD: nil,
      stdinFD: stdinA.readFD, stdoutFile: handleA,
      execute: { _ in AgentResponse("v1") },
      closeSession: {},
      handoff: { _, fd in
        handoffA.withLock { $0 = fd }
        return true
      })
    let v1ATask = Task { await v1A.run() }

    // Synchronize with ping (not initialize) so v1A has captured 0.3.7 in BinaryUpdateMonitor
    // while keeping initialized == false.
    var outBufA = Data()
    Self.writeAll(#"{"jsonrpc":"2.0","id":0,"method":"ping"}"# + "\n", to: stdinA.writeFD)
    let pingReplyA = try #require(await Self.readJSONLine(from: stdoutA.readFD, buffer: &outBufA))
    #expect(pingReplyA["id"] == 0)

    try Self.swapAppBundle(at: appA, shortVersion: "0.3.8", buildVersion: "2")
    Self.writeAll(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"# + "\n", to: stdinA.writeFD)
    await v1ATask.value
    let fdA = try #require(handoffA.withLock { $0 })

    let v2A = MCPServerRunner(
      version: "0.3.8", instructions: "Short", guide: "Guide",
      executablePath: execA.path, handoffFD: fdA,
      stdinFD: stdinA.readFD, stdoutFile: handleA,
      execute: { _ in AgentResponse("v2") },
      closeSession: {})
    let v2ATask = Task { await v2A.run() }

    let firstMsgA = try #require(await Self.readJSONLine(from: stdoutA.readFD, buffer: &outBufA))
    // First message MUST be the tools/list response, NOT a tools/list_changed notification.
    #expect(firstMsgA["id"] == 1)
    #expect(firstMsgA["method"] == nil)
    stdinA.closeWrite()
    await v2ATask.value

    // Case B: handoff AFTER initialize -> MUST emit notifications/tools/list_changed.
    let appB = workDir.appending(path: "ShaarB.app")
    let execB = try Self.makeAppBundle(root: appB, shortVersion: "0.3.7", buildVersion: "1")
    let stdinB = try TestPipe()
    let stdoutB = try TestPipe()
    defer {
      stdinB.closeAll()
      stdoutB.closeAll()
    }
    let handleB = FileHandle(fileDescriptor: stdoutB.writeFD, closeOnDealloc: false)
    let handoffB = Mutex<Int32?>(nil)

    let v1B = MCPServerRunner(
      version: "0.3.7", instructions: "Short", guide: "Guide",
      executablePath: execB.path, handoffFD: nil,
      stdinFD: stdinB.readFD, stdoutFile: handleB,
      execute: { _ in AgentResponse("v1") },
      closeSession: {},
      handoff: { _, fd in
        handoffB.withLock { $0 = fd }
        return true
      })
    let v1BTask = Task { await v1B.run() }

    var outBufB = Data()
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#
        + "\n",
      to: stdinB.writeFD)
    _ = try #require(await Self.readJSONLine(from: stdoutB.readFD, buffer: &outBufB))

    try Self.swapAppBundle(at: appB, shortVersion: "0.3.8", buildVersion: "2")
    Self.writeAll(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"# + "\n", to: stdinB.writeFD)
    await v1BTask.value
    let fdB = try #require(handoffB.withLock { $0 })

    let v2B = MCPServerRunner(
      version: "0.3.8", instructions: "Short", guide: "Guide",
      executablePath: execB.path, handoffFD: fdB,
      stdinFD: stdinB.readFD, stdoutFile: handleB,
      execute: { _ in AgentResponse("v2") },
      closeSession: {})
    let v2BTask = Task { await v2B.run() }

    let firstMsgB = try #require(await Self.readJSONLine(from: stdoutB.readFD, buffer: &outBufB))
    #expect(firstMsgB == ["jsonrpc": "2.0", "method": "notifications/tools/list_changed"])
    let secondMsgB = try #require(await Self.readJSONLine(from: stdoutB.readFD, buffer: &outBufB))
    #expect(secondMsgB["id"] == 2)
    stdinB.closeWrite()
    await v2BTask.value
  }

  @Test func drainTimeoutResumesStdinForCancelAndRetriesWhenIdle() async throws {
    let workDir = FileManager.default.temporaryDirectory
      .appending(path: "shaar-4591-timeout-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: workDir) }
    let appRoot = workDir.appending(path: "Shaar.app")
    let executable = try Self.makeAppBundle(
      root: appRoot, shortVersion: "0.3.7", buildVersion: "1")

    let stdinPipe = try TestPipe()
    let stdoutPipe = try TestPipe()
    defer {
      stdinPipe.closeAll()
      stdoutPipe.closeAll()
    }
    let stdoutHandle = FileHandle(fileDescriptor: stdoutPipe.writeFD, closeOnDealloc: false)
    let waitStarted = Mutex(false)
    let handoffBox = Mutex<Int32?>(nil)

    let runnerV1 = MCPServerRunner(
      version: "0.3.7", instructions: "Short", guide: "Guide",
      executablePath: executable.path, handoffFD: nil,
      stdinFD: stdinPipe.readFD, stdoutFile: stdoutHandle,
      execute: { request in
        if request.method == .wait {
          waitStarted.withLock { $0 = true }
          try? await Task.sleep(for: .seconds(30))
        }
        return AgentResponse("v1-done")
      },
      closeSession: {},
      drainTimeout: .milliseconds(80),
      handoff: { _, fd in
        handoffBox.withLock { $0 = fd }
        return true
      })
    let v1Task = Task { await runnerV1.run() }

    var outBuf = Data()
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"Codex"}}}"#
        + "\n",
      to: stdinPipe.writeFD)
    _ = try #require(await Self.readJSONLine(from: stdoutPipe.readFD, buffer: &outBuf))

    // Start a long-running shaar_wait call.
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"shaar_wait","arguments":{"tab":"t1","text":"never"}}}"#
        + "\n",
      to: stdinPipe.writeFD)
    let startDeadline = ContinuousClock.now + .seconds(2)
    while !waitStarted.withLock({ $0 }), ContinuousClock.now < startDeadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(waitStarted.withLock { $0 })

    // Swap binary while shaar_wait is running. Drain times out after 80ms and resumes stdin.
    try Self.swapAppBundle(at: appRoot, shortVersion: "0.3.8", buildVersion: "2")
    try await Task.sleep(for: .milliseconds(160))
    #expect(handoffBox.withLock { $0 } == nil)

    // Stdin must be responsive: ping is answered immediately while shaar_wait is still running.
    Self.writeAll(#"{"jsonrpc":"2.0","id":3,"method":"ping"}"# + "\n", to: stdinPipe.writeFD)
    let pingReply = try #require(await Self.readJSONLine(from: stdoutPipe.readFD, buffer: &outBuf))
    #expect(pingReply["id"] == 3)
    #expect(handoffBox.withLock { $0 } == nil)

    // Cancel the long shaar_wait; once idle, v1 automatically retries and completes handoff.
    Self.writeAll(
      #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":2}}"# + "\n",
      to: stdinPipe.writeFD)
    await v1Task.value
    let handoffFD = try #require(handoffBox.withLock { $0 })

    // Boot v2 and verify it emits list_changed and answers new calls.
    let runnerV2 = MCPServerRunner(
      version: "0.3.8", instructions: "Short", guide: "Guide",
      executablePath: executable.path, handoffFD: handoffFD,
      stdinFD: stdinPipe.readFD, stdoutFile: stdoutHandle,
      execute: { AgentResponse(["version": "0.3.8", "agent": .string($0.agent ?? "")]) },
      closeSession: {})
    let v2Task = Task { await runnerV2.run() }

    let notification = try #require(
      await Self.readJSONLine(from: stdoutPipe.readFD, buffer: &outBuf))
    #expect(notification == ["jsonrpc": "2.0", "method": "notifications/tools/list_changed"])

    Self.writeAll(
      #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"shaar_status"}}"# + "\n",
      to: stdinPipe.writeFD)
    let reply4 = try #require(await Self.readJSONLine(from: stdoutPipe.readFD, buffer: &outBuf))
    #expect(reply4["id"] == 4)
    #expect(
      reply4["result"]?["content"]?[0]?["text"]?.stringValue?.contains("version: 0.3.8") == true)

    stdinPipe.closeWrite()
    await v2Task.value
  }

  @Test func secondCheckMissingDoesNotBlacklistCandidateIdentity() async throws {
    let workDir = FileManager.default.temporaryDirectory
      .appending(path: "shaar-4591-second-check-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: workDir) }
    let appRoot = workDir.appending(path: "Shaar.app")
    let parkedRoot = workDir.appending(path: "Parked.app")
    let executable = try Self.makeAppBundle(
      root: appRoot, shortVersion: "0.3.7", buildVersion: "1")

    let stdinPipe = try TestPipe()
    let stdoutPipe = try TestPipe()
    defer {
      stdinPipe.closeAll()
      stdoutPipe.closeAll()
    }
    let stdoutHandle = FileHandle(fileDescriptor: stdoutPipe.writeFD, closeOnDealloc: false)
    let call1Started = Mutex(false)
    let releaseCall1 = Mutex(false)
    let movedOnce = Mutex(false)
    let handoffBox = Mutex<Int32?>(nil)

    let runnerV1 = MCPServerRunner(
      version: "0.3.7", instructions: "Short", guide: "Guide",
      executablePath: executable.path, handoffFD: nil,
      stdinFD: stdinPipe.readFD, stdoutFile: stdoutHandle,
      execute: { request in
        if request.text("tab") == "hold" {
          call1Started.withLock { $0 = true }
          while !releaseCall1.withLock({ $0 }) {
            try? await Task.sleep(for: .milliseconds(5))
          }
        }
        return AgentResponse("v1-ok")
      },
      closeSession: {
        let shouldMove = movedOnce.withLock { already -> Bool in
          guard !already else { return false }
          already = true
          return true
        }
        if shouldMove {
          try? FileManager.default.moveItem(at: appRoot, to: parkedRoot)
        }
      },
      handoff: { _, fd in
        handoffBox.withLock { $0 = fd }
        return true
      })
    let v1Task = Task { await runnerV1.run() }

    var outBuf = Data()
    // Start Call 1 so performHandoff will drain it before calling closeSession() and second check().
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"shaar_back","arguments":{"tab":"hold"}}}"#
        + "\n",
      to: stdinPipe.writeFD)
    let deadline = ContinuousClock.now + .seconds(2)
    while !call1Started.withLock({ $0 }), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(call1Started.withLock { $0 })

    // Swap to 0.3.8 (build 2) and send Call 2; release Call 1 so closeSession() moves appRoot aside
    // right before the second monitor.check() runs.
    try Self.swapAppBundle(at: appRoot, shortVersion: "0.3.8", buildVersion: "2")
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"shaar_status"}}"# + "\n",
      to: stdinPipe.writeFD)
    releaseCall1.withLock { $0 = true }

    let r1 = try #require(await Self.readJSONLine(from: stdoutPipe.readFD, buffer: &outBuf))
    let r2 = try #require(await Self.readJSONLine(from: stdoutPipe.readFD, buffer: &outBuf))
    #expect(Set([r1["id"]?.intValue, r2["id"]?.intValue]) == [1, 2])
    #expect(handoffBox.withLock { $0 } == nil)

    // Restore the EXACT SAME 0.3.8 bundle (same inode/mtime/size); it must NOT be blacklisted.
    try FileManager.default.moveItem(at: parkedRoot, to: appRoot)
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"shaar_status"}}"# + "\n",
      to: stdinPipe.writeFD)
    await v1Task.value
    let handoffFD = try #require(handoffBox.withLock { $0 })
    Darwin.close(handoffFD)
  }

  @Test func verifiesCandidateCodeSignatureAndRejectsTamperedOrMismatched() throws {
    let shaarBinary = try #require(Self.builtShaarExecutable())
    let workDir = FileManager.default.temporaryDirectory
      .appending(path: "shaar-4591-sig-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: workDir) }

    func codesign(_ url: URL, identifier: String) throws {
      let proc = Process()
      proc.executableURL = URL(filePath: "/usr/bin/codesign")
      proc.arguments = ["--force", "--sign", "-", "--identifier", identifier, url.path]
      proc.standardOutput = FileHandle.nullDevice
      proc.standardError = FileHandle.nullDevice
      try proc.run()
      proc.waitUntilExit()
      #expect(proc.terminationStatus == 0)
    }

    let appRoot = workDir.appending(path: "Shaar.app")
    let execV1 = try Self.makeAppBundle(
      root: appRoot, shortVersion: "0.3.7", buildVersion: "1", binarySource: shaarBinary)
    try codesign(execV1, identifier: "com.arcusis.shaar.test.cli")

    let monitor = BinaryUpdateMonitor(executablePath: execV1.path) {}
    let sig = try #require(BinaryUpdateMonitor.readCodeSignature(at: execV1.path))
    #expect(sig.signingIdentifier == "com.arcusis.shaar.test.cli")

    // 1. Valid candidate with matching ad-hoc signing identifier and bundle ID passes.
    try Self.swapAppBundle(
      at: appRoot, shortVersion: "0.3.8", buildVersion: "2", binarySource: shaarBinary)
    try codesign(execV1, identifier: "com.arcusis.shaar.test.cli")
    #expect(monitor.verifyCandidateSignature())

    // 2. Candidate signed with a different signing identifier is rejected.
    try codesign(execV1, identifier: "com.example.untrusted.cli")
    #expect(!monitor.verifyCandidateSignature())

    // 3. Re-sign properly, then flip a byte inside a signed code page -> SecStaticCodeCheckValidity rejects.
    try codesign(execV1, identifier: "com.arcusis.shaar.test.cli")
    #expect(monitor.verifyCandidateSignature())
    var tampered = try Data(contentsOf: execV1)
    let offset = min(4096, tampered.count / 2)
    tampered[offset] ^= 0xFF
    try tampered.write(to: execV1)
    #expect(!monitor.verifyCandidateSignature())

    // 4. Validly signed candidate with mismatched CFBundleIdentifier in Info.plist is rejected.
    try Self.swapAppBundle(
      at: appRoot, shortVersion: "0.3.8", buildVersion: "3", binarySource: shaarBinary)
    try codesign(execV1, identifier: "com.arcusis.shaar.test.cli")
    #expect(monitor.verifyCandidateSignature())
    let wrongPlist: [String: Any] = [
      "CFBundleIdentifier": "com.example.other",
      "CFBundleShortVersionString": "0.3.8",
      "CFBundleVersion": "3",
    ]
    let wrongPlistData = try PropertyListSerialization.data(
      fromPropertyList: wrongPlist, format: .xml, options: 0)
    try wrongPlistData.write(to: appRoot.appending(path: "Contents/Info.plist"))
    #expect(!monitor.verifyCandidateSignature())

    // 5. A team-signed release requirement rejects an ad-hoc signed candidate.
    let releaseIdentity = CodeSignatureIdentity(
      teamIdentifier: "TESTTEAM01", signingIdentifier: "com.arcusis.shaar.test.cli", isAdHoc: false)
    #expect(
      !BinaryUpdateMonitor.verifyCandidateSignature(
        at: execV1.path, matching: releaseIdentity, expectedBundleIdentifier: nil))

    // 6. Released Shaar bundle identifiers refuse handoff when initialSignature is nil.
    for releasedID in ["com.arcusis.browser", "com.arcusis.shaar"] {
      let releasedPlist: [String: Any] = [
        "CFBundleIdentifier": releasedID,
        "CFBundleShortVersionString": "0.3.8",
        "CFBundleVersion": "4",
      ]
      let releasedPlistData = try PropertyListSerialization.data(
        fromPropertyList: releasedPlist, format: .xml, options: 0)
      try releasedPlistData.write(to: appRoot.appending(path: "Contents/Info.plist"))
      #expect(
        !BinaryUpdateMonitor.verifyCandidateSignature(
          at: execV1.path, matching: nil, expectedBundleIdentifier: releasedID))
    }
  }

  @Test func decodesLegacyAndFutureOptionalHandoffFormats() throws {
    // Today's format without `formatVersion` must decode cleanly with default formatVersion == 1.
    let pending = Data(#"{"jsonrpc":"2.0","id":7,"method":"tools/list"}"#.utf8)
    let legacyJSON = """
      {"agent":"Codex","protocolVersion":"2025-11-25","initialized":true,"pendingStdinBytes":"\(pending.base64EncodedString())"}
      """
    let decodedLegacy = try JSONDecoder().decode(MCPHandoffState.self, from: Data(legacyJSON.utf8))
    #expect(decodedLegacy.formatVersion == 1)
    #expect(decodedLegacy.agent == "Codex")
    #expect(decodedLegacy.protocolVersion == "2025-11-25")
    #expect(decodedLegacy.initialized == true)
    #expect(decodedLegacy.pendingStdinBytes == pending)

    // Optional fields omitted + unknown future keys ignored.
    let minimalFutureJSON = """
      {"formatVersion":1,"futureOptionalField":"hello"}
      """
    let decodedMinimal = try JSONDecoder().decode(
      MCPHandoffState.self, from: Data(minimalFutureJSON.utf8))
    #expect(decodedMinimal.formatVersion == 1)
    #expect(decodedMinimal.agent == nil)
    #expect(decodedMinimal.protocolVersion == nil)
    #expect(decodedMinimal.initialized == false)
    #expect(decodedMinimal.pendingStdinBytes.isEmpty)
  }

  @Test func unreadableHandoffAnswersWithErrorInsteadOfHanging() async throws {
    func writeRawTempFD(_ data: Data) throws -> Int32 {
      let template = FileManager.default.temporaryDirectory
        .appending(path: "shaar-4591-bad-handoff-XXXXXX").path
      var bytes = Array(template.utf8CString)
      let fd = bytes.withUnsafeMutableBufferPointer { Darwin.mkstemp($0.baseAddress!) }
      #expect(fd >= 0)
      let path = bytes.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
      _ = Darwin.unlink(path)
      data.withUnsafeBytes { raw in
        if let base = raw.baseAddress, !data.isEmpty {
          _ = Darwin.write(fd, base, raw.count)
        }
      }
      _ = Darwin.lseek(fd, 0, SEEK_SET)
      return fd
    }

    // Case A: completely corrupt handoff bytes -> answers JSON-RPC -32603 (id: null) and exits.
    let stdinA = try TestPipe()
    let stdoutA = try TestPipe()
    defer {
      stdinA.closeAll()
      stdoutA.closeAll()
    }
    let badFDA = try writeRawTempFD(Data("not-valid-json".utf8))
    let runnerA = MCPServerRunner(
      version: "0.3.8", instructions: "Short", guide: "Guide",
      executablePath: nil, handoffFD: badFDA,
      stdinFD: stdinA.readFD,
      stdoutFile: FileHandle(fileDescriptor: stdoutA.writeFD, closeOnDealloc: false),
      execute: { _ in AgentResponse("unused") },
      closeSession: {})
    await runnerA.run()

    var outBufA = Data()
    let errA = try #require(await Self.readJSONLine(from: stdoutA.readFD, buffer: &outBufA))
    #expect(errA["id"] == .null)
    #expect(errA["error"]?["code"] == -32603)

    // Case B: unsupported future formatVersion with a held request -> answers -32603 with request id 42.
    let stdinB = try TestPipe()
    let stdoutB = try TestPipe()
    defer {
      stdinB.closeAll()
      stdoutB.closeAll()
    }
    let heldLine = Data(
      (#"{"jsonrpc":"2.0","id":42,"method":"tools/call","params":{"name":"shaar_status"}}"# + "\n")
        .utf8)
    let futureState = MCPHandoffState(
      formatVersion: 99, agent: "Codex", protocolVersion: "2025-11-25",
      initialized: true, pendingStdinBytes: heldLine)
    let badFDB = try writeRawTempFD(try JSONEncoder().encode(futureState))
    let runnerB = MCPServerRunner(
      version: "0.3.8", instructions: "Short", guide: "Guide",
      executablePath: nil, handoffFD: badFDB,
      stdinFD: stdinB.readFD,
      stdoutFile: FileHandle(fileDescriptor: stdoutB.writeFD, closeOnDealloc: false),
      execute: { _ in AgentResponse("unused") },
      closeSession: {})
    await runnerB.run()

    var outBufB = Data()
    let errB = try #require(await Self.readJSONLine(from: stdoutB.readFD, buffer: &outBufB))
    #expect(errB["id"] == 42)
    #expect(errB["error"]?["code"] == -32603)
  }

  @Test func writeHandoffFailureAnswersCallOnceWithoutLooping() async throws {
    let workDir = FileManager.default.temporaryDirectory
      .appending(path: "shaar-4591-write-fail-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: workDir) }
    let appRoot = workDir.appending(path: "Shaar.app")
    let executable = try Self.makeAppBundle(
      root: appRoot, shortVersion: "0.3.7", buildVersion: "1")

    let stdinPipe = try TestPipe()
    let stdoutPipe = try TestPipe()
    defer {
      stdinPipe.closeAll()
      stdoutPipe.closeAll()
    }
    let stdoutHandle = FileHandle(fileDescriptor: stdoutPipe.writeFD, closeOnDealloc: false)
    let probeCount = Mutex(0)
    let writeCount = Mutex(0)
    let execCount = Mutex(0)

    let runner = MCPServerRunner(
      version: "0.3.7", instructions: "Short", guide: "Guide",
      executablePath: executable.path, handoffFD: nil,
      stdinFD: stdinPipe.readFD, stdoutFile: stdoutHandle,
      execute: { _ in
        execCount.withLock { $0 += 1 }
        return AgentResponse("answered-by-v1")
      },
      closeSession: {},
      probe: { _, _, _ in
        probeCount.withLock { $0 += 1 }
        return true
      },
      writeHandoff: { _ in
        writeCount.withLock { $0 += 1 }
        return nil
      })
    let task = Task { await runner.run() }

    var outBuf = Data()
    Self.writeAll(#"{"jsonrpc":"2.0","id":0,"method":"ping"}"# + "\n", to: stdinPipe.writeFD)
    _ = try #require(await Self.readJSONLine(from: stdoutPipe.readFD, buffer: &outBuf))

    try Self.swapAppBundle(at: appRoot, shortVersion: "0.3.8", buildVersion: "2")
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"shaar_status"}}"# + "\n",
      to: stdinPipe.writeFD)
    let reply1 = try #require(await Self.readJSONLine(from: stdoutPipe.readFD, buffer: &outBuf))
    #expect(reply1["id"] == 1)
    #expect(reply1["result"]?["content"]?[0]?["text"] == "answered-by-v1")

    // A second immediate call stays within backoff and is answered without re-probing.
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"shaar_status"}}"# + "\n",
      to: stdinPipe.writeFD)
    let reply2 = try #require(await Self.readJSONLine(from: stdoutPipe.readFD, buffer: &outBuf))
    #expect(reply2["id"] == 2)
    #expect(execCount.withLock { $0 } == 2)
    #expect(probeCount.withLock { $0 } == 1)
    #expect(writeCount.withLock { $0 } == 1)

    stdinPipe.closeWrite()
    await task.value
  }

  @Test func failedProbeBacksOffAndRetriesSameIdentityWhenClockAdvances() async throws {
    // Unit-check the exact 30s -> 2m -> 10m backoff schedule.
    let id = BinaryIdentity(device: 1, inode: 2, mtimeSeconds: 3, mtimeNanoseconds: 4, size: 5)
    let t0 = ContinuousClock.now
    let first = HandoffBackoff.recordFailure(previous: nil, for: id, at: t0)
    #expect(first.retryDelay == .seconds(30))
    #expect(!first.canRetry(for: id, at: t0 + .seconds(29)))
    #expect(first.canRetry(for: id, at: t0 + .seconds(30)))

    let second = HandoffBackoff.recordFailure(previous: first, for: id, at: t0 + .seconds(30))
    #expect(second.retryDelay == .seconds(120))
    #expect(!second.canRetry(for: id, at: t0 + .seconds(149)))
    #expect(second.canRetry(for: id, at: t0 + .seconds(150)))

    let third = HandoffBackoff.recordFailure(previous: second, for: id, at: t0 + .seconds(150))
    #expect(third.retryDelay == .seconds(600))
    #expect(!third.canRetry(for: id, at: t0 + .seconds(749)))
    #expect(third.canRetry(for: id, at: t0 + .seconds(750)))

    // End-to-end with fake clock: probe times out once, call during backoff is answered by v1,
    // and after 30s the same identity is retried and switches cleanly to v2.
    let workDir = FileManager.default.temporaryDirectory
      .appending(path: "shaar-4591-backoff-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: workDir) }
    let appRoot = workDir.appending(path: "Shaar.app")
    let executable = try Self.makeAppBundle(
      root: appRoot, shortVersion: "0.3.7", buildVersion: "1")

    let stdinPipe = try TestPipe()
    let stdoutPipe = try TestPipe()
    defer {
      stdinPipe.closeAll()
      stdoutPipe.closeAll()
    }
    let stdoutHandle = FileHandle(fileDescriptor: stdoutPipe.writeFD, closeOnDealloc: false)
    let fakeNow = Mutex(t0)
    let probeCalls = Mutex(0)
    let handoffBox = Mutex<Int32?>(nil)

    let runnerV1 = MCPServerRunner(
      version: "0.3.7", instructions: "Short", guide: "Guide",
      executablePath: executable.path, handoffFD: nil,
      stdinFD: stdinPipe.readFD, stdoutFile: stdoutHandle,
      execute: { _ in AgentResponse("v1-fallback") },
      closeSession: {},
      now: { fakeNow.withLock { $0 } },
      probe: { _, _, _ in
        let attempt = probeCalls.withLock { count -> Int in
          count += 1
          return count
        }
        return attempt >= 2  // First probe fails (e.g. Gatekeeper >5s timeout); second succeeds.
      },
      handoff: { _, fd in
        handoffBox.withLock { $0 = fd }
        return true
      })
    let v1Task = Task { await runnerV1.run() }

    var outBuf = Data()
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"Codex"}}}"#
        + "\n",
      to: stdinPipe.writeFD)
    _ = try #require(await Self.readJSONLine(from: stdoutPipe.readFD, buffer: &outBuf))

    // Swap binary on disk; first probe fails at t0.
    try Self.swapAppBundle(at: appRoot, shortVersion: "0.3.8", buildVersion: "2")
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"shaar_status"}}"# + "\n",
      to: stdinPipe.writeFD)
    let reply2 = try #require(await Self.readJSONLine(from: stdoutPipe.readFD, buffer: &outBuf))
    #expect(reply2["id"] == 2)
    #expect(reply2["result"]?["content"]?[0]?["text"] == "v1-fallback")
    #expect(probeCalls.withLock { $0 } == 1)
    #expect(handoffBox.withLock { $0 } == nil)

    // Advance 10s (still within 30s backoff): answered immediately by v1 without re-probing.
    fakeNow.withLock { $0 = t0 + .seconds(10) }
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"shaar_status"}}"# + "\n",
      to: stdinPipe.writeFD)
    let reply3 = try #require(await Self.readJSONLine(from: stdoutPipe.readFD, buffer: &outBuf))
    #expect(reply3["id"] == 3)
    #expect(reply3["result"]?["content"]?[0]?["text"] == "v1-fallback")
    #expect(probeCalls.withLock { $0 } == 1)
    #expect(handoffBox.withLock { $0 } == nil)

    // Advance past 30s backoff: SAME identity is retried, probe succeeds, and session hands off.
    fakeNow.withLock { $0 = t0 + .seconds(31) }
    Self.writeAll(
      #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"shaar_status"}}"# + "\n",
      to: stdinPipe.writeFD)
    await v1Task.value
    #expect(probeCalls.withLock { $0 } == 2)
    let handoffFD = try #require(handoffBox.withLock { $0 })

    let runnerV2 = MCPServerRunner(
      version: "0.3.8", instructions: "Short", guide: "Guide",
      executablePath: executable.path, handoffFD: handoffFD,
      stdinFD: stdinPipe.readFD, stdoutFile: stdoutHandle,
      execute: { AgentResponse(["version": "0.3.8", "agent": .string($0.agent ?? "")]) },
      closeSession: {})
    let v2Task = Task { await runnerV2.run() }

    let note = try #require(await Self.readJSONLine(from: stdoutPipe.readFD, buffer: &outBuf))
    #expect(note == ["jsonrpc": "2.0", "method": "notifications/tools/list_changed"])
    let reply4 = try #require(await Self.readJSONLine(from: stdoutPipe.readFD, buffer: &outBuf))
    #expect(reply4["id"] == 4)
    #expect(
      reply4["result"]?["content"]?[0]?["text"]?.stringValue?.contains("version: 0.3.8") == true)

    stdinPipe.closeWrite()
    await v2Task.value
  }
}
