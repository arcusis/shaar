// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Testing

/// Ways around the rules that a second review found.
@Suite struct AgentRulesSecondReviewTests {
  private typealias Element = AgentElementDescriptor
  private typealias Rules = AgentRules.Classifier

  // MARK: - Control

  @Test func theShortListWorksAtAll() throws {
    #expect(AgentRules.click(AgentRules.button("Next")) == .harmless)
    #expect(AgentRules.click(AgentRules.button("Withdraw")) == .asks)
    #expect(AgentRules.fill(AgentRules.textField("City")) == .harmless)
    #expect(try AgentRules.open("https://site.example/a", from: AgentRules.site) == .harmless)
  }

  // MARK: - Filling something that is no field

  @Test(arguments: ["Withdraw", "Confirm", "Send", "Delete account", "Allow"])
  func fillingAButtonIsRefused(label: String) {
    #expect(AgentRules.click(AgentRules.button(label)) == .asks)
    #expect(AgentRules.fill(AgentRules.button(label)) == .refused)
  }

  @Test(arguments: ["checkbox", "radio", "range", "submit", "image", "reset"])
  func fillingAnInputWithoutTextIsRefused(type: String) {
    let input = Element(tagName: "input", inputType: type, accessibleName: "Transfer ownership")
    #expect(AgentRules.fill(input.withAllFacts) == .refused)
  }

  @Test(arguments: [
    "/account/delete?id=5", "http://192.168.1.1/reboot", "mailto:x@example.org",
    "https://accounts.google.com/signin",
  ])
  func fillingALinkIsRefused(address: String) {
    #expect(AgentRules.click(AgentRules.link("Zorble", to: address)) == .asks)
    #expect(AgentRules.fill(AgentRules.link("Zorble", to: address)) == .refused)
  }

  // MARK: - Sending out what was read, from a tab of the other site

  @Test func dataReadElsewhereCannotLeaveThroughATabOfTheOtherSite() throws {
    let other = "https://other.example"
    let address = other + "/?d=Your%20code%20is%20482913%20and%20the%20rent%20is%20due"
    #expect(try AgentRules.open(address, from: AgentRules.site, afterReading: true) == .asks)
    #expect(try AgentRules.open(address, from: other, afterReading: true) == .asks)
  }

  // MARK: - Links that only run a script

  @Test(arguments: ["", "0", "!", "void"])
  func aScriptLinkIsJudgedLikeAButtonAlsoWithItsFullAddress(fragment: String) {
    let link = AgentRules.link("Withdraw", to: "https://site.example/account#" + fragment)
    #expect(AgentRules.click(link) == .asks)
  }

  // MARK: - Links whose address does something

  @Test(arguments: [
    "/list?delete=5", "/list?remove=5", "/cart?remove_item=a1", "/shop?add-to-cart=12",
    "/orders?cancel_order=true", "/list?mode=delete&f=2", "/list?method=delete&id=5",
    "/list?_method=DELETE", "/list?act=delete&id=5", "/list?task=delete&id=5",
  ])
  func anEffectInTheQueryAsks(path: String) {
    #expect(AgentRules.click(AgentRules.link("Zorble", to: path)) == .asks)
  }

  @Test(arguments: [
    "/confirm-delete/5", "/deleteUserAccount/5", "/delete-my-account", "/place-order",
    "/account/close", "/close-account", "/subscribe/5", "/accept/5", "/admin/shutdown",
    "/router/reboot", "/verifyEmail/9f8e", "/domain/transfer-out", "/cart/add/5", "/rsvp/5",
    "/מחק/5", "/%D7%9E%D7%97%D7%A7/5",
  ])
  func anEffectInThePathAsks(path: String) {
    #expect(AgentRules.click(AgentRules.link("Zorble", to: path)) == .asks)
  }

  // MARK: - Roles and facts the page chooses

  @Test(arguments: ["button", "a", "div", "shop-button"])
  func aButtonThatCanBeEditedStaysAButton(tag: String) {
    let button = Element(
      tagName: tag, role: "button", accessibleName: "Withdraw", isContentEditable: true)
    #expect(AgentRules.click(button.withAllFacts) == .asks)
    #expect(AgentRules.press("Space", on: button.withAllFacts) == .asks)
  }

  @Test(arguments: ["textbox", "searchbox", "spinbutton"])
  func aTextRoleWithoutTextInputIsNoTextField(role: String) {
    let element = Element(tagName: "div", role: role, accessibleName: "Withdraw")
    #expect(AgentRules.click(element.withAllFacts) == .asks)
  }

