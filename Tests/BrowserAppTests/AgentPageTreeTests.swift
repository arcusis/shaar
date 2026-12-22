// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import Testing

  @testable import ArcusisBrowser

  @Suite struct AgentPageTreeTests {
    private static let site = "https://shop.example"

    private func tree(
      _ body: String, at address: String = site + "/cart", title: String = ""
    ) throws -> AgentPageTree {
      let sample = try AgentPageSample(body, at: address, title: title)
      return try #require(AgentPageTree(reply: sample.document))
    }

    /// The text of the page and whose it is.
    private func texts(_ tree: AgentPageTree) -> [String: AgentPageTree.Place] {
      Dictionary(tree.nodes.filter(\.isText).map { ($0.text, $0.place) }) { first, _ in first }
    }

    // MARK: - The page

    @Test func aPageIsReadWithEverythingInIt() throws {
      let tree = try tree(
        "<form><label for='q'>Search</label><INPUT ID='q' Type='text'/></form><p>One</p><p>Two</p>",
        title: "Cart")
      #expect(tree.address == "https://shop.example/cart")
      #expect(tree.origin == Self.site)
      #expect(tree.title == "Cart")
      #expect(tree.rootDocumentId == 1)
      #expect(tree.documents[0]?.frameId == "root")
      #expect(tree.isComplete)
      #expect(tree.foreignFrames.isEmpty)
      #expect(tree.nodes.filter(\.isText).map(\.text) == ["Cart", "Search", "One", "Two"])

      let input = try #require(tree.nodes.first { $0.tag == "input" })
      #expect(input.attributes == ["id": "q", "type": "text"])
      #expect(tree.elementsById[0]?["q"] == input.index)
      #expect(tree.labelsByTarget[0]?["q"]?.map { tree.nodes[$0].tag } == ["label"])
      let number = try #require(input.backendNodeId)
      #expect(tree.indexByBackendNodeId[number] == input.index)
      let second = try #require(tree.nodes.last { $0.tag == "p" })
      #expect(tree.nodes[second.childIndices[0]].parentIndex == second.index)
    }

    @Test func thereIsNoPageWithoutADocument() {
      #expect(AgentPageTree(reply: [:]) == nil)
      #expect(AgentPageTree(reply: ["root": ["nodeType": 1, "localName": "div"]]) == nil)
    }

    @Test func theTitleIsNotOneOfAFrameOrAPicture() throws {
      let tree = try tree(
        "<svg><title>Logo</title></svg><iframe src='/in'><title>Inside</title></iframe>")
      #expect(tree.title == nil)
    }

    @Test func whatIsInsideATemplateIsNotPartOfThePage() throws {
      let tree = try tree("<template><p>Hidden</p></template><p>Shown</p>")
      #expect(tree.nodes.filter(\.isText).map(\.text) == ["Shown"])
      #expect(tree.isComplete)
    }

    /// The page could otherwise name one thing and mean another.
    @Test func ofTwoEqualNamesTheFirstCountsAsInTheEngine() throws {
      let input: [String: Any] = [
        "nodeType": 1, "localName": "input", "attributes": ["type", "password", "TYPE", "text"],
      ]
      let tree = try #require(
        AgentPageTree(reply: ["root": ["nodeType": 9, "children": [input, input]]]))
      #expect(tree.nodes.last?.attributes == ["type": "password"])
      let twins = try self.tree("<p id='a'>One</p><p id='a'>Two</p>")
      let first = try #require(twins.elementsById[0]?["a"])
      #expect(twins.nodes[first].childIndices.map { twins.nodes[$0].text } == ["One"])
    }

    // MARK: - Shadow roots

    @Test func shadowRootsAreReadAndHaveTheirOwnNames() throws {
      let tree = try tree(
        """
        <p id='a'>Outside</p><div><shadow kind='closed'><p id='a'>Inside</p></shadow></div>
        <video><shadow kind='user-agent'><input id='b'/></shadow></video>
        """)
      let inside = try #require(tree.nodes.first { $0.text == "Inside" })
      #expect(inside.scopeIndex != 0)
      #expect(tree.elementsById[inside.scopeIndex]?["a"] == inside.parentIndex)
      #expect(tree.elementsById[0]?["a"] != inside.parentIndex)
      #expect(!inside.isInUserAgentShadow)
      let host = try #require(tree.nodes.first { $0.tag == "div" })
      #expect(host.shadowRootIndices.count == 1)
      #expect(host.childIndices.isEmpty)
      let part = try #require(tree.nodes.first { $0.tag == "input" })
      #expect(part.isInUserAgentShadow)
      #expect(!tree.elementsById.values.contains { $0["b"] != nil })
    }

    // MARK: - Frames

    @Test(arguments: [
      "<iframe src='/pay'>Text</iframe>",
      "<iframe src='https://shop.example:443/pay'>Text</iframe>",
      "<iframe>Text</iframe>",
      "<iframe src='about:blank'>Text</iframe>",
      "<iframe srcdoc='x' shows='about:srcdoc'>Text</iframe>",
      "<iframe src='/pay' sandbox='allow-scripts Allow-Same-Origin'>Text</iframe>",
      "<iframe><iframe src='https://shop.example/deep'>Text</iframe></iframe>",
    ])
    func aFrameOfTheSameSiteBelongsToThePage(body: String) throws {
      let body = body.replacing("src='/pay'", with: "src='/pay' shows='https://shop.example/pay'")
      let tree = try tree(body)
      #expect(texts(tree) == ["Text": .page])
      #expect(tree.foreignFrames.isEmpty)
      let frame = try #require(tree.nodes.first { $0.tag == "iframe" })
      let content = try #require(frame.contentIndex)
      #expect(tree.nodes[content].parentIndex == frame.index)
      #expect(frame.childIndices.isEmpty)
    }

    @Test(arguments: [
      "<iframe src='https://bank.example/'>Text</iframe>",
      // The frame has moved on since.
      "<iframe src='https://shop.example/' shows='https://bank.example/'>Text</iframe>",
      // The frame is empty until the other site answers.
      "<iframe src='https://bank.example/' shows='about:blank'>Text</iframe>",
      "<iframe src='//bank.example/' shows='about:blank'>Text</iframe>",
      "<iframe src='http://shop.example/'>Text</iframe>",
      "<iframe src='https://shop.example:8443/'>Text</iframe>",
      "<iframe src='https://a.shop.example/'>Text</iframe>",
      "<iframe src='https://shop.example/' sandbox=''>Text</iframe>",
      "<iframe srcdoc='x' shows='about:srcdoc' sandbox='allow-scripts'>Text</iframe>",
      "<iframe src='data:text/html,x'>Text</iframe>",
      "<iframe src='https://shop.example\\@bank.example/' shows='about:blank'>Text</iframe>",
      "<iframe src='https://shop.example@bank.example/'>Text</iframe>",
    ])
    func aFrameOfAnotherSiteIsMarked(body: String) throws {
      let tree = try tree(body)
      #expect(texts(tree) == ["Text": .otherSite])
      #expect(tree.foreignFrames.map(\.place) == [.otherSite])
      #expect(tree.foreignFrames.map { tree.nodes[$0.elementIndex].tag } == ["iframe"])
    }

    /// The site around it could otherwise lend its place in the page.
    @Test func aFrameOfThePageInsideAnotherSiteStaysForeign() throws {
      let tree = try tree(
        "<iframe src='https://bank.example/'><iframe src='https://shop.example/'>Text</iframe></iframe>"
      )
      #expect(texts(tree) == ["Text": .otherSite])
      #expect(tree.foreignFrames.count == 2)
      #expect(tree.nodes.last?.origin == Self.site)
    }

    /// The engine keeps it in another process and does not send what is in it.
    @Test func aFrameWithoutContentIsMarked() throws {
      let tree = try tree("<iframe src='https://shop.example/' shows='nothing'/>")
      #expect(tree.foreignFrames.map(\.place) == [.otherSite])
      #expect(tree.nodes.last?.contentIndex == nil)
    }

    @Test(arguments: ["chrome-extension://abc/panel.html", "chrome://settings/", "file:///a.html"])
    func aFrameWithoutAWebPageIsMarkedWithEverythingInIt(address: String) throws {
      let tree = try tree(
        "<iframe src='\(address)'>Text<iframe src='https://shop.example/'>Deep</iframe></iframe>")
      #expect(texts(tree) == ["Text": .notAWebPage, "Deep": .notAWebPage])
      #expect(tree.foreignFrames.map(\.place) == [.notAWebPage, .notAWebPage])
    }

    @Test func otherKindsOfFramesNeverBelongToThePage() throws {
      let tree = try tree(
        """
        <object data='https://shop.example/a.pdf'/><embed src='https://shop.example/b.swf'/>
        <fencedframe src='https://shop.example/'/><object/><embed/>
        """)
      let tags = tree.foreignFrames.map { tree.nodes[$0.elementIndex].tag }
      #expect(tags == ["object", "embed", "fencedframe"])
      #expect(tree.foreignFrames.allSatisfy { $0.place == .otherSite })
    }

    @Test func aPageWithoutASiteHasNoFramesOfItsOwn() throws {
      let tree = try tree("<iframe src='about:blank'>Text</iframe>", at: "about:blank")
      #expect(tree.origin == nil)
      #expect(texts(tree) == ["Text": .otherSite])
    }

    // MARK: - Relative addresses

    @Test func relativeAddressesStartWhereTheEngineSays() throws {
      var page = try #require(AgentPageSample("", at: Self.site).document["root"] as? [String: Any])
      #expect(try base(of: page) == URL(string: Self.site))
      page["baseURL"] = "https://files.example/a/"
      #expect(try base(of: page) == URL(string: "https://files.example/a/"))
      for unusable in [nil, "about:blank", "data:text/html,x", "https://a@files.example/"] {
        page["baseURL"] = unusable
        #expect(try base(of: page) == nil)
      }
    }

    private func base(of root: [String: Any]) throws -> URL? {
      try #require(AgentPageTree(reply: ["root": root])).documents[0]?.base
    }

    @Test func everyDocumentHasItsAddressAndItsFrame() throws {
      let tree = try tree("<iframe src='https://ads.example/one'><p>Ad</p></iframe>")
      let frame = try #require(tree.nodes.first { $0.tag == "iframe" })
      let inside = try #require(frame.contentIndex.flatMap { tree.documents[$0] })
      #expect(inside.address == "https://ads.example/one")
      #expect(inside.frameId == "frame of https://ads.example/one")
      #expect(tree.documents.count == 2)
    }

    @Test func aSlotShowsWhatIsInTheElementAroundIt() throws {
      let tree = try tree(
        "<x-button>Pay<i slot='icon'>now</i><shadow><b><slot/></b><slot name='icon'/></shadow></x-button>"
      )
      func parent(_ index: Int) -> String { tree.nodes[tree.nodes[index].parentIndex ?? 0].tag }
      let text = try #require(tree.nodes.first { $0.text == "Pay" })
      let icon = try #require(tree.nodes.first { $0.tag == "i" })
      let slot = try #require(tree.slots[text.index])
      #expect(parent(slot) == "b")
      #expect(tree.slotted[slot] == [text.index])
      #expect(tree.slots[icon.index].map { tree.nodes[$0].attributes["name"] } == "icon")
    }

    // MARK: - Pages that are not complete

    @Test func whatAStyleSheetAddsBelongsToItsElement() throws {
      let button: [String: Any] = [
        "nodeType": 1, "localName": "button", "backendNodeId": 7,
        "pseudoElements": [
          ["nodeType": 1, "localName": "::before", "backendNodeId": 8] as [String: Any]
        ],
      ]
      let root: [String: Any] = [
        "nodeType": 9, "documentURL": "https://site.example/", "backendNodeId": 1,
        "children": [button],
      ]
      let tree = try #require(AgentPageTree(reply: ["root": root]))
      let index = try #require(tree.indexByBackendNodeId[7])
      #expect(tree.nodes[index].tag == "button")
      #expect(tree.indexByBackendNodeId[8] == index)
      #expect(tree.nodes.count == 2)
    }

    @Test func whatTheEngineLeavesOutIsNoticed() throws {
      func isComplete(_ node: [String: Any]) throws -> Bool {
        let root: [String: Any] = ["nodeType": 9, "childNodeCount": 1, "children": [node]]
        return try #require(AgentPageTree(reply: ["root": root])).isComplete
      }
      let text: [String: Any] = ["nodeType": 3, "nodeValue": "Text"]
      var div: [String: Any] = ["nodeType": 1, "localName": "div"]
      #expect(try isComplete(div))
      div["childNodeCount"] = 2
      #expect(try !isComplete(div))
      div["children"] = [text]
      #expect(try !isComplete(div))
      div["children"] = [text, text]
      #expect(try isComplete(div))
      div["shadowRoots"] = [["nodeType": 11, "shadowRootType": "open", "childNodeCount": 1]]
      #expect(try !isComplete(div))
      div["shadowRoots"] = "unreadable"
      #expect(try !isComplete(div))
      div["shadowRoots"] = nil
      div["children"] = ["unreadable", "unreadable"]
      #expect(try !isComplete(div))
      div["childNodeCount"] = nil
      #expect(try !isComplete(div))
    }

    @Test func aPageThatIsTooLargeIsCutAndSaysSo() throws {
      let sample = try AgentPageSample(String(repeating: "<p>Text</p>", count: 50), at: Self.site)
      let cut = try #require(AgentPageTree(reply: sample.document, maxNodes: 40))
      #expect(cut.nodes.count == 40)
      #expect(!cut.isComplete)
      #expect(cut.nodes.allSatisfy { $0.childIndices.allSatisfy(cut.nodes.indices.contains) })
      let whole = try #require(AgentPageTree(reply: sample.document, maxNodes: 103))
      #expect(whole.isComplete)
    }

    /// A page can put as many elements into each other as it likes.
    @Test func aVeryDeepPageIsRead() throws {
      var deep: [String: Any] = ["nodeType": 3, "nodeValue": "Text"]
      for _ in 0..<1_000 { deep = ["nodeType": 1, "localName": "div", "children": [deep]] }
      let root: [String: Any] = ["nodeType": 9, "children": [deep]]
      let tree = try #require(AgentPageTree(reply: ["root": root]))
      #expect(tree.nodes.count == 1_002)
      #expect(tree.nodes.last?.text == "Text")
      #expect(tree.isComplete)
    }

    // MARK: - Sites

    @Test(arguments: [
      ("https://shop.example/a?b#c", "https://shop.example"),
      ("HTTPS://Shop.Example:443", "https://shop.example"),
      ("http://shop.example:80/", "http://shop.example"),
      ("http://shop.example:443/", "http://shop.example:443"),
      ("https://shop.example./", "https://shop.example"),
      ("http://[::1]:8080/", "http://[::1]:8080"),
      ("https://user@shop.example/", nil), ("https://shop.example\\.bank.example/", nil),
      ("https://shop.example\t.bank.example/", nil), ("https://shop%2Eexample/", nil),
      ("https:///a", nil), ("https://./", nil), ("file:///a", nil), ("about:blank", nil),
      ("data:text/html,x", nil), ("blob:https://shop.example/1", nil), ("", nil),
    ])
    func theSiteOfAnAddress(address: String, origin: String?) {
      #expect(AgentPageOrigin.of(address) == origin)
    }

    // MARK: - Accessibility tree

    @Test func theAccessibilityTreeIsRead() throws {
      let field: [String: Any] = [
        "nodeId": "2", "backendDOMNodeId": 7, "ignored": false,
        "role": ["type": "role", "value": "TextBox"], "name": ["type": "name", "value": "Mail"],
        "value": ["type": "string", "value": "a@b"],
        "properties": [
          ["name": "focused", "value": ["type": "booleanOrUndefined", "value": true]],
          ["name": "hidden", "value": ["type": "boolean", "value": false]],
        ],
      ]
      let hidden: [String: Any] = [
        "backendDOMNodeId": 8,
        "properties": [
          ["name": "hidden", "value": ["value": 1]],
          ["name": "disabled", "value": ["value": true]],
        ],
      ]
      let twin: [String: Any] = ["backendDOMNodeId": 7, "ignored": true]
      let tree = try #require(AgentAccessibilityTree(reply: ["nodes": [field, hidden, twin]]))
      let read = try #require(tree.focused.first)
      #expect(tree.focused.count == 1)
      #expect((read.role, read.name, read.backendNodeId) == ("textbox", "Mail", 7))
      #expect(read.value == "a@b")
      #expect(!read.isIgnored)
      #expect(tree.nodes(for: 7).map(\.isIgnored) == [false, true])
      #expect(tree.nodes(for: 9).isEmpty)
      #expect(tree.nodes[1].isIgnored && tree.nodes[1].name.isEmpty && !tree.nodes[1].isFocused)
      #expect(AgentAccessibilityTree(reply: [:]) == nil)
    }
  }
#endif
