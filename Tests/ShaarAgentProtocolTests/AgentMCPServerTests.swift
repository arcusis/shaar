// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization
import Testing

@testable import ShaarAgentProtocol

private final class Shared<Value: Sendable>: Sendable {
  private let stored: Mutex<Value>

  init(_ value: Value) { stored = Mutex(value) }

  var value: Value { stored.withLock { $0 } }

  func change(_ body: (inout Value) -> Void) { stored.withLock { body(&$0) } }
}

/// A server between an AI program, played by the test, and an invented app.
private struct Session {
  let server: AgentMCPServer
  let lines = Shared<[Data]>([])
  let requests = Shared<[AgentRPCRequest]>([])

  init(
    pinned: String? = nil, readOnly: Bool = false, maxLineBytes: Int = 1_000_000,
    maxCallsAtOnce: Int = 8, app: @escaping AgentMCPServer.Execute = { .success(id: $0.id) }
  ) {
    server = AgentMCPServer(
      configuration: AgentMCPConfiguration(
        serverVersion: "1.2.3", pinnedProfile: pinned, readOnly: readOnly,
        maxLineBytes: maxLineBytes, maxCallsAtOnce: maxCallsAtOnce),
      send: { [lines] line in lines.change { $0.append(line) } },
      execute: { [requests] request in
        requests.change { $0.append(request) }
        return await app(request)
      })
  }

  /// The answers so far, read back from the lines.
  func answers() throws -> [JSONValue] {
    try lines.value.map { try JSONDecoder().decode(JSONValue.self, from: $0) }
  }

  /// Sends a line and waits until everything it started has ended.
  @discardableResult
  func say(_ line: String) async throws -> JSONValue? {
    let before = lines.value.count
    await server.receive(Data(line.utf8))
    await server.waitForCalls()
    let new = try answers().dropFirst(before)
    #expect(new.count <= 1)
    return new.first
  }

  func ask(_ method: String, _ params: String = "{}", id: String = "1") async throws -> JSONValue {
    let line = #"{"jsonrpc":"2.0","id":\#(id),"method":"\#(method)","params":\#(params)}"#
    return try #require(try await say(line))
  }

