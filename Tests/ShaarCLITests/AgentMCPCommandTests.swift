// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation
import ShaarAgentProtocol
import Synchronization
import Testing

@testable import ShaarCLI

private struct PipePair {
  let readFD: Int32
  let writeFD: Int32

  static func create() throws -> PipePair {
    var fds: [Int32] = [-1, -1]
    guard Darwin.pipe(&fds) == 0 else {
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
    return PipePair(readFD: fds[0], writeFD: fds[1])
  }
}

private func writeAllFD(_ fd: Int32, _ text: String) {
  let data = Data(text.utf8)
  data.withUnsafeBytes { rawBuffer in
    guard let base = rawBuffer.baseAddress else { return }
    var written = 0
    while written < rawBuffer.count {
      let n = Darwin.write(fd, base.advanced(by: written), rawBuffer.count - written)
      if n > 0 {
        written += n
      } else if n < 0 && errno == EINTR {
        continue
      } else {
        break
      }
    }
  }
}

private func readAllFD(_ fd: Int32) -> Data {
  var result = Data()
  var buffer = [UInt8](repeating: 0, count: 4096)
  while true {
    let n = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
      guard let base = rawBuffer.baseAddress else { return 0 }
      return Darwin.read(fd, base, rawBuffer.count)
    }
    if n > 0 {
      result.append(contentsOf: buffer[0..<n])
    } else if n < 0 && errno == EINTR {
      continue
    } else {
      break
    }
  }
  return result
}

private func decodeNDJSONLines(_ data: Data) throws -> [JSONValue] {
  guard let text = String(data: data, encoding: .utf8) else { return [] }
  let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
  return try lines.map { line in
    try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
  }
}

@Suite(.serialized)
struct AgentMCPCommandTests {
  @Test func mcpCommandHandlesCRLFEmptyLinesAndEOFDrainOverPOSIXPipes() async throws {
    let stdinPipe = try PipePair.create()
    let stdoutPipe = try PipePair.create()
    let stderrPipe = try PipePair.create()

    defer {
      _ = Darwin.close(stdinPipe.readFD)
      _ = Darwin.close(stdoutPipe.readFD)
      _ = Darwin.close(stderrPipe.readFD)
    }

    let payload =
      "\r\n\n"
      + "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\"}}\r\n"
      + "\r\n"
      + "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}\r\n"
      + "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"shaar_status\",\"arguments\":{}}}\r\n"

    writeAllFD(stdinPipe.writeFD, payload)
    _ = Darwin.close(stdinPipe.writeFD)

    let options = CLIMCPOptions(
      profileSelector: "alice@example.com",
      readOnly: true,
      verbose: true
    )

    let exitCode = await AgentMCPCommand.run(
      options: options,
      serverVersion: "0.4.0",
      inputFD: stdinPipe.readFD,
      outputFD: stdoutPipe.writeFD,
      errorFD: stderrPipe.writeFD,
      installSignalHandlers: false,
      execute: { request in
        // Small delay ensures EOF waits for in-flight tool completion before exiting.
        try? await Task.sleep(for: .milliseconds(30))
        return .success(id: request.id, data: .object(["app": .string("Shaar")]))
      }
    )
    _ = Darwin.close(stdoutPipe.writeFD)
    _ = Darwin.close(stderrPipe.writeFD)

    #expect(exitCode == 0)

    let stdoutData = readAllFD(stdoutPipe.readFD)
    let stderrData = readAllFD(stderrPipe.readFD)

    let messages = try decodeNDJSONLines(stdoutData)
    #expect(messages.count == 2)
    #expect(messages[0]["id"] == .int(1))
    #expect(messages[0]["result"]?["protocolVersion"] == .string("2025-11-25"))
    #expect(messages[1]["id"] == .int(2))
    #expect(messages[1]["result"]?["isError"] == .bool(false))

    // Verbose diagnostics must go exclusively to stderr and NEVER echo raw profile/email values.
    let stderrText = try #require(String(data: stderrData, encoding: .utf8))
    #expect(stderrText.contains("shaar mcp: starting"))
    #expect(stderrText.contains("profile=pinned"))
    #expect(!stderrText.contains("alice@example.com"))
    #expect(stderrText.contains("EOF on stdin"))
  }

