// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  @Suite struct AgentPageElementTests {
    private typealias Rules = AgentSensitiveActionClassifier
    private static let site = "https://site.example"

    private func names(_ body: String, withOtherSites: Bool = false) throws -> [String] {
      try AgentPage(body).elements(withOtherSites: withOtherSites).map {
        "\($0.role) \($0.facts.accessibleName ?? "")"
      }
    }

    // MARK: - What is offered

    @Test func everythingOneCanUseIsOfferedInOrder() throws {
      #expect(
        try names(
          """
          <h1>Title</h1><a href='/x'>Link</a><a>No link</a><button>Button</button>
          <input aria-label='Field'/><input type='checkbox' aria-label='Box'/>
          <input type='hidden' aria-label='Hidden'/><select aria-label='List'/>
          <textarea aria-label='Text'/><div role='tab'>Tab</div><div tabindex='0'>Card</div>
          <div tabindex='-1'>Not reachable</div><p contenteditable='' aria-label='Note'/>
          """) == [
            "link Link", "button Button", "textbox Field", "checkbox Box", "combobox List",
            "textbox Text", "tab Tab", "div Card", "p Note",
          ])
    }

    @Test(arguments: [
      "<button unseen=''>No</button>", "<div aria-hidden='true'><button>No</button></div>",
      "<div inert=''><button>No</button></div>",
      "<video><shadow kind='user-agent'><button>No</button></shadow></video>",
      "<iframe src='chrome-extension://abc/a.html'><button>No</button></iframe>",
    ])
    func whatAUserCannotUseIsNotOffered(body: String) throws {
      #expect(try names(body, withOtherSites: true).isEmpty)
    }

    @Test func elementsOfOtherSitesAreOfferedOnlyIfAskedFor() throws {
      let body = "<iframe src='https://ads.example/'><button>Ad</button></iframe>"
      #expect(try names(body).isEmpty)
      let page = try AgentPage(body)
      let element = try #require(page.elements(withOtherSites: true).first)
      #expect(element.origin == "https://ads.example")
      #expect(element.facts.isCrossOriginSensitiveFrame == true)
    }

    /// The page could write "button (harmless)" or a whole sentence.
    @Test func theRoleIsTheWordOfTheEngine() throws {
      let page = try AgentPage("<button>Go</button>")
      let button = try page.element("Go")
      let id = try #require(button.backendNodeId)
      let answer: [String: Any] = ["nodes": [["backendDOMNodeId": id, "role": ["value": "Tab"]]]]
      let tree = try #require(AgentAccessibilityTree(reply: answer))
      let other = AgentPage(tree: page.tree, accessibility: [0: tree])
      #expect(other.element(id)?.role == "tab")
    }

    // MARK: - Rows with a box or a star

    /// The box and the star are controls of their own, so the agent gets the subject instead.
    private static func row(_ attributes: String, _ texts: String) -> String {
      "<ul><li \(attributes)><button aria-label='Star'/>\(texts)</li></ul>"
    }

    private static func element(_ name: String, in body: String) throws -> AgentPageElement {
      let elements = try AgentPage(body).elements()
      return try #require(elements.first { $0.facts.accessibleName == name }, "no \(name)")
    }

    @Test func theTextOfARowWithABoxStandsForTheRow() throws {
      let body = Self.row(
        "role='row' tabindex='-1' id='r1'",
        "<div><span>Dana</span></div><span>Lunch on <b>Friday</b></span>")
      #expect(try names(body) == ["button Star", "row Dana Lunch on Friday"])
      let page = try AgentPage(body)
      let text = try Self.element("Dana Lunch on Friday", in: body)
      #expect(
        page.tree.indexByBackendNodeId[text.backendNodeId].map { index in
          page.tree.nodes[page.tree.nodes[index].childIndices[0]].text
        } == "Lunch on ")
      #expect((text.facts.tagName, text.facts.role, text.facts.id) == ("span", "row", "r1"))
      #expect(text.facts.containsOtherControl == false && text.facts.isInList == true)
      #expect(text.facts.nameMatchesVisibleText == true)
      let result = Rules.assessClick(text.facts, currentOrigin: Self.site, session: .nothingRead)
      #expect(result.listItems != nil)
    }

    @Test func aRowWithoutABoxStandsForItself() throws {
      #expect(
        try names("<table><tr role='row' tabindex='-1'><td>Dana</td></tr></table>") == ["row Dana"])
    }

    @Test func theTextOfAButtonInARowIsNoPartOfTheName() throws {
      let body = Self.row(
        "role='row' tabindex='0'", "<button>Archive</button><span>Lunch on Friday</span>")
      let text = try Self.element("Lunch on Friday", in: body)
      #expect(text.facts.nameMatchesVisibleText == true)
    }

    @Test(arguments: [
      // The label says less than the row shows.
      ("Dana", "role='row' tabindex='0' aria-label='Dana'", "<span>Pay the rent</span>"),
      // The text has no element without the star.
      ("Dana", "role='row' tabindex='0' aria-label='Dana'", "Dana"),
      ("Withdraw all", "role='row' tabindex='0'", "<span>Withdraw all</span>"),
      ("Dana", "role='row' tabindex='0' id='delete-row'", "<span>Dana</span>"),
      ("Dana", "role='button' tabindex='0' aria-label='Dana'", "<span>Dana</span>"),
    ])
    func aRowWithABoxAsksEveryTimeIf(name: String, attributes: String, texts: String) throws {
      let row = try Self.element(name, in: Self.row(attributes, texts))
      let result = Rules.assessClick(row.facts, currentOrigin: Self.site, session: .nothingRead)
      #expect(result.isSensitive)
      #expect(result.listItems == nil)
    }

    // MARK: - Whether it is still the same

    @Test func anElementIsConfirmedOnlyIfNothingOfItHasChanged() throws {
      let body = "<form action='/a'><input aria-label='Name'/><button>Next</button></form>"
      let before = try Self.element("Next", in: body)
      func error(_ now: String) throws -> AgentErrorCode? {
        let page = try AgentPage(now)
        do throws(AgentControlError) { try page.confirm(before) } catch {
          return error.code
        }
        return nil
      }
      #expect(try error(body) == nil)
      #expect(try error(body.replacing("Next", with: "Pay")) == .targetMutated)
      #expect(try error(body.replacing("'/a'", with: "'/b'")) == .targetMutated)
      #expect(try error(body.replacing("<input", with: "<input type='file'")) == .targetMutated)
      #expect(try error(body.replacing("<button>", with: "<button unseen=''>")) == .staleRef)
      #expect(try error("<p>Gone</p>") == .staleRef)
    }

    @Test func theSameNumberOnAnotherPageIsAnotherElement() throws {
      let body = "<button>Next</button>"
      let before = try #require(AgentPage(body).elements().first)
      #expect(throws: AgentControlError.self) {
        try AgentPage(body, at: "https://other.example/").confirm(before)
      }
      var answer = try AgentPageSample(body, at: Self.site).document
      var root = try #require(answer["root"] as? [String: Any])
      root["backendNodeId"] = 99
      answer["root"] = root
      let tree = try #require(AgentPageTree(reply: answer))
      let page = AgentPage(
        tree: tree,
        accessibility: AgentScreenReaderSample(tree).replies
          .compactMapValues { AgentAccessibilityTree(reply: $0) })
      let now = try #require(page.element(before.backendNodeId))
      #expect(now.facts == before.facts && now != before)
    }

    // MARK: - What is around it

    private static func entry(_ name: String, _ body: String) throws -> String? {
      try element(name, in: body).entry?.text
    }

    @Test(arguments: [
      ("<ul><li><b>Dana</b><button>Delete</button><button>Star</button></li></ul>", "Dana"),
      ("<table><tr><td>Rent</td><td><button>Delete</button></td></tr></table>", "Rent"),
      ("<dialog><p>Delete all?</p><button>Delete</button></dialog>", "Delete all?"),
      ("<div role='listitem'><p>Rent</p><span><button>Delete</button></span></div>", "Rent"),
      (
        "<div role='row'><b>Dana</b><span><i>Rent</i><button>Delete</button></span></div>",
        "Dana Rent"
      ),
      // The name is often a link, and nothing says that this is a row.
      ("<p>Mails</p><div><a href='/1'>Rent</a><button>Delete</button></div>", "Rent"),
      ("<div><p before='Rent'/><button>Delete</button></div>", "Rent"),
      // What is hidden until one points at it.
      ("<ul><li>Dana<i unseen=''>Reply</i><button>Delete</button></li></ul>", "Dana Reply"),
      // A row that says nothing.
      ("<div>Rent<ul><li><button>Delete</button></li></ul></div>", "Rent"),
    ])
    func aButtonKnowsWhatIsBesideIt(body: String, beside: String) throws {
      #expect(try Self.entry("Delete", body) == beside)
    }

    @Test func nothingIsBesideAnElementThatSaysItself() throws {
      #expect(try Self.entry("Delete", "<button>Delete</button>") == nil)
      #expect(try Self.entry("Link", "<p>Text <a href='/x'>Link</a></p>") == nil)
      #expect(
        try Self.entry("Dana", "<ul><li>Noa<div role='row' tabindex='0'>Dana</div></li></ul>")
          == nil)
      let long = String(repeating: "word ", count: 1_000)
      #expect(try Self.entry("Delete", "<div>\(long)<button>Delete</button></div>") == nil)
    }

    /// Lists use their rows again for other entries, and keep the button.
    @Test func aButtonInARowThatShowsSomethingElseIsAnotherOne() throws {
      func page(_ text: String, hidden: String = "") throws -> AgentPage {
        try AgentPage(
          "<ul><li><b>\(text)</b><i unseen=''>\(hidden)</i><button>Delete</button></li></ul>")
      }
      let before = try page("Spam offer")
      let button = try #require(before.elements().first)
      #expect(before.textBeside(button) == "Spam offer")
      try page("Spam offer").confirm(button)
      let later = try page("Invoice from Dana")
      #expect(throws: AgentControlError.self) { try later.confirm(button) }
      #expect(throws: AgentControlError.self) {
        try page("Spam offer", hidden: "Dana").confirm(button)
      }
      let alone = try #require(AgentPage("<button>Delete</button>").elements().first)
      #expect(throws: AgentControlError.self) {
        try AgentPage("<button>Delete</button><p>Invoice</p>").confirm(alone)
      }
      // While Shaar types into it, a page may count the letters beside it.
      try later.confirm(button, isChangingEntry: true)
    }

    @Test func theQuestionNamesOnlyWhatIsShownBesideIt() throws {
      let page = try AgentPage(
        "<ul><li>Dana<i unseen=''>Reply</i><i aria-hidden='true'>New</i><button>Delete</button>"
          + "</li></ul>")
      // The page keeps "New" from a screen reader, and a user sees it.
      #expect(try page.textBeside(#require(page.elements().first)) == "Dana New")
      let secret = try AgentPage(
        "<ul><li>Card 4111 1111 1111 1111<button>Delete</button></li></ul>")
      #expect(try secret.textBeside(#require(secret.elements().first)) == "[withheld]")
    }

    // MARK: - A name that does not say what is shown

    @Test func aNameThatNobodySeesComesWithWhatIsShown() throws {
      func shown(_ body: String) throws -> String? {
        try #require(AgentPage(body).elements().first).shownText
      }
      #expect(try shown("<button aria-label='Harmless'>Next</button>") == "Next")
      #expect(try shown("<button aria-label='Next' before='Withdraw all'/>") == "Withdraw all")
      #expect(try shown("<button>Next</button>") == nil)
      #expect(try shown("<button before='Withdraw all'>Next</button>") == nil)
    }

    // MARK: - Large pages

    /// A page can put thousands of controls beside each other. If the time grew with the square of
    /// their number, this would take minutes.
    @Test(
      .timeLimit(.minutes(1)),
      arguments: ["<input name='f'/>", "<a href='/x'>Link</a>", "<li><button>Delete</button></li>"])
    func manyControlsTakeNoLongTime(control: String) throws {
      let page = try AgentPage("<form>" + String(repeating: control, count: 5_000) + "</form>")
      #expect(page.elements().count == 5_000)
      #expect(page.elements(atMost: 3).count == 3)
    }

    // MARK: - References

    @Test func aReferenceCountsForTheLastSnapshotOnly() throws {
      let page = try AgentPage("<button>One</button><button>Two</button>")
      let elements = page.elements()
      let start = ContinuousClock.now
      var references = AgentPageReferences()
      references.remember(elements, at: start)
      func code(_ name: String, _ generation: Int, after: Duration = .zero) -> AgentErrorCode? {
        do throws(AgentControlError) {
          _ = try references.element(name, generation: generation, at: start + after)
        } catch { return error.code }
        return nil
      }
      #expect(try references.element("@e2", generation: 1, at: start) == elements[1])
      for wrong in ["@e0", "@e3", "@e02", "@e+2", "e2", "2", "@E2", ""] {
        #expect(code(wrong, 1) == .staleRef, "\(wrong)")
      }
      #expect(code("@e2", 0) == .staleRef && code("@e2", 2) == .staleRef)
      #expect(code("@e2", 1, after: .seconds(899)) == nil)
      #expect(code("@e2", 1, after: .seconds(900)) == .staleRef)

      references.remember([elements[1]], at: start)
      #expect(references.generation == 2)
      #expect(code("@e1", 1) == .staleRef && code("@e2", 2) == .staleRef)
      #expect(try references.element("@e1", generation: 2, at: start) == elements[1])
    }
  }
#endif
