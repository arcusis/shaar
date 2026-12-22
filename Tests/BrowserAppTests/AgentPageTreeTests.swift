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
        """
        <svg><title>Logo</title><g><title>Part</title></g></svg>
        <div><shadow><title>Shadow</title></shadow></div>
        <iframe src='/in'><title>Inside</title></iframe>
        """)
      #expect(tree.title == nil)
    }

    /// The engine sends what a template holds apart from its children. A script can give it
    /// children as well, and a style sheet can show them.
    @Test func whatATemplateHoldsIsNotPartOfThePageButItsChildrenAre() throws {
      func text(_ value: String) -> [String: Any] { ["nodeType": 3, "nodeValue": value] }
      let template: [String: Any] = [
        "nodeType": 1, "localName": "template", "childNodeCount": 1, "children": [text("Child")],
        "templateContent": ["nodeType": 11, "childNodeCount": 1, "children": [text("Held")]],
      ]
      let tree = try #require(
        AgentPageTree(reply: ["root": ["nodeType": 9, "children": [template]]]))
      #expect(tree.nodes.filter(\.isText).map(\.text) == ["Child"])
      #expect(tree.isComplete)
    }

    @Test func aCDATASectionIsAText() throws {
      let section: [String: Any] = ["nodeType": 4, "nodeValue": "Text"]
      let comment: [String: Any] = ["nodeType": 8, "nodeValue": "Comment"]
      let tree = try #require(
        AgentPageTree(reply: ["root": ["nodeType": 9, "children": [section, comment]]]))
      #expect(tree.nodes.filter(\.isText).map(\.text) == ["Text"])
    }

    /// Otherwise a page could give a field the label of another one.
    @Test func aSpaceIsAPartOfAName() throws {
      let tree = try tree(
        "<p id=' a'>One</p><p id='a'>Two</p><p id=''/><label for='a '/><label for=''/>")
      let names = try #require(tree.elementsById[0])
      #expect(Set(names.keys) == [" a", "a"])
      #expect(names["a"].map { tree.nodes[tree.nodes[$0].childIndices[0]].text } == "Two")
      #expect(tree.labelsByTarget[0].map { Array($0.keys) } == ["a "])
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
      "<iframe><iframe>Text</iframe></iframe>",
      "<iframe><base target='_top'/>Text</iframe>",
      "<iframe src='/pay'><base href='/'/>Text</iframe>",
      // The page has changed its own address since.
      "<iframe filler='https://shop.example/list'>Text</iframe>",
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
      "<iframe src='https://shop.example./'>Text</iframe>",
      // The engine reads all of them as an address of the other site.
      "<iframe src='/\\bank.example/' shows='about:blank'>Text</iframe>",
      "<iframe src='\\\\bank.example/' shows='about:blank'>Text</iframe>",
      "<iframe src='/&#9;/bank.example/' shows='about:blank'>Text</iframe>",
      "<iframe src='/&#10;/bank.example/' shows='about:blank'>Text</iframe>",
      // Another site has put something into the empty frame.
      "<iframe filler='https://user.shop.example/'>Text</iframe>",
      "<iframe src='about:blank' filler='https://user.shop.example/'>Text</iframe>",
      "<iframe srcdoc='x' shows='about:srcdoc' filler='https://user.shop.example/'>Text</iframe>",
      "<iframe filler='data:text/html,x'>Text</iframe>",
      // It may have written this itself, to look like the page.
      "<iframe><base href='https://shop.example/'/>Text</iframe>",
      "<iframe srcdoc='x' shows='about:srcdoc'><div><base href='/'/></div>Text</iframe>",
    ])
    func aFrameOfAnotherSiteIsMarked(body: String) throws {
      let tree = try tree(body)
      #expect(texts(tree) == ["Text": .otherSite])
      #expect(tree.foreignFrames.map(\.place) == [.otherSite])
      #expect(tree.foreignFrames.map { tree.nodes[$0.elementIndex].tag } == ["iframe"])
    }

    /// Relative addresses of a page can start at another site. Those in an empty frame then do too.
    @Test func anEmptyFrameStartsWhereThePageAroundItDoes() throws {
      func place(ofFrameAt base: String) throws -> [AgentPageTree.Place] {
        let sample = try AgentPageSample("<iframe filler='\(base)'>Text</iframe>", at: Self.site)
        var page = try #require(sample.document["root"] as? [String: Any])
        page["baseURL"] = "https://files.example/a/"
        return try #require(AgentPageTree(reply: ["root": page])).foreignFrames.map(\.place)
      }
      #expect(try place(ofFrameAt: "https://files.example/a/").isEmpty)
      #expect(try place(ofFrameAt: "https://files.example/b/") == [.otherSite])
    }

    /// Some frames consist of an element and a frame that the engine puts into it. Any other frame
    /// of the engine is nothing we know.
    @Test func aFrameMadeByTheEngineIsNotReadAndSaysSo() throws {
      let inside = "<shadow kind='user-agent'><iframe src='/in'>Text</iframe></shadow>"
      let known = try tree("<fencedframe src='https://ads.example/'>\(inside)</fencedframe>")
      #expect(known.isComplete)
      let unknown = try tree("<div>\(inside)</div>")
      #expect(!unknown.isComplete)
      for tree in [known, unknown] { #expect(texts(tree).isEmpty) }
      #expect(known.foreignFrames.count == 1 && unknown.foreignFrames.isEmpty)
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
      let tree = try tree("<button after='B' before='A' marker='1'>Text</button>")
      let button = try #require(tree.nodes.first { $0.tag == "button" })
      let parts = button.styleSheetPartIndices.map { tree.nodes[$0] }
      #expect(parts.map(\.tag) == ["::marker", "::before", "::after"])
      #expect(parts.allSatisfy { $0.kind == .styleSheetPart && $0.parentIndex == button.index })
      #expect(parts.map { tree.indexByBackendNodeId[$0.backendNodeId ?? 0] } == parts.map(\.index))
      #expect(button.childIndices.map { tree.nodes[$0].text } == ["Text"])
      #expect(parts[1].index < button.childIndices[0] && button.childIndices[0] < parts[2].index)
      #expect(tree.isComplete)
    }

    @Test func theTextsOfAStyleSheetAreFoundOnce() throws {
      func texts(_ nodes: [[String: Any]]) throws -> [String] {
        try #require(AgentAccessibilityTree(reply: ["nodes": nodes])).texts(below: 8)
      }
      func node(_ id: String, _ name: String, inside: [String] = []) -> [String: Any] {
        ["nodeId": id, "name": ["value": name], "childIds": inside]
      }
      let part: [String: Any] = [
        "nodeId": "2", "backendDOMNodeId": 8, "ignored": true, "childIds": ["-3", "-5"],
      ]
      #expect(
        try texts([part, node("-3", "One", inside: ["-4"]), node("-4", "One"), node("-5", "Two")])
          == ["One", "Two"])
      var hidden = node("-3", "One")
      hidden["ignored"] = true
      #expect(try texts([part, hidden, node("-5", "Two")]) == ["Two"])
      // A list that goes around in a circle ends.
      #expect(try texts([node("-3", "", inside: ["-4"]), node("-4", "", inside: ["-3"])]).isEmpty)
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
      for unreadable in ["attributes", "pseudoElements"] {
        #expect(try !isComplete(["nodeType": 1, "localName": "div", unreadable: [1, 2]]))
      }
      let part: [String: Any] = ["nodeType": 1, "localName": "::before"]
      #expect(try !isComplete(["nodeType": 1, "localName": "div", "pseudoElements": [part]]))
    }

    /// The engine sends 10,000 characters of a text and then three dots.
    @Test func aTextThatTheEngineCutsIsNoticed() throws {
      func tree(_ length: Int, in tag: String) throws -> AgentPageTree {
        let text = String(repeating: "a", count: length) + "\u{2026}"
        return try self.tree("<\(tag)>\(text)</\(tag)>")
      }
      #expect(try !tree(10_000, in: "p").isComplete)
      #expect(try tree(9_000, in: "p").isComplete)
      for tag in ["script", "style"] {
        let tree = try tree(10_000, in: tag)
        #expect(tree.isComplete)
        #expect(tree.nodes.filter(\.isCut).map(tree.isCode) == [true])
      }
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
      ("https://shop.example./", "https://shop.example."),
      ("http://[::1]:8080/", "http://[::1]:8080"),
      ("https://user@shop.example/", nil), ("https://shop.example\\.bank.example/", nil),
      ("https://shop.example\t.bank.example/", nil), ("https://shop%2Eexample/", nil),
      ("https:///a", nil), ("https://./", nil), ("https://../", nil),
      ("file:///a", nil), ("about:blank", nil),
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

    @Test func anAccessibilityTreeThatIsCutSaysSo() throws {
      func isComplete(_ children: Any) throws -> Bool {
        let nodes: [[String: Any]] = [["nodeId": "1", "childIds": children], ["nodeId": "2"]]
        return try #require(AgentAccessibilityTree(reply: ["nodes": nodes])).isComplete
      }
      #expect(try isComplete(["2"]))
      #expect(try !isComplete(["2", "3"]))
      #expect(try !isComplete("unreadable"))
    }
  }
#endif