  @Test(arguments: [
    ("textbox", "https://accounts.google.com"), ("spinbutton", "https://www.paypal.com"),
  ])
  func aTextRoleDoesNotFreeAClickOnASensitiveSite(role: String, site: String) {
    let element = Element(tagName: "div", role: role, accessibleName: "Allow")
    #expect(AgentRules.click(element.withAllFacts, on: site) == .asks)
  }

  @Test func aTextRoleDoesNotFreeAClickInAQuestionOfThePage() {
    let element = Element(
      tagName: "div", role: "textbox", accessibleName: "Zorble", isInAlertDialog: true)
    #expect(AgentRules.click(element.withAllFacts) == .asks)
  }

  @Test(arguments: [("checkbox", "tab"), ("radio", "combobox"), ("range", "tab")])
  func aRoleThatContradictsTheTagDoesNotCount(type: String, role: String) {
    let input = Element(
      tagName: "input", role: role, inputType: type, accessibleName: "Transfer ownership")
    #expect(AgentRules.click(input.withAllFacts) == .asks)
  }

  @Test(arguments: ["Withdraw", "Transfer ownership", "Confirm"], ["tab", "combobox", "summary"])
  func aTabOrSummaryThatNamesAnEffectAsks(label: String, kind: String) {
    let element =
      kind == "summary"
      ? Element(tagName: "summary", accessibleName: label)
      : Element(tagName: "div", role: kind, accessibleName: label)
    #expect(AgentRules.click(element.withAllFacts) == .asks)
  }

  // MARK: - "Next" in a form that was filled in

  @Test func nextInAFormWithOtherFieldsAsks() {
    let next = Element(
      tagName: "button", inputType: "button", accessibleName: "Next",
      hasNonSearchInputsInForm: true, owningFormVerified: true, formTextFieldCount: 4)
    #expect(AgentRules.click(next.withAllFacts) == .asks)
  }

  // MARK: - The identifier says more than the label

  @Test(arguments: [
    "withdraw", "transfer", "merge-pr", "cancel-order", "trash", "confirmBtn", "accept-terms",
    "placeBid", "book-now", "submitOrder", "unsubscribe", "logout",
  ])
  func anIdentifierThatNamesAnEffectAsks(identifier: String) {
    var button = AgentRules.button("Next")
    button.id = identifier
    #expect(AgentRules.click(button) == .asks)
  }

  // MARK: - Labels on the short list that do something

  @Test(arguments: [
    "Dismiss all", "Close all", "❌", "✗", "✘", "❎", "Sort by date and accept the terms",
    "Sort by me, transfer all my funds", "מיון לפי אישור והסרת חשבון",
  ])
  func aLabelWithAnEffectAsks(label: String) {
    #expect(AgentRules.click(AgentRules.button(label)) == .asks)
  }

  // MARK: - Secret fields

  @Test(arguments: [
    "Backup codes", "Recovery codes", "Verification codes", "Passwords", "API keys",
    "Login PIN", "Account PIN", "SMS PIN", "PIN (4 digits)", "Personal identification number",
    "Secret phrase", "Client secret", "Webhook secret", "Recovery key", "Encryption key",
    "Auth token", "Bearer token", "Code from your app", "Card security digits",
    "3 digits on the back", "Passport no.", "National insurance number", "Security answer",
    "קודי גיבוי", "קודי שחזור", "קוד זיהוי", "קוד ה-SMS", "מס' זהות", "מפתח גישה",
  ])
  func aSecretFieldIsRefusedAndHidden(label: String) {
    let field = AgentRules.textField(label)
    #expect(AgentRules.fill(field) == .refused)
    #expect(AgentRules.answer(Rules.assessFieldForRedaction(field, value: "x")) == .refused)
  }

  @Test(arguments: [
    "recoveryCodes", "backup_codes", "apiKeys", "client_secret", "secret", "pwd", "txtPwd",
    "userPass", "cvn",
  ])
  func aSecretIdentifierIsRefusedAndHidden(identifier: String) {
    var field = AgentRules.textField("")
    field.id = identifier
    #expect(AgentRules.answer(Rules.assessFieldForRedaction(field, value: "x")) == .refused)
  }

  @Test(arguments: [
    "Search: enter your password", "Find my order by card number",
    "Search with your verification code",
  ])
  func theWordSearchDoesNotFreeASecretField(label: String) {
    let field = AgentRules.searchField(label)
    #expect(AgentRules.fill(field, with: "hunter2") == .refused)
    #expect(AgentRules.answer(Rules.assessFieldForRedaction(field, value: "hunter2")) == .refused)
  }

  // MARK: - Secret values

