// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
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
      #expect(try await read()["snapshot"] == "+ 3 - text \"Ready\" [e3]")
      engine.value = "new"
      #expect(try await read()["snapshot"] == "~ 2 - textbox \"Mail\" [e2] value=\"new\"")
      engine.text = nil
      #expect(try await read()["snapshot"] == "- 3 - text \"Ready\" [e3]")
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
        ])
      #expect(
        calls.first?.params["expression"] as? String
          == #"document.querySelector("input[name=\"mail\"]")"#)
      let group = try #require(calls.first?.params["objectGroup"] as? String)
      #expect(calls.last?.params["objectGroup"] as? String == group)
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
      #expect(engine.inspections.filter { $0.method == "Runtime.releaseObjectGroup" }.count == 4)
      await #expect(throws: AgentError.tabIsGone) {
        try await pages.answer(AgentRequest(.snapshot, ["selector": "input"]), in: session.target)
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
