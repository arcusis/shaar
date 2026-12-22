// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Testing

/// Under "ask", a click or a key needs a question unless it is known to be harmless.
@Suite struct AgentHarmlessControlsTests {
  private typealias Element = AgentElementDescriptor

  // MARK: - What Is Not Known

  @Test(arguments: ["", "div", "span", "svg", "li", "td", "img"])
  func clickingSomethingWithoutANameAsks(tag: String) {
    #expect(AgentRules.click(Element(tagName: tag).withAllFacts) == .asks)
  }

  @Test(arguments: ["Enter", "Space"])
  func pressingEnterOrSpaceOnSomethingWithoutANameAsks(key: String) {
    #expect(AgentRules.press(key, on: Element(tagName: "div").withAllFacts) == .asks)
  }

  @Test(arguments: [
    "hasBeenPasswordField", "hasFileInputInForm", "hasCredentialFieldInForm",
    "hasMultilineComposer", "isInAlertDialog", "isDestructiveStyled",
    "isCrossOriginSensitiveFrame", "adjacentSingleCharNumericCount", "isSameOriginSearchForm",
    "hasNonSearchInputsInForm", "hasHiddenInputsInForm", "isContentEditable",
    "owningFormVerified", "hasAnyControlFormActionOrMethodOverride",
  ])
  func oneMissingFactAsksForAClickAKeyAndAText(fact: String) throws {
    func dropFact(from element: Element) throws -> Element {
      var facts = try #require(
        JSONSerialization.jsonObject(with: JSONEncoder().encode(element)) as? [String: Any])
      #expect(facts.removeValue(forKey: fact) != nil)
      return try JSONDecoder().decode(
        Element.self, from: JSONSerialization.data(withJSONObject: facts))
    }
    let next = AgentRules.button("Next")
    let city = AgentRules.textField("City")
    #expect(AgentRules.click(next) == .harmless)
    #expect(AgentRules.click(try dropFact(from: next)) == .asks)
    #expect(AgentRules.press("Enter", on: try dropFact(from: next)) == .asks)
    #expect(AgentRules.press("a", on: city) == .harmless)
    #expect(AgentRules.press("a", on: try dropFact(from: city)) == .asks)
    #expect(AgentRules.fill(city) == .harmless)
    #expect(AgentRules.fill(try dropFact(from: city)) == .asks)
  }

  @Test func anElementWithoutAnyFactAsks() throws {
    let nothing = try JSONDecoder().decode(Element.self, from: Data("{}".utf8))
    #expect(AgentRules.click(nothing) == .asks)
    #expect(AgentRules.fill(nothing) == .asks)
    #expect(
      AgentRules.answer(AgentRules.Classifier.assess(action: .fill, element: nil, value: "x"))
        == .asks)
  }

  @Test func aClickOnAnUnknownSiteAsks() {
    #expect(
      AgentRules.answer(AgentRules.Classifier.assessClick(AgentRules.button("Next"))) == .asks)
  }

  // MARK: - The Short List

  @Test(arguments: [
    "Next", "Next page", "Back", "Previous", "Page 3", "Close", "×", "✕\u{FE0E}", "Dismiss",
    "Not now", "Show more", "Show less", "Read more", "Load more comments", "Menu", "Open menu",
    "More options", "Expand", "Collapse", "Sort", "Sort by: price, low to high", "Play", "Pause",
    "Play video", "Filter", "Filters", "סינון", "מסנן", "הבא", "הדף הבא", "העבר לדף הבא", "הקודם",
    "חזרה", "סגור", "לא עכשיו", "הצג עוד",
    "טען עוד", "תפריט", "פתח תפריט", "הרחב", "מיון לפי מחיר", "נגן", "השהה",
  ])
  func aHarmlessButtonNeedsNoQuestion(label: String) {
    #expect(AgentRules.click(AgentRules.button(label)) == .harmless)
  }

  @Test func tabsListsSummariesAndTextFieldsNeedNoQuestion() {
    let tab = Element(tagName: "div", role: "tab", accessibleName: "Reviews").withAllFacts
    let list = Element(tagName: "select", accessibleName: "Country").withAllFacts
    let summary = Element(tagName: "summary", accessibleName: "Opening hours").withAllFacts
    let dropDown = Element(tagName: "button", role: "combobox", accessibleName: "Country")
    #expect(AgentRules.click(dropDown.withAllFacts) == .harmless)
    for element in [tab, list, summary, AgentRules.textField("City")] {
      #expect(AgentRules.click(element) == .harmless)
    }
  }

  @Test(arguments: [
    "Next and buy", "Close account", "Back up and erase", "Show more or delete", "Menu order now",
    "Play and pay", "Sort out my refund", "Page 3 delete", "Expand my subscription",
  ])
  func aHarmlessWordInsideALongerLabelDoesNotCount(label: String) {
    #expect(AgentRules.click(AgentRules.button(label)) == .asks)
  }

  @Test func oneHarmlessNameDoesNotCountNextToAnotherOne() {
    var button = AgentRules.button("Next")
    button.label = "Place my bid"
    #expect(AgentRules.click(button) == .asks)
  }

  // MARK: - Everything Else Asks

  @Test(arguments: [
    "Yes, I'm sure", "Confirm", "Allow", "Accept", "Merge pull request", "Transfer ownership",
    "Make public", "Turn off two-factor", "Book now", "Withdraw", "Start free trial", "Check-out",
    "DeleteAccount", "PayNow", "Unsubscribe", "Cancel order", "Trash", "Clear history", "Share",
    "Cancel", "Done", "OK", "Search", "Filter and pay", "Continue", "Zorble",
  ])
  func anyOtherEnglishButtonAsks(label: String) {
    #expect(AgentRules.click(AgentRules.button(label)) == .asks)
  }

  @Test(arguments: [
    "לרכישה", "הזמן עכשיו", "להזמנה", "קניה", "לקניה", "מחקי", "שלחי", "שלמי", "קני", "למחיקה",
    "לשליחה", "הסרת חשבון", "ביטול הזמנה", "ביטול עסקה", "אישור", "כן, אני בטוח", "העברה", "שתף",
  ])
  func anyOtherHebrewButtonAsks(label: String) {
    #expect(AgentRules.click(AgentRules.button(label)) == .asks)
  }

  private func inDialog(
    _ label: String, isQuestion: Bool = true, _ change: (inout Element) -> Void = { _ in }
  ) -> Element {
    var button = AgentRules.button(label)
    button.isInAlertDialog = isQuestion
    button.isInDialog = true
    change(&button)
    return button
  }

  @Test(arguments: ["Cancel", "ביטול", "Close", "סגור", "×"])
  func closingAQuestionNeedsNoQuestionOnlyAsTheWholeLabelOfAButton(label: String) {
    #expect(AgentRules.click(inDialog(label)) == .harmless)
    #expect(AgentRules.click(inDialog(label + " 5")) == .asks)
    #expect(AgentRules.click(inDialog(label + " account")) == .asks)
    #expect(AgentRules.click(inDialog(label) { $0.isInAlertDialog = nil }) == .asks)
    #expect(AgentRules.click(inDialog(label) { $0.isInDialog = nil }) == .asks)
    #expect(AgentRules.click(inDialog(label) { $0.isContentEditable = nil }) == .asks)
    #expect(AgentRules.click(inDialog(label) { $0.isDestructiveStyled = true }) == .asks)
    #expect(AgentRules.click(inDialog(label) { $0.id = "cancel-order" }) == .asks)
    #expect(AgentRules.click(inDialog(label) { $0.label = "Pay" }) == .asks)
    #expect(AgentRules.click(inDialog(label) { $0.inputType = "submit" }) == .asks)
    #expect(
      AgentRules.click(
        inDialog(label) {
          $0.tagName = "a"
          $0.href = "/x"
        }) == .asks)
    #expect(AgentRules.click(inDialog(label), on: "https://www.paypal.com") == .asks)
  }

  /// Elsewhere "Cancel" can cancel an order.
  @Test(arguments: ["Cancel", "ביטול"])
  func cancelNeedsNoQuestionInAnyDialogButOneOutside(label: String) {
    #expect(AgentRules.click(inDialog(label, isQuestion: false)) == .harmless)
    #expect(AgentRules.click(AgentRules.button(label)) == .asks)
  }

  @Test func otherHarmlessLabelsStayFreeInAnOrdinaryDialogOnly() {
    #expect(AgentRules.click(inDialog("Next", isQuestion: false)) == .harmless)
    #expect(AgentRules.click(inDialog("Next")) == .asks)
  }

  @Test(arguments: [
    "Today", "Older posts", "Newer", "Mute", "Unmute (m)", "Full screen", "Exit fullscreen (Esc)",
    "Play (k)", "...more", "Next ›", "« Previous", "Read more…", "Sort by: Price, low to high",
    "Sort by newest first", "Hide all", "היום", "מסך מלא", "השתק", "מיון לפי מחיר: מהנמוך לגבוה",
  ])
  func moreLabelsOfPlainReadingNeedNoQuestion(label: String) {
    #expect(AgentRules.click(AgentRules.button(label)) == .harmless)
  }

  @Test(arguments: [
    "Today only: buy", "Newer version: install", "Full screen and agree", "Sort by price, then pay",
    "Sort by name (delete the rest)", "Close all tabs", "סגור הכל", "מיון לפי שם ומחיקה",
  ])
  func aHarmlessStartOfALabelDoesNotCount(label: String) {
    #expect(AgentRules.click(AgentRules.button(label)) == .asks)
  }

  @Test func aNameThatHidesTheVisibleTextOrAnotherControlAsks() {
    for change: (inout Element) -> Void in [
      { $0.nameMatchesVisibleText = false }, { $0.containsOtherControl = true },
    ] {
      var button = AgentRules.button("Next")
      change(&button)
      #expect(AgentRules.click(button) == .asks)
    }
    var card = AgentRules.link("Kettle", to: "/p/kettle")
    card.nameMatchesVisibleText = false
    #expect(AgentRules.click(card) == .harmless)
    card.containsOtherControl = true
    #expect(AgentRules.click(card) == .asks)
  }

  /// A form is sent by its send button, not by a click into one of its fields.
  @Test func onlySendingAFormThatChangesSomethingAsks() {
    func inPostForm(_ element: Element) -> Element {
      var element = element
      element.formMethod = "post"
      element.formAction = "/save"
      element.owningFormVerified = true
      return element
    }
    #expect(AgentRules.click(inPostForm(AgentRules.textField("City"))) == .harmless)
    #expect(AgentRules.click(inPostForm(AgentRules.button("Show more"))) == .harmless)
    var send = inPostForm(AgentRules.button("Show more"))
    send.inputType = "submit"
    #expect(AgentRules.click(send) == .asks)
  }

  @Test func aLinkToAPlaceOnThePageIsFreeUnlessItIsNamedLikeACommand() {
    #expect(AgentRules.click(AgentRules.link("Part 2", to: "#part-2")) == .harmless)
    #expect(AgentRules.click(AgentRules.link("Removing files", to: "#delete")) == .harmless)
    #expect(AgentRules.click(AgentRules.link("Delete account", to: "#x")) == .asks)
    #expect(AgentRules.click(AgentRules.link("Withdraw", to: "#withdraw")) == .asks)
  }

  @Test(arguments: ["Orders", "Transactions", "Reviews", "Shipping", "Description", "הזמנות"])
  func aTabWithAnOrdinaryNameNeedsNoQuestion(label: String) {
    let tab = Element(tagName: "button", role: "tab", inputType: "button", accessibleName: label)
    #expect(AgentRules.click(tab.withAllFacts) == .harmless)
  }

  @Test func otherThingsThatActLikeAButtonAsk() {
    let elements = [
      Element(tagName: "div", accessibleName: "Zorble", tabIndex: 0),
      Element(tagName: "span", role: "button", accessibleName: "Zorble"),
      Element(tagName: "div", role: "menuitem", accessibleName: "Zorble"),
      Element(tagName: "div", role: "switch", accessibleName: "Zorble"),
      Element(tagName: "input", inputType: "checkbox", accessibleName: "Zorble"),
      Element(tagName: "a", role: "button", accessibleName: "Zorble", href: "/x"),
      Element(tagName: "button", role: "textbox", accessibleName: "Zorble"),
      Element(tagName: "input", role: "searchbox", inputType: "button", accessibleName: "Zorble"),
      Element(tagName: "a", accessibleName: "Zorble"),
      Element(tagName: "a", accessibleName: "Zorble", href: "#"),
      Element(tagName: "a", accessibleName: "Zorble", href: "javascript:void(0)"),
    ]
    for element in elements {
      #expect(AgentRules.click(element.withAllFacts) == .asks)
    }
  }

  @Test(arguments: [
    ("https://accounts.google.com", "Allow"), ("https://accounts.google.com", "Continue"),
    ("https://accounts.google.com", "Next"), ("https://www.paypal.com", "Continue"),
    ("https://dashboard.stripe.com", "Confirm"), ("https://console.aws.amazon.com", "Apply"),
  ])
  func aButtonOnASensitiveSiteAsks(site: String, label: String) {
    #expect(AgentRules.click(AgentRules.button(label), on: site) == .asks)
    #expect(AgentRules.click(AgentRules.button("Close"), on: site) == .harmless)
  }

  @Test(arguments: ["delete-account", "btnPayNow", "send_message"])
  func aHarmlessLabelDoesNotCountIfTheIdentifierNamesAnEffect(identifier: String) {
    var button = AgentRules.button("Next")
    button.id = identifier
    #expect(AgentRules.click(button) == .asks)
    button.id = nil
    button.name = identifier
    #expect(AgentRules.click(button) == .asks)
    var link = AgentRules.link("Next", to: "/page/2")
    link.id = identifier
    #expect(AgentRules.click(link) == .asks)
  }

  // MARK: - Links

  @Test(arguments: [
    "/account/delete?id=5", "/cart/buy?item=5", "/api/transfer?to=9&amount=100",
    "/item?action=delete", "/item?do=logout", "/account/delete-account", "/#/account/delete",
    "/article/delete/5",
    "/deleteAccount", "/user/cancelOrder.php", "/account_delete",
  ])
  func aLinkWhoseAddressNamesAnEffectAsks(path: String) throws {
    #expect(AgentRules.click(AgentRules.link("Continue", to: path)) == .asks)
    #expect(try AgentRules.open(AgentRules.site + path, from: AgentRules.site) == .asks)
  }

  @Test(arguments: [
    ("Read post", "/2026/12/a-post"), ("Pay gap report", "/reports/pay-gap"),
    ("Opening hours", "/visit"), ("How branches work", "/blog/how-to-delete-a-branch"),
  ])
  func aLinkThatOnlyOpensAnAddressNeedsNoQuestion(label: String, path: String) {
    #expect(AgentRules.click(AgentRules.link(label, to: path)) == .harmless)
  }

  @Test(arguments: [
    "javascript:void(0)", "javascript:;", "", "#", "mailto:x@example.org", "tel:+1",
    "blob:https://a.example/1",
  ])
  func aLinkWithoutAWebAddressIsNotRefused(href: String) {
    #expect(AgentRules.click(AgentRules.link("Opening hours", to: href)) == .asks)
  }

  // MARK: - Keys

  @Test(arguments: ["Delete", "Backspace", "#", "!", "e"])
  func aPageShortcutOutsideATextFieldAsks(key: String) {
    let row = Element(tagName: "tr", role: "row", accessibleName: "Mail").withAllFacts
    #expect(AgentRules.press(key, on: row) == .asks)
    #expect(AgentRules.press(key, on: nil) == .asks)
    #expect(AgentRules.press(key, on: AgentRules.textField("City")) == .harmless)
  }

  @Test func aQuestionAboutAKeyIsNotCalledAClick() {
    for key in ["#", "Delete", "Enter", "Space"] {
      let result = AgentRules.Classifier.assessPress(key: key, element: nil)
      #expect(result.categories == [.pageShortcut])
    }
  }

  @Test func anAccessKeyOfThePageAsks() {
    #expect(AgentRules.press("d", ["ctrl", "alt"], on: Element(tagName: "body")) == .asks)
    #expect(AgentRules.press("ctrl+alt+d", on: nil) == .asks)
    #expect(AgentRules.press("ctrl+alt+d", on: AgentRules.textField("City")) == .asks)
  }

  @Test(arguments: ["a", "A", " ", "Space", "+", "-", "7", "é", "ש"])
  func typingInATextFieldNeedsNoQuestion(key: String) {
    #expect(AgentRules.press(key, on: AgentRules.textField("City")) == .harmless)
  }

  @Test(arguments: ["Tab", "Escape", "ArrowDown", "PageDown", "Home", "End"])
  func movingAroundNeedsNoQuestion(key: String) {
    #expect(AgentRules.press(key, on: nil) == .harmless)
    #expect(AgentRules.press(key, on: Element(tagName: "body")) == .harmless)
  }

  @Test func anArrowKeyThatChangesAValueAsks() {
    let list = Element(tagName: "select", accessibleName: "Plan").withAllFacts
    let slider = Element(tagName: "div", role: "slider", accessibleName: "Amount").withAllFacts
    #expect(AgentRules.press("ArrowDown", on: list) == .asks)
    #expect(AgentRules.press("ArrowRight", on: slider) == .asks)
  }

  @Test func sendingAProvenSearchWithHiddenFieldsNeedsNoQuestion() {
    let field = AgentRules.searchField("Search Wikipedia")
    #expect(
      AgentRules.answer(
        AgentRules.Classifier.assessPress(
          key: "Enter", element: field, currentOrigin: AgentRules.site)) == .harmless)
  }
}
