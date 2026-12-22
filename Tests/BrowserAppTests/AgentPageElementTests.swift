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
        "<div><span>Dana</span></div><span>Lunch on <b>Friday</b></span>"
      ).replacing("<ul>", with: "<ul aria-label='Inbox'>")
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
      #expect(result.listItems?.listName == "inbox")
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

    private static func beside(_ name: String, _ body: String) throws -> String? {
      let page = try AgentPage(body)
      return page.textBeside(
        try #require(page.elements().first { $0.facts.accessibleName == name }))?.text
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
      // The name is a button, a picture or the label of a box, or the row has a label.
      ("<ul><li><button>Rent</button><button>Delete</button></li></ul>", "Rent"),
      ("<div><div><button>Rent</button><button>Delete</button></div></div>", "Rent"),
      ("<ul><li><img alt='Rent'/><button>Delete</button></li></ul>", "Rent"),
      (
        "<ul><li><input type='checkbox' aria-label='Rent'/><button>Delete</button></li></ul>",
        "Rent"
      ),
      ("<ul><li aria-label='Rent'><button>Delete</button></li></ul>", "Rent"),
      // A row that says nothing.
      ("<div>Rent<ul><li><button>Delete</button></li></ul></div>", "Rent"),
    ])
    func aButtonKnowsWhatIsBesideIt(body: String, beside: String) throws {
      #expect(try Self.beside("Delete", body) == beside)
    }

    @Test func nothingIsBesideAnElementThatSaysItself() throws {
      #expect(try Self.beside("Delete", "<button>Delete</button>") == nil)
      #expect(try Self.beside("Link", "<p>Text <a href='/x'>Link</a></p>") == nil)
      #expect(
        try Self.beside("Dana", "<ul><li>Noa<div role='row' tabindex='0'>Dana</div></li></ul>")
          == nil)
      let long = String(repeating: "word ", count: 1_000)
      #expect(try Self.beside("Delete", "<div>\(long)<button>Delete</button></div>") == nil)
      // A row is a row, however long it is.
      let page = try AgentPage(
        "<article><h2>Rent</h2>\(long)\(long)<button>Delete</button></article>")
      let button = try #require(page.elements().first)
      let row = try #require(page.textBeside(button))
      #expect(row.text.hasPrefix("Rent word") && !row.isInDialog)
      // A question shows 4,096 letters and says that the row goes on.
      #expect((9_000...10_100).contains(row.text.count))
    }

    /// Only both rows together say whose entry this is.
    @Test(arguments: [
      (
        "<table><tr><td>OUTER</td><td><ul><li>Old</li><li>New <button>Delete</button></li></ul>"
          + "</td></tr></table>", "New, OUTER"
      ),
      ("<ul><li>OUTER<ul><li>New <button>Delete</button></li></ul></li></ul>", "New, OUTER"),
      (
        "<table><tr><td>OUTER</td><td><table><tr><td>New</td><td><button>Delete</button></td></tr>"
          + "</table></td></tr></table>", "New, OUTER"
      ),
      ("<dialog>OUTER<ul><li>New <button>Delete</button></li></ul></dialog>", "New, OUTER"),
      (
        "<div role='row'>OUTER<div role='list'><div role='listitem'>New <button>Delete</button>"
          + "</div></div></div>", "New, OUTER"
      ),
      ("<article>OUTER<ul><li>New <button>Delete</button></li></ul></article>", "New, OUTER"),
      // The other entries of the same list say nothing about this one.
      ("<ul><li><ul><li>OUTER</li><li>New <button>Delete</button></li></ul></li></ul>", "New"),
    ])
    func aRowInAnotherRowBelongsToBoth(shape: String, beside: String) throws {
      func body(_ outer: String) -> String { shape.replacing("OUTER", with: outer) }
      #expect(
        try Self.beside("Delete", body("Invoice")) == beside.replacing("OUTER", with: "Invoice"))
      let button = try #require(AgentPage(body("Invoice")).elements().last)
      try AgentPage(body("Invoice")).confirm(button)
      let error = #expect(throws: AgentControlError.self) {
        try AgentPage(body("Contract")).confirm(button)
      }
      #expect(error?.code == .targetMutated)
    }

    @Test func aDialogIsCalledADialogAndARowInItARow() throws {
      func isInDialog(_ body: String) throws -> Bool? {
        let page = try AgentPage(body)
        return try page.textBeside(#require(page.elements().first))?.isInDialog
      }
      let button = "Dana <button>Delete</button>"
      #expect(try isInDialog("<dialog>\(button)</dialog>") == true)
      #expect(try isInDialog("<div role='alertdialog'>\(button)</div>") == true)
      #expect(try isInDialog("<dialog>Team<ul><li>\(button)</li></ul></dialog>") == false)
    }

    /// A long mail is protected as a short one is, although the button is in a small row of its own.
    @Test(arguments: [
      "<ul><li><button>Reply</button></li><li><button>Delete</button></li></ul><p>LONG</p>",
      "<ul><li><button>Reply</button><button>Delete</button></li></ul><p>LONG</p>",
      "<ul><li><button>Delete</button><i>Shift+3</i></li></ul><p>LONG</p>",
      "<p>LONG</p><ul><li><i>report.pdf</i><button>Delete</button></li></ul>",
      "<p>LONG</p><div role='dialog'><i>More</i><button>Delete</button></div>",
      "<p>LONG</p><table><tr><td>Size</td><td><button>Delete</button></td></tr></table>",
    ])
    func aLongArticleIsKnownByItsHeadings(content: String) throws {
      let long = String(repeating: "word ", count: 1_000)
      let titles = [
        "<h2>NAME</h2>", "<div role='heading'>NAME</div>", "<h5><img alt='NAME'/></h5>",
        "<h1>Mail</h1><h2>NAME</h2>",
      ]
      for title in titles {
        func page(_ name: String) throws -> AgentPage {
          try AgentPage(
            "<article>\(title)\(content)</article>"
              .replacing("LONG", with: long).replacing("NAME", with: name))
        }
        let first = try page("Spam offer")
        let button = try #require(first.elements().last)
        let beside = try #require(first.textBeside(button))
        #expect(beside.text.contains(title.contains("Mail") ? "Mail" : "Spam offer"))
        #expect(!beside.isInUntitledArticle)
        try first.confirm(button)
        let error = #expect(throws: AgentControlError.self) {
          try page("Invoice from Dana").confirm(button)
        }
        #expect(error?.code == .targetMutated, "\(title)")
      }
    }

    @Test func aLongArticleCanHaveALabelOrNoTitle() throws {
      func page(_ label: String, _ title: String = "") throws -> AgentPage {
        let long = String(repeating: "word ", count: 1_000)
        return try AgentPage(
          "<article \(label)>\(title)\(long)<ul><li>New <button>Delete</button></li></ul></article>"
        )
      }
      let labelled = try page("aria-label='Rent'")
      let button = try #require(labelled.elements().first)
      #expect(labelled.textBeside(button)?.text == "New, Rent")
      #expect(throws: AgentControlError.self) { try page("aria-label='Bill'").confirm(button) }
      let untitled = try page("")
      let other = try #require(untitled.elements().first)
      #expect(untitled.textBeside(other)?.text == "New")
      #expect(untitled.textBeside(other)?.isInUntitledArticle == true)
      let hidden = try page("", "<h2 unseen=''>Rent</h2>")
      let last = try #require(hidden.elements().first)
      #expect(hidden.textBeside(last)?.isInUntitledArticle == true)
      #expect(throws: AgentControlError.self) {
        try page("", "<h2 unseen=''>Bill</h2>").confirm(last)
      }
    }

    /// Otherwise a clock anywhere on the page would stop every click in it.
    @Test func whatIsWrittenInALongArticleMayChange() throws {
      func page(_ time: String) throws -> AgentPage {
        let long = String(repeating: "word ", count: 1_000)
        return try AgentPage(
          "<article>\(time) \(long)<ul><li>New <button>Delete</button></li></ul></article>")
      }
      let button = try #require(page("10:00").elements().first)
      #expect(try page("10:00").textBeside(button)?.text == "New")
      try page("10:01").confirm(button)
    }

    /// Lists use their rows again for other entries, and keep the button.
    @Test func aButtonInARowThatShowsSomethingElseIsAnotherOne() throws {
      func page(_ text: String, hidden: String = "") throws -> AgentPage {
        try AgentPage(
          "<ul><li><b>\(text)</b><i unseen=''>\(hidden)</i><button>Delete</button></li></ul>")
      }
      let before = try page("Spam offer")
      let button = try #require(before.elements().first)
      #expect(before.textBeside(button)?.text == "Spam offer")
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

    /// The name of a row is not always a text.
    @Test(arguments: [
      "<ul><li><button>NAME</button><button>Delete</button></li></ul>",
      "<div><div><button>NAME</button><button>Delete</button></div><p>LONG</p></div>",
      "<ul><li><input type='checkbox' aria-label='NAME'/><button>Delete</button></li></ul>",
      "<ul><li aria-label='NAME'><button>Delete</button></li></ul>",
      "<ul><li><img alt='NAME'/><button>Delete</button></li></ul>",
      "<ul><li><i title='NAME'/><button>Delete</button></li></ul>",
      "<ul><li><input type='button' value='NAME'/><button>Delete</button></li></ul>",
      "<ul><li><a href='/x'>NAME</a><button>Delete</button></li></ul>",
      "<ul><li><a href='/NAME'>Open</a><button>Delete</button></li></ul>",
      "<ul><li><span before='NAME'/><button>Delete</button></li></ul>",
      "<ul><li><x-t><shadow><b>NAME</b></shadow></x-t><button>Delete</button></li></ul>",
      "<article><h2>NAME</h2><p>LONG</p><button>Delete</button></article>",
      "<article><p>LONG</p><p>NAME</p><button>Delete</button></article>",
    ])
    func aRowWithAnotherNameIsAnotherRow(shape: String) throws {
      let shape = shape.replacing("LONG", with: String(repeating: "word ", count: 1_000))
      func page(_ name: String) throws -> AgentPage {
        try AgentPage(shape.replacing("NAME", with: name))
      }
      let button = try #require(
        page("Spam").elements().first { $0.facts.accessibleName == "Delete" })
      try page("Spam").confirm(button)
      let error = #expect(throws: AgentControlError.self) { try page("Dana").confirm(button) }
      #expect(error?.code == .targetMutated && error?.message.contains("row") == true)
    }

    /// Otherwise a dialog could not be filled in and then sent.
    @Test func whatIsTypedIntoAFieldIsNoOtherRow() throws {
      func page(_ value: String) throws -> AgentPage {
        try AgentPage(
          """
          <dialog><p>New mail</p><input aria-label='To' value='\(value)'/>
          <div contenteditable='' aria-label='Text'>\(value)</div><button>Save</button></dialog>
          """)
      }
      let save = try #require(page("Da").elements().last)
      try page("Dana").confirm(save)
    }

    @Test func theQuestionNamesOnlyWhatIsShownBesideIt() throws {
      let page = try AgentPage(
        "<ul><li>Dana<i unseen=''>Reply</i><i aria-hidden='true'>New</i><button>Delete</button>"
          + "</li></ul>")
      // The page keeps "New" from a screen reader, and a user sees it.
      #expect(try page.textBeside(#require(page.elements().first))?.text == "Dana New")
      let secret = try AgentPage(
        "<ul><li>Card 4111 1111 1111 1111<button>Delete</button></li></ul>")
      #expect(try secret.textBeside(#require(secret.elements().first))?.text == "[withheld]")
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

    @Test(.timeLimit(.minutes(1)))
    func manyButtonsInOneRowTakeNoLongTime() throws {
      let buttons = String(repeating: "<div><button>Delete</button></div>", count: 5_000)
      let page = try AgentPage("<article><p>Rent</p>\(buttons)</article>")
      let elements = page.elements()
      #expect(elements.count == 5_000 && Set(elements.map(\.entry?.content)).count == 1)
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
