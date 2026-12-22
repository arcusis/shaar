// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  /// What Shaar finds out about an element has to reach the rules for sensitive actions complete.
  @Suite struct AgentElementFactsTests {
    private typealias Rules = AgentSensitiveActionClassifier
    private static let site = "https://site.example"

    private static func facts(_ body: String, _ name: String) throws -> AgentElementDescriptor {
      let page = try AgentPage(body)
      return page.facts(of: try page.element(name).index)
    }

    private static func asks(_ body: String, _ name: String) throws -> Bool {
      Rules.assessClick(try facts(body, name), currentOrigin: site, session: .nothingRead)
        .isSensitive
    }

    private static func isSecret(_ body: String, former: Set<Int> = []) throws -> Bool {
      let page = try AgentPageSample(body, at: site).page(formerPasswordFields: former)
      return page.isSecret[try page.element("Field").index]
    }

    // MARK: - Every fact

    @Test func noFactIsLeftOut() throws {
      let page = try AgentPage(
        "<form><input/><button>Go</button></form><a href='/x'>Link</a><p>Text</p><div role='row'/>")
      for node in page.tree.nodes where node.isElement {
        let facts = page.facts(of: node.index)
        let missing = Mirror(reflecting: facts).children.compactMap(\.label).filter { label in
          let value = Mirror(reflecting: facts).children.first { $0.label == label }?.value
          return Mirror(reflecting: value ?? 0).displayStyle == .optional
            && Mirror(reflecting: value ?? 0).children.isEmpty
        }
        // Texts that an element may not have, and what no page can say of itself.
        #expect(
          Set(missing).isSubset(of: [
            "role", "inputType", "autocomplete", "webkitTextSecurity", "label", "name", "id",
            "placeholder", "href", "formAction", "formMethod", "formRole", "tabIndex", "listName",
            "accessibleName",
          ]), "\(node.tag): \(missing)")
      }
    }

    @Test func theFactsOfAFieldAreItsOwn() throws {
      let field = try Self.facts(
        """
        <label for='f1'>Town</label>
        <input type='TEXT' name='town' id='f1' placeholder='City' tabindex='3' title='Where'/>
        """, "f1")
      #expect((field.tagName, field.inputType, field.accessibleName) == ("input", "text", "Town"))
      #expect((field.name, field.id, field.placeholder) == ("town", "f1", "City"))
      #expect((field.label, field.tabIndex) == ("Where Town", 3))
      #expect(field.isContentEditable == false && field.adjacentSingleCharNumericCount == 0)
      #expect(field.owningFormVerified == false && field.formMethod == nil)
      #expect(!Rules.assessFill(field, value: "Haifa", session: .nothingRead).isSensitive)
      #expect(try Self.facts("<div contenteditable=''  id='a'/>", "a").isContentEditable == true)
    }

    // MARK: - Fields for secrets

    @Test(arguments: [
      "<input type=' Password ' aria-label='Field'/>",
      "<input autocomplete='section-a cc-number' aria-label='Field'/>",
      "<input id='x' aria-label='Field'/><label for='x'>Credit card number</label>",
      "<label>Password <input aria-label='Field'/></label>",
      "<label unseen=''>Password <input aria-label='Field' id='Field'/></label>",
      "<textarea aria-label='Field' name='api_key'/>",
      "<select aria-label='Field' title='Security code'/>",
      "<div role='textbox' aria-label='Field' id='otp-code'/>",
      "<div contenteditable='' aria-label='Field' title='Recovery phrase'/>",
      "<p style='-WebKit-Text-Security: disc'><b role='button' aria-label='Field'/></p>",
      "<div><input maxlength='1' aria-label='Field'/><input maxlength='1'/></div>"
        + "<div><input maxlength='1'/><input maxlength=' 1 '/></div>",
    ])
    func aFieldForASecretIsFound(body: String) throws {
      #expect(try Self.isSecret(body))
    }

    @Test(arguments: [
      "<input aria-label='Field'/>", "<input type='checkbox' aria-label='Field' title='Password'/>",
      "<button aria-label='Field'>Reset password</button>",
      "<div><input maxlength='1' aria-label='Field'/><input maxlength='1'/></div>",
      "<h1 aria-label='Field' role='button'>Password</h1>",
    ])
    func whatIsNoFieldForASecretStaysReadable(body: String) throws {
      #expect(try !Self.isSecret(body))
    }

    @Test func aFieldThatShowsItsPasswordStaysASecret() throws {
      let body = "<input type='text' aria-label='Field'/>"
      let number = try AgentPageSample(body, at: Self.site).number(of: "Field")
      #expect(try Self.isSecret(body, former: [number]))
      #expect(try !Self.isSecret(body, former: [number + 1]))
    }

    /// Nobody knows what another site asks for.
    @Test func aFieldOfAnotherSiteCountsAsASecret() throws {
      let input = "<input aria-label='Field'/>"
      #expect(try Self.isSecret("<iframe src='https://bank.example/'>\(input)</iframe>"))
      #expect(try !Self.isSecret("<iframe src='/in'>\(input)</iframe>"))
    }

    // MARK: - Names

    @Test func aButtonIsJudgedByItsLabelAndItsIdentifier() throws {
      func asks(_ attributes: String) throws -> Bool {
        try Self.asks("<button type='button' \(attributes)/>", "b")
      }
      #expect(try !asks("id='b' aria-label='Next'"))
      #expect(try Self.asks("<button type='button' id='delete-account'>Next</button>", "Next"))
      #expect(try asks("id='b' aria-label='Next' name='payNow'"))
      #expect(try asks("id='b' aria-label='Zorble'"))
    }

    @Test(arguments: [
      "<button type='button' aria-label='Next'>Withdraw all</button>",
      "<button type='button' aria-label='Next'><i aria-hidden='true'>Withdraw</i></button>",
      "<button type='button' aria-label='Next'><i inert=''>Withdraw</i></button>",
      "<input type='button' aria-label='Next' value='Withdraw all'/>",
      "<a href='#' aria-label='Next'>Withdraw all</a>",
      "<summary aria-label='Next'><button type='button'>Withdraw</button></summary>",
      "<button type='button' aria-label='Next'><iframe src='/x'/></button>",
      "<div role='button' aria-label='Withdraw'><button type='button'>Next</button></div>",
      // The text comes from outside of the shadow root that the button is in.
      "<x-b>Withdraw<shadow><button type='button' aria-label='Next'><slot/></button></shadow></x-b>",
      "<x-b><shadow><button type='button' aria-label='Next'><x-t><shadow>Withdraw</shadow></x-t>"
        + "</button></shadow></x-b>",
      // The button around it is inside the shadow root.
      "<x-b><b tabindex='0' role='tab'>Next</b><shadow><button><slot/></button></shadow></x-b>",
    ])
    func aHarmlessNameOverSomethingElseAsks(body: String) throws {
      #expect(try Self.asks(body, "Next"))
    }

    @Test(arguments: [
      "<button type='button'>Next</button>",
      "<button type='button'>Next<i unseen=''>Please wait</i></button>",
      "<button type='button'>Next<style>.a {}</style></button>",
      "<button type='button' aria-label='Next'>x</button>", "<button>Next</button>",
      "<input type='button' value='Next'/>",
      "<x-b>Next<shadow><button><slot/></button></shadow></x-b>",
    ])
    func aNameThatSaysWhatIsThereNeedsNoQuestion(body: String) throws {
      #expect(try !Self.asks(body, "Next"))
    }

    @Test func aTextTooLongToCompareLeavesTheFactOpen() throws {
      let text = String(repeating: "word ", count: 2_000)
      let facts = try Self.facts("<button aria-label='Next'>\(text)</button>", "Next")
      #expect(facts.nameMatchesVisibleText == nil)
    }

    // MARK: - Addresses

    @Test(arguments: [
      ("/a", "https://site.example/a"), ("b?c=1#d", "https://site.example/b?c=1#d"),
      ("//else.example/", "https://else.example/"), ("\\\\else.example/", "https://else.example/"),
      ("/\\else.example/", "https://else.example/"), ("/a?x=\\", "https://site.example/a?x=%5C"),
      (" ht&#10;tps://else.example/ ", "https://else.example/"),
      ("javascript:go()", "javascript:go()"),
    ])
    func anAddressIsReadAsTheEngineDoes(written: String, address: String) throws {
      #expect(try Self.facts("<a href='\(written)'>Link</a>", "Link").href == address)
      let link =
        "<a xmlns:xlink='http://www.w3.org/1999/xlink' xlink:href='\(written)' aria-label='Link'/>"
      #expect(try Self.facts("<svg>\(link)</svg>", "Link").href == address)
    }

    @Test func theEndOfALongAddressIsJudgedToo() throws {
      let start = "/list?x=" + String(repeating: "a", count: 520)
      #expect(try !Self.asks("<a href='\(start)'>Zorble</a>", "Zorble"))
      #expect(try Self.asks("<a href='\(start)&amp;action=delete'>Zorble</a>", "Zorble"))
    }

    /// A page can give one `id` to thousands of labels, and put one label around thousands of
    /// fields.
    @Test func theFirstLabelsOfAFieldCount() throws {
      let labels = (1...9).map { "<label for='f'>L\($0)</label>" }.joined()
      let named = try Self.facts(labels + "<input id='f' aria-label='Field'/>", "Field").label
      #expect(named == "Field L1 L2 L3 L4 L5 L6 L7 L8")
      let page = try AgentPage(
        "<label>Town" + String(repeating: "<input/>", count: 50) + "</label>")
      let fields = page.tree.nodes.filter { $0.tag == "input" }
      #expect(fields.map { page.facts(of: $0.index).label } == Array(repeating: "Town", count: 50))
    }

    // MARK: - Around the element

    @Test func onlyAQuestionOfThePageCountsAsAlertDialog() throws {
      func facts(_ start: String) throws -> [Bool?] {
        let tag = start.prefix { $0 != " " }
        let button = try Self.facts("<\(start)><button>Zorble</button></\(tag)>", "Zorble")
        return [button.isInDialog, button.isInAlertDialog]
      }
      #expect(try facts("div role='alertdialog'") == [true, true])
      #expect(try facts("div role='dialog' aria-modal='true'") == [true, false])
      #expect(try facts("dialog open=''") == [true, false])
      #expect(try facts("dialog") == [false, false])
      // A panel beside the page is no dialog that blocks it.
      #expect(try facts("div role='dialog'") == [false, false])
    }

    @Test(arguments: [
      ("<ul><li><a href='/x'>Zorble</a></li></ul>", true),
      ("<div role='grid'><div role='row' tabindex='0'>Zorble</div></div>", true),
      ("<div role='row'>Zorble</div><div role='row'>B</div>", true),
      ("<div role='row'>Zorble</div>", false),
      ("<div><a href='/x'>Zorble</a><b>Text</b></div>", false),
      ("<div role='row'>Zorble</div><div role='tab'>B</div>", false),
      ("<ul role='toolbar'><li role='row'>Zorble</li></ul>", false),
    ])
    func anItemOfAListIsRecognized(body: String, isInList: Bool) throws {
      #expect(try Self.facts(body, "Zorble").isInList == isInList)
    }

    @Test func aListIsNamedByItsLabelOnly() throws {
      func listName(_ attributes: String) throws -> String? {
        try Self.facts("<div \(attributes)><div role='row'>Zorble</div></div>", "Zorble").listName
      }
      #expect(try listName("role='grid' aria-label='Inbox'") == "Inbox")
      #expect(try listName("role='grid'") == nil)
      #expect(try listName("aria-label='Inbox'") == nil)
    }

    @Test(arguments: [
      ("class='btn btn-danger'", true), ("data-variant='Destructive'", true),
      ("class='dangerous-goods'", false), ("class='btn'", false),
    ])
    func aButtonThatWarnsIsRecognized(attributes: String, isDanger: Bool) throws {
      let facts = try Self.facts("<button \(attributes)>Zorble</button>", "Zorble")
      #expect(facts.isDestructiveStyled == isDanger)
    }

    // MARK: - Forms

    @Test func aButtonWithoutATypeSendsOnlyTheFormItIsIn() throws {
      let button = "<button>Show more</button>"
      let post = "method='post' action='/x'"
      #expect(try !Self.asks(button, "Show more"))
      #expect(try Self.asks("<form \(post)>\(button)</form>", "Show more"))
      let named = "<button form='f'>Show more</button><form id='f' \(post)/>"
      #expect(try Self.asks(named, "Show more"))
      #expect(try Self.facts(named, "Show more").formMethod == "post")
      // The page names a form that is not there, so the button has none.
      let other = "<form \(post)><button form='none'>Show more</button></form>"
      #expect(try Self.facts(other, "Show more").formMethod == nil)
    }

    /// The engine puts the controls of such a form beside it.
    @Test func aFormThatBeginsInATableKeepsItsControls() throws {
      let facts = try Self.facts(
        """
        <table><form method='post' action='/x'/><tr><td><input type='password'/></td>
        <td><button>Next</button></td></tr></table>
        """, "Next")
      #expect((facts.formMethod, facts.inputType) == ("post", "submit"))
      #expect(facts.hasCredentialFieldInForm == true)
      #expect(facts.owningFormVerified == false)
      let beside = try Self.facts("<div><form method='post'/><button>Next</button></div>", "Next")
      #expect(beside.formMethod == nil)
    }

    @Test func aButtonCanSendAFormSomewhereElse() throws {
      func field(_ button: String) throws -> AgentElementDescriptor {
        try Self.facts(
          "<form action='/a'><input id='f'/><button type='button'/>\(button)</form>", "f")
      }
      let plain = try field("<button/>")
      #expect((plain.formMethod, plain.formAction) == ("get", "https://site.example/a"))
      #expect(plain.hasAnyControlFormActionOrMethodOverride == false)
      let other = try field("<button formaction='//else.example' formmethod='POST'/>")
      #expect((other.formMethod, other.formAction) == ("post", "https://else.example"))
      #expect(other.hasAnyControlFormActionOrMethodOverride == true)
      let own = try Self.facts("<form action='/a'><button formaction=''>Go</button></form>", "Go")
      #expect(own.formAction == "https://site.example/account")
    }

    @Test func whatIsInTheFormIsCounted() throws {
      func form(_ controls: String) throws -> AgentElementDescriptor {
        try Self.facts("<form>\(controls)<button>Go</button></form>", "Go")
      }
      let empty = try form("")
      #expect(
        [
          empty.hasFileInputInForm, empty.hasCredentialFieldInForm, empty.hasMultilineComposer,
          empty.hasHiddenInputsInForm, empty.hasNonSearchInputsInForm,
        ] == Array(repeating: false, count: 5))
      #expect(empty.formTextFieldCount == 0 && empty.owningFormVerified == true)
      #expect(try form("<input type='file'/>").hasFileInputInForm == true)
      #expect(try form("<input type='password'/>").hasCredentialFieldInForm == true)
      #expect(try form("<input type='hidden'/>").hasHiddenInputsInForm == true)
      #expect(try form("<textarea/>").hasMultilineComposer == true)
      #expect(try form("<div contenteditable=''/>").hasMultilineComposer == true)
      #expect(try form("<input type='checkbox'/>").hasNonSearchInputsInForm == true)
      #expect(try form("<input/><textarea/><select/>").formTextFieldCount == 2)
      let foreign = "<iframe src='https://b.example'><form><button>Go</button></form></iframe>"
      #expect(try Self.facts(foreign, "Go").owningFormVerified == false)
    }

    // MARK: - Searching

    private static let field = "<input type='search' aria-label='Search'/>"

    private static func searchAsks(_ body: String) throws -> Bool {
      let field = try facts(body, "Search")
      return Rules.assessPress(
        key: "Enter", element: field, currentOrigin: site, session: .nothingRead
      ).isSensitive
    }

    @Test(arguments: [
      "<form action='/search' role='search'>\(field)</form>", "<form>\(field)</form>",
      "<form action='/s' method='get'><input type='hidden' name='lang'/>\(field)</form>",
      "<form action='/s'><input name='q' aria-label='Search'/><button>Search</button></form>",
      "<search><form action='/s'><input name='x' aria-label='Search'/></form></search>",
    ])
    func aSearchNeedsNoQuestion(body: String) throws {
      #expect(try !Self.searchAsks(body))
    }

    @Test(arguments: [
      field, "<form method='post'>\(field)</form>", "<form action='//b.example'>\(field)</form>",
      "<form>\(field)<input type='text' name='amount'/></form>",
      "<form>\(field)<input type='checkbox' name='all'/></form>",
      "<form>\(field)<button formmethod='post'>Go</button></form>",
      "<form>\(field)<button formaction='//b.example'>Go</button></form>",
      "<form>\(field)<input type='password'/></form>", "<form>\(field)<textarea/></form>",
      "<div role='alertdialog'><form>\(field)</form></div>",
      "<iframe src='https://b.example/'><form>\(field)</form></iframe>",
    ])
    func whatIsMoreThanASearchAsks(body: String) throws {
      #expect(try Self.searchAsks(body))
    }

    @Test func aSearchAsksTheSameSiteForOneText() throws {
      func facts(_ body: String) throws -> AgentElementDescriptor { try Self.facts(body, "Search") }
      #expect(try facts("<form>\(Self.field)</form>").isSameOriginSearchForm == true)
      #expect(
        try facts("<form action='//b.example'>\(Self.field)</form>").isSameOriginSearchForm == false
      )
      let two = try facts("<form>\(Self.field)<input type='search'/></form>")
      #expect(two.hasNonSearchInputsInForm == true)
    }

    @Test func aSearchWithAnotherKindOfFieldIsMore() throws {
      let form = "<form role='search'><input type='number' aria-label='Price'/></form>"
      #expect(try Self.facts(form, "Price").hasNonSearchInputsInForm == true)
      let town = "<form role='search'><input aria-label='Town'/></form>"
      #expect(try Self.facts(town, "Town").hasNonSearchInputsInForm == false)
    }

    @Test func theFirstButtonOfAFormSendsIt() throws {
      let form = """
        <form action='/s'>\(Self.field)<button>Go</button>
        <button formaction='//b.example'>Other</button></form>
        """
      #expect(try Self.facts(form, "Search").formAction == Self.site + "/s")
    }

    @Test func theFormOfAnIncompletePageIsNotCertain() throws {
      let sample = try AgentPageSample("<form><button>Go</button></form><p>A</p>", at: Self.site)
      let tree = try #require(AgentPageTree(reply: sample.document, maxNodes: 6))
      let button = try #require(tree.nodes.first { $0.tag == "button" })
      let page = AgentPage(tree: tree, accessibility: [:])
      #expect(page.facts(of: button.index).owningFormVerified == false)
    }
  }
#endif
