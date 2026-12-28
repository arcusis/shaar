// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import JavaScriptCore
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  @MainActor
  @Suite struct AgentSnapshotDiffTests {
    private typealias Node = FakeScreenReaderNode
    private let engine = FakeAgentEngine()
    private let pages: AgentPages
    private let session: AgentPageSession

    init() {
      pages = AgentPages(engine: engine, texts: AgentLongTexts())
      session = AgentPageSession(target: FakeAgentTabs.target, runtime: engine, document: nil)
    }

    private func read(_ options: [String: JSONValue] = ["diff": true]) async throws -> JSONValue {
      try await AgentPageSession.$current.withValue(session) {
        try await pages.answer(AgentRequest(.snapshot, options), in: session.target)
      }
    }

    @Test func firstReadAndNavigationGiveFullOutlines() async throws {
      let first = try await read()
      #expect(first["diff"] == false)
      #expect(first["snapshot"] == "- button \"Send\" [e1]\n- textbox \"Mail\" [e2]")
      let same = try await read()
      #expect(same["diff"] == true)
      #expect(same["snapshot"] == "unchanged")
      let other = AgentEngineTarget(tabID: "other", profileID: "p", windowID: "w")
      let separate = try await pages.answer(AgentRequest(.snapshot, ["diff": true]), in: other)
      #expect(separate == first)
      engine.address += "next"
      #expect(try await read()["diff"] == false)
      engine.document = "2"
      let next = try await read()
      #expect(next["diff"] == false)
      #expect(next["snapshot"]?.stringValue?.contains("[e3]") == true)
      engine.document = ""
      _ = try await read()
      #expect(try await read()["diff"] == false)
    }

    @Test func eachReadReplacesTheBaseline() async throws {
      #expect(try await read([:])["diff"] == nil)
      engine.text = "Ready"
      #expect(try await read()["snapshot"] == "+ 3 - text \"Ready\"")
      engine.value = "new"
      #expect(try await read()["snapshot"] == "~ 2 - textbox \"Mail\" [e2] value=\"new\"")
      engine.text = nil
      #expect(try await read()["snapshot"] == "- 3 - text \"Ready\"")
      engine.isPressed = true
      engine.value = ""
      #expect(try await read()["diff"] == false)
      #expect(try await read(["diff": true, "interactive": true])["diff"] == false)
    }

    @Test func skipsDeltasThatWouldBeLongerThanThePage() async throws {
      engine.text = String(repeating: "old", count: 100)
      _ = try await read()
      engine.text = nil
      #expect(try await read()["diff"] == false)
    }

    @Test func scopesUsePrintedDepthAndKeepPageRefs() async throws {
      engine.replies[.accessibilityTree] = Node.reply(
        Node(
          role: "RootWebArea",
          children: [
            Node(role: "link", name: "Outside", element: 2),
            Node(
              role: "dialog", name: "Confirm", element: 3,
              children: [
                Node(
                  role: "generic", isIgnored: true,
                  children: [
                    Node(role: "button", name: "Save", element: 4)
                  ])
              ]),
          ]))
      let shallow = try await read(["maxDepth": 0])
      #expect(shallow["snapshot"] == "- link \"Outside\" [e1]\n- dialog \"Confirm\" [e2]")
      let scoped = try await read(["ref": "e2", "maxDepth": 1, "diff": true])
      #expect(scoped["diff"] == false)
      #expect(scoped["snapshot"] == "- dialog \"Confirm\" [e2]\n  - button \"Save\" [e3]")
      #expect(try await read(["ref": "e3"])["snapshot"] == "- button \"Save\" [e3]")
      engine.replies[.accessibilityTree] = nil
      await #expect(throws: AgentError.self) { try await read(["ref": "e2"]) }
      engine.document = "other"
      await #expect(throws: AgentError.self) { try await read(["ref": "e1"]) }
    }

    @Test func selectorUsesAnEscapedExpressionAndReleasesItsHandle() async throws {
      engine.selectorReply = ["result": ["objectId": "match"]]
      engine.selectorElement = 6
      let result = try await read(["selector": "input[name=\"mail\"]"])
      #expect(result["snapshot"] == "- textbox \"Mail\" [e1]")
      let calls = engine.inspections
      #expect(
        calls.map(\.method) == [
          "Runtime.evaluate", "DOM.describeNode", "Runtime.releaseObjectGroup",
          "Runtime.evaluate", "Runtime.releaseObjectGroup",
        ])
      #expect(
        calls.first?.params["expression"] as? String
          == #"document.querySelector("input[name=\"mail\"]")"#)
      let group = try #require(calls.first?.params["objectGroup"] as? String)
      #expect(calls[2].params["objectGroup"] as? String == group)
      #expect(calls[3].params["serializationOptions"] != nil)
      #expect(
        calls[3].params["objectGroup"] as? String == calls[4].params["objectGroup"] as? String)
      engine.selectorElement = nil
      await #expect(throws: AgentError.self) { try await read(["selector": "input"]) }
      engine.selectorReply = ["result": ["subtype": "null"]]
      await #expect(throws: AgentError(.elementNotFound, "No element matches the selector.")) {
        try await read(["selector": "#missing"])
      }
      engine.selectorReply = ["exceptionDetails": [:]]
      await #expect(throws: AgentError(.invalidArgument, "Invalid CSS selector.")) {
        try await read(["selector": "["])
      }
      #expect(engine.inspections.filter { $0.method == "Runtime.releaseObjectGroup" }.count == 5)
      await #expect(throws: AgentError.tabIsGone) {
        try await pages.answer(AgentRequest(.snapshot, ["selector": "input"]), in: session.target)
      }
    }

    @Test func measuresViewportAndPicksTopVisibleDialog() throws {
      let context = try #require(JSContext())
      context.evaluateScript(
        """
        const innerWidth = 100, innerHeight = 100;
        function box(id, top, zIndex, cursor = 'auto') {
          return {id, nodeType: 1, cursor, zIndex, visibility: 'visible', opacity: '1',
            matches: s => s !== ':modal' && zIndex > 0,
            getBoundingClientRect: () => ({top, left: 0, width: 50, height: 10, bottom: top + 10, right: 50}),
            contains: hit => hit === id};
        }
        const high = box('high', 20, 4), low = box('low', 10, 2);
        const hidden = box('hidden', 30, 5);
        hidden.visibility = 'hidden';
        const nodes = [box('card', -2, 0, 'pointer'), high, low, hidden, box('out', 100, 8),
          box('footer', 105, 0, 'pointer')];
        const document = {
          defaultView: { getComputedStyle: node => node },
          createRange: () => ({}),
          createTreeWalker: () => { let i = 0; return {nextNode: () => nodes[i++]}; },
          elementFromPoint: (x, y) => y < 20 ? 'low' : 'high'
        };
        """)
      let visible = try #require(
        context.evaluateScript(AgentSnapshotLayout.script(viewportOnly: true)))
      #expect(context.exception == nil)
      #expect(visible.atIndex(1).forProperty("id").toString() == "high")
      #expect(visible.atIndex(2).forProperty("length").toInt32() == 1)
      #expect(visible.atIndex(2).atIndex(0).forProperty("id").toString() == "card")
      #expect(visible.atIndex(3).forProperty("length").toInt32() == 1)
      let all = try #require(
        context.evaluateScript(AgentSnapshotLayout.script(viewportOnly: false)))
      #expect(all.atIndex(2).forProperty("length").toInt32() == 2)
    }

    @Test func dragAndDropWrappersKeepRefsWithoutMarkingOrdinaryText() async throws {
      let context = try #require(JSContext())
      context.evaluateScript(
        """
        const innerWidth = 800, innerHeight = 600;
        const nodes = [10, 20, 30].map(id => ({
          id, nodeType: 1, visibility: 'visible', opacity: '1', matches: () => false,
          getAttribute: name => name === 'draggable' && id === 10 ? 'true' : null
        }));
        nodes[1].ondrop = () => {};
        const document = {
          defaultView: { getComputedStyle: node => node },
          createRange: () => ({}),
          createTreeWalker: () => { let i = 0; return {nextNode: () => nodes[i++]}; }
        };
        """)
      let result = try #require(
        context.evaluateScript(AgentSnapshotLayout.script(viewportOnly: false)))
      let targets = try #require(result.atIndex(2).toArray() as? [[String: Any]])
      engine.pointers = targets.compactMap { $0["id"] as? Int }
      #expect(engine.pointers == [10, 20])
      let children = zip([10, 20, 30], ["Goods", "Basket", "Caption"]).map { id, name in
        Node(
          role: id == 10 ? "group" : "generic", element: id, isIgnored: id != 10,
          children: [
            Node(role: "StaticText", name: name, element: id + 1)
          ])
      }
      engine.replies[.accessibilityTree] = Node.reply(Node(role: "RootWebArea", children: children))
      let snapshot = try await read(["interactive": true])
      #expect(snapshot["snapshot"] == "- text \"Goods\" [e1]\n- text \"Basket\" [e2]")
      #expect(pages.names[session.target.tabID]?["e1"] == 10)
      #expect(pages.names[session.target.tabID]?["e2"] == 20)
    }

    @Test func visibleScopeKeepsTargetsAndRequiresGeometry() async throws {
      engine.text = "Clickable"
      engine.pointers = [8]
      engine.visible = [6]
      let options: [String: JSONValue] = ["viewportOnly": true, "diff": true]
      let first = try await read(options)
      #expect(first["snapshot"] == "- textbox \"Mail\" [e1]\n- text \"Clickable\" [e2]")
      #expect(try await read(options)["snapshot"] == "unchanged")
      #expect(try await read()["diff"] == false)
      engine.reportsLayout = false
      await #expect(throws: AgentError.self) { try await read(options) }
      #expect(try await read([:])["snapshot"]?.stringValue?.contains("[e3]") == true)
    }

    @Test func onlyOrdinarySnapshotsCanRecoverFromMissingLayoutSupport() async throws {
      engine.inspectionError = AgentError(.unsupported, "Unavailable")
      #expect(try await read()["snapshot"]?.stringValue?.contains("Send") == true)
      await #expect(throws: AgentError.self) { try await read(["viewportOnly": true]) }
      await #expect(throws: AgentError.self) { try await read(["maxTokens": 0]) }
      engine.inspectionError = .tabIsGone
      await #expect(throws: AgentError.tabIsGone) { try await read() }
    }

    @Test func changingLoaderInvalidatesNamesAndDeltas() async throws {
      engine.loaderID = "first"
      _ = try await read()
      #expect(try await read()["snapshot"] == "unchanged")
      engine.loaderID = "next"
      await #expect(throws: AgentError.self) { try await read(["ref": "e1"]) }
      let next = try await read()
      #expect(next["diff"] == false)
      #expect(next["snapshot"] == "- button \"Send\" [e3]\n- textbox \"Mail\" [e4]")
      await #expect(throws: AgentError.self) { try await read(["ref": "e1"]) }
    }

    @Test func autoScopesToModalUnlessAnExplicitRootWins() async throws {
      engine.replies[.accessibilityTree] = Node.reply(
        Node(
          role: "RootWebArea",
          children: [
            Node(role: "button", name: "Behind", element: 5),
            Node(
              role: "dialog", name: "Confirm", element: 6, properties: ["modal": true],
              children: [Node(role: "button", name: "Done", element: 7)]),
          ]))
      _ = try await read()
      engine.modal = 6
      let modal = try await read()
      #expect(modal["diff"] == false)
      #expect(modal["snapshot"] == "- dialog \"Confirm\" [e2] modal\n  - button \"Done\" [e3]")
      #expect(try await read()["snapshot"] == "unchanged")
      #expect(try await read(["ref": "e1"])["snapshot"] == "- button \"Behind\" [e1]")
    }

    @Test func tokenLimitAlsoBoundsDiffAndRetainsTheLastControl() async throws {
      engine.replies[.accessibilityTree] = Node.reply(
        Node(
          role: "RootWebArea",
          children: [
            Node(role: "heading", name: "Order", element: 1),
            Node(role: "StaticText", name: String(repeating: "🙂", count: 200)),
            Node(role: "button", name: "Submit", element: 2),
          ]))
      let options: [String: JSONValue] = ["diff": true, "maxTokens": 96]
      let first = try await read(options)
      let text = try #require(first["snapshot"]?.stringValue)
      #expect(text.utf8.count <= 96)
      #expect(text.hasPrefix(#"- heading "Order" [e1]"#))
      #expect(text.contains("\n…\n"))
      #expect(text.hasSuffix(#"- button "Submit" [e2]"#))
      #expect(try await read(options)["snapshot"] == "unchanged")
      for budget in [1, 4, 8, 9, 10, 64, 108, 1200] {
        let params: [String: JSONValue] = ["diff": true, "maxTokens": .int(Int64(budget))]
        #expect(try await read(params)["diff"] == false)
        let second = try await read(params)
        let output = try #require(second["snapshot"]?.stringValue)
        #expect(output.utf8.count <= budget)
      }
    }

    /// Called from MainActor. The renderer checks its queue before walking the tree.
    @Test func largeOutlineBuildsOffMainAndReportsOnlySparseEdits() async throws {
      func show(_ ids: [Int], changed: Int? = nil) {
        let children = ids.map {
          Node(role: "button", name: $0 == changed ? "Changed" : "Button", element: $0)
        }
        engine.replies[.accessibilityTree] = Node.reply(
          Node(role: "RootWebArea", children: children))
      }
      var ids = Array(1...1500)
      show(ids)
      let large = try await read()
      #expect(large["snapshot"]?["more"] != nil)
      #expect(large["snapshot"]?["text"]?.stringValue?.hasSuffix("[e1500]") == true)
      ids.remove(at: 4)
      ids.insert(1501, at: 10)
      show(ids, changed: 999)
      let small = try await read()
      #expect(
        small["snapshot"] == """
          - 5 - button "Button" [e5]
          + 11 - button "Button" [e1501]
          ~ 999 - button "Changed" [e999]
          """)
    }
  }
#endif
