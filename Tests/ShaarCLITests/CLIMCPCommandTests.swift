// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation
import ShaarAgentProtocol
import Synchronization
import Testing

@testable import ShaarCLI

private final class Shared<Value: Sendable>: Sendable {
  private let stored: Mutex<Value>

  init(_ value: Value) { stored = Mutex(value) }

  var value: Value { stored.withLock { $0 } }

  func change(_ body: (inout Value) -> Void) { stored.withLock { body(&$0) } }
}

/// Stands in for the connection to the app.
private struct InventedApp: ShaarRPCClient {
  let requests = Shared<[AgentRPCRequest]>([])
  let timeouts = Shared<[Duration]>([])
  var answer: @Sendable (AgentRPCRequest) async throws -> AgentRPCResponse = {
    .success(id: $0.id)
  }

  func send(_ request: AgentRPCRequest, timeout: Duration) async throws -> AgentRPCResponse {
    requests.change { $0.append(request) }
    timeouts.change { $0.append(timeout) }
    return try await answer(request)
  }
}

/// `shaar mcp` with a pipe as its standard input.
private struct MCPSession {
  let app: InventedApp
  let input = Pipe()
  let output = Shared<[JSONValue]>([])
  let files = Shared<[String: Data]>([:])
  let end: Task<AgentExitCode, Never>

  init(
    _ arguments: [String] = [], app: InventedApp = InventedApp(),
    write: (@Sendable (Data) throws -> Void)? = nil
  ) {
    self.app = app
    let runner = ShaarCLIRunner(
      environment: [:], clientFactory: { _ in app },
      stdoutWriter: write ?? { [output] line in
        guard !line.isEmpty else { return }
        let answer = try JSONDecoder().decode(JSONValue.self, from: line)
        output.change { $0.append(answer) }
      },
      pathCanonicalizer: { $0 + "#checked" },
      downloadFileWriter: { [files] data, path in files.change { $0[path] = data } },
      mcpInput: input.fileHandleForReading.fileDescriptor)
    end = Task { await runner.run(arguments: ["mcp"] + arguments) }
  }

  func say(_ text: String) { input.fileHandleForWriting.write(Data(text.utf8)) }