  @discardableResult
  func greet(version: String = "2025-11-25") async throws -> JSONValue {
    let answer = try await ask("initialize", #"{"protocolVersion":"\#(version)"}"#)
    #expect(try await say(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
    return answer
  }

  func call(_ tool: String, _ arguments: String = "{}", id: String = "1") async throws -> JSONValue
  {
    try await ask("tools/call", #"{"name":"\#(tool)","arguments":\#(arguments)}"#, id: id)
  }

  func tools() async throws -> [String: JSONValue] {
    let list = try #require(try await ask("tools/list")["result"]?["tools"]?.arrayValue)
    return Dictionary(uniqueKeysWithValues: list.map { ($0["name"]?.stringValue ?? "", $0) })
  }
}

private func problem(_ answer: JSONValue?) -> Int64? { answer?["error"]?["code"]?.intValue }

/// The code of a refusal that the model gets to see.
private func refusal(_ answer: JSONValue) -> String? {
  guard answer["result"]?["isError"] == .bool(true) else { return nil }
  return answer["result"]?["structuredContent"]?["error"]?["code"]?.stringValue
}

/// Keeps calls open until the test lets them go, for at most ten seconds.
private final class Gate: Sendable {
  private let isOpen = Shared(false)

  func open() { isOpen.change { $0 = true } }

  func pass() async {
    let end = ContinuousClock.now + .seconds(10)
    while !isOpen.value && !Task.isCancelled && ContinuousClock.now < end {
      try? await Task.sleep(for: .milliseconds(2))
    }
  }
}

@Suite(.timeLimit(.minutes(1))) struct AgentMCPServerTests {
  // MARK: - The conversation

  @Test func nothingWorksBeforeTheGreetingIsComplete() async throws {
    let session = Session()
    #expect(try await session.ask("ping")["result"] == .object([:]))
    #expect(problem(try await session.ask("tools/list")) == -32600)
    #expect(problem(try await session.call("shaar_status")) == -32600)

    let greeting = try await session.ask("initialize", #"{"protocolVersion":"2025-06-18"}"#)
    #expect(greeting["result"]?["serverInfo"]?["version"] == .string("1.2.3"))
    #expect(greeting["result"]?["capabilities"]?["tools"]?["listChanged"] == .bool(false))
    #expect(problem(try await session.call("shaar_status")) == -32600)
    #expect(session.requests.value.isEmpty)

    try await session.say(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
    #expect(try await session.call("shaar_status")["result"]?["isError"] == .bool(false))
    #expect(problem(try await session.ask("initialize", #"{"protocolVersion":"x"}"#)) == -32600)
  }

  @Test(arguments: ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"])
  func theVersionOfTheProgramIsUsed(version: String) async throws {
    let session = Session()
    let greeting = try await session.greet(version: version)
    #expect(greeting["result"]?["protocolVersion"] == .string(version))
    let result = try await session.call("shaar_status")["result"]
    #expect((result?["structuredContent"] != nil) == (version >= "2025-06-18"))
  }

  @Test func anUnknownVersionGetsOneThatShaarKnows() async throws {
    let greeting = try await Session().greet(version: "2031-01-01")
    #expect(greeting["result"]?["protocolVersion"] == .string("2025-06-18"))
    #expect(problem(try await Session().ask("initialize")) == -32602)
  }

  @Test func theAnswerHasTheIdOfTheQuestion() async throws {
    let session = Session()
    for (sent, expected) in [("7", JSONValue.int(7)), (#""7""#, .string("7"))] {
      #expect(try await session.ask("ping", id: sent)["id"] == expected)
    }
  }

  @Test(arguments: [
    ("not json", -32700),
    (#"{"jsonrpc":"2.0","id":1,"id":2,"method":"ping"}"#, -32700),
    (#"[{"jsonrpc":"2.0","id":1,"method":"ping"}]"#, -32600),
    (#"{"jsonrpc":"1.0","id":1,"method":"ping"}"#, -32600),
    (#"{"jsonrpc":"2.0","id":1}"#, -32600),
    (#"{"jsonrpc":"2.0","id":null,"method":"ping"}"#, -32600),
    (#"{"jsonrpc":"2.0","id":1.5,"method":"ping"}"#, -32600),
    (#"{"jsonrpc":"2.0","id":1,"method":"ping","params":null}"#, -32602),
    (#"{"jsonrpc":"2.0","id":1,"method":"resources/list"}"#, -32601),
  ])
  func aWrongMessageIsAnError(line: String, code: Int64) async throws {
    #expect(problem(try await Session().say(line)) == code)
  }

  @Test func aNoteIsNeverAnswered() async throws {
    let session = Session()
    try await session.greet()
    #expect(try await session.say(#"{"jsonrpc":"2.0","method":"something/else"}"#) == nil)
    let call = #"{"jsonrpc":"2.0","method":"tools/call","params":{"name":"shaar_status"}}"#
    #expect(try await session.say(call) == nil)
    #expect(session.requests.value.isEmpty)
  }

  @Test func aLineThatIsTooLongIsNotRead() async throws {
    let session = Session(maxLineBytes: 100)
    let line =
      #"{"jsonrpc":"2.0","id":1,"method":"ping","params":{"a":"\#(String(repeating: "a", count: 100))"}}"#
    #expect(problem(try await session.say(line)) == -32600)
    await session.server.refuseTooLongLine()
    #expect(try session.answers().map { $0["id"] } == [.null, .null])
  }

  @Test func everyAnswerIsOneLine() async throws {
    let session = Session { request in
      .success(id: request.id, untrusted: .string("one\ntwo\r\n\u{2028}three\u{85}four"))
    }
    try await session.greet()
    _ = try await session.call("shaar_snapshot", #"{"profile":"Sample","tabId":"t"}"#)
    _ = try await session.ask(#"a\nb"#)
    _ = try await session.call("shaar_status", id: #""a\nb""#)
    for line in session.lines.value {
      #expect(line.last == 0x0A && line.dropLast().allSatisfy { $0 != 0x0A && $0 != 0x0D })
    }
  }

  // MARK: - Calls at the same time

  @Test func aCancelledCallStopsAndIsNotAnswered() async throws {
    let stopped = Shared(0)
    let session = Session { request in
      await Gate().pass()
      if Task.isCancelled { stopped.change { $0 += 1 } }
      return .success(id: request.id)
    }
    try await session.greet()
    let before = session.lines.value.count
    for id in ["5", #""five""#] {
      await session.server.receive(
        Data(
          #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"shaar_status"}}"#
            .utf8))
      try await session.say(
        #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":\#(id)}}"#)
    }
    #expect(stopped.value == 2)
    #expect(session.lines.value.count == before)
  }

  @Test func twoCallsCannotHaveTheSameIdAndOnlyAFewRunAtOnce() async throws {
    let gate = Gate()
    let session = Session(maxCallsAtOnce: 2) { request in
      await gate.pass()
      return .success(id: request.id)
    }
    try await session.greet()
    let before = session.lines.value.count
    for id in [1, 1, 2, 3] {
      await session.server.receive(
        Data(
          #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"shaar_status"}}"#
            .utf8))
    }
    #expect(try session.answers().dropFirst(before).map(problem) == [-32600, -32000])
    gate.open()
    await session.server.waitForCalls()
    let results = try session.answers().dropFirst(before + 2)
    #expect(results.compactMap { $0["id"]?.intValue }.sorted() == [1, 2])
    #expect(results.allSatisfy { $0["result"] != nil })
    #expect(session.requests.value.count == 2)
  }

  @Test func theEndOfTheProgramStopsItsCalls() async throws {
    let session = Session { request in
      await Gate().pass()
      return .success(id: request.id)
    }
    try await session.greet()
    await session.server.receive(
      Data(
        #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"shaar_status"}}"#.utf8))
    await session.server.cancelCalls()
    await session.server.waitForCalls()
    #expect(session.lines.value.count == 1)
  }

  // MARK: - What the user chose for this server

  @Test func aServerThatOnlyReadsRefusesEveryOtherTool() async throws {
    let session = Session(readOnly: true)
    try await session.greet()
    let offered = Set(try await session.tools().keys)
    #expect(
      offered == [
        "shaar_status", "shaar_list_profiles", "shaar_list_tabs", "shaar_list_windows",
        "shaar_snapshot", "shaar_wait", "shaar_screenshot", "shaar_list_downloads",
      ])
    for tool in AgentMCPTool.all where !offered.contains(tool.name) {
      let result = try await session.call(tool.name, Self.goodArguments(for: tool))["result"]
      #expect(result?["isError"] == .bool(true), "\(tool.name)")
      #expect(result?["structuredContent"]?["error"]?["code"] == .string("permissionDenied"))
    }
    #expect(session.requests.value.isEmpty)
  }

  @Test func aPinnedServerUsesOnlyTheProfileOfTheUser() async throws {
    let session = Session(pinned: "Sample profile")
    let greeting = try await session.greet()
    let tools = try await session.tools()
    #expect(tools.values.allSatisfy { $0["inputSchema"]?["properties"]?["profile"] == nil })
    #expect(!"\(greeting)\(tools)".contains("Sample profile"))

    _ = try await session.call("shaar_list_tabs")
    _ = try await session.call("shaar_list_tabs", #"{"profile":"Sample profile"}"#)
    #expect(session.requests.value.map(\.profileSelector) == ["Sample profile", "Sample profile"])

    let refused = try await session.call("shaar_list_tabs", #"{"profile":"Other"}"#)
    #expect(refused["result"]?["isError"] == .bool(true))
    #expect(!"\(refused)".contains("Sample profile"))
    #expect(session.requests.value.count == 2)
  }

  @Test func withoutAProfileNothingIsSent() async throws {
    let session = Session()
    try await session.greet()
    for tool in AgentMCPTool.all where tool.method.requiresProfile {
      let result = try await session.call(
        tool.name, Self.goodArguments(for: tool, withProfile: false))["result"]
      #expect(
        result?["structuredContent"]?["error"]?["code"] == .string("profileRequired"),
        "\(tool.name)")
    }
    #expect(session.requests.value.isEmpty)
  }

  // MARK: - The tools

  @Test func everyToolSendsItsArgumentsUnchanged() async throws {
    let session = Session()
    try await session.greet()
    for tool in AgentMCPTool.all {
      let arguments = Self.goodArguments(for: tool)
      _ = try await session.call(tool.name, arguments)
      let request = try #require(session.requests.value.last)
      var sent = try #require(
        try JSONDecoder().decode(JSONValue.self, from: Data(arguments.utf8)).objectValue)
      let profile = sent.removeValue(forKey: "profile")
      #expect(request.method == tool.method)
      #expect(request.params == sent, "\(tool.name)")
      #expect(request.profileSelector == profile?.stringValue, "\(tool.name)")
      #expect(request.unknownOption == nil, "\(tool.name)")
    }
    #expect(session.requests.value.count == AgentMCPTool.all.count)
  }

  @Test func everyMethodHasOneToolWithExactlyTheOptionsShaarReads() {
    #expect(Set(AgentMCPTool.all.map(\.name)).count == AgentMCPTool.all.count)
    #expect(
      AgentMCPTool.all.map(\.method.rawValue).sorted()
        == AgentMethod.allCases.map(\.rawValue).sorted())
    for tool in AgentMCPTool.all {
      let offered = Set(tool.arguments.keys).subtracting(["profile"])
      #expect(
        offered == tool.method.options, "\(tool.name)")
      #expect(tool.arguments["profile"] != nil || !tool.method.requiresProfile)
      #expect(Set(tool.required).isSubset(of: tool.arguments.keys))
    }
  }

  @Test func theListSaysWhatAToolTakesAndDoes() async throws {
    let session = Session()
    try await session.greet()
    let tools = try await session.tools()
    #expect(tools.count == AgentMCPTool.all.count)
    let press = try #require(tools["shaar_press"])
    let schema = try #require(press["inputSchema"])
    #expect(schema["type"] == .string("object"))
    #expect(schema["additionalProperties"] == .bool(false))
    #expect(schema["required"] == .array([.string("tabId"), .string("key")]))
    #expect(
      schema["properties"]?["modifiers"]?["items"]?["enum"]
        == .array([.string("shift"), .string("control"), .string("alt")]))
    #expect(press["annotations"]?["readOnlyHint"] == .bool(false))
    #expect(press["annotations"]?["destructiveHint"] == .bool(true))
    let snapshot = tools["shaar_snapshot"]?["annotations"]
    #expect(snapshot?["readOnlyHint"] == .bool(true))
    #expect(snapshot?["openWorldHint"] == .bool(true))
    #expect(
      tools["shaar_wait"]?["inputSchema"]?["properties"]?["timeoutMs"]?["maximum"]
        == .int(120_000))
  }

  // MARK: - Wrong arguments

  @Test(arguments: [
    ("shaar_click", #"{"tabId":"t","ref":"@e1"}"#),
    ("shaar_click", #"{"tabId":"t","ref":"@e1","snapshotGen":3}"#),
    ("shaar_click", #"{"tabId":"t","ref":"@e1","snapshotGen":"3","button":"right"}"#),
    ("shaar_click", #"{"tabId":null,"ref":"@e1","snapshotGen":"3"}"#),
    ("shaar_click", #"{"tabId":"","ref":"@e1","snapshotGen":"3"}"#),
    ("shaar_click", #"{"tabId":"a\nb","ref":"@e1","snapshotGen":"3"}"#),
    ("shaar_click", #"{"tabId":"a\u202eb","ref":"@e1","snapshotGen":"3"}"#),
    ("shaar_open", #"{"url":"https://site.example","tabId":"t","newTab":true}"#),
    ("shaar_open", #"{"url":"https://site.example","newTab":"yes"}"#),
    ("shaar_fill", #"{"tabId":"t","ref":"@e1","snapshotGen":"3","value":"a\u0000b"}"#),
    ("shaar_press", #"{"tabId":"t","key":"a","ref":"@e1"}"#),
    ("shaar_press", #"{"tabId":"t","key":"a","modifiers":["meta"]}"#),
    ("shaar_press", #"{"tabId":"t","key":"a","modifiers":[]}"#),
    ("shaar_scroll", #"{"tabId":"t"}"#),
    ("shaar_scroll", #"{"tabId":"t","direction":"top"}"#),
    ("shaar_scroll", #"{"tabId":"t","direction":"up","ref":"@e1","snapshotGen":"3"}"#),
    ("shaar_scroll", #"{"tabId":"t","amountPx":5,"ref":"@e1","snapshotGen":"3"}"#),
    ("shaar_scroll", #"{"tabId":"t","direction":"up","amountPx":0}"#),
    ("shaar_wait", #"{"tabId":"t"}"#),
    ("shaar_wait", #"{"tabId":"t","selector":"a"}"#),
    ("shaar_wait", #"{"tabId":"t","text":"a","url":"b"}"#),
    ("shaar_wait", #"{"tabId":"t","loadState":"idle"}"#),
    ("shaar_wait", #"{"tabId":"t","text":"a","timeoutMs":120001}"#),
    ("shaar_upload", #"{"tabId":"t","ref":"@e1","snapshotGen":"3","paths":[1]}"#),
    ("shaar_upload", #"{"tabId":"t","ref":"@e1","snapshotGen":"3","paths":"/a"}"#),
    ("shaar_close_window", #"{"windowId":"w","force":true}"#),
    ("shaar_status", #"{"verbose":true}"#),
  ])
  func aCallThatDoesNotFitIsAResultTheModelCanCorrect(tool: String, arguments: String) async throws
  {
    let session = Session(pinned: "Sample")
    try await session.greet()
    #expect(refusal(try await session.call(tool, arguments)) == "invalidArgument")
    #expect(session.requests.value.isEmpty)
  }

  @Test(arguments: [("shaar_everything", "{}"), ("shaar_status", "null"), ("shaar_status", "[]")])
  func aCallWithoutAToolOrArgumentsIsAnError(tool: String, arguments: String) async throws {
    let session = Session(pinned: "Sample")
    try await session.greet()
    #expect(problem(try await session.call(tool, arguments)) == -32602)
    #expect(session.requests.value.isEmpty)
  }

  @Test(arguments: [
    "Command+w", "cmd+q", "Meta", "meta+a", "⌘c", "Super+l", "Control+Command+f", "ＣＭＤ+q",
    "c\u{200B}md+q", "\u{E03D}",
  ])
  func noKeyCanReachTheMenusOfTheBrowser(key: String) async throws {
    let session = Session(pinned: "Sample")
    try await session.greet()
    #expect(
      refusal(try await session.call("shaar_press", #"{"tabId":"t","key":"\#(key)"}"#))
        == "invalidArgument")
    #expect(session.requests.value.isEmpty)
  }

  @Test func anEmptyTextClearsAFieldAndALongOneIsRefused() async throws {
    let session = Session(pinned: "Sample", maxLineBytes: 2_000_000)
    try await session.greet()
    func fill(_ value: String) async throws -> JSONValue {
      try await session.call(
        "shaar_fill", #"{"tabId":"t","ref":"@e1","snapshotGen":"3","value":"\#(value)"}"#)
    }
    _ = try await fill("")
    #expect(session.requests.value.last?.params["value"] == .string(""))
    let limit = AgentParameterLimits.maxFillValueUTF8Bytes
    #expect(
      refusal(try await fill(String(repeating: "a", count: limit + 1))) == "invalidArgument")
    #expect(session.requests.value.count == 1)
  }

  @Test func anErrorShowsNoControlCharacters() async throws {
    let session = Session(pinned: "Sample")
    try await session.greet()
    let result = try await session.call("shaar_status", #"{"\u001b[2J\u202e":1}"#)["result"]
    let messages = [
      result?["content"]?.arrayValue?.first?["text"],
      result?["structuredContent"]?["error"]?["message"],
      try await session.ask(#"\u001b[2J\u202e"#)["error"]?["message"],
    ]
    for message in messages {
      let message = try #require(message?.stringValue)
      #expect(!message.unicodeScalars.contains { $0 == "\u{1B}" || $0 == "\u{202E}" })
    }
  }

  @Test func anErrorOfTheAppIsAResultThatFailed() async throws {
    let session = Session(pinned: "Sample") { request in
      .failure(id: request.id, code: .engineError, message: "The page has changed.")
    }
    try await session.greet()
    let answer = try await session.call("shaar_list_tabs")
    #expect(answer["error"] == nil)
    #expect(answer["result"]?["isError"] == .bool(true))
  }

  // MARK: - Arguments that fit

  private static func goodArguments(for tool: AgentMCPTool, withProfile: Bool = true) -> String {
    let own =
      switch tool.method {
      case .status, .profiles, .windowsList: ""
      case .tabs: #""windowId":"w","agentOwnedOnly":true"#
      case .windowsCreate: #""url":"https://site.example""#
      case .windowsFocus, .windowsClose: #""windowId":"w""#
      case .open: #""url":"https://site.example","newTab":true"#
      case .snapshot: #""tabId":"t","maxBytes":1000,"includeIframes":true"#
      case .click: #""tabId":"t","ref":"@e1","snapshotGen":"3""#
      case .fill: #""tabId":"t","ref":"@e1","snapshotGen":"3","value":"one\ntwo""#
      case .press: #""tabId":"t","ref":"@e1","snapshotGen":"3","key":"a","modifiers":["shift"]"#
      case .scroll: #""tabId":"t","direction":"down","amountPx":300"#
      case .wait: #""tabId":"t","text":"Ready","timeoutMs":5000"#
      case .upload: #""tabId":"t","ref":"@e1","snapshotGen":"3","paths":["/a/b.txt"]"#
      case .screenshot: #""tabId":"t","fullPage":true"#
      case .downloadsList: #""limit":5"#
      case .downloadGet: #""downloadId":"d","saveAs":"/a/b.txt""#
      case .downloadWait: #""saveAs":"/a/b.txt","timeoutMs":5000"#
      case .closeTab: #""tabId":"t","force":true"#
      }
    guard withProfile, tool.method.requiresProfile else { return "{\(own)}" }
    return own.isEmpty ? #"{"profile":"Sample"}"# : #"{"profile":"Sample",\#(own)}"#
  }
}
