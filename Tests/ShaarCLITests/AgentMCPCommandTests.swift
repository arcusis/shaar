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

    let options = AgentMCPOptions(
      profile: "alice@example.com",
      readOnly: true,
      serverVersion: "0.4.0",
      verbose: true
    )

    let exitCode = await AgentMCPCommand.run(
      options: options,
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

    let options = AgentMCPOptions(maxLineBytes: 256)
    let exitCode = await AgentMCPCommand.run(
      options: options,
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
      options: AgentMCPOptions(verbose: true),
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
        options: AgentMCPOptions(profile: "work"),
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

  @Test func mcpCommandOptionsParseAndRouteDiagnosticsToStderrOnly() async throws {
    let parsed = try AgentMCPOptions.parse(
      ["--profile", "work", "--read-only", "--channel=preview", "--verbose"],
      serverVersion: "1.2.3",
      environment: [:]
    )
    #expect(parsed.profile == "work")
    #expect(parsed.readOnly == true)
    #expect(parsed.channel == "preview")
    #expect(parsed.verbose == true)
    #expect(parsed.serverVersion == "1.2.3")
    #expect(parsed.maxLineBytes == 8 * 1024 * 1024)

    // --help prints to stderr only and returns exit code 0.
    let helpIn = try PipePair.create()
    let helpOut = try PipePair.create()
    let helpErr = try PipePair.create()
    defer {
      _ = Darwin.close(helpIn.readFD)
      _ = Darwin.close(helpIn.writeFD)
      _ = Darwin.close(helpOut.readFD)
      _ = Darwin.close(helpErr.readFD)
    }

    let helpCode = await AgentMCPCommand.run(
      arguments: ["--help"],
      inputFD: helpIn.readFD,
      outputFD: helpOut.writeFD,
      errorFD: helpErr.writeFD,
      installSignalHandlers: false,
      execute: { .success(id: $0.id) }
    )
    _ = Darwin.close(helpOut.writeFD)
    _ = Darwin.close(helpErr.writeFD)

    #expect(helpCode == 0)
    #expect(readAllFD(helpOut.readFD).isEmpty)
    let helpText = try #require(String(data: readAllFD(helpErr.readFD), encoding: .utf8))
    #expect(helpText.contains("Usage: shaar mcp"))

    // Unknown flag prints to stderr only and returns usage error exit code 2.
    let errIn = try PipePair.create()
    let errOut = try PipePair.create()
    let errErr = try PipePair.create()
    defer {
      _ = Darwin.close(errIn.readFD)
      _ = Darwin.close(errIn.writeFD)
      _ = Darwin.close(errOut.readFD)
      _ = Darwin.close(errErr.readFD)
    }

    let errCode = await AgentMCPCommand.run(
      arguments: ["--bogus-flag"],
      inputFD: errIn.readFD,
      outputFD: errOut.writeFD,
      errorFD: errErr.writeFD,
      installSignalHandlers: false,
      execute: { .success(id: $0.id) }
    )
    _ = Darwin.close(errOut.writeFD)
    _ = Darwin.close(errErr.writeFD)

    #expect(errCode == AgentExitCode.usageError.rawValue)
    #expect(readAllFD(errOut.readFD).isEmpty)
    let errText = try #require(String(data: readAllFD(errErr.readFD), encoding: .utf8))
    #expect(errText.contains("--bogus-flag"))

    // Invalid option values must not echo raw values (prevents email leakage on --profile).
    let invalidProfileError = AgentMCPOptionsError.invalidValue(
      flag: "--profile", value: "secret@example.com")
    #expect(!invalidProfileError.message.contains("secret@example.com"))
    #expect(invalidProfileError.message.contains("--profile"))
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
        options: AgentMCPOptions(),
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
        options: AgentMCPOptions(),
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
}
