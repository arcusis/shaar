// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Testing

/// Passwords, codes, card numbers and keys: refused for filling, and hidden from the agent.
@Suite struct AgentSecretFieldTests {
  private static func isHidden(_ element: AgentElementDescriptor, value: String? = nil) -> Bool {
    AgentRules.Classifier.assessFieldForRedaction(element, value: value).isSensitive
  }

  @Test(arguments: [
    "CVV2", "CVC2", "Card no.", "Card #", "CC number", "MM/YY", "PIN", "Enter your PIN",
    "Password1", "Enter the 6-digit code", "Code we sent you", "TIN", "Expiry date", "Exp. date",
    "Card holder", "Wallet phrase", "BIP-39 words", "Unlock pattern", "Memorable word",
    "שם הנעורים של האם",
    "Backup code", "Recovery code", "Authenticator code", "Two-factor code", "Access key",
    "קוד גיבוי", "הסיסמה",
    "הקלידו את הסיסמה", "סיסמת כניסה", "מספר הכרטיס", "מס' כרטיס", "ת.ז.", "ת.ז", "ת\"ז",
    "מספר ת.ז.", "תעודת הזהות", "3 ספרות בגב הכרטיס", "הקוד שנשלח אליך",
  ])
  func aSecretFieldIsRefusedAndHidden(label: String) {
    let field = AgentRules.textField(label)
    #expect(AgentRules.fill(field) == .refused)
    #expect(Self.isHidden(field))
  }

  @Test(arguments: [
    "Geben Sie ein Thema ein", "Tin roof color", "Coupon expiry", "Pin this note", "City",
    "Date of birth (dd/mm/yyyy)", "Promo code", "Postal code", "Business card design", "עיר",
    "קוד קופון",
  ])
  func anOrdinaryFieldCanBeFilledAndRead(label: String) {
    let field = AgentRules.textField(label)
    #expect(AgentRules.fill(field) == .harmless)
    #expect(!Self.isHidden(field, value: "x"))
  }

  @Test(arguments: ["Search credit card offers", "Search password managers", "חיפוש כרטיס אשראי"])
  func theWordsOfAProvenSearchFieldAreNoSecret(label: String) {
    #expect(AgentRules.fill(AgentRules.searchField(label)) == .harmless)
    #expect(!Self.isHidden(AgentRules.searchField(label)))
    #expect(AgentRules.fill(AgentRules.textField(label)) == .refused)
  }

  @Test func aUserNameFieldThatOffersAPasskeyCanBeFilled() {
    let field = AgentRules.textField("Email", autocomplete: "username webauthn")
    #expect(AgentRules.fill(field, with: "dana@example.org") == .harmless)
  }

  @Test func aFieldThatWasNotLookedAtCloselyIsHidden() {
    #expect(
      Self.isHidden(
        AgentElementDescriptor(tagName: "input", inputType: "text", accessibleName: "City")))
    #expect(AgentRules.Classifier.assess(action: .inspect, element: nil).isSensitive)
  }

  // MARK: - Card Numbers and Keys in a Value

  @Test(arguments: [" ", ".", "\n", "–", "/", "_", " - "])
  func aCardNumberIsFoundWithAnySeparator(separator: String) {
    let value = ["4111", "1111", "1111", "1111"].joined(separator: separator)
    #expect(AgentRules.fill(AgentRules.textField("Notes"), with: value) == .refused)
    #expect(Self.isHidden(AgentRules.textField("Notes"), value: value))
  }

  @Test func aCardNumberIsFoundInOtherDigitsAndNextToOtherNumbers() {
    let groups = ["4111", "1111", "1111", "1111"]
    let arabicDigits = String(
      groups.joined().unicodeScalars.compactMap { UnicodeScalar($0.value - 0x30 + 0x0660) }
        .map(Character.init))
    let withDateAndCode = (groups + ["12/28", "123"]).joined(separator: " ")
    let afterACount = (["2"] + groups).joined(separator: " ")
    for value in [arabicDigits, withDateAndCode, afterACount] {
      #expect(AgentRules.fill(AgentRules.textField("Notes"), with: value) == .refused)
    }
  }

  @Test(arguments: [
    "490154203237518", "9780306400001", "1766370600004", "12 34 56 78 90 12 34 56",
    "2026-12-22 10:30:00",
  ])
  func aNumberThatIsNoCardCanBeTyped(value: String) {
    #expect(AgentRules.fill(AgentRules.textField("Serial or ISBN"), with: value) == .harmless)
  }

  @Test(arguments: [
    "https://site.example/r?t=1766370600004", "https://site.example/post/2000000000000000008",
  ])
  func aTimeOrPostNumberInAnAddressIsNoCard(address: String) throws {
    #expect(try AgentRules.open(address, from: AgentRules.site) == .harmless)
  }

  @Test func aCardNumberIsFoundInAnAddressThatWasEncodedSeveralTimes() throws {
    let address = "https://site.example/?c=%252534%252531%252531%25253" + "1111111111111"
    #expect(AgentURLPolicy.validateOpenURL(address).isAllowed)
    #expect(try AgentRules.open(address, from: AgentRules.site) == .refused)
  }

  @Test(arguments: [
    ["xoxb", "-123456789012-abcdefghijklmnop"], ["glpat", "-abcdefghij1234567890"],
    ["AI", "za" + String(repeating: "a", count: 35)],
    ["-----BEGIN PGP PRIVATE", " KEY BLOCK-----"],
  ])
  func keysOfKnownServicesAreFound(parts: [String]) {
    #expect(AgentRules.fill(AgentRules.textField("Notes"), with: parts.joined()) == .refused)
  }
}