  @Test func mcpCommandDrainsOversizedLineAndProcessesFollowingLines() async throws {
    let stdinPipe = try PipePair.create()
    let stdoutPipe = try PipePair.create()
    let stderrPipe = try PipePair.create()

    defer {
      _ = Darwin.close(stdinPipe.readFD)
      _ = Darwin.close(stdoutPipe.readFD)
      _ = Darwin.close(stderrPipe.readFD)
    }

    let oversized =
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\",\"params\":{\"pad\":\""
      + String(repeating: "a", count: 600) + "\"}}\n"
    let validPing = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}\n"

    writeAllFD(stdinPipe.writeFD, oversized + validPing)
    _ = Darwin.close(stdinPipe.writeFD)

    let exitCode = await AgentMCPCommand.run(
      options: CLIMCPOptions(),
      maxLineBytes: 256,
      inputFD: stdinPipe.readFD,
      outputFD: stdoutPipe.writeFD,
      errorFD: stderrPipe.writeFD,
      installSignalHandlers: false,
      execute: { .success(id: $0.id) }
    )
    _ = Darwin.close(stdoutPipe.writeFD)
    _ = Darwin.close(stderrPipe.writeFD)

    #expect(exitCode == 0)
    let messages = try decodeNDJSONLines(readAllFD(stdoutPipe.readFD))
    #expect(messages.count == 2)
    #expect(messages[0]["id"] == .null)
    #expect(messages[0]["error"]?["code"] == .int(-32600))
    #expect(messages[1]["id"] == .int(2))
    #expect(messages[1]["result"] == .object([:]))
  }

  @Test func mcpCommandExitsCleanlyOnBrokenStdoutEPIPE() async throws {
    let stdinPipe = try PipePair.create()
    let stdoutPipe = try PipePair.create()
    let stderrPipe = try PipePair.create()

    defer {
      _ = Darwin.close(stdinPipe.readFD)
      _ = Darwin.close(stdinPipe.writeFD)
      _ = Darwin.close(stderrPipe.readFD)
    }

    // Close the read end of stdout immediately so the first write hits EPIPE.
    _ = Darwin.close(stdoutPipe.readFD)

    // Write a ping without closing stdin; broken stdout write must trigger clean exit 0.
    writeAllFD(stdinPipe.writeFD, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}\n")

    let exitCode = await AgentMCPCommand.run(
      options: CLIMCPOptions(verbose: true),
      inputFD: stdinPipe.readFD,
      outputFD: stdoutPipe.writeFD,
      errorFD: stderrPipe.writeFD,
      installSignalHandlers: false,
      execute: { .success(id: $0.id) }
    )
    _ = Darwin.close(stdoutPipe.writeFD)
    _ = Darwin.close(stderrPipe.writeFD)

    #expect(exitCode == 0)
    let stderrText = try #require(String(data: readAllFD(stderrPipe.readFD), encoding: .utf8))
    #expect(stderrText.contains("broken pipe"))
  }

  @Test func mcpCommandTaskCancellationInterruptsPostEOFInFlightWait() async throws {
    let stdinPipe = try PipePair.create()
    let stdoutPipe = try PipePair.create()
    let stderrPipe = try PipePair.create()

    defer {
      _ = Darwin.close(stdinPipe.readFD)
      _ = Darwin.close(stdoutPipe.readFD)
      _ = Darwin.close(stderrPipe.readFD)
    }

    let started = AsyncStream<Void>.makeStream()

    final class CancelTracker: Sendable {
      private let state = Mutex<Bool>(false)
      func mark() { state.withLock { $0 = true } }
      func isMarked() -> Bool { state.withLock { $0 } }
    }
    let tracker = CancelTracker()

    let payload =
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\"}}\n"
      + "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}\n"
      + "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"shaar_wait\",\"arguments\":{\"tabId\":\"t1\",\"loadState\":\"load\"}}}\n"
    writeAllFD(stdinPipe.writeFD, payload)
    _ = Darwin.close(stdinPipe.writeFD)

    let runnerTask = Task<Int32, Never> {
      await AgentMCPCommand.run(
        options: CLIMCPOptions(profileSelector: "work"),
        inputFD: stdinPipe.readFD,
        outputFD: stdoutPipe.writeFD,
        errorFD: stderrPipe.writeFD,
        installSignalHandlers: false,
        execute: { request in
          started.continuation.yield(())
          do {
            try await Task.sleep(for: .seconds(10))
          } catch {
            tracker.mark()
          }
          return .success(id: request.id)
        }
      )
    }

    var iter = started.stream.makeAsyncIterator()
    _ = await iter.next()

    // Cancel while post-EOF waitForInFlightTasks is blocked waiting on the 10-second tool call.
    runnerTask.cancel()
    let exitCode = await runnerTask.value
    _ = Darwin.close(stdoutPipe.writeFD)
    _ = Darwin.close(stderrPipe.writeFD)

    #expect(exitCode == 0)
    #expect(tracker.isMarked() == true)
  }

  @Test func mcpCommandOptionsParseViaCLIArgumentParserWithoutEchoingProfileValues() throws {
    let parser = CLIArgumentParser(environment: [:])
    let parsed = try parser.parse([
      "mcp", "--profile", "work", "--read-only", "--channel=preview", "--verbose",
    ])
    #expect(
      parsed.command
        == .mcp(
          CLIMCPOptions(
            profileSelector: "work",
            readOnly: true,
            socketPath: nil,
            channel: .preview,
            verbose: true)))
    #expect(AgentMCPConfiguration.defaultMaxLineBytes == 8 * 1024 * 1024)

    // --help maps cleanly to .help.
    let helpParsed = try parser.parse(["mcp", "--help"])
    #expect(helpParsed.command == .help)

    // Unknown flag throws usageError (exit code 2).
    do {
      _ = try parser.parse(["mcp", "--bogus-flag"])
      Issue.record("Expected unknown flag error for --bogus-flag")
    } catch let error as CLIArgumentError {
      #expect(error.exitCode == .usageError)
      #expect(error.message.contains("--bogus-flag"))
    }

    // Invalid --profile value must not echo raw values (prevents email/NUL leakage).
    do {
      _ = try parser.parse(["mcp", "--profile=secret\0@example.com"])
      Issue.record("Expected invalid profile error for NUL byte")
    } catch let error as CLIArgumentError {
      #expect(error.exitCode == .usageError)
      #expect(error.message.contains("--profile"))
      #expect(!error.message.contains("secret"))
      #expect(!error.message.contains("example.com"))
    }
  }

  @Test func mcpCommandHandlesMaxIntLineLimitAndBoundedStreamBackpressure() async throws {
    let stdinPipe = try PipePair.create()
    let stdoutPipe = try PipePair.create()
    let stderrPipe = try PipePair.create()

    defer {
      _ = Darwin.close(stdinPipe.readFD)
      _ = Darwin.close(stdoutPipe.readFD)
      _ = Darwin.close(stderrPipe.readFD)
    }

    // Write 100 ping lines (> 64 bounded buffer capacity) to verify backpressure drops zero lines.
    var payload = ""
    for i in 1...100 {
      payload += "{\"jsonrpc\":\"2.0\",\"id\":\(i),\"method\":\"ping\"}\n"
    }
    writeAllFD(stdinPipe.writeFD, payload)
    _ = Darwin.close(stdinPipe.writeFD)

    // Also verifies maxLineBytes == Int.max does not overflow maxLineBytes + 1.
    let exitCode = await AgentMCPCommand.run(
      options: CLIMCPOptions(),
      maxLineBytes: Int.max,
      inputFD: stdinPipe.readFD,
      outputFD: stdoutPipe.writeFD,
      errorFD: stderrPipe.writeFD,
      installSignalHandlers: false,
      execute: { .success(id: $0.id) }
    )
    _ = Darwin.close(stdoutPipe.writeFD)
    _ = Darwin.close(stderrPipe.writeFD)

    #expect(exitCode == 0)
    let messages = try decodeNDJSONLines(readAllFD(stdoutPipe.readFD))
    #expect(messages.count == 100)
    #expect(messages.first?["id"] == .int(1))
    #expect(messages.last?["id"] == .int(100))
  }

  @Test func mcpCommandInterruptsBlockedStdoutWriteOnTaskCancellation() async throws {
    let stdinPipe = try PipePair.create()
    let stdoutPipe = try PipePair.create()
    let stderrPipe = try PipePair.create()

    defer {
      _ = Darwin.close(stdinPipe.readFD)
      _ = Darwin.close(stdinPipe.writeFD)
      _ = Darwin.close(stdoutPipe.readFD)
      _ = Darwin.close(stderrPipe.readFD)
    }

    // Pre-fill stdout pipe in non-blocking mode so any further write blocks until drained or shutdown.
    let oldFlags = Darwin.fcntl(stdoutPipe.writeFD, F_GETFL)
    _ = Darwin.fcntl(stdoutPipe.writeFD, F_SETFL, oldFlags | O_NONBLOCK)
    let filler = [UInt8](repeating: 0x20, count: 4096)
    while true {
      let n = filler.withUnsafeBytes { rawBuffer -> Int in
        guard let base = rawBuffer.baseAddress else { return -1 }
        return Darwin.write(stdoutPipe.writeFD, base, rawBuffer.count)
      }
      if n <= 0 { break }
    }
    _ = Darwin.fcntl(stdoutPipe.writeFD, F_SETFL, oldFlags)

    writeAllFD(stdinPipe.writeFD, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}\n")

    let runnerTask = Task<Int32, Never> {
      await AgentMCPCommand.run(
        options: CLIMCPOptions(),
        inputFD: stdinPipe.readFD,
        outputFD: stdoutPipe.writeFD,
        errorFD: stderrPipe.writeFD,
        installSignalHandlers: false,
        execute: { .success(id: $0.id) }
      )
    }

    try await Task.sleep(for: .milliseconds(60))
    runnerTask.cancel()
    let exitCode = await runnerTask.value
    _ = Darwin.close(stdoutPipe.writeFD)
    _ = Darwin.close(stderrPipe.writeFD)

    #expect(exitCode == 0)
  }

  @Test func mcpCommandConcurrentRunsRefcountSigpipeWithoutRace() async throws {
    async let first: Int32 = {
      let stdinPipe = try PipePair.create()
      let stdoutPipe = try PipePair.create()
      let stderrPipe = try PipePair.create()
      defer {
        _ = Darwin.close(stdinPipe.readFD)
        _ = Darwin.close(stdinPipe.writeFD)
        _ = Darwin.close(stderrPipe.readFD)
      }
      _ = Darwin.close(stdoutPipe.readFD)
      writeAllFD(stdinPipe.writeFD, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}\n")
      let code = await AgentMCPCommand.run(
        options: CLIMCPOptions(),
        inputFD: stdinPipe.readFD,
        outputFD: stdoutPipe.writeFD,
        errorFD: stderrPipe.writeFD,
        installSignalHandlers: false,
        execute: { .success(id: $0.id) }
      )
      _ = Darwin.close(stdoutPipe.writeFD)
      _ = Darwin.close(stderrPipe.writeFD)
      return code
    }()

    async let second: Int32 = {
      let stdinPipe = try PipePair.create()
      let stdoutPipe = try PipePair.create()
      let stderrPipe = try PipePair.create()
      defer {
        _ = Darwin.close(stdinPipe.readFD)
        _ = Darwin.close(stdoutPipe.readFD)
        _ = Darwin.close(stderrPipe.readFD)
      }
      writeAllFD(stdinPipe.writeFD, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}\n")
      _ = Darwin.close(stdinPipe.writeFD)
      let code = await AgentMCPCommand.run(
        options: CLIMCPOptions(),
        inputFD: stdinPipe.readFD,
        outputFD: stdoutPipe.writeFD,
        errorFD: stderrPipe.writeFD,
        installSignalHandlers: false,
        execute: { .success(id: $0.id) }
      )
      _ = Darwin.close(stdoutPipe.writeFD)
      _ = Darwin.close(stderrPipe.writeFD)
      return code
    }()

    let (code1, code2) = try await (first, second)
    #expect(code1 == 0)
    #expect(code2 == 0)
  }

  @Test func mcpRunDefaultMCPDownloadMaterializesUntrustedAndDataAndFailsClosedOnMalformed()
    async throws
  {
    struct MockRPCClient: ShaarRPCClient {
      let handler: @Sendable (AgentRPCRequest, Duration) async throws -> AgentRPCResponse

      func send(_ request: AgentRPCRequest, timeout: Duration) async throws -> AgentRPCResponse {
        try await handler(request, timeout)
      }
    }

    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("shaar-mcp-dl-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let outUntrusted = tempDir.appendingPathComponent("from-untrusted.bin").path
    let outData = tempDir.appendingPathComponent("from-data.bin").path
    let outMalformed = tempDir.appendingPathComponent("malformed.bin").path
    let outNonString = tempDir.appendingPathComponent("non-string.bin").path
    let outNonStringUntrusted = tempDir.appendingPathComponent("non-string-untrusted.bin").path

    final class WrittenFilesBox: Sendable {
      private let state = Mutex<[(path: String, data: Data)]>([])
      func append(path: String, data: Data) {
        state.withLock { $0.append((path: path, data: data)) }
      }
      func all() -> [(path: String, data: Data)] {
        state.withLock { $0 }
      }
    }
    let writtenFiles = WrittenFilesBox()

    let stdinPipe = try PipePair.create()
    let stdoutPipe = try PipePair.create()
    let stderrPipe = try PipePair.create()
    defer {
      _ = Darwin.close(stdinPipe.readFD)
      _ = Darwin.close(stdoutPipe.readFD)
      _ = Darwin.close(stderrPipe.readFD)
    }

    func encodeJSONString(_ value: String) throws -> String {
      String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    let lines = [
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\"}}",
      "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}",
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"shaar_wait_download\",\"arguments\":{\"tabId\":\"t-untrusted\",\"saveAs\":\(try encodeJSONString(outUntrusted))}}}",
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"shaar_wait_download\",\"arguments\":{\"tabId\":\"t-data\",\"saveAs\":\(try encodeJSONString(outData))}}}",
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"shaar_wait_download\",\"arguments\":{\"tabId\":\"t-malformed\",\"saveAs\":\(try encodeJSONString(outMalformed))}}}",
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/call\",\"params\":{\"name\":\"shaar_wait_download\",\"arguments\":{\"tabId\":\"t-nonstring\",\"saveAs\":\(try encodeJSONString(outNonString))}}}",
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"tools/call\",\"params\":{\"name\":\"shaar_wait_download\",\"arguments\":{\"tabId\":\"t-nonstring-untrusted\",\"saveAs\":\(try encodeJSONString(outNonStringUntrusted))}}}",
    ]
    writeAllFD(stdinPipe.writeFD, lines.joined(separator: "\n") + "\n")
    _ = Darwin.close(stdinPipe.writeFD)

    let untrustedB64 = Data("hello-untrusted".utf8).base64EncodedString()
    let dataB64 = Data("hello-data".utf8).base64EncodedString()

    let exitCode = await ShaarCLIRunner.runDefaultMCP(
      options: CLIMCPOptions(profileSelector: "work"),
      clientFactory: {
        MockRPCClient { request, _ in
          switch request.params["tabId"]?.stringValue {
          case "t-untrusted":
            return .success(
              id: request.id,
              data: .object(["downloadId": .string("dl-u"), "state": .string("completed")]),
              untrusted: .object([
                "dataBase64": .string(untrustedB64),
                "filename": .string("doc.bin"),
              ]))
          case "t-data":
            return .success(
              id: request.id,
              data: .object([
                "downloadId": .string("dl-d"),
                "contentBase64": .string(dataB64),
              ]))
          case "t-malformed":
            return .success(
              id: request.id,
              data: .object(["downloadId": .string("dl-bad")]),
              untrusted: .object(["dataBase64": .string("!!!not-valid-base64!!!")]))
          case "t-nonstring":
            return .success(
              id: request.id,
              data: .object([
                "downloadId": .string("dl-ns"),
                "contentBase64": .int(12345),
              ]))
          case "t-nonstring-untrusted":
            return .success(
              id: request.id,
              data: .object(["downloadId": .string("dl-nsu")]),
              untrusted: .object(["dataBase64": .bool(true)]))
          default:
            return .success(id: request.id)
          }
        }
      },
      stderrWriter: { _ in },
      inputFD: stdinPipe.readFD,
      outputFD: stdoutPipe.writeFD,
      errorFD: stderrPipe.writeFD,
      installSignalHandlers: false,
      downloadFileWriter: { data, path in
        writtenFiles.append(path: path, data: data)
      }
    )
    _ = Darwin.close(stdoutPipe.writeFD)
    _ = Darwin.close(stderrPipe.writeFD)

    #expect(exitCode == .ok)
    let messages = try decodeNDJSONLines(readAllFD(stdoutPipe.readFD))
    let byID = Dictionary(
      uniqueKeysWithValues: messages.compactMap { msg -> (Int64, JSONValue)? in
        guard let id = msg["id"]?.intValue else { return nil }
        return (id, msg)
      })

    // 1) untrusted.dataBase64 materialized and stripped from untrusted content.
    #expect(byID[2]?["result"]?["isError"] == .bool(false))
    let untrustedBlock = try #require(byID[2]?["result"]?["content"]?[1]?["text"]?.stringValue)
    #expect(untrustedBlock.contains("doc.bin"))
    #expect(!untrustedBlock.contains(untrustedB64))

    // 2) data.contentBase64 materialized.
    #expect(byID[3]?["result"]?["isError"] == .bool(false))

    // 3-5) Malformed and non-string base64 fail closed (isError == true, structuredContent.ok == false).
    for failID: Int64 in [4, 5, 6] {
      let result = try #require(byID[failID]?["result"])
      #expect(result["isError"] == .bool(true), "Expected isError=true for id \(failID)")
      #expect(
        result["structuredContent"]?["ok"] == .bool(false),
        "Expected ok=false for id \(failID)")
    }

    let files = writtenFiles.all()
    #expect(files.count == 2)
    #expect(files.contains { $0.data == Data("hello-untrusted".utf8) })
    #expect(files.contains { $0.data == Data("hello-data".utf8) })
  }

  @Test func mcpExecuteMCPRequestUploadFailsClosedOnMissingNonArrayEmptyOrNonStringPaths()
    async throws
  {
    final class BoolBox: Sendable {
      private let state = Mutex<Bool>(false)
      func set() { state.withLock { $0 = true } }
      func value() -> Bool { state.withLock { $0 } }
    }

    struct FailIfCalledRPCClient: ShaarRPCClient {
      let called: BoolBox
      func send(_ request: AgentRPCRequest, timeout: Duration) async throws -> AgentRPCResponse {
        called.set()
        return .success(id: request.id)
      }
    }

    let invalidParamsList: [[String: JSONValue]] = [
      // Missing paths
      ["tabId": .string("t1"), "ref": .string("@e1"), "snapshotGen": .string("g1")],
      // Non-array paths
      ["tabId": .string("t1"), "paths": .string("/tmp/file.txt")],
      // Empty paths array
      ["tabId": .string("t1"), "paths": .array([])],
      // Non-string element inside paths array
      ["tabId": .string("t1"), "paths": .array([.string("/tmp/ok.txt"), .int(99)])],
    ]

    for (index, params) in invalidParamsList.enumerated() {
      let called = BoolBox()
      let request = AgentRPCRequest(
        id: .int(Int64(index + 1)),
        method: .upload,
        profileSelector: "work",
        params: params)
      let response = await ShaarCLIRunner.executeMCPRequest(
        request,
        clientFactory: { FailIfCalledRPCClient(called: called) },
        pathCanonicalizer: { $0 })
      #expect(response.ok == false, "Expected fail-closed response for case \(index)")
      #expect(response.error?.code == .invalidArgument)
      #expect(called.value() == false, "Server must not be called for invalid upload")
    }

    // Valid string paths canonicalize and forward cleanly.
    final class PathsBox: Sendable {
      private let state = Mutex<[JSONValue]>([])
      func set(_ paths: [JSONValue]) { state.withLock { $0 = paths } }
      func value() -> [JSONValue] { state.withLock { $0 } }
    }
    let forwardedPaths = PathsBox()
    struct RecordingClient: ShaarRPCClient {
      let forwardedPaths: PathsBox
      func send(_ request: AgentRPCRequest, timeout: Duration) async throws -> AgentRPCResponse {
        if case .array(let paths) = request.params["paths"] {
          forwardedPaths.set(paths)
        }
        return .success(id: request.id)
      }
    }
    let validReq = AgentRPCRequest(
      id: .int(10),
      method: .upload,
      profileSelector: "work",
      params: ["tabId": .string("t1"), "paths": .array([.string("relative.txt")])])
    let okResp = await ShaarCLIRunner.executeMCPRequest(
      validReq,
      clientFactory: { RecordingClient(forwardedPaths: forwardedPaths) },
      pathCanonicalizer: { "/canonical/\($0)" })
    #expect(okResp.ok == true)
    #expect(forwardedPaths.value() == [.string("/canonical/relative.txt")])
  }
}
