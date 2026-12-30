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
    root: URL, shortVersion: String, buildVersion: String, binarySource: URL? = nil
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
    } else {
      try Data("#!/bin/sh\necho \(shortVersion)\n".utf8).write(to: executable)
      chmod(executable.path, 0o755)
    }
    return executable
  }

  /// Atomically replaces `appRoot` with a newly staged bundle (mirroring Sparkle's swap).
  private static func swapAppBundle(
    at appRoot: URL, shortVersion: String, buildVersion: String, binarySource: URL? = nil
  ) throws {
    let parent = appRoot.deletingLastPathComponent()
    let staged = parent.appending(path: "Staged-\(UUID().uuidString).app")
    let backup = parent.appending(path: "Backup-\(UUID().uuidString).app")
    _ = try makeAppBundle(
      root: staged, shortVersion: shortVersion, buildVersion: buildVersion,
      binarySource: binarySource)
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
    var outBuf = Data()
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

    try? stdinPipe.fileHandleForWriting.close()
    process.waitUntilExit()
  }
}
