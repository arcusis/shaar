// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import Testing

  @testable import ArcusisBrowser

  /// Writes the answer of the engine to `Accessibility.getFullAXTree`.
  struct FakeScreenReaderNode {
    var role: String
    var name = ""
    var value = ""
    var element: Int?
    var isIgnored = false
    var properties: [String: Any] = [:]
    var children: [FakeScreenReaderNode] = []

    static func reply(_ root: FakeScreenReaderNode) -> [String: Any] {
      var list: [[String: Any]] = []
      _ = root.write(into: &list)
      return ["nodes": list]
    }

    private func write(into list: inout [[String: Any]]) -> String {
      let index = list.count
      list.append([:])
      let children = children.map { $0.write(into: &list) }
      var raw: [String: Any] = [
        "nodeId": "\(index)", "ignored": isIgnored, "role": ["value": role], "childIds": children,
        "name": ["value": name], "value": ["value": value],
        "properties": properties.map { ["name": $0.key, "value": ["value": $0.value]] },
      ]
      raw["backendDOMNodeId"] = element
      list[index] = raw
      return "\(index)"
    }
  }

  @Suite struct AgentOutlineTests {
    private typealias Node = FakeScreenReaderNode

    private func outline(
      _ children: [FakeScreenReaderNode], frames: [Int: FakeScreenReaderNode] = [:],
      isShort: Bool = false
    ) -> AgentOutline {
      let page = Node(role: "RootWebArea", name: "Page", element: 1, children: children)
      var trees = frames.mapValues { AgentScreenReaderTree(reply: Node.reply($0)) }
      trees[0] = AgentScreenReaderTree(reply: Node.reply(page))
      var outline = AgentOutline(trees: trees, isShort: isShort, names: AgentElementNames())
      outline.write()
      return outline
    }

    @Test func writesWhatThePageShows() {
      let outline = self.outline([
        Node(
          role: "heading", name: "Hello  you", element: 2, properties: ["level": 2],
          children: [Node(role: "StaticText", name: "Hello you", element: 3)]),
        Node(
          role: "generic", element: 4, isIgnored: true,
          children: [
            Node(
              role: "link", name: "Say \"hi\"", element: 5,
              properties: ["url": "https://example.com/", "focusable": true])
          ]),
        Node(
          role: "textbox", name: "Mail", value: "a@b", element: 6, properties: ["required": true]),
        Node(role: "checkbox", name: "Yes", element: 7, properties: ["checked": "false"]),
      ])
      #expect(
        outline.lines == [
          #"- heading "Hello you" [e1] level=2"#,
          #"- link "Say \"hi\"" [e2] url=https://example.com/"#,
          #"- textbox "Mail" [e3] required value="a@b""#,
          #"- checkbox "Yes" [e4] checked=false"#,
        ])
      #expect(outline.names["e3"] == 6)
    }

    @Test func putsOneThingIntoAnother() {
      let outline = self.outline([
        Node(
          role: "list", element: 2,
          children: [
            Node(
              role: "listitem", element: 3,
              children: [Node(role: "StaticText", name: "One", element: 4)])
          ])
      ])
      #expect(outline.lines == ["- list [e1]", "  - listitem [e2]", #"    - text "One" [e3]"#])
    }

    /// Two in one box can be told apart.
    @Test func everyTextCanBeUsed() {
      let outline = self.outline([
        Node(
          role: "paragraph", element: 7,
          children: [
            Node(role: "StaticText", name: "Goods", element: 8),
            Node(role: "StaticText", name: "Basket", element: 9),
          ]),
        // Drawn by a style.
        Node(role: "generic", element: 10, children: [Node(role: "StaticText", name: "≡")]),
        Node(role: "paragraph", element: 11, children: [Node(role: "StaticText", name: "•")]),
      ])
      #expect(
        outline.lines == [
          #"- text "Goods" [e1]"#, #"- text "Basket" [e2]"#, #"- text "≡" [e3]"#, #"- text "•""#,
        ])
      #expect(["e1", "e2", "e3"].map { outline.names[$0] } == [8, 9, 10])
    }

    @Test func theShortOneHasOnlyWhatOneCanActOn() {
      let outline = self.outline(
        [
          Node(role: "heading", name: "Hello", element: 2),
          Node(role: "StaticText", name: "Text", element: 3),
          Node(role: "link", name: "Go", element: 4, properties: ["url": "https://example.com/"]),
          Node(role: "generic", name: "Card", element: 5, properties: ["focusable": true]),
        ], isShort: true)
      #expect(outline.lines == [#"- link "Go" [e1]"#, #"- generic "Card" [e2]"#])
    }

    @Test func framesStandWhereTheyAre() {
      let inner = Node(
        role: "RootWebArea", element: 20, children: [Node(role: "button", name: "In", element: 21)])
      let outline = self.outline(
        [Node(role: "Iframe", element: 2), Node(role: "Iframe", name: "Ad", element: 3)],
        frames: [2: inner])
      #expect(
        outline.lines == [
          "- iframe [e1]", #"  - button "In" [e2]"#,
          #"- iframe "Ad" [e3] (of another site, its content is not listed)"#,
        ])
    }

    @Test func aNameStaysWithItsElement() {
      var names = AgentElementNames()
      names.start("a")
      #expect(names.name(for: 5) == "e1")
      #expect(names.name(for: 6) == "e2")
      #expect(names.name(for: 5) == "e1")
      names.start("b")
      #expect(names["e1"] == nil)
      #expect(names.name(for: 5) == "e3")
    }
  }
#endif
