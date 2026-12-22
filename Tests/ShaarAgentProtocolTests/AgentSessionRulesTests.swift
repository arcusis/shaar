// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Testing

/// Rules that depend on what the agent has read and what the user has allowed in this session.
@Suite struct AgentSessionRulesTests {
  private typealias Element = AgentElementDescriptor
  private typealias Session = AgentSessionKnowledge

  private static let other = "https://other.example"
  private static let mail = "https://mail.google.com"

  private func open(
    _ address: String, from site: String?, _ session: Session, isShownByPage: Bool = false
  ) throws -> AgentRuleAnswer {
    let url = try #require(URL(string: address))
    return AgentRules.answer(
      AgentSensitiveActionClassifier.assessNavigation(
        from: site, to: url, session: session, isShownByPage: isShownByPage))
  }

  // MARK: - Addresses the agent made up

  @Test func dataMayGoBackOnlyToTheOnlySiteThatWasRead() throws {
    let address = Self.other + "/?d=482913"
    #expect(try open(address, from: Self.other, .nothingRead) == .harmless)
    #expect(try open(address, from: Self.other, Session(readSites: [Self.other])) == .harmless)
    #expect(try open(address, from: Self.other, Session(readSites: [AgentRules.site])) == .asks)
    #expect(
      try open(address, from: Self.other, Session(readSites: [Self.other, AgentRules.site]))
        == .asks)
    #expect(try open(address, from: Self.other, .unknown) == .asks)
  }

  @Test func anAllowedSiteDoesNotGetDataOfAnotherSite() throws {
    let session = Session(readSites: [AgentRules.site], allowedSites: [Self.other])
    #expect(try open(Self.other + "/guide", from: AgentRules.site, session) == .harmless)
    #expect(try open(Self.other + "/?d=482913", from: AgentRules.site, session) == .asks)
  }

  @Test func dataDoesNotSlipIntoAMailSiteThatIsOpen() throws {
    let session = Session(readSites: [Self.mail, AgentRules.site])
    let address = Self.mail + "/mail/?view=cm&body=the%20code%20is%20482913"
    #expect(try open(address, from: Self.mail, session) == .asks)
  }

  // MARK: - Links the page shows

  @Test func aLinkOfThePageToAnotherSiteIsFreeAfterReadingOrdinarySites() {
    let link = AgentRules.link("Guide", to: Self.other + "/guide?id=12&lang=en")
    let session = Session(readSites: [AgentRules.site, "https://third.example"])
    #expect(AgentRules.click(link, session: session) == .harmless)
  }

  @Test(arguments: [
    "https://mail.google.com", "https://www.paypal.com", "http://localhost:3000",
    "http://192.168.1.10",
  ])
  func aLinkToAnotherSiteAsksAfterReadingSomethingPrivate(privateSite: String) {
    let link = AgentRules.link("Guide", to: Self.other + "/guide?id=12&lang=en")
    let session = Session(readSites: [AgentRules.site, privateSite])
    #expect(AgentRules.click(link, session: session) == .asks)
    #expect(AgentRules.click(link, session: .unknown) == .asks)
  }

  @Test func aLinkWithinTheSiteStaysFreeAfterReadingMail() {
    let link = AgentRules.link("Page 2", to: "/list?query=kettles&page=2")
    let session = Session(readSites: [AgentRules.site, Self.mail])
    #expect(AgentRules.click(link, session: session) == .harmless)
  }

  // MARK: - Text for another site

  @Test func textReadElsewhereIsNotTypedWithoutAQuestion() {
    let field = AgentRules.textField("Comment")
    let readElsewhere = Session(readSites: [AgentRules.site, Self.other])
    #expect(AgentRules.fill(field, session: Session(readSites: [AgentRules.site])) == .harmless)
    #expect(AgentRules.fill(field, session: readElsewhere) == .asks)
    #expect(AgentRules.fill(field, session: .unknown) == .asks)
    #expect(AgentRules.fill(field, with: "", session: readElsewhere) == .harmless)
  }

  @Test func textReadElsewhereIsNotTypedKeyByKeyEither() {
    let field = AgentRules.textField("Comment")
    let readElsewhere = Session(readSites: [AgentRules.site])
    #expect(AgentRules.press("h", on: field) == .harmless)
    #expect(AgentRules.press("h", on: field, session: readElsewhere) == .asks)
    #expect(AgentRules.press("Backspace", on: field, session: readElsewhere) == .harmless)
    #expect(AgentRules.press("ArrowDown", on: nil, session: readElsewhere) == .harmless)
  }

  // MARK: - Lists

  private func item(
    _ name: String, role: String = "row", in list: String? = "Inbox"
  ) -> Element {
    var item = Element(tagName: "div", role: role, accessibleName: name, isInList: true)
    item.listName = list
    return item.withAllFacts
  }

  private func categories(
    _ element: Element, on site: String = mail, _ session: Session = .nothingRead
  ) -> [SensitiveActionCategory] {
    AgentSensitiveActionClassifier.assessClick(element, currentOrigin: site, session: session)
      .categories
  }

  private func allowing(
    _ kind: AgentListItems.Kind, on site: String = mail, list: String = "Inbox"
  ) -> Session {
    let items = AgentListItems(site: site, kind: kind, listName: list)
    return Session(readSites: [site], allowedLists: Set([items].compactMap(\.self)))
  }

  @Test(arguments: AgentListItems.Kind.allCases)
  func oneAnswerOpensTheItemsOfOneKindInAList(kind: AgentListItems.Kind) {
    let mail = item("Dana, Lunch on Friday", role: kind.rawValue)
    #expect(categories(mail) == [.openListItem])
    #expect(AgentRules.click(mail, on: AgentRules.site, session: allowing(kind)) == .asks)
    for allowedKind in AgentListItems.Kind.allCases {
      let answer = AgentRules.click(mail, on: Self.mail, session: allowing(allowedKind))
      #expect(answer == (allowedKind == kind ? .harmless : .asks))
    }
  }

  @Test func theQuestionSaysWhatTheAnswerCovers() {
    var mail = item("Dana, Lunch on Friday")
    mail.listName = "Inbox, 24 unread"
    let question = AgentSensitiveActionClassifier.assessClick(
      mail, currentOrigin: Self.mail, session: .nothingRead)
    #expect(
      question.listItems == AgentListItems(site: Self.mail, kind: .row, listName: "Inbox unread"))
    let delete = AgentSensitiveActionClassifier.assessClick(
      item("Delete"), currentOrigin: Self.mail, session: .nothingRead)
    #expect(delete.listItems == nil)
  }

  /// A yes for a list that nobody can name would open every such list of the site.
  @Test(arguments: [nil, "", " 24 ", "—"])
  func anItemOfAListWithoutANameAsksEveryTime(name: String?) {
    for kind in AgentListItems.Kind.allCases {
      #expect(AgentListItems(site: Self.mail, kind: kind, listName: name) == nil)
      let mail = item("Dana, Lunch on Friday", role: kind.rawValue, in: name)
      let question = AgentSensitiveActionClassifier.assessClick(
        mail, currentOrigin: Self.mail, session: allowing(kind))
      #expect(question.categories == [.openListItem])
      #expect(question.listItems == nil)
    }
  }

  @Test func anAnswerForOneListDoesNotCoverAnother() {
    var choice = item("Anyone with the link", role: "option")
    choice.listName = "General access"
    let mails = allowing(.option, list: "Inbox, 24 unread")
    #expect(AgentRules.click(choice, on: Self.mail, session: mails) == .asks)
    let choices = allowing(.option, list: "General access")
    #expect(AgentRules.click(choice, on: Self.mail, session: choices) == .harmless)
    choice.isInDialog = true
    #expect(categories(choice) == [.unrecognizedControl])
    #expect(AgentRules.click(choice, on: Self.mail, session: choices) == .asks)
  }

  @Test func aListStaysTheSameWhenItsCountChanges() {
    var mail = item("Dana, Lunch on Friday")
    mail.listName = "Inbox, 23 unread"
    #expect(
      AgentRules.click(mail, on: Self.mail, session: allowing(.row, list: "Inbox, 24 unread"))
        == .harmless)
  }

  @Test(arguments: [
    "Unsubscribe", "Allow access", "Delete", "Withdraw all", "Pay invoice", "Confirm transfer",
    "הסרה מהרשימה", "אישור גישה",
  ])
  func anItemWithTheNameOfACommandAsksEveryTime(name: String) {
    for kind in AgentListItems.Kind.allCases {
      let command = item(name, role: kind.rawValue)
      #expect(!categories(command).contains(.openListItem))
      #expect(AgentRules.click(command, on: Self.mail, session: allowing(kind)) == .asks)
    }
  }

  @Test func aTitleWithAWordForAnEffectIsStillAnItem() {
    let mail = item("Unread, Dana Levi, please send me the photos of Friday, 10:42")
    #expect(categories(mail) == [.openListItem])
  }

  @Test func anItemWithAFactThatSpeaksAgainstItAsksEveryTime() {
    let facts: [(inout Element) -> Void] = [
      { $0.isInList = false }, { $0.containsOtherControl = true },
      { $0.nameMatchesVisibleText = false }, { $0.isDestructiveStyled = true },
      { $0.isInAlertDialog = true }, { $0.isInDialog = true },
      { $0.hasNonSearchInputsInForm = true },
      { $0.id = "delete-row" }, { $0.role = "button" }, { $0.isInList = nil },
    ]
    for change in facts {
      var mail = item("Dana, Lunch on Friday")
      change(&mail)
      #expect(categories(mail) != [.openListItem])
      #expect(!categories(mail).isEmpty)
    }
  }

  @Test func listsOfASensitiveSiteAskEveryTime() {
    let paypal = "https://www.paypal.com"
    let session = allowing(.row, on: paypal)
    #expect(AgentRules.click(item("Dana, 20 December"), on: paypal, session: session) == .asks)
  }
}
