// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserTestSupport
  import ChromiumBridge
  import Foundation
  import ShaarAgentProtocol
  import Synchronization
  import Testing

  @testable import ArcusisBrowser

  extension AgentTabsTests {
    @Test func retirementDuringWindowTransferPreservesTheConsoleCursor() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let runtime = RecordingRuntime()
      let tools = AgentPageTools(
        engine: ChromiumAgentEngine(runtime: runtime), runtime: runtime,
        panelLeases: TabPanelLeaseCenter(runtime: runtime), texts: AgentLongTexts())
      tools.observeTabClosures(in: fixture.host)
      let tab = fixture.front.uuidString
      let target = AgentEngineTarget(tabID: tab, profileID: "P", windowID: "W")
      _ = try await tools.answer(AgentRequest(.console), in: target)
      runtime.log("before", in: tab)
      let window = try await fixture.ask(.windowOpen, ["url": "https://new.example"])
      _ = try await fixture.ask(.tabMove, ["tab": .string(tab), "window": window["id"] ?? .null])
      #expect(tools.lastNumbers[tab]?.last == 1)
      runtime.held = ["after"]
      let answer = try await tools.answer(AgentRequest(.console, ["after": 1]), in: target)
      #expect(answer["isIncomplete"] == true)
      #expect(answer["next"] == 2)
      let replay = try await tools.answer(AgentRequest(.console), in: target)
      #expect(replay["messages"]?[0]?["text"] == "after")
      fixture.host.events.router.onTabRetired?(tab)
      #expect(tools.lastNumbers.isEmpty && runtime.closed == [1, 2])
    }
  }

  @MainActor @Suite struct AgentPageToolsTests {
    private static let first = AgentEngineTarget(tabID: "A", profileID: "P", windowID: "W")
    private static let second = AgentEngineTarget(tabID: "B", profileID: "P", windowID: "W")

    private let runtime = RecordingRuntime()
    private let texts = AgentLongTexts(partLength: 40)

    private func tools(
      patience: Duration = .seconds(20), pause: Duration = .seconds(5)
    ) -> AgentPageTools {
      AgentPageTools(
        engine: ChromiumAgentEngine(runtime: runtime), runtime: runtime,
        panelLeases: TabPanelLeaseCenter(runtime: runtime), texts: texts,
        patience: patience, pause: pause)
    }

    private func record(_ target: AgentEngineTarget, with tools: AgentPageTools) async throws {
      _ = try await tools.answer(AgentRequest(.console), in: target)
    }

    private func texts(in answer: JSONValue) -> [String?] {
      (answer["messages"]?.arrayValue ?? []).map { $0["text"]?.stringValue }
    }

    // MARK: Script

    @Test func completedScriptsAndRetiredRecordingsReleaseTheirKeys() async throws {
      let tools = tools()
      let request = AgentRequest(.eval, ["script": "1"])
      runtime.scriptAnswer = ["result": ["value": 1]]
      _ = try await tools.answer(request, in: Self.first)
      #expect(tools.runningScripts.isEmpty)
      runtime.scriptAnswer = ["exceptionDetails": ["text": "failed"]]
      await #expect(throws: AgentError.self) { try await tools.answer(request, in: Self.first) }
      #expect(tools.runningScripts.isEmpty)

      let tab = UUID()
      let target = AgentEngineTarget(tabID: tab.uuidString, profileID: "P", windowID: "W")
      try await record(target, with: tools)
      tools.stop(in: tab)
      #expect(tools.lastNumbers[tab.uuidString] != nil)
      tools.forget(tab.uuidString)
      #expect(tools.lastNumbers.isEmpty)
      try await record(target, with: tools)
      tools.forget(tab.uuidString)
      #expect(runtime.closed == [1, 2] && tools.lastNumbers.isEmpty)
    }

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

    @Test func consoleReplaysMessagesFromExistingLocalhostSubscription() async throws {
      let center = TabPanelLeaseCenter(runtime: runtime)
      let local = center.subscribe(to: .init(tabID: "A", profileID: "P", windowID: "W")) { _ in }
      _ = try await local.ready()
      runtime.log("before", in: "A")
      runtime.send(2, ["text": "uncaught"], to: "A")
      let tools = AgentPageTools(
        engine: ChromiumAgentEngine(runtime: runtime), runtime: runtime,
        panelLeases: center, texts: texts, patience: .seconds(2), pause: .seconds(1))
      let answer = try await tools.answer(AgentRequest(.console), in: Self.first)
      #expect(texts(in: answer) == ["before", "uncaught"])
      #expect(runtime.asked == [.open])
      local.cancel()
      #expect(runtime.closed.isEmpty)
      tools.stop()
    }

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

    @Test func anUncaughtErrorSaysWhereItWas() async throws {
      let tools = tools()
      try await record(Self.first, with: tools)
      let place = ["function": "f", "source": "https://frame.test/f.js:1"]
      runtime.send(2, ["text": "Uncaught", "stack": [place]], to: "A")
      let answer = try await tools.answer(AgentRequest(.console), in: Self.first)
      #expect(texts(in: answer) == ["Uncaught"])
      #expect(answer["messages"]?[0]?["stack"]?[0] == "f https://frame.test/f.js:1")
      #expect(runtime.questions == 2)
    }

    @Test func whatWasThereBeforeIsMarkedAndHasNoTime() async throws {
      let tools = tools()
      runtime.held = ["old"]
      try await record(Self.first, with: tools)
      runtime.log("new", in: "A")
      let answer = try await tools.answer(AgentRequest(.console), in: Self.first)
      let rows = answer["messages"]?.arrayValue ?? []
      #expect(texts(in: answer) == ["old", "new"])
      #expect(rows.map { $0["isEarlier"] } == [true, nil])
      #expect(rows.map { $0["time"] == nil } == [true, false])
      #expect(answer["isIncomplete"] == nil)
    }

    /// The engine reports the old messages only when the page is not busy any more.
    @Test func aBusyPageBringsItsOldMessagesLate() async throws {
      let tools = tools(patience: .milliseconds(100))
      var next: JSONValue = 0
      for round in 1...2 {
        runtime.endLease(of: "A")
        runtime.answersUntilBusy = 0
        let during = try await tools.answer(
          AgentRequest(.console, ["after": next]), in: Self.first)
        #expect(texts(in: during) == [])
        #expect(during["isIncomplete"] == (round == 1 ? nil : true))
        runtime.log("old", in: "A")
        runtime.answersUntilBusy = nil
        try await waitUntil { runtime.plainAnswers > 0 }
        runtime.log("new", in: "A")
        let all = try await tools.answer(AgentRequest(.console), in: Self.first)
        #expect(texts(in: all) == ["old", "new"])
        #expect(all["messages"]?.arrayValue?.map { $0["isEarlier"] } == [true, nil])
        let since = try await tools.answer(AgentRequest(.console, ["after": next]), in: Self.first)
        #expect(texts(in: since) == (round == 1 ? ["old", "new"] : ["new"]))
        next = all["next"] ?? .null
        runtime.plainAnswers = 0
      }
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

    @Test func aRedirectHasNoContentOfItsOwn() async throws {
      let tools = tools()
      try await record(Self.first, with: tools)
      for address in ["https://a.test/old", "https://a.test/new"] {
        runtime.send(4, ["requestID": "7", "url": address, "method": "GET"], to: "A")
      }
      runtime.bodies = ["7": "content of new"]
      await #expect(throws: AgentError.self) {
        try await tools.answer(AgentRequest(.network, ["request": "1"]), in: Self.first)
      }
      let content = try await tools.answer(
        AgentRequest(.network, ["request": "2"]), in: Self.first)
      #expect(content["content"] == "content of new")
    }

    // MARK: Recording

    @Test func recordingEndsWhenNobodyUsesTheTabAndCanBeginAgain() async throws {
      let tools = tools(pause: .milliseconds(20))
      try await record(Self.first, with: tools)
      runtime.log("before", in: "A")
      tools.idleTime = .zero
      try await waitUntil { runtime.closed == [1] }
      tools.idleTime = .seconds(300)
      runtime.log("nobody listens", in: "A")

      runtime.held = ["before", "nobody listens"]
      let first = try await tools.answer(AgentRequest(.console, ["after": 1]), in: Self.first)
      #expect(texts(in: first) == [])
      #expect(first["isIncomplete"] == true)
      runtime.log("again", in: "A")
      let new = AgentRequest(.console, ["after": first["next"] ?? .null])
      let second = try await tools.answer(new, in: Self.first)
      #expect(texts(in: second) == ["again"])
      #expect(second["isIncomplete"] == nil)
      let all = try await tools.answer(AgentRequest(.console), in: Self.first)
      #expect(texts(in: all) == ["before", "nobody listens", "again"])
    }

    @Test func stopEndsTheRecordingOfThatTabAlone() async throws {
      let tools = tools()
      let inUse = AgentTabUse()
      inUse.onTakenBack = { tools.stop(in: $0) }
      let (stopped, other) = (UUID(), UUID())
      for tab in [stopped, other] {
        let target = AgentEngineTarget(tabID: tab.uuidString, profileID: "P", windowID: "W")
        try await record(target, with: tools)
      }
      inUse.stop(stopped)
      #expect(runtime.closed == [1])
    }

    @Test func whoIsStoppedWhileARecordingBeginsDoesNotWaitForThePage() async throws {
      let tools = tools()
      runtime.answersUntilBusy = 0
      var hasEnded = false
      let command = Task {
        defer { hasEnded = true }
        try await record(Self.first, with: tools)
      }
      try await waitUntil { runtime.asked == [.open] }
      command.cancel()
      #expect(await eventually { hasEnded })
      runtime.answersUntilBusy = nil
      await #expect(throws: CancellationError.self) { try await command.value }
    }

    @Test func aMoveToAnotherWindowIsAPauseToo() async throws {
      let tools = tools()
      try await record(Self.first, with: tools)
      runtime.log("before", in: "A")
      runtime.endLease(of: "A")
      let answer = try await tools.answer(
        AgentRequest(.network, ["after": 1]), in: Self.first)
      #expect(answer["isIncomplete"] == true)
    }

    @Test func aPageThatStandsStillIsLetGo() async throws {
      let tools = tools(patience: .milliseconds(500))
      try await record(Self.first, with: tools)
      runtime.standsStill = true
      for number in 0..<30 { runtime.send(2, ["text": "Uncaught \(number)"], to: "A") }
      async let one = tools.answer(AgentRequest(.console, ["wait": 20_000]), in: Self.first)
      async let two = tools.answer(
        AgentRequest(.console, ["contains": "never", "wait": 20_000]), in: Self.first)
      let answers = try await [one, two]
      #expect(answers.map { texts(in: $0).count } == [30, 0])
      #expect(runtime.closed == [1])
      #expect(runtime.questions == 2)
      #expect(answers.filter { $0["note"] != nil }.count == 1)
      runtime.standsStill = false
      let later = try await tools.answer(AgentRequest(.console), in: Self.first)
      #expect(later["note"] == nil)
    }

    @Test func aSlowScriptDoesNotEndTheRecording() async throws {
      let tools = tools(patience: .milliseconds(150), pause: .milliseconds(200))
      try await record(Self.first, with: tools)
      runtime.log("before", in: "A")
      runtime.scriptTime = .milliseconds(1_200)
      async let script = tools.answer(AgentRequest(.eval, ["script": "slow()"]), in: Self.first)
      try await waitUntil { runtime.scripts == ["slow()"] }
      let during = try await tools.answer(AgentRequest(.console), in: Self.first)
      _ = try await script
      let after = try await tools.answer(AgentRequest(.console), in: Self.first)
      for answer in [during, after] {
        #expect(texts(in: answer) == ["before"])
        #expect(answer["note"] == nil)
        #expect(answer["isIncomplete"] == nil)
      }
      #expect(runtime.closed.isEmpty)
    }

    /// Busy from the start, or only once the first question is answered.
    @Test(arguments: [0, 1]) func aBusyPageKeepsItsRecording(answers: Int) async throws {
      let tools = tools(patience: .milliseconds(100))
      try await record(Self.first, with: tools)
      runtime.log("before", in: "A")
      runtime.answersUntilBusy = answers
      let during = try await tools.answer(AgentRequest(.console), in: Self.first)
      runtime.answersUntilBusy = nil
      runtime.log("after", in: "A")
      let after = try await tools.answer(AgentRequest(.console), in: Self.first)
      #expect(texts(in: during) == ["before"])
      #expect(texts(in: after) == ["before", "after"])
      #expect(after["note"] == nil)
      #expect(after["isIncomplete"] == nil)
      #expect(runtime.closed.isEmpty)
    }

    @Test func aPageThatStopsLaterIsLetGoWithoutACommand() async throws {
      let tools = tools(patience: .milliseconds(300), pause: .milliseconds(200))
      try await record(Self.first, with: tools)
      runtime.standsStill = true
      try await waitUntil { runtime.closed == [1] }
      runtime.standsStill = false
      let answer = try await tools.answer(AgentRequest(.console), in: Self.first)
      #expect(answer["note"] != nil)
    }

    @Test func switchingOffEndsAllRecordingsAndForgetsLongTexts() async throws {
      let tools = tools()
      let long = texts.shorten(String(repeating: "x", count: 100))
      let path = FileManager.default.temporaryDirectory
        .appending(path: "s\(UUID().uuidString.prefix(8))/control.sock").path
      let settings = try TemporaryDefaults()
      defer { settings.remove() }
      let defaults = settings.defaults
      let control = AgentControl(path: path, defaults: defaults, inUse: AgentTabUse())
      control.start(
        AgentService(tabs: FakeAgentTabs(), page: tools, tools: tools, texts: texts))
      control.isOn = true
      try await record(Self.first, with: tools)
      try await record(Self.second, with: tools)
      control.isOn = false
      #expect(runtime.closed.sorted() == [1, 2])
      #expect(throws: AgentError.self) {
        try texts.answer(AgentRequest(.more, long["more"]?.objectValue ?? [:]))
      }

      control.isOn = true
      try await record(Self.first, with: tools)
      control.end()
      #expect(runtime.closed.sorted() == [1, 2, 3])
    }

    @Test func whoWaitsForATabThatClosesIsToldSo() async throws {
      let tools = tools()
      try await record(Self.first, with: tools)
      let start = ContinuousClock.now
      let waiting = Task {
        try await tools.answer(AgentRequest(.console, ["wait": 20_000]), in: Self.first)
      }
      try await Task.sleep(for: .milliseconds(200))
      runtime.gone.withLock { $0 = ["A"] }
      await #expect(throws: AgentError.tabIsGone) { try await waiting.value }
      #expect(ContinuousClock.now - start < .seconds(15))
      await #expect(throws: AgentError.tabIsGone) {
        try await tools.answer(AgentRequest(.network), in: Self.first)
      }
    }

    @Test func whatAPageSaidBeforeItClosedIsStillAnswered() async throws {
      let tools = tools()
      try await record(Self.first, with: tools)
      runtime.log("done", in: "A")
      runtime.gone.withLock { $0 = ["A"] }
      let request = AgentRequest(.console, ["contains": "done", "wait": 60_000])
      #expect(texts(in: try await tools.answer(request, in: Self.first)) == ["done"])
    }

    @Test func aTabThatCannotBeRecordedIsAnError() async {
      runtime.refuses = true
      let tools = tools()
      await #expect(throws: (any Error).self) {
        try await tools.answer(AgentRequest(.console), in: Self.first)
      }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
      #expect(await eventually(condition))
    }
  }

  /// Answers like the engine: one recording for each tab.
  @MainActor
  private final class RecordingRuntime: ARCChromiumRuntime {
    typealias Completion = @MainActor @Sendable ([String: Any]?, (any Error)?) -> Void

    var scriptAnswer: [String: Any] = [:]
    /// What the console of a page holds when a recording begins.
    var held: [String] = []
    /// At the statement `debugger`: scripts run, messages do not come.
    var standsStill = false
    var scriptTime = Duration.zero
    /// After so many scripts the page is busy and runs no others. It is not while this is nil.
    var answersUntilBusy: Int?
    var plainAnswers = 0
    private var lastScript: Task<Void, Never>?
    var bodies: [String: String] = [:]
    var resources: [String: String] = [:]
    var refuses = false
    /// Tabs that are closed.
    nonisolated let gone = Mutex<Set<String>>([])
    private(set) var scripts: [String] = []
    private(set) var closed: [Int] = []
    private(set) var questions = 0
    private(set) var asked: [ARCPageRecordOperation] = []
    private var leases: [String: Int] = [:]
    private var lastLease = 0

    /// As when the tab moves to another window.
    func endLease(of tab: String) { leases[tab] = nil }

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

    override func windowID(forTabID tabID: String) -> String? {
      gone.withLock { $0.contains(tabID) ? nil : "W" }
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
          for text in held { log(text, in: tabID) }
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
      let isMessage = script.contains("MessageChannel")
      if isMessage { questions += 1 } else if script != "0" { scripts.append(script) }
      if isMessage, standsStill { return }
      let (time, answer) = isMessage || script == "0" ? (.zero, [:]) : (scriptTime, scriptAnswer)
      // The engine takes one script after the other in each tab.
      let earlier = lastScript
      lastScript = Task {
        await earlier?.value
        if time > .zero { try? await Task.sleep(for: time) }
        while answersUntilBusy == 0 { try? await Task.sleep(for: .milliseconds(5)) }
        answersUntilBusy = answersUntilBusy.map { $0 - 1 }
        completion(answer, nil)
        if script == "0" { plainAnswers += 1 }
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