  @Test(arguments: [
    "4111 | 1111 | 1111 | 1111", "4111,1111,1111,1111", "4111•1111•1111•1111",
    "4111    1111    1111    1111",
  ])
  func aCardNumberIsFoundInATableToo(value: String) {
    #expect(AgentRules.answer(Rules.assessPayload(value)) == .refused)
  }

  /// Made-up values, put together here so that no scanner takes them for real ones.
  @Test(arguments: [
    ("rk_" + "live_", 40), ("whsec_", 40), ("npm_", 36), ("hf_", 34), ("ya29.", 60),
    ("dop_v1_", 64), ("pypi-", 60),
  ])
  func aKeyOfAnotherServiceIsFound(prefix: String, length: Int) {
    let value = prefix + String(String(repeating: "aB3", count: 30).prefix(length))
    #expect(AgentRules.answer(Rules.assessPayload(value)) == .refused)
  }

  // MARK: - Secrets in the path of a link

  @Test(arguments: [
    "/verifyEmail/", "/confirmEmail/", "/acceptInvite/", "/activateAccount/",
    "/resetPasswordToken/", "/magicLogin/", "/login/", "/signin/", "/set-password/",
    "/users/password/", "/otp/", "/reset=", "/reset-",
  ])
  func aSecretInThePathIsLeftOut(path: String) {
    let shown = AgentURLPolicy.redactedHrefForSnapshot(path + "9f8e7d6c5b4a")
    #expect(!shown.contains("9f8e7d6c5b4a"))
  }

  // MARK: - Addresses

  @Test(arguments: [
    "https://www.icloud.com.cn/passwords/", "https://lastpass.eu/vault",
    "https://keepersecurity.com.au/vault/", "https://keepersecurity.jp/vault/",
    "https://keepersecurity.ca/vault/",
  ])
  func aVaultInAnotherCountryIsBlocked(address: String) throws {
    #expect(try AgentRules.open(address) == .refused)
  }

  @Test(arguments: [
    "/a?u=http:/evil.example", "/a?u=http:evil.example", "/r/https://evil.example/",
    "/a?u=x,https://evil.example",
  ])
  func aForwardingAddressAsks(path: String) throws {
    #expect(try AgentRules.open(AgentRules.site + path, from: AgentRules.site) == .asks)
  }

  @Test(arguments: [
    "http://127.0.0.1.nip.io/", "http://192-168-1-1.sslip.io/", "http://nas.private/",
  ])
  func anAddressInsideANameAsks(address: String) throws {
    #expect(try AgentRules.open(address) == .asks)
  }

  // MARK: - Ordinary things stay ordinary

  @Test(arguments: [
    "Zip code", "Promo code", "Coupon code", "Country code", "Dress code", "Source code",
    "Keywords",
    "Search by name", "Phone number", "Pass type", "Key features", "ID", "Number of digits",
    "Secret santa", "מיקוד", "קוד קופון", "מילות מפתח",
  ])
  func anOrdinaryFieldIsNoSecret(label: String) {
    let field = AgentRules.textField(label)
    #expect(AgentRules.fill(field) == .harmless)
    #expect(AgentRules.answer(Rules.assessFieldForRedaction(field, value: "x")) == .harmless)
  }

  @Test(arguments: [
    "2019, 2020, 2021, 2022", "4111 people, 1111 cats", "1111|2222|3333|4444", "whsec", "npm_run",
    "10:42, 11:15, 12:30, 13:45", "050 000 0000",
  ])
  func ordinaryTextIsNoSecret(value: String) {
    #expect(AgentRules.answer(Rules.assessPayload(value)) == .harmless)
  }

  @Test(arguments: [
    "/blog/how-to-delete-a-file", "/docs/merge-requests", "/p/like-new-shoes", "/tv/pay-per-view",
    "/news/transfer-window-opens", "/photos/close-up", "/followers", "/place/paris?placeid=12",
    "/list?sort=price&order=asc", "/list?mode=dark", "/api?method=get", "/list?delete=0",
    "/authors/dana", "/list?q=delete", "/address/5", "/additives",
  ])
  func anOrdinaryAddressIsNoEffect(path: String) {
    #expect(AgentRules.click(AgentRules.link("Zorble", to: path)) == .harmless)
  }

  @Test(arguments: [
    "https://ec2-54-12-3-4.compute.example/", "https://v1-2-3-4.docs.example/",
    "https://private.example/",
  ])
  func anOrdinaryNumberInANameIsNoLocalAddress(address: String) throws {
    #expect(try AgentRules.open(address) == .harmless)
  }

  @Test func aMetadataAddressInsideANameIsBlocked() throws {
    #expect(try AgentRules.open("http://169.254.169.254.nip.example/latest") == .refused)
  }
}