  func greet() {
    say(
      #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#)
    say("\n" + #"{"jsonrpc":"2.0","method":"notifications/initialized"}"# + "\r\n\r\n \n")
  }

  func call(_ tool: String, _ arguments: String = "{}", id: Int = 1) {
    say(
      #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(arguments)}}"#
        + "\n")
  }

  /// Waits for this many answers after the greeting and returns the last.
  func answer(_ count: Int = 1) async throws -> JSONValue {
    for _ in 0..<2_000 where output.value.count <= count {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(output.value.count == count + 1)
    return try #require(output.value.last)
  }

  func close() async throws -> AgentExitCode {
    try input.fileHandleForWriting.close()
    return await end.value
  }
}

private func errorCode(_ answer: JSONValue) -> String? {
  answer["result"]?["structuredContent"]?["error"]?["code"]?.stringValue
}

@Suite(.timeLimit(.minutes(1))) struct CLIMCPCommandTests {
  @Test func aConversationOverPipes() async throws {
    let session = MCPSession(["--profile", "Sample"])
    session.greet()
    session.call("shaar_list_tabs")
    let answer = try await session.answer()
    #expect(answer["id"] == .int(1))
    #expect(answer["result"]?["isError"] == .bool(false))
    #expect(session.app.requests.value.map(\.profileSelector) == ["Sample"])
    #expect(try await session.close() == .ok)
  }

  @Test func aReadOnlyServerSendsNoClick() async throws {
    let session = MCPSession(["--profile", "Sample", "--read-only"])
    session.greet()
    session.call("shaar_click", #"{"tabId":"t","ref":"@e1","snapshotGen":"3"}"#)
    #expect(errorCode(try await session.answer()) == "permissionDenied")
    #expect(session.app.requests.value.isEmpty)
    _ = try await session.close()
  }

  @Test func whenTheProgramIsGoneItsCallsStop() async throws {
    let stopped = Shared(false)
    let session = MCPSession(
      app: InventedApp { request in
        do { try await Task.sleep(for: .seconds(60)) } catch { stopped.change { $0 = true } }
        return .success(id: request.id)
      })
    session.greet()
    session.call("shaar_status")
    for _ in 0..<2_000 where session.app.requests.value.isEmpty {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(try await session.close() == .ok)
    #expect(stopped.value)
    #expect(session.output.value.count == 1)
  }

  @Test func whenNobodyReadsTheAnswersTheServerEnds() async throws {
    let session = MCPSession(write: { _ in throw CocoaError(.fileWriteUnknown) })
    session.greet()
    #expect(await session.end.value == .internalError)
  }

  @Test func theUserHasTimeToAnswerAQuestion() async throws {
    let session = MCPSession(["--profile", "Sample"])
    session.greet()
    session.call("shaar_click", #"{"tabId":"t","ref":"@e1","snapshotGen":"3"}"#)
    _ = try await session.answer()
    session.call("shaar_wait", #"{"tabId":"t","text":"a","timeoutMs":120000}"#)
    _ = try await session.answer(2)
    let timeouts = session.app.timeouts.value
    try #require(timeouts.count == 2)
    #expect(timeouts[0] > ShaarSocketClient.defaultInteractiveApprovalTimeout)
    #expect(timeouts[1] > timeouts[0] + .seconds(119))
    _ = try await session.close()
  }

  @Test func pathsAreCheckedBeforeTheyAreSent() async throws {
    let session = MCPSession(["--profile", "Sample"])
    session.greet()
    let upload = #"{"tabId":"t","ref":"@e1","snapshotGen":"3","paths":["PATH"]}"#
    session.call("shaar_upload", upload.replacing("PATH", with: "/a/b.txt"))
    _ = try await session.answer()
    #expect(
      session.app.requests.value.last?.params["paths"] == .array([.string("/a/b.txt#checked")]))

    session.call("shaar_upload", upload.replacing("PATH", with: "b.txt"))
    #expect(errorCode(try await session.answer(2)) == "invalidArgument")
    session.call("shaar_wait_download", #"{"saveAs":"b.txt"}"#)
    #expect(errorCode(try await session.answer(3)) == "invalidArgument")
    session.call("shaar_wait_download", #"{"saveAs":"/System/b.txt"}"#)
    #expect(errorCode(try await session.answer(4)) == "fileAccessRefused")
    #expect(session.app.requests.value.count == 1)
    _ = try await session.close()
  }

  @Test func aDownloadIsSavedAndTheProgramSeesNoFileContent() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let content = Shared("aGVsbG8=")
    let session = MCPSession(
      ["--profile", "Sample"],
      app: InventedApp { request in
        .success(id: request.id, untrusted: .object(["dataBase64": .string(content.value)]))
      })
    session.greet()
    session.call("shaar_wait_download", #"{"saveAs":"\#(folder.path)/a.txt"}"#)
    #expect(!"\(try await session.answer())".contains("aGVsbG8="))
    #expect(Array(session.files.value.values) == [Data("hello".utf8)])

    content.change { $0 = "not base64" }
    session.call("shaar_wait_download", #"{"saveAs":"\#(folder.path)/b.txt"}"#)
    #expect(errorCode(try await session.answer(2)) == "internalError")
    #expect(session.files.value.count == 1)
    _ = try await session.close()
  }

  @Test func anErrorOfTheConnectionIsAnAnswer() async throws {
    let session = MCPSession(
      app: InventedApp { _ in throw ShaarSocketClientError.serverClosedConnection })
    session.greet()
    session.call("shaar_status")
    #expect(try await session.answer()["result"]?["isError"] == .bool(true))
    _ = try await session.close()
  }

  @Test(arguments: [["--timeout", "5s"], ["--pretty"], ["--no-prompt"], ["extra"], ["--force"]])
  func anOptionWithoutAnEffectIsAnError(arguments: [String]) {
    #expect(throws: CLIArgumentError.self) {
      try CLIArgumentParser(environment: [:]).parse(["mcp"] + arguments)
    }
  }

  @Test func theOptionsOfTheCommandLine() throws {
    let parser = CLIArgumentParser(environment: ["SHAAR_PROFILE": "Sample", "SHAAR_TIMEOUT": "5s"])
    let plain = try parser.parse(["mcp"])
    #expect(plain.command == .mcp(readOnly: false))
    #expect(plain.global.profileSelector == "Sample")
    let other = try parser.parse(["mcp", "--profile", "Other", "--read-only", "--socket", "/a"])
    #expect(other.command == .mcp(readOnly: true))
    #expect(other.global.profileSelector == "Other")
    #expect(other.global.socketPath == "/a")
  }

  // MARK: - Lines

  @Test func aLongLineIsSkippedAndTheNextOneIsRead() async throws {
    let pipe = Pipe()
    let long = String(repeating: "a", count: 200_000)
    let text = "first\n" + long + "\n\n" + String(repeating: "b", count: 100_000) + "\nlast"
    async let writing: Void = onOwnThread {
      pipe.fileHandleForWriting.write(Data(text.utf8))
      try pipe.fileHandleForWriting.close()
    }
    var reader = CLILineReader(
      fd: pipe.fileHandleForReading.fileDescriptor, maxLineBytes: 100_000)
    #expect(await reader.next() == .complete(Data("first".utf8)))
    #expect(await reader.next() == .tooLong)
    #expect(await reader.next() == .complete(Data(repeating: 0x62, count: 100_000)))
    #expect(await reader.next() == nil)
    try await writing
  }

  @Test func aLineThatArrivesInPiecesIsOneLine() async throws {
    let pipe = Pipe()
    let descriptor = pipe.fileHandleForReading.fileDescriptor
    _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
    let writing = Task.detached {
      for piece in ["one ", "li", "ne\nsecond\n"] {
        try await Task.sleep(for: .milliseconds(20))
        pipe.fileHandleForWriting.write(Data(piece.utf8))
      }
    }
    var reader = CLILineReader(fd: descriptor, maxLineBytes: 100)
    #expect(await reader.next() == .complete(Data("one line".utf8)))
    #expect(await reader.next() == .complete(Data("second".utf8)))
    try await writing.value
  }
}
