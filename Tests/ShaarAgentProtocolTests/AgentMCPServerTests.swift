// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Synchronization
import Testing

@Suite struct AgentMCPServerTests {
  private final class Program: Sendable {
    private let lines = Mutex<[JSONValue]>([])

    var answers: [JSONValue] { lines.withLock { $0 } }

    func take(_ line: Data) {
      guard let value = try? JSONDecoder().decode(JSONValue.self, from: line) else { return }
      lines.withLock { $0.append(value) }
    }
  }

  private let program = Program()

  private func server(
    _ execute: @escaping AgentMCPServer.Execute = { _ in AgentResponse("done") }
  ) -> AgentMCPServer {
    AgentMCPServer(
      version: "1.2", instructions: "Short", guide: "Guide",
      send: { [program] in program.take($0) }, execute: execute)
  }

  private func say(_ text: String, to server: AgentMCPServer) async {
    await server.receive(Data(text.utf8))
    await server.waitForCalls()
  }

  @Test func listsTwoWebMCPToolsAndForwardsTypedArguments() async throws {
    let server = self.server { request in
      #expect(AgentCommand.of(request.method).problem(in: request.params) == nil)
      return AgentResponse(.object(request.params))
    }
    await say(#"{"id":1,"method":"tools/list"}"#, to: server)
    let tools = try #require(program.answers.first?["result"]?["tools"]?.arrayValue)
    let web = tools.filter { $0["name"]?.stringValue?.hasPrefix("shaar_webmcp_") == true }
    #expect(web.map { $0["name"] } == ["shaar_webmcp_list", "shaar_webmcp_call"])
    #expect(web.first?["annotations"]?["readOnlyHint"] == true)
    #expect(web.last?["annotations"] == nil)
    #expect(web.last?["inputSchema"]?["properties"]?["arguments"]?["type"] == "object")
    let args = #"{"tab":"t","name":"book","arguments":{"count":3}}"#
    let call = #"{"name":"shaar_webmcp_call","arguments":\#(args)}"#
    await say(#"{"id":2,"method":"tools/call","params":\#(call)}"#, to: server)
    let result = program.answers.last?["result"]?["content"]?[0]?["text"]?.stringValue
    #expect(result?.contains(#"{"count":3}"#) == true)
    #expect(result?.contains("webmcp: call") == true)
  }

  @Test(arguments: [
    #"{"name":"shaar_webmcp_list","arguments":{"tab":"t","name":"book"}}"#,
    #"{"name":"shaar_webmcp_call","arguments":{"tab":"t","name":"book","arguments":[]}}"#,
    #"{"name":"shaar_text","arguments":{"tab":"t","webmcp":"call","name":"book"}}"#,
    #"{"name":"shaar_screenshot","arguments":{"tab":"t","inline":true}}"#,
    #"{"name":"shaar_drag","arguments":{"tab":"t","point":"0,0","to":"1,2","steps":101}}"#,
  ])
  func rejectsInvalidMediaCommands(call: String) async {
    let server = self.server { _ in
      Issue.record("An invalid command reached the browser")
      return AgentResponse(.null)
    }
    await say(#"{"id":1,"method":"tools/call","params":\#(call)}"#, to: server)
    #expect(program.answers.last?["result"]?["isError"] == true)
  }

  @Test func aSpilledPictureIsAPath() async {
    let server = self.server { _ in AgentResponse(["path": "/tmp/result.png"]) }
    let call = #"{"name":"shaar_screenshot","arguments":{"tab":"t"}}"#
    await say(#"{"id":1,"method":"tools/call","params":\#(call)}"#, to: server)
    #expect(
      program.answers.last?["result"]?["content"] == [
        ["type": "text", "text": "path: /tmp/result.png"]
      ])
  }

  @Test func greets() async {
    await say(
      #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#,
      to: server())
    let result = program.answers.first?["result"]
    #expect(result?["protocolVersion"] == "2025-06-18")
    #expect(result?["capabilities"] == ["tools": ["listChanged": true]])
    #expect(result?["serverInfo"] == ["name": "shaar", "version": "1.2"])
    #expect(result?["instructions"] == "Short")
  }

  @Test func restoresHandoffStateAndEmitsToolsListChanged() async {
    let first = server()
    await say(
      #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","clientInfo":{"name":"Codex"}}}"#,
      to: first)
    let state = await first.handoffState
    #expect(
      state
        == AgentMCPServer.HandoffState(
          agent: "Codex", protocolVersion: "2025-06-18", initialized: true))

    let secondProgram = Program()
    let second = AgentMCPServer(
      version: "1.3", instructions: "Short", guide: "Guide",
      send: { secondProgram.take($0) },
      execute: { AgentResponse(["agent": .string($0.agent ?? "")]) },
      handoff: state)
    await second.notifyToolsListChanged()
    await say(
      #"{"id":2,"method":"tools/call","params":{"name":"shaar_status"}}"#,
      to: second)
    #expect(
      secondProgram.answers.first
        == ["jsonrpc": "2.0", "method": "notifications/tools/list_changed"])
    #expect(secondProgram.answers.last?["id"] == 2)
    #expect(secondProgram.answers.last?["result"]?["content"]?[0]?["text"] == "agent: Codex")
  }

  @Test func resolvesLegacy036ToolNames() async throws {
    let requests = Mutex<[AgentRequest]>([])
    let server = self.server { request in
      requests.withLock { $0.append(request) }
      return AgentResponse("done")
    }
    let legacyCases: [(String, AgentMethod)] = [
      ("shaar_folder_create", .folderCreate),
      ("shaar_folder_delete", .folderDelete),
      ("shaar_folder_rename", .folderRename),
      ("shaar_space_create", .spaceCreate),
      ("shaar_space_delete", .spaceDelete),
      ("shaar_space_change", .spaceChange),
      ("shaar_favorite_add", .favoriteAdd),
      ("shaar_favorite_move", .favoriteMove),
      ("shaar_favorite_remove", .favoriteRemove),
    ]
    for (index, (toolName, expectedMethod)) in legacyCases.enumerated() {
      let call: JSONValue = [
        "id": .int(Int64(index + 1)),
        "method": "tools/call",
        "params": ["name": .string(toolName), "arguments": [:]],
      ]
      await server.receive(try JSONEncoder().encode(call))
      await server.waitForCalls()
      let last = try #require(requests.withLock { $0.last })
      #expect(last.method == expectedMethod)
      #expect(program.answers.last?["error"] == nil)
    }
  }

  @Test func offersTheNewestVersionToAnUnknownOne() async {
    await say(
      #"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"1"}}"#,
      to: server())
    #expect(program.answers.first?["id"] == "a")
    #expect(program.answers.first?["result"]?["protocolVersion"] == "2025-11-25")
  }

  @Test func listsEveryCommandIndividuallyOrAsAnAction() async throws {
    await say(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#, to: server())
    let tools = try #require(program.answers.first?["result"]?["tools"]?.arrayValue)
    let groups = ["folder", "space", "favorite", "profile", "settings"]
    let singles = AgentCommand.cli.filter { command in
      !groups.contains { command.words.hasPrefix($0 + " ") }
    }
    #expect(tools.count == singles.count + groups.count + 1)
    let go = try #require(tools.first { $0["name"] == "shaar_goto" })
    #expect(go["inputSchema"]?["required"] == ["tab", "url"])
    #expect(
      go["inputSchema"]?["properties"]?["waitUntil"]?["enum"]
        == ["load", "domcontentloaded", "none"])
    let wait = try #require(tools.first { $0["name"] == "shaar_wait" })
    #expect(wait["inputSchema"]?["required"] == ["tab"])
    for name in ["hidden", "noText"] {
      #expect(wait["inputSchema"]?["properties"]?[name]?["type"] == "string")
      #expect(AgentCommand.of(.wait).problem(in: ["tab": "t", name: true]) != nil)
    }
    let names = tools.compactMap { $0["name"]?.stringValue }
    #expect(names.count == Set(names).count)
    #expect(tools.allSatisfy { $0["inputSchema"]?["additionalProperties"] == nil })
    for command in AgentCommand.cli {
      let words = command.words.split(separator: " ")
      if names.contains("shaar_" + words.joined(separator: "_")) { continue }
      let group = try #require(tools.first { $0["name"] == .string("shaar_" + words[0]) })
      let properties = try #require(group["inputSchema"]?["properties"])
      #expect(
        properties["action"]?["enum"]?.arrayValue?.contains(.string(String(words[1]))) == true)
      for option in command.options { #expect(properties[option.name] != nil) }
    }
    let upload = try #require(tools.first { $0["name"] == "shaar_upload" })
    #expect(upload["inputSchema"]?["required"] == ["tab", "ref", "files"])
    #expect(upload["inputSchema"]?["properties"]?["files"]?["items"] == ["type": "string"])
    #expect(upload["annotations"] == nil)
    let list = try #require(tools.first { $0["name"] == "shaar_tab_list" })
    #expect(list["annotations"]?["readOnlyHint"] == true)
  }

  @Test func routesGroupedToolsAndOlderNames() async throws {
    let requests = Mutex<[AgentRequest]>([])
    let server = self.server { request in
      requests.withLock { $0.append(request) }
      return AgentResponse(["key": "warnBeforeQuit", "value": false])
    }
    for command in AgentCommand.cli {
      let words = command.words.split(separator: " ").map(String.init)
      guard words.count == 2,
        ["settings", "profile", "space", "folder", "favorite"].contains(words[0])
      else { continue }
      let params: JSONValue = [
        "name": .string("shaar_" + words[0]), "arguments": ["action": .string(words[1])],
      ]
      let call: JSONValue = ["id": 1, "method": "tools/call", "params": params]
      await server.receive(try JSONEncoder().encode(call))
      await server.waitForCalls()
      let request = try #require(requests.withLock { $0.last })
      if words[0] == "settings" {
        let text = try #require(
          program.answers.last?["result"]?["content"]?[0]?["text"]?.stringValue)
        let json = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        #expect(json["value"] == false)
      }
      #expect(request.method == command.method)
      #expect(request.text("action") == command.action?.rawValue)
    }
    await say(
      #"{"id":1,"method":"tools/call","params":{"name":"shaar_folder_create","arguments":{"name":"Trips"}}}"#,
      to: server)
    #expect(requests.withLock { $0.last } == AgentRequest(.folderCreate, ["name": "Trips"]))
    for name in ["shaar_profiles", "shaar_profile", "shaar_settings"] {
      await say(
        #"{"id":2,"method":"tools/call","params":{"name":"\#(name)","arguments":{"action":"profileDelete"}}}"#,
        to: server)
      #expect(program.answers.last?["error"]?["code"] == -32602)
    }
  }

