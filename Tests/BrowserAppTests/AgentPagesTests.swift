// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import BrowserTestSupport
  import ChromiumBridge
  import Foundation
  import JavaScriptCore
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  /// Answers like the engine for a page with a button (5) and a field (6).
  @MainActor
  final class FakeAgentEngine: ARCChromiumRuntime, AgentEngine {
    struct Call {
      let command: AgentEngineCommand
      let params: [String: Any]
    }

    private(set) var calls: [Call] = []
    var document = "1"
    var pictureFacts: [String: Any] = ["devicePixelRatio": 2]
    /// What the script that is not about the page itself says.
    var scriptResult: Any = "type"
    var replies: [AgentEngineCommand: [String: Any]] = [
      .boxOfElement: ["model": ["border": [10, 20, 50, 20, 50, 40, 10, 40]]],
      .elementAtPoint: ["backendNodeId": 5],
    ]
    var failures: Set<AgentEngineCommand> = []
    var frames: [String: [String: Any]] = [:]
    /// What the page says is at a point.
    var seen: [String: Any] = [:]
    var focused = ["button||||"]
    /// What the screen reader says is in the field, and whether the button is pressed.
    var value = ""
    var isPressed: Bool?
    /// A text on the page (8).
    var text: String?
    var address = "https://example.com/"
    /// The page moves the focus from any element to this one.
    var focusGoesTo: Int?
    /// The page itself gives a field the focus.
    var opensField = false
    /// Called before the engine answers.
    var onCall: (@MainActor (Call) async throws -> Void)?

    func call(
      _ command: AgentEngineCommand, _ params: [String: Any], in target: AgentEngineTarget
    ) async throws -> [String: Any] {
      // The real one sends nothing for work that was cancelled.
      try Task.checkCancellation()
      let call = Call(command: command, params: params)
      calls.append(call)
      try await onCall?(call)
      if failures.contains(command) {
        throw NSError(domain: "org.arcusis.shaar.engine.devtools", code: 13)
      }
      switch command {
      case .script:
        return ["result": ["value": result(of: params["expression"] as? String ?? "")]]
      case .accessibilityNode where params["backendNodeId"] as? Int == 6:
        return FakeScreenReaderNode.reply(
          FakeScreenReaderNode(
            role: "textbox", name: "Mail", value: value, element: 6,
            properties: ["focused": focus == 6]))
      case .accessibilityTree:
        if let frame = params["frameId"] as? String { return frames[frame] ?? [:] }
        return replies[command] ?? tree
      case .describeElement where !frames.isEmpty:
        let id = String(params["backendNodeId"] as? Int ?? 0)
        return frames[id] == nil ? [:] : ["node": ["frameId": id]]
      case .describeElement where replies[command] == nil:
        return ["node": ["backendNodeId": params["backendNodeId"], "nodeName": "BUTTON"]]
      default: return replies[command] ?? [:]
      }
    }

    private var tree: [String: Any] {
      return FakeScreenReaderNode.reply(
        FakeScreenReaderNode(
          role: "RootWebArea", element: 1,
          children: [
            FakeScreenReaderNode(
              role: "button", name: "Send", element: 5,
              properties: ["focused": focus == 5].merging(
                isPressed.map { ["pressed": "\($0)"] } ?? [:]
              ) { $1 }),
            FakeScreenReaderNode(
              role: "textbox", name: "Mail", value: value, element: 6,
              properties: ["focused": focus == 6]),
          ]
            + (text.map { [FakeScreenReaderNode(role: "StaticText", name: $0, element: 8)] }
              ?? [])))
    }

    private(set) var inspections: [(method: String, params: [AnyHashable: Any])] = []
    var inspectionError: AgentError?
    var loaderID: String?
    var modal: Int?
    var pointers: [Int] = []
    var visible: [Int] = []
    var reportsLayout = true
    var selectorReply: [String: Any]?
    var selectorElement: Int?
    var waitsForInspection = false

    override func inspectorCall(
      _ method: String, params: [AnyHashable: Any], tabID: String, profileID: String,
      windowID: String, completion: @escaping @MainActor @Sendable ([String: Any]?, Error?) -> Void
    ) {
      inspections.append((method, params))
      if waitsForInspection { return }
      if let inspectionError {
        completion(nil, inspectionError)
        return
      }
      switch method {
      case "Accessibility.getPartialAXTree":
        #expect(params["fetchRelatives"] as? Bool == false)
        let id =
          params["backendNodeId"] as? Int
          ?? (params["objectId"] as? String == "active" ? focus : nil)
        let nodes = tree["nodes"] as? [[String: Any]] ?? []
        completion(["nodes": nodes.filter { $0["backendDOMNodeId"] as? Int == id }], nil)
      case "DOM.describeNode":
        #expect(params["objectId"] as? String == "match")
        completion(["node": ["backendNodeId": selectorElement as Any]], nil)
      case "Runtime.evaluate" where params["serializationOptions"] != nil:
        guard reportsLayout else { return completion([:], nil) }
        func node(_ id: Int) -> [String: Any] {
          ["type": "node", "value": ["backendNodeId": id]]
        }
        let parts: [[String: Any]] = [
          ["value": ["loaderId": loaderID as Any]], modal.map(node) ?? ["type": "null"],
          ["value": pointers.map(node)], ["value": visible.map(node)],
          ["type": "string", "value": document],
          ["type": "string", "value": address],
          ["type": "string", "value": "Example"],
        ]
        completion(["result": ["deepSerializedValue": ["value": parts]]], nil)
      case "Runtime.evaluate":
        if let selectorReply { return completion(selectorReply, nil) }
        #expect(params["expression"] as? String == AgentPageScript.activeElement)
        completion(["result": ["objectId": "active"]], nil)
      case "Runtime.releaseObjectGroup": completion([:], nil)
      default:
        Issue.record("Unexpected Inspector command")
        completion(nil, AgentError.tabIsGone)
      }
    }

    private var focus: Int? {
      if opensField { return 6 }
      let last = params(of: .focusElement).last?["backendNodeId"] as? Int
      return last == nil ? nil : focusGoesTo ?? last
    }

    static func picture(width: Int, height: Int) -> String {
      let picture = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)
      return picture?.representation(using: .png, properties: [:])?.base64EncodedString() ?? ""
    }

    func params(of command: AgentEngineCommand) -> [[String: Any]] {
      calls.filter { $0.command == command }.map(\.params)
    }

    private func result(of script: String) -> Any {
      if script == AgentPageScript.document { return ["document": document] }
      if script == AgentPageScript.picture { return facts.merging(pictureFacts) { $1 } }
      if script == AgentPageScript.facts || script == AgentPageScript.viewport { return facts }
      if script == AgentPageScript.focusedElements(measure: false) {
        return ["document": document, "focused": focused]
      }
      if script == AgentPageScript.focusedElements(measure: true) {
        return ["document": document, "focused": focused, "point": ["x": 30, "y": 30]]
      }
      if script.contains("let fill = null;") {
        var reply: [String: Any] = [
          "document": document, "focused": focused, "fill": scriptResult,
        ]
        if script.contains("measure = true") { reply["point"] = ["x": 30, "y": 30] }
        return reply
      }
      if script.contains("signature(control)") {
        return seen.merging(["document": document]) { $1 }
      }
      return scriptResult
    }

    private var facts: [String: Any] {
      [
        "document": document, "url": address, "title": "Example", "width": 800,
        "height": 600, "scrollY": 100, "fullWidth": 800,
        "fullHeight": 20_000, "field": opensField ? "input|mail|||" : "",
      ]
    }
  }

  /// An agent at work, with the pointer that the user sees.
  @MainActor
  private struct AgentWithPointer {
    let pointers = AgentPointers(defaults: UserDefaults(suiteName: "AgentPages-\(UUID())")!)
    let tab = UUID()
    private let pages: AgentPages
    private let session: AgentPageSession

    init(on engine: FakeAgentEngine) {
      session = AgentPageSession(target: FakeAgentTabs.target, runtime: engine, document: nil)
      pages = AgentPages(engine: engine, texts: AgentLongTexts()) { [pointers, tab] request, _ in
        AgentPointer(pointers: pointers, tab: tab, agent: request.agent ?? "")
      }
    }

    func ask(_ method: AgentMethod, _ params: [String: JSONValue] = [:]) async throws {
      _ = try await AgentPageSession.$current.withValue(session) {
        try await pages.answer(AgentRequest(method, params, agent: "Helper"), in: session.target)
      }
    }

    /// Without the mouse the pointer comes a little later, because no command waits for it.
    func points(at place: CGPoint) async -> Bool {
      for _ in 0..<500 where pointers.pointers[tab]?.first?.point != place {
        try? await Task.sleep(for: .milliseconds(10))
      }
      return pointers.pointers[tab]?.first?.point == place
    }
  }

  @MainActor
  @Suite struct AgentPagesTests {
    private let engine = FakeAgentEngine()
    private let pages: AgentPages
    private let session: AgentPageSession

    init() {
      pages = AgentPages(engine: engine, texts: AgentLongTexts())
      session = AgentPageSession(target: FakeAgentTabs.target, runtime: engine, document: nil)
    }

    @discardableResult
    private func ask(
      _ method: AgentMethod, _ params: [String: JSONValue] = [:]
    ) async throws -> JSONValue {
      try await AgentPageSession.$current.withValue(session) {
        try await pages.answer(AgentRequest(method, params), in: session.target)
      }
    }

    private func mouse() -> [String] {
      engine.params(of: .mouse).map { "\($0["type"]!) \($0["x"]!),\($0["y"]!)" }
    }

    private func presses() -> Int { mouse().filter { $0.hasPrefix("mousePressed") }.count }

    private func code(_ work: () async throws -> JSONValue) async -> AgentErrorCode? {
      do {
        _ = try await work()
        return nil
      } catch {
        return AgentError(error).code
      }
    }

    @Test func readsAPage() async throws {
      let answer = try await ask(.snapshot)
      #expect(answer["title"] == "Example")
      #expect(answer["url"] == "https://example.com/")
      #expect(answer["snapshot"] == "- button \"Send\" [e1]\n- textbox \"Mail\" [e2]")
      engine.scriptResult = "All the text"
      #expect(try await ask(.text) == "All the text")
    }

    @Test func enablesAccessibilityOncePerDocumentAndRetriesFailures() async throws {
      engine.failures = [.enableAccessibilityTree]
      #expect(await code { try await ask(.snapshot) } == .pageError)
      engine.failures = []
      try await ask(.snapshot)
      try await ask(.snapshot)
      #expect(engine.params(of: .enableAccessibilityTree).count == 2)
      engine.document = "2"
      try await ask(.snapshot)
      #expect(engine.params(of: .enableAccessibilityTree).count == 3)
      #expect(engine.params(of: .accessibilityTree).count == 3)
    }

    @Test func readsSiblingFramesConcurrentlyAndVisitsNestedFramesOnce() async throws {
      func tree(_ ids: [Int]) -> [String: Any] {
        FakeScreenReaderNode.reply(
          FakeScreenReaderNode(
            role: "RootWebArea",
            children: ids.map { FakeScreenReaderNode(role: "Iframe", element: $0) }))
      }
      engine.replies[.accessibilityTree] = tree([5, 6, 7])
      engine.frames = ["5": tree([8]), "6": tree([8]), "8": tree([])]
      var entered = 0
      engine.onCall = { call in
        guard let frame = call.params["frameId"] as? String, frame != "8" else { return }
        entered += 1
        if entered == 1 {
          #expect(await eventually { entered == 2 })
        }
      }
      let page = AgentPageInput(engine: engine, target: session.target)
      let trees = try await page.trees(in: "1")
      #expect(trees.keys.sorted() == [0, 5, 6, 8])
      #expect(engine.params(of: .accessibilityTree).count == 4)
    }

    @Test func fillAndClickReadOnlyTheAffectedNodes() async throws {
      let agent = AgentWithPointer(on: engine)
      try await agent.ask(.snapshot)
      engine.failures = [.accessibilityTree, .enableAccessibilityTree]
      func facts() -> Int {
        engine.params(of: .script).filter { $0["expression"] as? String == AgentPageScript.facts }
          .count
      }
      try await agent.ask(.fill, ["ref": "e2", "value": "new"])
      #expect(facts() == 2)
      #expect(engine.params(of: .boxOfElement).isEmpty)
      #expect(engine.inspections.compactMap { $0.params["backendNodeId"] as? Int } == [6, 6])
      engine.replies[.describeElement] = [
        "node": ["backendNodeId": 5, "nodeName": "BUTTON", "attributes": ["aria-pressed", "true"]]
      ]
      engine.isPressed = true
      try await agent.ask(.click, ["ref": "e1"])
      #expect(facts() == 4)
      #expect(engine.params(of: .boxOfElement).count == 1)
      #expect(engine.inspections.last?.params["backendNodeId"] as? Int == 5)
      engine.onCall = { [engine] call in
        if call.params["type"] as? String == "mouseReleased" { engine.opensField = true }
      }
      try await agent.ask(.click, ["point": "30,40"])
      #expect(facts() == 6)
      #expect(
        engine.inspections.suffix(3).map(\.method) == [
          "Runtime.evaluate", "Accessibility.getPartialAXTree", "Runtime.releaseObjectGroup",
        ])
      #expect(engine.params(of: .accessibilityTree).count == 1)
      #expect(engine.params(of: .enableAccessibilityTree).count == 1)
    }

    @Test func requiresFocusProofButCanOmitNews() async throws {
      try await ask(.snapshot)
      engine.inspectionError = AgentError(.pageError, "No page.")
      engine.failures = [.accessibilityTree]
      #expect(await code { try await ask(.fill, ["ref": "e2", "value": "x"]) } == .pageError)
      #expect(engine.params(of: .insertText).isEmpty)
      #expect(try await ask(.type, ["text": "x"]) == ["done": true])
      #expect(engine.params(of: .accessibilityTree).count == 3)
    }

    @discardableResult
    private func askWithoutSession(
      _ method: AgentMethod, _ params: [String: JSONValue] = [:]
    ) async throws -> JSONValue {
      try await pages.answer(AgentRequest(method, params), in: session.target)
    }

    @Test func readsAndFillsWithoutATaskLocalSession() async throws {
      _ = try await askWithoutSession(.snapshot)
      let result = try await askWithoutSession(.fill, ["ref": "e2", "value": "hello"])
      #expect(result["element"] == #"textbox "Mail" [e2] focused"#)
      let page = AgentPageInput(engine: engine, target: session.target)
      #expect(try await page.node(of: nil).focused == [6])
      #expect(engine.inspections.isEmpty)
      #expect(engine.params(of: .insertText).count == 1)
      await #expect(throws: AgentError.self) { try await page.node(of: 99) }
    }

    @Test func findsTheRequestedNodeInAFrameWithoutInspector() async throws {
      engine.replies[.accessibilityTree] = FakeScreenReaderNode.reply(
        FakeScreenReaderNode(role: "Iframe", element: 5))
      engine.frames["5"] = FakeScreenReaderNode.reply(
        FakeScreenReaderNode(role: "textbox", element: 9, properties: ["focused": true]))
      let page = AgentPageInput(engine: engine, target: session.target)
      #expect(try await page.node(of: 9).focused == [9])
      #expect(try await page.node(of: nil).focused == [9])
      #expect(engine.inspections.isEmpty)
    }

    @Test func fallsBackToAutomationWhenInspectorCannotReadTheNode() async throws {
      try await ask(.snapshot)
      engine.inspectionError = AgentError(.unsupported, "Partial tree unavailable.")
      let result = try await ask(.fill, ["ref": "e2", "value": "hello"])
      #expect(result["element"] == #"textbox "Mail" [e2] focused"#)
      #expect(engine.params(of: .accessibilityTree).count == 3)
      #expect(engine.params(of: .enableAccessibilityTree).count == 1)
      engine.focusGoesTo = 5
      #expect(await code { try await ask(.fill, ["ref": "e2", "value": "x"]) } == .pageError)
      #expect(engine.params(of: .insertText).count == 1)
    }

    @Test func neverFallsBackAcrossTabsOrAfterTabClosure() async throws {
      let other = AgentEngineTarget(tabID: "other", profileID: "p", windowID: "w")
      let page = AgentPageInput(engine: engine, target: other)
      await AgentPageSession.$current.withValue(session) {
        await #expect(throws: AgentError.tabIsGone) { try await page.node(of: 5) }
      }
      #expect(engine.inspections.isEmpty)
      try await ask(.snapshot)
      engine.inspectionError = .tabIsGone
      #expect(await code { try await ask(.type, ["ref": "e2", "text": "secret"]) } == .tabNotFound)
      #expect(engine.params(of: .accessibilityTree).count == 1)
      #expect(engine.params(of: .key).isEmpty && engine.params(of: .insertText).isEmpty)
    }

    @Test func cancellationInterruptsAnUnansweredFocusCheck() async throws {
      try await ask(.snapshot)
      engine.waitsForInspection = true
      let filling = Task { try await ask(.fill, ["ref": "e2", "value": "secret"]) }
      #expect(
        await eventually {
          engine.inspections.contains { $0.method == "Accessibility.getPartialAXTree" }
        })
      filling.cancel()
      await #expect(throws: CancellationError.self) { try await filling.value }
      #expect(engine.params(of: .accessibilityTree).count == 1)
      #expect(engine.params(of: .insertText).isEmpty)
    }

    @Test func focusAndPrepareFillSkipsPickerMutationUntilFocusIsProven() throws {
      let context = try #require(JSContext())
      context.evaluateScript(
        """
        const performance = {timeOrigin: 1}, innerWidth = 100, innerHeight = 100;
        class HTMLTextAreaElement {}
        class HTMLInputElement {}
        const picker = Object.assign(new HTMLInputElement(), {
          localName: 'input', tagName: 'INPUT', type: 'date', value: '2026-01-01',
          readOnly: false, disabled: false, ownerDocument: {},
          getAttribute: name => name === 'type' ? 'date' : (name === 'value' ? '2026-01-01' : '')
        });
        picker.ownerDocument.defaultView = {HTMLTextAreaElement, HTMLInputElement};
        const document = {activeElement: picker};
        """)
      let answer = try #require(
        context.evaluateScript(
          AgentPageScript.focusAndPrepareFill(
            expectedSignature: "input|||date|2026-01-01", isAdded: false, measure: false)))
      #expect(context.exception == nil)
      #expect(answer.forProperty("fill")?.toString() == "picker")
      #expect(context.evaluateScript("picker.value")?.toString() == "2026-01-01")
    }

    @Test func coalescesSnapshotClickAndFillCalls() async throws {
      // First snapshot: layout+facts (1 inspector eval) + enable + getFullAXTree (0 extra facts).
      _ = try await ask(.snapshot)
      #expect(engine.params(of: .script).isEmpty)
      // Repeat snapshot: layout+facts + getFullAXTree only.
      let callsBeforeRepeat = engine.calls.count
      _ = try await ask(.snapshot)
      #expect(engine.calls.count - callsBeforeRepeat == 1)  // only .accessibilityTree
      #expect(engine.params(of: .script).isEmpty)

      // In-viewport click: skips scrollToElement and first viewport check.
      let callsBeforeClick = engine.calls.count
      _ = try await ask(.click, ["ref": "e1"])
      let clickCalls = engine.calls.dropFirst(callsBeforeClick).map(\.command)
      #expect(!clickCalls.contains(.scrollToElement))
      #expect(clickCalls.count == 10)

      // Fill: skips scrollToElement and combines focusedElements + fill selection.
      let callsBeforeFill = engine.calls.count
      _ = try await ask(.fill, ["ref": "e2", "value": "fast"])
      let fillCalls = engine.calls.dropFirst(callsBeforeFill).map(\.command)
      #expect(!fillCalls.contains(.scrollToElement))
      // Only before facts, focusAndPrepareFill, and after facts.
      #expect(fillCalls.filter { $0 == .script }.count == 3)
    }

    @Test func measuresTheVisibleFieldInsideAFrameOnlyForAPointer() throws {
      let context = try #require(JSContext())
      context.evaluateScript(
        """
        const performance = {timeOrigin: 1}, innerWidth = 100, innerHeight = 100;
        let reads = 0;
        const field = {localName: 'input', ownerDocument: {}, getAttribute: () => '',
          getBoundingClientRect() { reads++; return {left: 0, right: 80, top: 0, bottom: 20}; }};
        const frame = {localName: 'iframe', ownerDocument: {}, getAttribute: () => '',
          contentDocument: {activeElement: field}, clientLeft: 2, clientTop: 3,
          getBoundingClientRect() { reads++; return {left: 38, top: 17}; }};
        const document = {activeElement: frame};
        """)
      _ = context.evaluateScript(AgentPageScript.focusedElements(measure: false))
      #expect(context.evaluateScript("reads")?.toInt32() == 0)
      let answer = try #require(
        context.evaluateScript(AgentPageScript.focusedElements(measure: true)))
      #expect(answer.forProperty("point")?.forProperty("x")?.toInt32() == 70)
      #expect(answer.forProperty("point")?.forProperty("y")?.toInt32() == 30)
      #expect(
        context.evaluateScript(AgentPageScript.activeElement)?.isEqual(
          to: context.evaluateScript("field")) == true)
    }

    @Test func convertsJSONWithoutConfusingNumbersAndBooleans() async throws {
      let page = AgentPageInput(engine: engine, target: session.target)
      engine.scriptResult = [
        "items": [NSNull(), true, false, 0, 1, 1.0, 2.5, Int64.max, "ok"] as [Any]
      ]
      #expect(
        try await page.run("test") == [
          "items": [.null, true, false, 0, 1, 1, 2.5, .int(.max), "ok"]
        ])
      engine.scriptResult = NSDecimalNumber(string: "0.25")
      #expect(try await page.run("test") == 0.25)
      engine.scriptResult = Double.infinity
      await #expect(throws: (any Error).self) { try await page.run("test") }
    }

    @Test func clicksTheMiddleOfAnElement() async throws {
      try await ask(.snapshot)
      try await ask(.click, ["ref": "e1", "count": 2])
      #expect(
        mouse() == [
          "mouseMoved 30.0,30.0",
          "mousePressed 30.0,30.0", "mouseReleased 30.0,30.0",
          "mousePressed 30.0,30.0", "mouseReleased 30.0,30.0",
        ])
      // In-viewport elements skip redundant scrollIntoViewIfNeeded.
      #expect(engine.params(of: .scrollToElement).isEmpty)
      #expect(engine.params(of: .mouse).last?["clickCount"] as? Int == 2)
      #expect(engine.params(of: .elementAtPoint).count == 2)
      #expect(engine.params(of: .describeElement).compactMap { $0["depth"] as? Int } == [0])
    }

    @Test func hoverCanCoverAnInitiallyClearButton() async throws {
      try await ask(.snapshot)
      engine.onCall = { [engine] call in
        guard call.params["type"] as? String == "mouseMoved" else { return }
        engine.replies[.elementAtPoint] = ["backendNodeId": 7]
        engine.seen = ["name": #"div "Haifa and Eilat""#]
      }
      do {
        try await ask(.click, ["ref": "e1"])
        Issue.record("The menu received a click")
      } catch {
        #expect(AgentError(error).code == .notVisible)
        #expect(AgentError(error).message.contains("Haifa and Eilat"))
      }
      #expect(mouse() == ["mouseMoved 30.0,30.0"])
      #expect(engine.params(of: .elementAtPoint).count == 2)
      #expect(engine.params(of: .accessibilityTree).count == 1)
    }

    @Test func clicksOnlyWhatCanBeSeen() async throws {
      try await ask(.snapshot)
      engine.replies[.boxOfElement] = ["model": ["border": [0, 500, 100, 500, 100, 900, 0, 900]]]
      try await ask(.hover, ["ref": "e1"])
      #expect(mouse() == ["mouseMoved 50.0,550.0"])
      engine.replies[.boxOfElement] = ["model": ["border": [0, 700, 9, 700, 9, 900, 0, 900]]]
      #expect(await code { try await ask(.click, ["ref": "e1"]) } == .notVisible)
      engine.failures = [.scrollToElement]
      #expect(await code { try await ask(.click, ["ref": "e1"]) } == .notVisible)
    }

    @Test func pressesNothingThatCoversAnElement() async throws {
      try await ask(.snapshot)
      engine.seen = ["name": "div \"Accept all\""]
      engine.replies[.elementAtPoint] = ["backendNodeId": 7]
      do {
        try await ask(.click, ["ref": "e1"])
        Issue.record("The click has to fail.")
      } catch {
        #expect(AgentError(error).code == .notVisible)
        #expect(AgentError(error).message.contains("div \"Accept all\""))
        #expect(!AgentError(error).message.contains("[e"))
      }
      #expect(await code { try await ask(.drag, ["ref": "e1", "to": "e2"]) } == .notVisible)
      engine.failures = [.elementAtPoint]
      #expect(await code { try await ask(.click, ["ref": "e1"]) } == .notVisible)
      #expect(presses() == 0)
      let place = engine.params(of: .elementAtPoint).first
      #expect(place?["x"] as? Int == 30 && place?["y"] as? Int == 130)
      // Who names a point means whatever is there.
      try await ask(.click, ["point": "30,30"])
      #expect(presses() == 1)
    }

    @Test func namesAKnownCoverWithoutMovingOrPressingTheMouse() async throws {
      try await ask(.snapshot)
      engine.replies[.elementAtPoint] = ["backendNodeId": 6]
      engine.seen = ["name": "input"]
      do {
        try await ask(.click, ["ref": "e1"])
        Issue.record("The click has to fail.")
      } catch {
        #expect(AgentError(error).code == .notVisible)
        #expect(AgentError(error).message.contains("input [e2]"))
      }
      #expect(mouse().isEmpty)
      #expect(engine.params(of: .describeElement).count == 2)
    }

    @Test func bringsAnElementOutFromUnderABarOnce() async throws {
      try await ask(.snapshot)
      engine.scriptResult = true
      engine.replies[.elementAtPoint] = ["backendNodeId": 7]
      func scrolls() -> [String] {
        engine.params(of: .script).compactMap { $0["expression"] as? String }
          .filter { $0.contains("scrollBy") }
      }
      #expect(await code { try await ask(.click, ["ref": "e1"]) } == .notVisible)
      #expect(scrolls().count == 1 && scrolls()[0].contains("top: -270"))
      engine.onCall = { [engine] in
        if ($0.params["expression"] as? String)?.contains("scrollBy") == true {
          engine.replies[.elementAtPoint] = ["backendNodeId": 5]
        }
      }
      try await ask(.click, ["ref": "e1"])
      #expect(scrolls().count == 2 && presses() == 1)
      #expect(engine.params(of: .describeElement).count == 4)
    }

    @Test func clicksElementClippedByScrolledContainerThenCoveredByStickyHeader() async throws {
      try await ask(.snapshot)
      engine.scriptResult = true
      // Element lies inside the 800x600 window viewport so the initial scrollToElement is skipped,
      // yet it is clipped by an inner scroll container (backendNodeId 7).
      engine.replies[.boxOfElement] = ["model": ["border": [10, 200, 50, 200, 50, 220, 10, 220]]]
      engine.replies[.elementAtPoint] = ["backendNodeId": 7]
      engine.onCall = { [engine] call in
        if call.command == .scrollToElement {
          // Inner scroll container reveals the element, landing it under a sticky header (8).
          engine.replies[.boxOfElement] = ["model": ["border": [10, 20, 50, 20, 50, 40, 10, 40]]]
          engine.replies[.elementAtPoint] = ["backendNodeId": 8]
        } else if call.command == .script,
          (call.params["expression"] as? String)?.contains("scrollBy") == true
        {
          // Follow-up window scroll moves the element out from under the sticky header.
          engine.replies[.boxOfElement] = [
            "model": ["border": [10, 300, 50, 300, 50, 320, 10, 320]]
          ]
          engine.replies[.elementAtPoint] = ["backendNodeId": 5]
        }
      }
      try await ask(.click, ["ref": "e1"])
      let scrolls = engine.params(of: .script).compactMap { $0["expression"] as? String }
        .filter { $0.contains("scrollBy") }
      #expect(engine.params(of: .scrollToElement).count == 1)
      #expect(scrolls.count == 1)
      #expect(presses() == 1)
      #expect(mouse().last == "mouseReleased 30.0,310.0")
    }

    @Test func pressesWhatIsInAnElementAndItsLabel() async throws {
      try await ask(.snapshot)
      engine.replies[.elementAtPoint] = ["backendNodeId": 7]
      engine.replies[.describeElement] = [
        "node": ["backendNodeId": 5, "children": [["backendNodeId": 7]]]
      ]
      try await ask(.click, ["ref": "e1"])
      #expect(presses() == 1)
      // An icon that a style draws has a number of its own.
      engine.replies[.describeElement] = [
        "node": ["backendNodeId": 5, "pseudoElements": [["backendNodeId": 7]]]
      ]
      try await ask(.click, ["ref": "e1"])
      #expect(presses() == 2)
      engine.replies[.describeElement] = [
        "node": [
          "backendNodeId": 5, "nodeName": "INPUT", "attributes": ["id", "a", "type", "radio"],
        ]
      ]
      engine.seen = ["control": "input|a||radio|"]
      try await ask(.click, ["ref": "e1"])
      #expect(presses() == 3)
      engine.seen = ["control": "input|b||radio|"]
      #expect(await code { try await ask(.click, ["ref": "e1"]) } == .notVisible)
    }

    @Test func pressesATextWhereItIs() async throws {
      engine.text = "Goods"
      engine.pointers = [8]
      let outline = try await ask(.snapshot)["snapshot"]?.stringValue
      #expect(outline?.hasSuffix(#"- text "Goods" [e3]"#) == true)
      let text: [String: Any] = ["backendNodeId": 8, "nodeName": "#text"]
      engine.onCall = { [engine] call in
        guard call.command == .describeElement else { return }
        let number = call.params["backendNodeId"] as? Int
        let around: [String: Any] = [
          "backendNodeId": number ?? 0, "nodeName": "SPAN", "children": number == 5 ? [text] : [],
        ]
        engine.replies[.describeElement] = ["node": number == 8 ? text : around]
      }
      // The engine names the element around the text.
      try await ask(.click, ["ref": "e3"])
      #expect(presses() == 1)
      engine.replies[.elementAtPoint] = ["backendNodeId": 7]
      #expect(await code { try await ask(.click, ["ref": "e3"]) } == .notVisible)
      #expect(presses() == 1)
      #expect(
        engine.params(of: .describeElement).compactMap { $0["backendNodeId"] as? Int } == [
          8, 8, 5, 8, 8, 7,
        ])
    }

    @Test func pressesALinkOverTwoLinesWhereItIs() async throws {
      try await ask(.snapshot)
      engine.onCall = { [engine] call in
        guard call.command == .elementAtPoint else { return }
        let isOnLink = call.params["x"] as? Int == 46 && call.params["y"] as? Int == 124
        engine.replies[.elementAtPoint] = ["backendNodeId": isOnLink ? 5 : 1]
      }
      try await ask(.click, ["ref": "e1"])
      #expect(mouse().last == "mouseReleased 46.0,24.0")
    }

    @Test func noticesANewPageBeforeThePress() async throws {
      for moment in [AgentEngineCommand.scrollToElement, .elementAtPoint] {
        engine.document = "1"
        engine.onCall = nil
        // Place the element offscreen when testing navigation during scrollToElement.
        engine.replies[.boxOfElement] =
          moment == .scrollToElement
          ? ["model": ["border": [10, 720, 50, 720, 50, 740, 10, 740]]]
          : ["model": ["border": [10, 20, 50, 20, 50, 40, 10, 40]]]
        try await ask(.snapshot)
        engine.onCall = { [engine] in if $0.command == moment { engine.document = "2" } }
        #expect(await code { try await ask(.click, ["ref": "e1"]) } == .elementNotFound)
      }
      #expect(presses() == 0)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [AgentMethod.click, .drag]) func releasesTheButton(
      method: AgentMethod
    ) async throws {
      try await ask(.snapshot)
      engine.scriptResult = false
      let (news, pressed) = AsyncStream<Void>.makeStream()
      engine.onCall = { call in
        guard call.params["type"] as? String == "mousePressed" else { return }
        pressed.yield()
        try await Task.sleep(for: .seconds(600))
      }
      let work = Task { try await ask(method, ["ref": "e1", "to": "e2"]) }
      for await _ in news { break }
      work.cancel()
      await #expect(throws: CancellationError.self) { try await work.value }
      for _ in 0..<1_000 where mouse().last != "mouseReleased 30.0,30.0" { await Task.yield() }
      #expect(mouse().last == "mouseReleased 30.0,30.0")
    }

    @Test func clicksAPoint() async throws {
      try await ask(.click, ["point": "3, 4.5"])
      #expect(mouse() == ["mousePressed 3.0,4.5", "mouseReleased 3.0,4.5"])
      #expect(await code { try await ask(.click, ["point": "3"]) } == .invalidArgument)
      #expect(await code { try await ask(.click, ["point": "-1,2"]) } == .invalidArgument)
    }

    @Test func namesOfAnotherDocumentAreGone() async throws {
      #expect(await code { try await ask(.click, ["ref": "e1"]) } == .elementNotFound)
      try await ask(.snapshot)
      engine.document = "2"
      #expect(await code { try await ask(.click, ["ref": "e1"]) } == .elementNotFound)
      #expect(mouse().isEmpty)
    }

    @Test func fillingReadsOnlyTheFieldBeforeAndAfterTyping() async throws {
      try await askWithoutSession(.snapshot)
      engine.failures = [.accessibilityTree]
      engine.value = "Value set by the page"
      let reply = try await askWithoutSession(.fill, ["ref": "e2", "value": "typed"])
      #expect(
        reply == [
          "done": true, "element": #"textbox "Mail" [e2] focused value="Value set by the page""#,
        ])
      #expect(engine.params(of: .accessibilityTree).count == 1)
      let reads = engine.params(of: .accessibilityNode)
      #expect(reads.count == 2)
      #expect(
        reads.allSatisfy {
          $0["backendNodeId"] as? Int == 6 && $0["fetchRelatives"] as? Bool == false
        })
    }

    @Test func aMissingPartialTreeStillChecksFocusAndReportsTheValue() async throws {
      try await askWithoutSession(.snapshot)
      engine.failures = [.accessibilityNode]
      engine.value = "changed"
      let reply = try await askWithoutSession(.fill, ["ref": "e2", "value": "typed"])
      #expect(reply["element"] == #"textbox "Mail" [e2] focused value="changed""#)
      engine.focusGoesTo = 5
      #expect(
        await code { try await askWithoutSession(.fill, ["ref": "e2", "value": "wrong"]) }
          == .pageError)
      #expect(engine.params(of: .insertText).count == 1)
    }

    @Test func fillsAField() async throws {
      try await ask(.snapshot)
      try await ask(.fill, ["ref": "e2", "value": "a\"b"])
      #expect(engine.params(of: .focusElement).first?["backendNodeId"] as? Int == 6)
      #expect(engine.params(of: .describeElement).compactMap { $0["depth"] as? Int } == [0])
      #expect(engine.params(of: .key).isEmpty)
      #expect(engine.params(of: .insertText).first?["text"] as? String == "a\"b")
      try await ask(.fill, ["ref": "e2", "value": ""])
      #expect(engine.params(of: .key).first?["key"] as? String == "Delete")
      #expect(engine.params(of: .insertText).count == 1)
      try await ask(.fill, ["ref": "e2", "value": .string(String(repeating: "ש", count: 3_000))])
      let parts = engine.params(of: .insertText).dropFirst().compactMap { $0["text"] as? String }
      #expect(parts.map(\.count) == [2_000, 1_000])
      engine.scriptResult = "done"
      try await ask(.fill, ["ref": "e2", "value": "2026-12-23"])
      #expect(engine.params(of: .insertText).count == 3)
      engine.scriptResult = "This is no field."
      #expect(await code { try await ask(.fill, ["ref": "e2", "value": "a"]) } == .pageError)
    }

    @Test func addsToAField() async throws {
      try await ask(.snapshot)
      try await ask(.fill, ["ref": "e2", "value": "more", "append": true])
      #expect(engine.params(of: .insertText).first?["text"] as? String == "more")
      let script = AgentPageScript.focusAndPrepareFill(
        expectedSignature: "button||||", isAdded: true, measure: false)
      #expect(engine.params(of: .script).contains { $0["expression"] as? String == script })
      try await ask(.fill, ["ref": "e2", "value": "", "append": true])
      #expect(engine.params(of: .key).isEmpty)
    }

    @Test func saysWhatIsInAFieldAfterwards() async throws {
      try await ask(.snapshot)
      engine.onCall = { [engine] in
        if let text = $0.params["text"] as? String { engine.value = text }
      }
      #expect(
        try await ask(.fill, ["ref": "e2", "value": "a@b"])
          == ["done": true, "element": #"textbox "Mail" [e2] focused value="a@b""#])
      // Typing goes to the element with the focus.
      #expect(
        try await ask(.type, ["text": "👍🏽"])["element"]
          == #"textbox "Mail" [e2] focused value="👍🏽""#)
      #expect(try await ask(.press, ["key": "Tab"]) == ["done": true])
    }

    @Test func saysWhatAClickChanged() async throws {
      try await ask(.snapshot)
      #expect(try await ask(.click, ["ref": "e1"]) == ["done": true])
      engine.replies[.describeElement] = [
        "node": [
          "backendNodeId": 5, "nodeName": "BUTTON", "attributes": ["aria-pressed", "false"],
        ]
      ]
      engine.isPressed = false
      engine.onCall = { [engine] in
        guard $0.params["type"] as? String == "mouseReleased" else { return }
        engine.isPressed = true
        engine.address = "https://example.com/#sent"
      }
      #expect(
        try await ask(.click, ["ref": "e1"]) == [
          "done": true, "url": "https://example.com/#sent",
          "element": #"button "Send" [e1] pressed"#,
        ])
      // The names of the other page are not known yet.
      engine.onCall = { [engine] in
        if $0.params["type"] as? String == "mouseReleased" { engine.document = "2" }
      }
      #expect(
        try await ask(.click, ["ref": "e1"]) == [
          "done": true, "url": "https://example.com/#sent", "title": "Example",
        ])
    }

    @Test func thePointerIsWhereTheMouseWorks() async throws {
      let agent = AgentWithPointer(on: engine)
      try await agent.ask(.snapshot)
      #expect(agent.pointers.pointers.isEmpty)
      let calls = engine.calls.count
      try await agent.ask(.click, ["point": "30,40", "count": 2])
      let pointer = AgentPointers.Pointer(
        id: "Helper", shade: 0, point: CGPoint(x: 30, y: 40), clicks: 2)
      #expect(agent.pointers.pointers[agent.tab] == [pointer])
      let withPointer = engine.calls.count - calls
      try await ask(.click, ["point": "30,40", "count": 2])
      #expect(engine.calls.count - calls == 2 * withPointer, "The pointer asks the page nothing")
    }

    @Test func thePointerGoesAlongWithoutTheMouse() async throws {
      let agent = AgentWithPointer(on: engine)
      let (field, middle) = (CGPoint(x: 30, y: 30), CGPoint(x: 400, y: 300))
      try await agent.ask(.snapshot)
      try await agent.ask(.fill, ["ref": "e2", "value": "new"])
      #expect(await agent.points(at: field))
      engine.scriptResult = true
      try await agent.ask(.scroll, ["direction": "down"])
      #expect(await agent.points(at: middle), "What scrolls is the page")
      try await agent.ask(.scroll, ["ref": "e2"])
      #expect(await agent.points(at: field))
    }

    @Test func saysWhichFieldAStepOpened() async throws {
      _ = try await ask(.snapshot)
      engine.onCall = { [engine] in
        if $0.params["type"] as? String == "mouseReleased" { engine.opensField = true }
      }
      let answer = try await ask(.click, ["ref": "e1"])
      #expect(answer == ["done": true, "focused": #"textbox "Mail" [e2] focused"#])
      // The focus did not move again.
      #expect(try await ask(.click, ["ref": "e1"]) == ["done": true])
    }

    /// What was done is done, also if the page does not answer any more.
    @Test func aStepIsDoneWithoutNews() async throws {
      try await ask(.snapshot)
      engine.onCall = { [engine] in
        if $0.params["type"] as? String == "mouseReleased" { engine.failures = [.script] }
      }
      #expect(try await ask(.click, ["ref": "e1"]) == ["done": true])
    }

    @Test func whatEndsTheWorkAfterAStepIsNotHidden() async throws {
      try await ask(.snapshot)
      engine.onCall = { call in
        guard call.params["type"] as? String == "mouseReleased" else { return }
        withUnsafeCurrentTask { $0?.cancel() }
      }
      let work = Task { try await ask(.click, ["ref": "e1"]) }
      await #expect(throws: CancellationError.self) { try await work.value }
    }

    @Test func writesOnlyIntoTheElementThatWasNamed() async throws {
      try await ask(.snapshot)
      engine.focused = ["input|search|||"]
      for method in [AgentMethod.fill, .choose, .type, .press] {
        let params: [String: JSONValue] = [
          "ref": "e1", "value": "a", "option": "a", "text": "a", "key": "a",
        ]
        #expect(await code { try await ask(method, params) } == .pageError)
      }
      #expect(engine.params(of: .insertText).isEmpty && engine.params(of: .key).isEmpty)
      // The field can be in a frame or a shadow tree.
      engine.focused = ["my-field||||", "button||||"]
      try await ask(.fill, ["ref": "e1", "value": "a"])
      #expect(engine.params(of: .insertText).count == 1)
      // Two fields that look the same to a script.
      engine.focusGoesTo = 6
      #expect(await code { try await ask(.fill, ["ref": "e1", "value": "a"]) } == .pageError)
      #expect(engine.params(of: .insertText).count == 1)
    }

    @Test func verifiesDelegatedFocusWithOneDescriptionOfTheHost() async throws {
      try await ask(.snapshot)
      engine.focused = ["my-field||||", "input||||"]
      engine.focusGoesTo = 6
      engine.replies[.describeElement] = [
        "node": [
          "backendNodeId": 5, "nodeName": "MY-FIELD",
          "shadowRoots": [["children": [["backendNodeId": 6]]]],
        ]
      ]
      try await ask(.type, ["ref": "e1", "text": "hi"])
      #expect(engine.params(of: .describeElement).compactMap { $0["depth"] as? Int } == [0, 64])
      #expect(engine.params(of: .insertText).first?["text"] as? String == "h")
      #expect(engine.params(of: .key).compactMap { $0["text"] as? String } == ["i"])
      #expect(engine.params(of: .accessibilityTree).count == 1)
    }

    @Test func batchesPrintableRunsBetweenKeys() async throws {
      try await ask(.type, ["text": "aB\n👍🏽 café\tשלום\r\n"])
      let inputs = engine.calls.compactMap { call -> String? in
        if call.command == .insertText { return call.params["text"] as? String }
        guard call.command == .key else { return nil }
        return "\(call.params["type"]!) \(call.params["key"]!)"
      }
      #expect(
        inputs == [
          "a", "keyDown B", "keyUp B", "keyDown Enter", "keyUp Enter",
          "👍🏽 caf", "keyDown é", "keyUp é", "keyDown Tab", "keyUp Tab",
          "שלו", "keyDown ם", "keyUp ם", "keyDown Enter", "keyUp Enter",
        ])
      #expect(
        engine.params(of: .key).compactMap { $0["text"] as? String } == ["B", "\r", "é", "ם", "\r"])
      #expect(engine.params(of: .focusElement).isEmpty)
      try await ask(.press, ["key": "Shift+Tab"])
      #expect(engine.params(of: .key).suffix(2).compactMap { $0["modifiers"] as? Int } == [8, 8])
    }

    @Test func typesTheLastCharacterAndDispatchesEditingKeysWithoutText() async throws {
      try await ask(.type, ["text": "word\u{08}\u{1b}\u{7f}+"])
      #expect(engine.params(of: .insertText).compactMap { $0["text"] as? String } == ["wor"])
      let events = engine.params(of: .key)
      let keys = ["d", "Backspace", "Escape", "Delete", "+"]
      #expect(events.compactMap { $0["key"] as? String } == keys.flatMap { [$0, $0] })
      #expect(
        events.compactMap { $0["type"] as? String } == keys.flatMap { _ in ["keyDown", "keyUp"] })
      #expect(events.compactMap { $0["text"] as? String } == ["d", "+"])
      #expect(
        events.compactMap { $0["windowsVirtualKeyCode"] as? Int } == [68, 68, 8, 8, 27, 27, 46, 46])
    }

    @Test func chunksLongRunsWithoutSplittingCharacters() async throws {
      let text = String(repeating: "👍🏽", count: 4_001)
      try await ask(.type, ["text": .string(text)])
      try await ask(.type, ["text": ""])
      let parts = engine.params(of: .insertText).compactMap { $0["text"] as? String }
      #expect(parts.map(\.count) == [2_000, 2_000])
      let keys = engine.params(of: .key)
      #expect(keys.compactMap { $0["type"] as? String } == ["keyDown", "keyUp"])
      #expect(keys.compactMap { $0["key"] as? String } == ["👍🏽", "👍🏽"])
      #expect(parts.joined() + keys.compactMap { $0["text"] as? String }.joined() == text)
    }

    @Test func limitsInsertionsByBytesAsWellAsCharacters() async throws {
      let text = String(repeating: "a" + String(repeating: "\u{0301}", count: 20), count: 2_000)
      try await ask(.type, ["text": .string(text)])
      let parts = engine.params(of: .insertText).compactMap { $0["text"] as? String }
      #expect(parts.count == 2)
      #expect(parts.allSatisfy { $0.utf8.count <= 65_536 })
      #expect(parts.joined() == text)
      let oversized = "a" + String(repeating: "\u{0301}", count: 33_000)
      #expect(await code { try await ask(.type, ["text": .string(oversized)]) } == .invalidArgument)
      #expect(engine.params(of: .insertText).count == 2)
    }

    @Test func choosesAnOption() async throws {
      try await ask(.snapshot)
      engine.scriptResult = "done"
      try await ask(.choose, ["ref": "e2", "option": "Two"])
      engine.scriptResult = "There is only: One"
      #expect(await code { try await ask(.choose, ["ref": "e2", "option": "Two"]) } == .pageError)
    }

    @Test func scrolls() async throws {
      engine.scriptResult = true
      try await ask(.scroll, ["direction": "up", "amount": 50])
      #expect(
        engine.params(of: .script).contains {
          ($0["expression"] as? String)?.contains("top: -50") == true
        })
      engine.scriptResult = false
      #expect(await code { try await ask(.scroll, ["direction": "down"]) } == .notVisible)
      let least: JSONValue = .int(.min)
      #expect(
        await code { try await ask(.scroll, ["direction": "up", "amount": least]) } == .notVisible)
    }

    @Test func dragsWithTheMouse() async throws {
      try await ask(.snapshot)
      engine.scriptResult = false
      try await ask(.drag, ["ref": "e1", "to": "e2"])
      #expect(mouse().count == 13)
      #expect(mouse().prefix(2) == ["mouseMoved 30.0,30.0", "mousePressed 30.0,30.0"])
      #expect(engine.params(of: .mouse)[5]["buttons"] as? Int == 1)
      engine.scriptResult = true
      try await ask(.drag, ["ref": "e1", "to": "e2"])
      #expect(presses() == 2)
      #expect(
        !engine.params(of: .script).contains {
          ($0["expression"] as? String)?.contains("DragEvent") == true
        })
    }

    @Test func interpolatesViewportDragWithoutAReference() async throws {
      try await ask(.drag, ["point": "10,90", "to": "70,30", "steps": 3])
      #expect(
        mouse() == [
          "mousePressed 10.0,90.0", "mouseMoved 30.0,70.0", "mouseMoved 50.0,50.0",
          "mouseMoved 70.0,30.0", "mouseReleased 70.0,30.0",
        ])
      let events = engine.params(of: .mouse)
      #expect(events.allSatisfy { $0["button"] as? String == "left" })
      #expect(events.compactMap { $0["buttons"] as? Int } == [1, 1, 1, 1, 0])
      #expect(engine.params(of: .accessibilityTree).isEmpty)
      #expect(
        await code { try await ask(.drag, ["point": "10,20", "to": "800,20"]) } == .notVisible)
      #expect(
        await code { try await ask(.drag, ["point": "10,20", "to": "20,10", "steps": 0]) }
          == .invalidArgument)
      #expect(presses() == 1)
    }

    @Test func marksIssueRealRefsWithoutScrollingOrChangingTheDocument() async throws {
      let original = FakeAgentEngine.picture(width: 800, height: 600)
      engine.replies[.picture] = ["data": original]
      let result = try await ask(.screenshot, ["marks": true])
      #expect(result["picture"]?.stringValue != original)
      #expect(
        engine.params(of: .boxOfElement).compactMap { $0["backendNodeId"] as? Int }.sorted() == [
          5, 6,
        ])
      #expect(engine.params(of: .scrollToElement).isEmpty)
      #expect(
        engine.params(of: .script).allSatisfy {
          [AgentPageScript.document, AgentPageScript.picture].contains(
            $0["expression"] as? String ?? "")
        })
      try await ask(.click, ["ref": "e1"])
      #expect(engine.params(of: .describeElement).first?["backendNodeId"] as? Int == 5)
      let outline = try await ask(.snapshot)["snapshot"]?.stringValue
      #expect(outline?.contains("Mail\" [e2]") == true)
      engine.document = "2"
      _ = try await ask(.screenshot, ["marks": true])
      #expect(await code { try await ask(.click, ["ref": "e1"]) } == .elementNotFound)
      try await ask(.click, ["ref": "e3"])
    }

    @Test func skipsMissingBoxesAndRefusesMarksFromAnotherDocument() async throws {
      let original = FakeAgentEngine.picture(width: 800, height: 600)
      engine.replies[.picture] = ["data": original]
      engine.replies[.boxOfElement] = [:]
      #expect(try await ask(.screenshot, ["marks": true])["picture"]?.stringValue == original)
      engine.onCall = { [weak engine] call in
        if call.command == .picture { engine?.document = "2" }
      }
      #expect(await code { try await ask(.screenshot, ["marks": true]) } == .elementNotFound)
    }

    @Test func measuresLargeOutlinesInOrderAndKeepsSnapshotNumbers() async throws {
      let page = AgentPageInput(engine: engine, target: FakeAgentTabs.target)
      let controls = (1...20).map { ("e\($0)", $0) }
      let marks = try await AgentSetOfMark.measure(controls, on: page)
      #expect(marks.map(\.ref) == controls.map { $0.0 })
      var table = AgentElementNames()
      table.start(engine.document)
      _ = table.name(for: 6)
      _ = table.name(for: 8)
      pages.names[FakeAgentTabs.target.tabID] = table
      engine.replies[.picture] = ["data": FakeAgentEngine.picture(width: 40, height: 20)]
      let result = try await ask(.screenshot, ["marks": true, "ref": "e1"])
      #expect(result["picture"] != nil)
      #expect(engine.params(of: .scrollToElement).last?["backendNodeId"] as? Int == 6)
      try await ask(.click, ["ref": "e3"])
      #expect(engine.params(of: .describeElement).last?["backendNodeId"] as? Int == 5)
    }

    @Test func gridAloneDoesNotReadAccessibility() async throws {
      let original = FakeAgentEngine.picture(width: 800, height: 600)
      engine.replies[.picture] = ["data": original]
      let result = try await ask(.screenshot, ["grid": true])
      #expect(result["picture"]?.stringValue != original)
      #expect(engine.calls.map(\.command) == [.script, .picture])
    }

    @Test func passesThroughNativeViewportPNG() async throws {
      engine.pictureFacts = ["scrollX": 12, "devicePixelRatio": 1.25]
      let encoded = FakeAgentEngine.picture(width: 800, height: 600)
      engine.replies[.picture] = ["data": encoded]
      #expect(try await ask(.screenshot) == ["picture": .string(encoded)])
      #expect(engine.calls.map(\.command) == [.script, .picture])
      let params = try #require(engine.params(of: .picture).first)
      #expect(params["format"] as? String == "png")
      #expect(params["quality"] == nil)
      #expect(params["optimizeForSpeed"] as? Bool == true)
      #expect(params["captureBeyondViewport"] as? Bool == true)
      let clip = try #require(params["clip"] as? [String: CGFloat])
      #expect(clip == ["x": 12, "y": 100, "width": 800, "height": 600, "scale": 0.8])
    }

    @Test func clipsFullPageAtTheDrawingLimit() async throws {
      engine.pictureFacts["fullWidth"] = 120
      let encoded = FakeAgentEngine.picture(width: 120, height: 16_000)
      engine.replies[.picture] = ["data": encoded]
      let result = try await ask(.screenshot, ["fullPage": true, "format": "png", "raw": true])
      #expect(result == ["picture": .string(encoded)])
      let clip = try #require(engine.params(of: .picture).first?["clip"] as? [String: CGFloat])
      #expect(clip == ["x": 0, "y": 0, "width": 120, "height": 16_000, "scale": 0.5])
    }

    @Test func passesThroughCompressedScreenshotsWithQuality() async throws {
      try await ask(.snapshot)
      engine.replies[.boxOfElement] = [
        "model": ["border": [10, 20, 11, 20, 11, 21, 10, 21]]
      ]
      let png = try #require(Data(base64Encoded: FakeAgentEngine.picture(width: 1, height: 1)))
      let bitmap = try #require(NSBitmapImageRep(data: png))
      let jpeg = try #require(bitmap.representation(using: .jpeg, properties: [:]))
      let webp = "UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA"
      for (format, encoded) in [("jpeg", jpeg.base64EncodedString()), ("webp", webp)] {
        engine.replies[.picture] = ["data": encoded]
        let result = try await ask(
          .screenshot, ["ref": "e1", "format": .string(format), "quality": 88])
        #expect(result["picture"]?.stringValue == encoded)
        #expect(result["mimeType"]?.stringValue == "image/\(format)")
        let params = try #require(engine.params(of: .picture).last)
        #expect(params["quality"] as? Int == 88)
        #expect(params["format"] as? String == format)
        let clip = try #require(params["clip"] as? [String: CGFloat])
        #expect(clip == ["x": 10, "y": 120, "width": 1, "height": 1, "scale": 0.5])
      }
    }

    @Test func reducesOversizedViewportPNGAndRejectsInvalidData() async throws {
      engine.replies[.picture] = ["data": FakeAgentEngine.picture(width: 1600, height: 1200)]
      let answer = try await ask(.screenshot)["picture"]?.stringValue
      let picture = try #require(
        answer.flatMap { Data(base64Encoded: $0) }.flatMap(NSBitmapImageRep.init))
      #expect(picture.pixelsWide == 800 && picture.pixelsHigh == 600)
      #expect(engine.params(of: .picture).count == 1)
      #expect(await code { try await ask(.screenshot, ["format": "jpeg"]) } == .pageError)
      engine.replies[.picture] = ["data": "QUJD"]
      #expect(await code { try await ask(.screenshot) } == .pageError)
    }

    @Test func clipsTheVisibleElementAfterScrollingEvenWithFullPage() async throws {
      try await ask(.snapshot)
      engine.onCall = { [weak engine] call in
        if call.command == .scrollToElement {
          engine?.pictureFacts = ["scrollX": 12, "scrollY": 300, "devicePixelRatio": 2]
        }
      }
      engine.replies[.boxOfElement] = [
        "model": ["border": [-0.5, 20.2, 39.5, 20.2, 39.5, 39.7, -0.5, 39.7]]
      ]
      let encoded = FakeAgentEngine.picture(width: 40, height: 20)
      engine.replies[.picture] = ["data": encoded]
      let result = try await ask(.screenshot, ["ref": "e1", "fullPage": true])
      #expect(result == ["picture": .string(encoded)])
      #expect(engine.params(of: .scrollToElement).last?["backendNodeId"] as? Int == 5)
      #expect(
        engine.calls.suffix(5).map(\.command)
          == [.script, .scrollToElement, .boxOfElement, .script, .picture])
      let clip = try #require(engine.params(of: .picture).first?["clip"] as? [String: CGFloat])
      #expect(clip == ["x": 12, "y": 320, "width": 40, "height": 20, "scale": 0.5])
    }

    @Test func refusesUnknownHiddenOrStaleScreenshotElements() async throws {
      try await ask(.snapshot)
      #expect(await code { try await ask(.screenshot, ["ref": "e9"]) } == .elementNotFound)
      engine.replies[.boxOfElement] = [
        "model": ["border": [810, 20, 850, 20, 850, 40, 810, 40]]
      ]
      #expect(await code { try await ask(.screenshot, ["ref": "e1"]) } == .notVisible)
      engine.onCall = { [weak engine] call in
        if call.command == .scrollToElement { engine?.document = "2" }
      }
      #expect(await code { try await ask(.screenshot, ["ref": "e1"]) } == .elementNotFound)
      #expect(engine.params(of: .picture).isEmpty)
    }

    @Test func waits() async throws {
      engine.scriptResult = true
      try await ask(.wait, ["text": "Ready"])
      engine.scriptResult = false
      #expect(
        await code { try await ask(.wait, ["selector": "p", "timeout": 1]) } == .timeout)
      engine.failures = [.script]
      #expect(await code { try await ask(.wait, ["load": true, "timeout": 1]) } == .timeout)
    }

    @Test func waitsNoLongerThanAskedForAPageThatDoesNotAnswer() async throws {
      engine.onCall = { _ in try await Task.sleep(for: .seconds(600)) }
      #expect(await code { try await ask(.wait, ["text": "a", "timeout": 200]) } == .timeout)
    }

    @Test func aWaitGoesOnWhileThePageIsBusy() async throws {
      engine.scriptResult = true
      engine.onCall = { [engine] _ in
        engine.onCall = nil
        throw NSError(domain: "org.arcusis.shaar.engine.devtools", code: 3)
      }
      try await ask(.wait, ["text": "a"])
    }

    @Test func uploadsNothingIfTwoFieldsCouldBeMeant() async throws {
      try await ask(.snapshot)
      func field(_ number: Int) -> [String: Any] {
        ["backendNodeId": number, "nodeName": "INPUT", "attributes": ["type", "file"]]
      }
      engine.replies[.pageTree] = [
        "root": [
          "backendNodeId": 1,
          "children": [
            ["backendNodeId": 20, "children": [field(21)]],
            ["backendNodeId": 30, "children": [field(6)]],
            ["backendNodeId": 40, "children": [["backendNodeId": 5]]],
          ],
        ]
      ]
      let files: JSONValue = [.string(#filePath)]
      #expect(
        await code { try await ask(.upload, ["ref": "e1", "files": files]) } == .invalidArgument)
      #expect(engine.params(of: .chooseFiles).isEmpty)
      try await ask(.upload, ["ref": "e2", "files": files])
      #expect(engine.params(of: .chooseFiles).first?["backendNodeId"] as? Int == 6)
    }

    @Test func saysWhichFileIsInAFieldAfterwards() async throws {
      try await ask(.snapshot)
      engine.replies[.pageTree] = [
        "root": ["backendNodeId": 6, "nodeName": "INPUT", "attributes": ["type", "file"]]
      ]
      engine.onCall = { [engine] in
        if $0.command == .chooseFiles { engine.value = "letter.txt" }
      }
      let answer = try await ask(.upload, ["ref": "e2", "files": [.string(#filePath)]])
      #expect(answer["element"]?.stringValue?.contains(#"[e2] value="letter.txt""#) == true)
    }

    @Test(arguments: [
      (3, AgentErrorCode.timeout), (4, .tabNotFound), (11, .timeout), (13, .pageError),
    ]) func saysWhatTheEngineSays(number: Int, code: AgentErrorCode) {
      let error = NSError(domain: "org.arcusis.shaar.engine.devtools", code: number)
      #expect(AgentError(error).code == code)
      #expect(AgentError(error).message.contains("may have happened") == (number == 3))
    }

    @Test func uploadsIntoAHiddenField() async throws {
      try await ask(.snapshot)
      engine.replies[.pageTree] = [
        "root": [
          "backendNodeId": 1,
          "children": [
            [
              "backendNodeId": 2,
              "children": [
                ["backendNodeId": 5],
                ["backendNodeId": 9, "nodeName": "INPUT", "attributes": ["type", "file"]],
              ],
            ],
            ["backendNodeId": 6, "nodeName": "INPUT", "attributes": ["type", "text"]],
          ],
        ]
      ]
      let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      try Data().write(to: file)
      defer { try? FileManager.default.removeItem(at: file) }
      try await ask(.upload, ["ref": "e1", "files": [.string(file.path)]])
      #expect(engine.params(of: .pageTree).first?["depth"] as? Int == 64)
      #expect(engine.params(of: .chooseFiles).first?["backendNodeId"] as? Int == 9)
    }

    /// The engine refuses a path that leads over a link.
    @Test func uploadsAFileBehindALinkFromItsRealPlace() async throws {
      try await askForAField()
      let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: folder) }
      try Data().write(to: folder.appending(path: "letter.txt"))
      let link = folder.appending(path: "link.txt")
      try FileManager.default.createSymbolicLink(
        atPath: link.path, withDestinationPath: "letter.txt")
      try await ask(.upload, ["ref": "e1", "files": [.string(link.path)]])
      let files = try #require(engine.params(of: .chooseFiles).first?["files"] as? [String])
      #expect(files.count == 1 && files[0].hasSuffix("\(folder.lastPathComponent)/letter.txt"))
      #expect(files[0].hasPrefix("/private/") == folder.path.hasPrefix("/var/"))
    }

    @Test(arguments: ["/missing", "/usr", "/dev/null"])
    func uploadsOnlyWhatIsAFile(place: String) async throws {
      try await askForAField()
      let files: JSONValue = [.string(place)]
      #expect(
        await code { try await ask(.upload, ["ref": "e1", "files": files]) } == .invalidArgument)
      #expect(engine.params(of: .chooseFiles).isEmpty)
    }

    /// The page is not the reason if the engine refuses the files.
    @Test func aRefusedFileIsNotBlamedOnThePage() async throws {
      try await askForAField()
      engine.onCall = { [engine] call in
        guard call.command == .chooseFiles else { return }
        engine.onCall = nil
        throw NSError(domain: "org.arcusis.shaar.engine.devtools", code: 8)
      }
      let files: JSONValue = [.string(#filePath)]
      #expect(
        await code { try await ask(.upload, ["ref": "e1", "files": files]) } == .invalidArgument)
    }

    private func askForAField() async throws {
      try await ask(.snapshot)
      engine.replies[.pageTree] = [
        "root": [
          "backendNodeId": 5, "nodeName": "INPUT", "attributes": ["type", "file"],
        ]
      ]
    }

    nonisolated static let scripts = [
      AgentPageScript.facts, AgentPageScript.text, AgentPageScript.isVisible("a[title='\"']"),
      AgentPageScript.fill("a\"\\\n</script>", isAdded: false),
      AgentPageScript.fill("a", isAdded: true), AgentPageScript.choose("One 'two'"),
      AgentPageScript.scroll(x: 0, y: -5), AgentPageScript.seen(at: CGPoint(x: 1.5, y: 2)),
      AgentPageScript.focusedElements(measure: true),
      AgentPageScript.focusedElements(measure: false),
      AgentPageScript.focusAndPrepareFill(
        expectedSignature: "input|mail||text|", isAdded: false, measure: true),
      AgentPageScript.focusAndPrepareFill(
        expectedSignature: "input|mail||text|", isAdded: true, measure: false),
      AgentPageScript.activeElement, AgentPageScript.viewport, AgentPageScript.document,
      AgentPageScript.picture,
      AgentPageScript.drag(from: CGPoint(x: 1.5, y: 2), to: CGPoint(x: 3, y: 4)),
    ]

    @Test(arguments: scripts) func everyScriptIsOneExpression(script: String) throws {
      let context = try #require(JSContext())
      let code = JSStringCreateWithCFString("void (\(script))" as CFString)
      defer { JSStringRelease(code) }
      #expect(JSCheckScriptSyntax(context.jsGlobalContextRef, code, nil, 1, nil))
    }
  }

  @Suite struct AgentKeyTests {
    @Test func pressesKeys() throws {
      let tab = try AgentKey("shift+tab")
      #expect(tab.press["key"] as? String == "Tab")
      #expect(tab.press["modifiers"] as? Int == 8)
      #expect(tab.press["text"] == nil)
      #expect(try AgentKey("+").press["text"] as? String == "+")
      #expect(try AgentKey("Control++").press["modifiers"] as? Int == 2)
      #expect(try AgentKey("Control+a").press["text"] == nil)
      #expect(try AgentKey("Enter").press["text"] as? String == "\r")
      #expect(try AgentKey("space").press["code"] as? String == "Space")
      #expect(try AgentKey("a").press["windowsVirtualKeyCode"] as? Int == 65)
    }

    @Test(arguments: ["Command+a", "F19x", "", "Shift+"]) func refusesOthers(text: String) {
      #expect(throws: AgentError.self) { try AgentKey(text) }
    }
  }
#endif
