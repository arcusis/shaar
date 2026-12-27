// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol
  import Synchronization
  import Testing

  @testable import ArcusisBrowser
  @testable import ShaarCLI

  @MainActor
  @Suite struct AgentBatchTests {
    private let engine = FakeAgentEngine()
    private let pages: AgentPages
    private let service: AgentService
    private let session: AgentPageSession

    init() {
      let texts = AgentLongTexts()
      pages = AgentPages(engine: engine, texts: texts)
      service = AgentService(tabs: FakeAgentTabs(), page: pages, tools: pages, texts: texts)
      session = AgentPageSession(target: FakeAgentTabs.target, runtime: engine, document: nil)
    }

    private func ask(_ request: AgentRequest) async -> AgentResponse {
      await AgentPageSession.$current.withValue(session) { await service.answer(request) }
    }

    @Test func oneSocketRequestRunsBothActionsWithoutReadingAnOutline() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(
        path: "s\(UUID().uuidString.prefix(8))")
      let path = directory.appending(path: "control.sock").path
      let calls = Mutex<[AgentMethod]>([])
      let server = try #require(
        AgentServer(path: path) { request in
          calls.withLock { $0.append(request.method) }
          return await ask(request)
        })
      defer {
        server.stop()
        try? FileManager.default.removeItem(at: directory)
      }
      let connection = ShaarConnection(path: path)
      let tool = ShaarTool(answer: { await connection.answer($0) }, version: "1", serve: {})
      let output = await tool.run([
        "batch", "--tab=t", "--json",
        #"[{"action":"type","text":"A"},{"action":"type","text":"B"}]"#,
      ])
      let reply = try JSONDecoder().decode(JSONValue.self, from: Data(output.text.utf8))
      #expect(reply["result"]?["turn"]?["steps"]?.arrayValue?.count == 2)
      #expect(calls.withLock { $0 } == [.batch])
      #expect(engine.params(of: .key).compactMap { $0["text"] as? String } == ["A", "B"])
      #expect(engine.params(of: .accessibilityTree).isEmpty)
    }

    @Test func runsInOrderInOneTurnWithOnlyOneFinalRead() async throws {
      let first = await ask(AgentRequest(.snapshot, ["tab": "t"]))
      #expect(first.error == nil)
      engine.onCall = { [weak engine] call in
        if call.command == .insertText { engine?.value = "Ada" }
        if call.command == .key { engine?.scriptResult = true }
      }
      let actions: JSONValue = [
        ["action": "hover", "ref": "e1"],
        ["action": "fill", "ref": "e2", "value": "Ada"],
        ["action": "press", "key": "Enter"],
        ["action": "wait", "load": true],
        ["action": "scroll", "direction": "down"],
        ["action": "click", "point": "30,40"],
      ]
      let response = await ask(
        AgentRequest(.batch, ["tab": "t", "actions": actions, "diff": true]))
      let result = try #require(response.result?["turn"])
      #expect(result["done"] == true)
      #expect(
        result["steps"] == [
          ["action": "hover", "done": true],
          ["action": "fill", "done": true],
          ["action": "press", "done": true],
          ["action": "wait", "done": true],
          ["action": "scroll", "done": true],
          ["action": "click", "done": true],
        ])
      #expect(result["diff"] == true)
      #expect(result["snapshot"] == "~ 2 - textbox \"Mail\" [e2] focused value=\"Ada\"")
      #expect(engine.params(of: .accessibilityTree).count == 2)
      #expect(
        engine.inspections.map(\.method) == [
          "Runtime.evaluate", "Runtime.releaseObjectGroup", "Accessibility.getPartialAXTree",
          "Runtime.evaluate", "Runtime.releaseObjectGroup",
        ])
      #expect(
        engine.calls.map(\.command).filter { [.insertText, .key, .mouse].contains($0) }
          == [.mouse, .insertText, .key, .key, .mouse, .mouse])
      #expect(
        engine.params(of: .script).contains {
          $0["expression"] as? String == AgentPageScript.scroll(x: 0, y: 600)
        })
    }

    @Test func finalReadUsesTheExactSnapshotScope() async throws {
      engine.selectorReply = ["result": ["objectId": "match"]]
      engine.selectorElement = 1
      engine.visible = [5, 8]
      engine.text = "Static"
      var params: [String: JSONValue] = [
        "tab": "t", "interactive": true, "maxDepth": 0, "selector": "#form",
        "maxTokens": 128, "viewportOnly": true,
      ]
      let first = try #require(await ask(AgentRequest(.snapshot, params)).result?["turn"])
      #expect(first["snapshot"] == #"- button "Send" [e1]"#)
      params["actions"] = [["action": "type", "text": "A"]]
      params["diff"] = true
      let result = try #require(await ask(AgentRequest(.batch, params)).result?["turn"])
      #expect(result["diff"] == true)
      #expect(result["snapshot"] == "unchanged")
      params["diff"] = false
      params["snapshot"] = true
      let full = try #require(await ask(AgentRequest(.batch, params)).result?["turn"])
      #expect(full["snapshot"] == first["snapshot"])
      #expect(full["diff"] == nil)
    }

    @Test func rejectsInvalidBudgetBeforeActing() async {
      let response = await ask(
        AgentRequest(
          .batch,
          [
            "tab": "t", "actions": [["action": "type", "text": "x"]], "diff": true, "maxTokens": 0,
          ]))
      #expect(response.error?.code == .invalidArgument)
      #expect(engine.calls.isEmpty)
    }

    @Test(arguments: [true, false]) func stopsByDefaultAndCanContinue(stop: Bool) async throws {
      var params: [String: JSONValue] = [
        "tab": "t", "snapshot": true,
        "actions": [
          ["action": "type", "text": "a"], ["action": "click", "ref": "e404"],
          ["action": "type", "text": "b"],
        ],
      ]
      if !stop { params["stopOnError"] = false }
      let response = await ask(AgentRequest(.batch, params))
      let result = try #require(response.result?["turn"])
      #expect(result["done"] == false)
      #expect(result["steps"]?.arrayValue?.count == (stop ? 2 : 3))
      #expect(result["steps"]?[1]?["error"] == "elementNotFound")
      #expect(result["snapshot"]?.stringValue != nil)
      #expect(
        engine.params(of: .key).compactMap { $0["text"] as? String }
          == (stop ? ["a"] : ["a", "b"]))
    }

    @Test func reportsActionsEvenWhenFinalSnapshotFails() async {
      engine.failures = [.accessibilityTree]
      let response = await ask(
        AgentRequest(
          .batch,
          [
            "tab": "t", "actions": [["action": "type", "text": "x"]], "snapshot": true,
          ]))
      let result = response.result?["turn"]
      #expect(result?["done"] == false)
      #expect(result?["steps"]?[0]?["done"] == true)
      #expect(result?["snapshotError"] == "pageError")
    }

    @Test func rejectsTheWholeRequestBeforeChangingAnything() async {
      let response = await ask(
        AgentRequest(
          .batch,
          [
            "tab": "t", "stopOnError": false,
            "actions": [["action": "press", "key": "Tab"], ["action": "fill", "ref": "e1"]],
          ]))
      #expect(response.error?.code == .invalidArgument)
      #expect(response.error?.message.contains("Step 2") == true)
      #expect(engine.calls.isEmpty)
    }

    @Test func cancellationAlwaysStopsTheBatch() async {
      engine.onCall = { call in
        if call.command == .insertText { withUnsafeCurrentTask { $0?.cancel() } }
      }
      let response = await Task {
        await ask(
          AgentRequest(
            .batch,
            [
              "tab": "t", "stopOnError": false, "snapshot": true,
              "actions": [["action": "type", "text": "xy"], ["action": "press", "key": "Enter"]],
            ]))
      }.value
      #expect(response.error?.code == .timeout)
      #expect(engine.params(of: .key).isEmpty)
      #expect(engine.params(of: .accessibilityTree).isEmpty)
    }
  }
#endif
