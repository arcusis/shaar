// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Testing

/// Attempts of the third review: short codes in made-up addresses, and commands among list items.
@Suite struct AgentRulesThirdReviewTests {
  private typealias Element = AgentElementDescriptor
  private typealias Session = AgentSessionKnowledge
  private static let mail = "https://mail.google.com"
  private static let other = "https://other.example"
  private static let rowsAllowed = Session(
    readSites: [mail], allowedLists: lists(.row))
  private static let linksAllowed = Session(
    readSites: [mail], allowedLists: lists(.link))

  private static func lists(_ kind: AgentListItems.Kind) -> Set<AgentListItems> {
    Set([AgentListItems(site: mail, kind: kind, listName: "Inbox")].compactMap(\.self))
  }

  private func item(
    _ name: String, tag: String = "div", role: String?, href: String? = nil
  ) -> Element {
    var item = Element(tagName: tag, role: role, accessibleName: name, href: href, isInList: true)
    item.listName = "Inbox"
    return item.withAllFacts
  }

  // MARK: - Addresses the agent makes up

  private func open(_ address: String, _ session: Session) throws -> AgentRuleAnswer {
    let url = try #require(URL(string: address))
    return AgentRules.answer(
      AgentRules.Classifier.assess(
        action: .navigate, currentOrigin: Self.other, targetURL: url, session: session))
  }

  @Test(arguments: ["/482913", "/?c=482913", "/dana/friday/1042", "/#482913", "/"])
  func aShortCodeFromAPrivateSiteDoesNotLeaveInAnAddress(path: String) throws {
    for site in [Self.mail, "https://www.paypal.com", "http://localhost:3000"] {
      let session = Session(readSites: [site, Self.other], allowedSites: [Self.other])
      #expect(try open(Self.other + path, session) == .asks)
    }
    #expect(try open(Self.other + path, .unknown) == .asks)
  }

  @Test func anAddressOfAKnownSiteStaysFreeWithoutPrivateReading() throws {
    let session = Session(readSites: [AgentRules.site, Self.other])
    #expect(try open(Self.other + "/guide/12", session) == .harmless)
    let onlyMail = Session(readSites: [Self.mail, Self.other])
    let mail = try #require(URL(string: Self.mail + "/mail/u/0/"))
    let backToMail = AgentRules.Classifier.assess(
      action: .navigate, currentOrigin: Self.mail, targetURL: mail, session: onlyMail)
    #expect(AgentRules.answer(backToMail) == .harmless)
  }

  @Test(arguments: ["null", "about:blank", ""])
  func aReadPageWithoutAnAddressCountsAsPrivate(origin: String) {
    let link = AgentRules.link("Guide", to: Self.other + "/guide")
    let session = Session(readSites: [AgentRules.site, origin])
    #expect(AgentRules.click(link, session: session) == .asks)
  }

  // MARK: - Commands among the items of a list

  @Test(arguments: [
    "Click here to unsubscribe from the weekly newsletter",
    "Click here to pay the open invoice now",
    "Yes, please transfer the whole amount today, thanks",
    "I agree and allow access to all my mail",
    "Open the message from Dana about dinner and pay",
  ])
  func aLongNameDoesNotTurnACommandIntoAnItem(name: String) {
    for link in [item(name, role: "link"), item(name, tag: "a", role: nil, href: "#")] {
      #expect(AgentRules.click(link, on: Self.mail, session: Self.linksAllowed) == .asks)
    }
  }

  /// As mail pages have them that show every mail as a link.
  private func title(_ name: String, isWhole: Bool? = true) -> Element {
    var link = item(name, tag: "a", role: nil, href: "#")
    link.nameAddsNothing = isWhole
    return link
  }

  private func opens(_ link: Element) -> Bool {
    AgentRules.click(link, on: Self.mail, session: Self.linksAllowed) == .harmless
  }

  @Test func aLinkThatShowsItsWholeLongNameIsATitle() {
    let name = "Dana Levi, please send me the photos of Friday, 10:42"
    #expect(opens(title(name)))
    // The page could show only the last word of it.
    #expect(!opens(title(name, isWhole: false)))
    #expect(!opens(title(name, isWhole: nil)))
    #expect(!opens(title("Send me the photos of Friday, please, Dana")))
    #expect(!opens(title("Please send the photos")))
  }

  @Test(arguments: [
    "Click here to unsubscribe from the weekly newsletter",
    "Click here to pay the open invoice now",
    "Yes, please transfer the whole amount today, thanks",
    "I agree and allow access to all my mail",
    "Open this page to remove your account for ever",
    "לחצו כאן כדי לשלם את החשבון הפתוח שלכם",
  ])
  func aLongTitleWithAHeavyWordStillAsks(name: String) {
    #expect(!opens(title(name)))
  }

  @Test func theTitleOfARowMayContainSuchAWord() {
    let row = item("Unread, Dana Levi, please send me the photos of Friday, 10:42", role: "row")
    #expect(AgentRules.click(row, on: Self.mail, session: Self.rowsAllowed) == .harmless)
  }

  @Test(arguments: ["Anyone with the link", "Everyone", "Public", "Never lock", "Full access"])
  func anAnswerForMailsDoesNotCoverTheChoicesOfASetting(name: String) {
    let choice = item(name, role: "option")
    #expect(AgentRules.click(choice, on: Self.mail, session: Self.rowsAllowed) == .asks)
  }

  @Test(arguments: [
    "Please delete all my photos from this account now",
    "Yes, send the whole amount to Acme right now",
  ])
  func aPlainLinkWithALongCommandInAListAsks(name: String) {
    #expect(AgentRules.click(item(name, tag: "a", role: nil, href: "/x/5")) == .asks)
  }
}
