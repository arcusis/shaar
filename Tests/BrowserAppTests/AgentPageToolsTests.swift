// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import ChromiumBridge
  import Foundation
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  @MainActor @Suite struct AgentPageToolsTests {
    private static let first = AgentEngineTarget(tabID: "A", profileID: "P", windowID: "W")
    private static let second = AgentEngineTarget(tabID: "B", profileID: "P", windowID: "W")

    private let runtime = RecordingRuntime()
    private let texts = AgentLongTexts(partLength: 40)

    private func tools(idleTime: Duration = .seconds(300)) -> AgentPageTools {
      AgentPageTools(
        engine: ChromiumAgentEngine(runtime: runtime), runtime: runtime, texts: texts,
        idleTime: idleTime)
    }

    private func record(_ target: AgentEngineTarget, with tools: AgentPageTools) async throws {
      _ = try await tools.answer(AgentRequest(.console), in: target)
    }

    private func texts(in answer: JSONValue) -> [String?] {
      (answer["messages"]?.arrayValue ?? []).map { $0["text"]?.stringValue }
    }

    // MARK: Script

    @Test func aScriptGivesItsValue() async throws {
      runtime.scriptAnswer = ["result": ["type": "object", "value": ["a": [1, true, "x"]]]]
      let request = AgentRequest(.eval, ["script": "go()"])
      let answer = try await tools().answer(request, in: Self.first)
      #expect(answer == ["type": "object", "value": ["a": [1, true, "x"]]])
      #expect(runtime.scripts == ["go()"])
    }

    @Test func aScriptNeedsNoRecording() async throws {
      runtime.refuses = true
      runtime.scriptAnswer = ["result": ["type": "number", "value": 2]]
      let answer = try await tools().answer(AgentRequest(.eval, ["script": "1+1"]), in: Self.first)
      #expect(answer["value"] == 2)
      #expect(runtime.asked.isEmpty)
    }

    @Test func aScriptWithoutAValueSaysSo() async throws {
      runtime.scriptAnswer = ["result": ["type": "undefined"]]
      let answer = try await tools().answer(AgentRequest(.eval, ["script": "x"]), in: Self.first)
      #expect(answer == ["type": "undefined"])
      runtime.scriptAnswer = ["result": ["type": "number", "unserializableValue": "NaN"]]
      let number = try await tools().answer(AgentRequest(.eval, ["script": "x"]), in: Self.first)
      #expect(number == ["type": "number", "value": "NaN"])
    }

    @Test func aScriptThatFailsSaysWhy() async {
      runtime.scriptAnswer = [
        "result": ["type": "object"],
        "exceptionDetails": ["text": "Uncaught", "exception": ["description": "Error: no"]],
      ]
      await #expect(throws: AgentError(.pageError, "Error: no")) {
        try await tools().answer(AgentRequest(.eval, ["script": "x"]), in: Self.first)
      }
    }

    @Test func aLongValueIsCutAndTheRestCanBeRead() async throws {
      let list = Array(100..<120)
      runtime.scriptAnswer = ["result": ["type": "object", "value": list]]
      let answer = try await tools().answer(AgentRequest(.eval, ["script": "x"]), in: Self.first)
      let begin = try #require(answer["value"])
      #expect(begin["isCut"] == true)
      let more = try texts.answer(AgentRequest(.more, begin["more"]?.objectValue ?? [:]))
      let json = (begin["text"]?.stringValue ?? "") + (more["text"]?.stringValue ?? "")
      let whole = "[" + list.map(String.init).joined(separator: ",") + "]"
      #expect(whole.hasPrefix(json))
      #expect(json.count == 80)
    }

    // MARK: Console

    @Test func messagesAreThereFromTheFirstConsoleCommandOn() async throws {
      let tools = tools()
      try await record(Self.first, with: tools)
      runtime.log("one", in: "A")
      runtime.log("other tab", in: "B")
      let answer = try await tools.answer(AgentRequest(.console), in: Self.first)
      #expect(texts(in: answer) == ["one"])
      #expect(answer["next"] == 1)
    }

    @Test func severalAgentsReadSeveralTabsAtOnce() async throws {
      let tools = tools()
      try await record(Self.first, with: tools)
      try await record(Self.second, with: tools)
      runtime.log("a", in: "A")
      runtime.log("b", in: "B")
      async let one = tools.answer(AgentRequest(.console, agent: "x"), in: Self.first)
      async let two = tools.answer(AgentRequest(.console, agent: "y"), in: Self.first)
      async let three = tools.answer(AgentRequest(.console, agent: "x"), in: Self.second)
      let answers = try await [one, two, three]
      #expect(answers.map(texts(in:)) == [["a"], ["a"], ["b"]])
    }

    @Test func oneCanWaitForAMessage() async throws {
      let tools = tools()
      try await record(Self.first, with: tools)
      runtime.log("earlier", in: "A")
      let waiting = Task {
        try await tools.answer(
          AgentRequest(.console, ["after": 1, "contains": "READY", "wait": 20_000]),
          in: Self.first)
      }
      try await Task.sleep(for: .milliseconds(100))
      runtime.log("not this", in: "A")
      runtime.log("now ready", in: "A")
      #expect(texts(in: try await waiting.value) == ["now ready"])
    }

    @Test func aWaitThatFindsNothingEnds() async throws {
      let request = AgentRequest(.console, ["wait": 60])
      let answer = try await tools().answer(request, in: Self.first)
      #expect(texts(in: answer) == [])
    }

    @Test func onlyProblemsCanBeAskedFor() async throws {
      let tools = tools()
      try await record(Self.first, with: tools)
      runtime.log("fine", in: "A")
      runtime.log("bad", level: "error", in: "A")
      let answer = try await tools.answer(
        AgentRequest(.console, ["errors": true]), in: Self.first)
      #expect(texts(in: answer) == ["bad"])
    }

    @Test func anUncaughtErrorGetsItsTextFromThePage() async throws {
      let tools = tools()
      try await record(Self.first, with: tools)
      runtime.pageErrors = ["Uncaught Error: broken"]
      runtime.send(2, ["text": "Uncaught"], to: "A")
      runtime.send(2, ["text": "Uncaught"], to: "A")
      let answer = try await tools.answer(AgentRequest(.console), in: Self.first)
      #expect(texts(in: answer) == ["Uncaught Error: broken", "Uncaught"])
    }

    // MARK: Network

    @Test func requestsAreListedAndTheirContentRead() async throws {
      let tools = tools()
      try await record(Self.first, with: tools)
      let address = "https://a.test/data.json"
      runtime.send(4, ["requestID": "7.1", "url": address, "method": "GET"], to: "A")
      runtime.send(
        5, ["requestID": "7.1", "status": 200, "mimeType": "application/json"], to: "A")
      runtime.send(6, ["requestID": "7.1", "encodedBytes": 12], to: "A")
      runtime.send(4, ["requestID": "7.2", "url": "https://b.test/", "method": "GET"], to: "A")

      let list = try await tools.answer(
        AgentRequest(.network, ["contains": "a.test"]), in: Self.first)
      let row = try #require(list["requests"]?[0])
      #expect(list["requests"]?.arrayValue?.count == 1)
      #expect(row["url"] == .string(address))
      #expect(row["status"] == 200)
      #expect(row["type"] == "application/json")
      #expect(row["size"] == 12)
      #expect(row["milliseconds"] != nil)

      runtime.bodies = ["7.1": "{\"ok\":true}"]
      let content = try await tools.answer(
        AgentRequest(.network, ["request": row["id"] ?? .null]), in: Self.first)
      #expect(content["content"] == "{\"ok\":true}")
      #expect(content["isBase64"] == false)
    }

    @Test func theContentOfThePageItselfComesFromThePage() async throws {
      let tools = tools()
      try await record(Self.first, with: tools)
      runtime.send(4, ["requestID": "1", "url": "https://a.test/#x", "method": "GET"], to: "A")
      runtime.resources = ["https://a.test/": "<html>"]
      let content = try await tools.answer(
        AgentRequest(.network, ["request": "1"]), in: Self.first)
      #expect(content["content"] == "<html>")
    }

    @Test func contentThatIsGoneAndAnUnknownRequestAreErrors() async throws {
      let tools = tools()
      try await record(Self.first, with: tools)
      runtime.send(4, ["requestID": "1", "url": "https://a.test/", "method": "POST"], to: "A")
      runtime.resources = ["https://a.test/": "not this one"]
      for id in ["1", "2"] {
        await #expect(throws: AgentError.self) {
          try await tools.answer(AgentRequest(.network, ["request": .string(id)]), in: Self.first)
        }
      }
    }

    // MARK: Recording

    @Test func recordingEndsWhenNobodyUsesTheTabAndCanBeginAgain() async throws {
      let tools = tools(idleTime: .milliseconds(30))
      try await record(Self.first, with: tools)
      runtime.log("before", in: "A")
      try await waitUntil { runtime.closed == [1] }
      runtime.log("nobody listens", in: "A")

      try await record(Self.first, with: tools)
      runtime.log("again", in: "A")
      let answer = try await tools.answer(
        AgentRequest(.console, ["after": 1]), in: Self.first)
      #expect(texts(in: answer) == ["again"])
    }

    @Test func aTabThatCannotBeRecordedIsAnError() async {
      runtime.refuses = true
      let tools = tools()
      await #expect(throws: (any Error).self) {
        try await tools.answer(AgentRequest(.console), in: Self.first)
      }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
      let deadline = ContinuousClock.now + .seconds(20)
      while !condition(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(condition())
    }
  }

  /// Answers like the engine: one recording for each tab.
  @MainActor
  private final class RecordingRuntime: ARCChromiumRuntime {
    typealias Completion = @MainActor @Sendable ([String: Any]?, (any Error)?) -> Void

    var scriptAnswer: [String: Any] = [:]
    var pageErrors: [String] = []
    var bodies: [String: String] = [:]
    var resources: [String: String] = [:]
    var refuses = false
    private(set) var scripts: [String] = []
    private(set) var closed: [Int] = []
    private(set) var asked: [ARCPageRecordOperation] = []
    private var leases: [String: Int] = [:]
    private var lastLease = 0

    func log(_ text: String, level: String = "log", in tab: String) {
      send(1, ["text": text, "level": level], to: tab)
    }

    func send(_ event: Int, _ data: [String: Any], to tab: String) {
      let payload: [String: Any] = [
        "schemaVersion": 1, "kind": "panelEvent", "eventID": event, "leaseID": leases[tab] ?? 0,
        "data": data,
      ]
      guard let json = try? JSONSerialization.data(withJSONObject: payload) else { return }
      onDevToolsPanelEvent?(tab, "P", "W", json, 0)
    }

    override func pageRecordRequest(
      _ operation: ARCPageRecordOperation, payload: [String: Any], tabID: String,
      profileID: String, windowID: String, completion: @escaping Completion
    ) {
      asked.append(operation)
      guard !refuses else { return completion(nil, CocoaError(.featureUnsupported)) }
      switch operation {
      case .open:
        if leases[tabID] == nil {
          lastLease += 1
          leases[tabID] = lastLease
        }
        completion(["leaseID": leases[tabID] ?? 0], nil)
      case .close:
        closed.append(payload["leaseID"] as? Int ?? 0)
        leases[tabID] = nil
        completion([:], nil)
      default:
        let body = bodies[payload["requestID"] as? String ?? ""]
        completion(body.map { ["body": $0, "base64Encoded": false] }, nil)
      }
    }

    override func developerCall(
      _ method: String, params: [AnyHashable: Any], tabID: String, profileID: String,
      windowID: String, completion: @escaping Completion
    ) {
      let script = params["expression"] as? String ?? ""
      if script.contains("?.take(") {
        let text = pageErrors.isEmpty ? nil : pageErrors.removeFirst()
        completion(["result": text.map { ["value": $0] } ?? [:]], nil)
      } else if script.isEmpty || script.contains("__shaarPageErrorsV1") {
        completion(["identifier": "1"], nil)
      } else {
        scripts.append(script)
        completion(scriptAnswer, nil)
      }
    }

    override func inspectorCall(
      _ method: String, params: [AnyHashable: Any], tabID: String, profileID: String,
      windowID: String, completion: @escaping Completion
    ) {
      switch method {
      case "Page.getResourceTree": completion(["frameTree": ["frame": ["id": "main"]]], nil)
      case "Page.getResourceContent":
        let content = resources[params["url"] as? String ?? ""]
        completion(content.map { ["content": $0, "base64Encoded": false] }, nil)
      default: completion([:], nil)
      }
    }
  }
#endif