  @Test func passesACallOnWithTheNameOfTheProgram() async {
    let server = self.server {
      AgentResponse(["agent": .string($0.agent ?? ""), "tab": $0.params["tab"]!])
    }
    await say(
      #"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"example"}}}"#, to: server)
    await say(
      #"{"id":2,"method":"tools/call","params":{"name":"shaar_back","arguments":{"tab":"t"}}}"#,
      to: server)
    #expect(program.answers.last?["result"]?["content"]?[0]?["text"] == "agent: example\ntab: t")
  }

  @Test func givesTheGuideToWhoAsks() async {
    await say(#"{"id":1,"method":"tools/call","params":{"name":"shaar_guide"}}"#, to: server())
    #expect(program.answers.last?["result"]?["content"]?[0]?["text"] == "Guide")
  }

  @Test func givesAPictureAsAPicture() async {
    let server = self.server { _ in AgentResponse(["picture": "QUJD"]) }
    let call = #"{"name":"shaar_screenshot","arguments":{"tab":"t"}}"#
    await say(#"{"id":1,"method":"tools/call","params":\#(call)}"#, to: server)
    #expect(
      program.answers.last?["result"]?["content"]
        == [["type": "image", "data": "QUJD", "mimeType": "image/png"]])
  }

  @Test func describesScreenshotOptions() async throws {
    await say(#"{"id":1,"method":"tools/list"}"#, to: server())
    let tools = try #require(program.answers.first?["result"]?["tools"]?.arrayValue)
    let schema = try #require(tools.first { $0["name"] == "shaar_screenshot" }?["inputSchema"])
    #expect(schema["required"] == ["tab"])
    let properties = try #require(schema["properties"])
    #expect(properties["format"]?["enum"] == ["png", "jpeg", "webp"])
    #expect(properties["format"]?["default"] == "png")
    #expect(properties["quality"]?["type"] == "integer")
    #expect(properties["quality"]?["minimum"] == 1)
    #expect(properties["quality"]?["maximum"] == 100)
  }

  @Test(arguments: ["jpeg", "webp"])
  func returnsScreenshotBytesWithTheirMediaType(format: String) async {
    let server = self.server { request in
      #expect(request.text("format") == format)
      #expect(request.number("quality") == 73)
      return AgentResponse(["picture": "QUJD", "mimeType": .string("image/\(format)")])
    }
    let args = #"{"tab":"t","format":"\#(format)","quality":73}"#
    let call = #"{"name":"shaar_screenshot","arguments":\#(args)}"#
    await say(#"{"id":1,"method":"tools/call","params":\#(call)}"#, to: server)
    #expect(
      program.answers.last?["result"]?["content"]
        == [["type": "image", "data": "QUJD", "mimeType": .string("image/\(format)")]])
  }

  @Test(arguments: [
    #""format":"jpg""#, #""format":false"#, #""quality":80"#, #""format":"png","quality":1"#,
    #""format":"jpeg","quality":0"#, #""format":"webp","quality":101"#,
    #""format":"jpeg","quality":3.5"#, #""format":"webp","quality":"50""#,
    #""format":"jpeg","quality":true"#, #""format":"jpeg","quality":null"#,
  ])
  func rejectsInvalidScreenshotOptions(options: String) async {
    let server = self.server { _ in
      Issue.record("Invalid screenshot reached the browser")
      return AgentResponse(.null)
    }
    let call = #"{"name":"shaar_screenshot","arguments":{"tab":"t",\#(options)}}"#
    await say(#"{"id":1,"method":"tools/call","params":\#(call)}"#, to: server)
    #expect(program.answers.last?["result"]?["isError"] == true)
  }

  @Test func tellsTheModelWhatWentWrong() async {
    let server = self.server { _ in AgentResponse(AgentError(.tabNotFound, "Gone.")) }
    await say(#"{"id":1,"method":"tools/call","params":{"name":"shaar_back"}}"#, to: server)
    #expect(program.answers.last?["result"]?["isError"] == true)
    #expect(program.answers.last?["result"]?["content"]?[0]?["text"] == "tabNotFound: Gone.")
  }

  @Test func severalCallsRunAtOnceAndCanBeCancelled() async {
    let server = self.server { request in
      if request.method == .wait { try? await Task.sleep(for: .seconds(600)) }
      return AgentResponse("done")
    }
    await server.receive(
      Data(#"{"id":1,"method":"tools/call","params":{"name":"shaar_wait"}}"#.utf8))
    await server.receive(
      Data(#"{"id":2,"method":"tools/call","params":{"name":"shaar_status"}}"#.utf8))
    await say(
      #"{"method":"notifications/cancelled","params":{"requestId":1}}"#, to: server)
    #expect(program.answers.map { $0["id"] } == [2])
  }

  @Test func aWaitDoesNotBlockItsOwnTabOrCancellation() async throws {
    let (started, signal) = AsyncStream<Void>.makeStream()
    let server = self.server { request in
      if request.method == .wait {
        signal.yield()
        try? await Task.sleep(for: .seconds(3))
      }
      return AgentResponse("done")
    }
    let wait = #"{"name":"shaar_wait","arguments":{"tab":"a","text":"done"}}"#
    let click = #"{"name":"shaar_click","arguments":{"tab":"a","ref":"e1"}}"#
    await server.receive(Data(#"{"id":1,"method":"tools/call","params":\#(wait)}"#.utf8))
    var events = started.makeAsyncIterator()
    _ = await events.next()
    await server.receive(Data(#"{"id":2,"method":"tools/call","params":\#(click)}"#.utf8))
    await server.receive(Data(#"{"id":3,"method":"ping"}"#.utf8))
    let deadline = ContinuousClock.now + .seconds(2)
    while program.answers.count < 2, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(program.answers.contains { $0["id"] == 2 })
    #expect(program.answers.contains { $0["id"] == 3 })
    await say(#"{"method":"notifications/cancelled","params":{"requestId":1}}"#, to: server)
    #expect(program.answers.count == 2)
  }

  @Test func reusingAnIDDoesNotBlockThePreviousTab() async {
    let (finished, signal) = AsyncStream<Void>.makeStream()
    let server = self.server { request in
      if request.text("tab") == "b" {
        try? await Task.sleep(for: .seconds(2))
      } else if request.method == .forward {
        signal.yield()
      }
      return AgentResponse("done")
    }
    let first = #"{"name":"shaar_back","arguments":{"tab":"a"}}"#
    let second = #"{"name":"shaar_back","arguments":{"tab":"b"}}"#
    let third = #"{"name":"shaar_forward","arguments":{"tab":"a"}}"#
    await say(#"{"id":1,"method":"tools/call","params":\#(first)}"#, to: server)
    await server.receive(Data(#"{"id":1,"method":"tools/call","params":\#(second)}"#.utf8))
    await server.receive(Data(#"{"id":2,"method":"tools/call","params":\#(third)}"#.utf8))
    var events = finished.makeAsyncIterator()
    _ = await events.next()
    await say(#"{"method":"notifications/cancelled","params":{"requestId":1}}"#, to: server)
    #expect(program.answers.map { $0["id"] } == [1, 2])
  }

  @Test func callsForOneTabKeepTheirOrder() async {
    let done = Mutex<[String]>([])
    let server = self.server { request in
      let name = "\(request.method) \(request.text("tab") ?? "")"
      // The first one ends last, unless something waits for it.
      while request.method == .fill, done.withLock({ $0.count }) < 2 { await Task.yield() }
      done.withLock { $0.append(name) }
      return AgentResponse("done")
    }
    for (id, call) in ["fill a", "click a", "back b", "dialog a", "text a"].enumerated() {
      let parts = call.split(separator: " ")
      let params = #"{"name":"shaar_\#(parts[0])","arguments":{"tab":"\#(parts[1])"}}"#
      await server.receive(
        Data(#"{"id":\#(id),"method":"tools/call","params":\#(params)}"#.utf8))
    }
    await server.waitForCalls()
    let order = done.withLock { $0 }
    #expect(order.filter { $0 != "back b" && $0 != "dialog a" } == ["fill a", "click a", "text a"])
    #expect(Set(order.prefix(2)) == ["back b", "dialog a"])
  }

  @Test func aCallForManyTabsWaitsForAllOfThem() async {
    let done = Mutex<[AgentMethod]>([])
    let mayEnd = Mutex(false)
    let server = self.server { request in
      while request.method == .fill, !mayEnd.withLock({ $0 }) { await Task.yield() }
      done.withLock { $0.append(request.method) }
      return AgentResponse("done")
    }
    for call in [
      #"{"name":"shaar_fill","arguments":{"tab":"b"}}"#,
      #"{"name":"shaar_tab_close","arguments":{"tab":["a","b"]}}"#,
      #"{"name":"shaar_text","arguments":{"tab":"a"}}"#, #"{"name":"shaar_status"}"#,
    ].enumerated() {
      await server.receive(
        Data(#"{"id":\#(call.offset),"method":"tools/call","params":\#(call.element)}"#.utf8))
    }
    while done.withLock({ $0.isEmpty }) { await Task.yield() }
    mayEnd.withLock { $0 = true }
    await server.waitForCalls()
    #expect(done.withLock { $0 } == [.status, .fill, .tabClose, .text])
  }

  @Test func aCancelledCallIsNotDoneWhenItsTurnComes() async {
    let done = Mutex<[AgentMethod]>([])
    let mayEnd = Mutex(false)
    let server = self.server { request in
      while !mayEnd.withLock({ $0 }) { await Task.yield() }
      done.withLock { $0.append(request.method) }
      return AgentResponse("done")
    }
    for (id, name) in ["fill", "click", "back"].enumerated() {
      let params = #"{"name":"shaar_\#(name)","arguments":{"tab":"a"}}"#
      await server.receive(
        Data(#"{"id":\#(id),"method":"tools/call","params":\#(params)}"#.utf8))
    }
    await server.receive(
      Data(#"{"method":"notifications/cancelled","params":{"requestId":1}}"#.utf8))
    mayEnd.withLock { $0 = true }
    await server.waitForCalls()
    #expect(done.withLock { $0 } == [.fill, .back])
  }

  @Test(arguments: [
    (#"nonsense"#, -32600), (#"{"id":1,"method":"other"}"#, -32601),
    (#"{"id":1,"method":"tools/call","params":{"name":"other"}}"#, -32602),
  ])
  func refusesWhatItDoesNotKnow(line: String, code: Int64) async {
    await say(line, to: server())
    #expect(program.answers.first?["error"]?["code"]?.intValue == code)
  }

  @Test func answersNoNotification() async {
    await say(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, to: server())
    await say(#"{"id":1,"method":"ping"}"#, to: server())
    #expect(program.answers.count == 1)
  }

  @Test func describesBatchAndSnapshotOptions() async throws {
    await say(#"{"id":1,"method":"tools/list"}"#, to: server())
    let tools = try #require(program.answers.first?["result"]?["tools"]?.arrayValue)
    let batch = try #require(tools.first { $0["name"] == "shaar_batch" })
    #expect(batch["annotations"] == nil)
    #expect(batch["inputSchema"]?["required"] == ["tab", "actions"])
    let actions = try #require(batch["inputSchema"]?["properties"]?["actions"])
    #expect(actions["type"] == "array")
    #expect(actions["items"]?["required"] == ["action"])
    #expect(
      actions["items"]?["properties"]?["action"]?["enum"]?.arrayValue?.contains("fill") == true)
    let snapshot = try #require(tools.first { $0["name"] == "shaar_snapshot" })
    #expect(snapshot["annotations"]?["readOnlyHint"] == true)
    #expect(snapshot["inputSchema"]?["properties"]?["ref"]?["type"] == "string")
    for tool in [snapshot, batch] {
      let properties = try #require(tool["inputSchema"]?["properties"])
      #expect(properties["maxDepth"]?["type"] == "integer")
      #expect(properties["maxDepth"]?["minimum"] == 0)
      #expect(properties["maxTokens"]?["type"] == "integer")
      #expect(properties["maxTokens"]?["minimum"] == 1)
      #expect(properties["selector"]?["type"] == "string")
      #expect(properties["interactive"]?["type"] == "boolean")
      #expect(properties["viewportOnly"]?["type"] == "boolean")
      #expect(properties["diff"]?["type"] == "boolean")
    }
  }

  @Test func sendsTheEntireBatchAsOneRequest() async {
    let requests = Mutex<[AgentRequest]>([])
    let server = self.server { request in
      requests.withLock { $0.append(request) }
      return AgentResponse(["done": true])
    }
    await say(
      #"{"id":1,"method":"tools/call","params":{"name":"shaar_batch","arguments":{"tab":"t","actions":[{"action":"type","text":"A"},{"action":"press","key":"Enter"}],"diff":true,"maxTokens":128}}}"#,
      to: server)
    let sent = requests.withLock { $0 }
    #expect(
      sent == [
        AgentRequest(
          .batch,
          [
            "tab": "t",
            "actions": [["action": "type", "text": "A"], ["action": "press", "key": "Enter"]],
            "diff": true, "maxTokens": 128,
          ])
      ])
    #expect(program.answers.count == 1)
  }
}
