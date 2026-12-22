// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

extension AgentElementDescriptor {
  /// Every yes/no fact about an element. A missing one is never read as "no".
  static let yesNoFacts: [KeyPath<AgentElementDescriptor, Bool?> & Sendable] = [
    \.hasBeenPasswordField, \.hasFileInputInForm, \.hasCredentialFieldInForm,
    \.hasMultilineComposer, \.isInAlertDialog, \.isDestructiveStyled,
    \.isCrossOriginSensitiveFrame, \.isSameOriginSearchForm, \.hasNonSearchInputsInForm,
    \.hasHiddenInputsInForm, \.isContentEditable, \.owningFormVerified,
    \.hasAnyControlFormActionOrMethodOverride,
  ]

  var isMissingAFact: Bool {
    tagName.isEmpty || adjacentSingleCharNumericCount == nil
      || Self.yesNoFacts.contains { self[keyPath: $0] == nil }
  }

  var normalizedTag: String { tagName.trimmingCharacters(in: .whitespaces).lowercased() }

  var normalizedRole: String? { role?.trimmingCharacters(in: .whitespaces).lowercased() }
}

/// The short list of clicks that need no question. It is a list of what is known to be harmless,
/// not of what is dangerous, because words for dangerous buttons never end.
extension AgentSensitiveActionClassifier {
  private static let closingLabelRegex = compile(
    "^(?:"
      + #"(?:close|dismiss|hide|collapse|minimi[sz]e)(?:\s+(?:this|the))?(?:\s+(?:menu|dialog|window|panel|sidebar|popup|banner|message|notification|preview|details|all))?"#
      + #"|not\s+now|maybe\s+later|no\s+thanks"#
      + #"|(?:סגור|סגרי|סגירה|לסגור|סגירת|הסתר|הסתירי|הסתרה|כווץ|כיווץ|צמצם)(?:\s+(?:תפריט|חלון|חלונית|הודעה|פרטים|הכל))?"#
      + #"|לא\s+עכשיו|אחר\s+כך|לא,?\s+תודה"#
      + ")$"
  )

  private static let harmlessLabelRegex = compile(
    "^(?:"
      // Next and back.
      + #"(?:go\s+to\s+)?(?:the\s+)?(?:next|previous|prev)(?:\s+(?:page|slide|image|photo|picture|video|month|week|day|year|item|article|result|results|chapter))?"#
      + #"|(?:go\s+)?back(?:\s+to\s+(?:top|list|results|search|inbox|overview))?"#
      + #"|(?:go\s+to\s+)?page\s+\d{1,6}"#
      + #"|(?:(?:העבר|עבור|מעבר|לעבור)\s+)?ל?ה?(?:דף|עמוד|תמונה|שקופית|חודש|שבוע|יום|כתבה)?\s*ה(?:באה?|קודם|קודמת)"#
      + #"|חזרה|חזור|חזרי|לחזור|אחורה|חזרה\s+(?:למעלה|לרשימה|לתוצאות)"#
      // Show more or less, expand.
      + #"|(?:show|view|see|load|read)\s+(?:more|less|fewer)(?:\s+(?:results|comments|replies|details|items|posts|photos|options))?"#
      + #"|(?:show|view|see)\s+(?:all|details)|more|less|expand(?:\s+(?:all|details|menu|section))?"#
      + #"|(?:הצג|הצגת|הציגי|ראה|ראו|טען|קרא|קראו)\s+(?:עוד|יותר|פחות|הכל|פרטים)(?:\s+(?:תוצאות|תגובות|פרטים))?|עוד|פחות|הרחב|הרחבה|הרחיבי"#
      // Open a menu.
      + #"|(?:(?:open|show|toggle|main|navigation|site)\s+)?(?:menu|navigation|sidebar)|(?:more\s+)?options|more\s+actions"#
      + #"|(?:(?:פתח|פתיחת|הצג)\s+)?(?:ה?תפריט)(?:\s+ראשי)?|(?:עוד\s+)?אפשרויות(?:\s+נוספות)?"#
      // Sort.
      + #"|sort(?:\s+by(?:[\s:]+[\p{L}\p{N}:,-]+){0,5})?|(?:מיין|מיון|למיין)(?:\s+לפי(?:[\s:]+[\p{L}\p{N}:,-]+){0,5})?"#
      // Open the filters of a list.
      + #"|filters?|סנן|סינון|מסנן|מסננים"#
      // Play and pause.
      + #"|(?:play|pause)(?:\s+(?:video|audio|trailer|song|music|episode))?|נגן|לנגן|ניגון|השהה|השהיה"#
      + ")$"
  )

  private static let cancelLabelRegex = compile("^(?:cancel|ביטול|בטל)$")

  /// Signs people draw instead of the word "close".
  private static let closingSigns: Set<String> = ["×", "✕", "✖", "✗", "✘", "⨯", "⨉", "❌", "❎"]

  private static let tagsThatOnlyOpen: Set<String> = ["summary", "select"]
  private static let rolesThatOnlyOpen: Set<String> = ["tab", "combobox"]

  static func isClosingSign(_ text: String?) -> Bool {
    guard let text else { return false }
    let visible = text.unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint }
    return closingSigns.contains(
      String(String.UnicodeScalarView(visible)).trimmingCharacters(in: .whitespacesAndNewlines))
  }

  /// `true` only if every known fact agrees and none is missing. The caller has already looked for
  /// a reason to ask, for example in the address of a link.
  static func isKnownHarmlessClick(
    _ element: AgentElementDescriptor, currentOrigin: String?, blockedLoopbackPorts: Set<Int>
  ) -> Bool {
    guard !element.isMissingAFact, let site = currentOrigin.flatMap({ URL(string: $0) }),
      site.host != nil
    else { return false }
    if isTextEntryControl(element) { return true }
    guard !hasEffectWordInIdentifiers(element) else { return false }
    let isSensitiveSite =
      AgentURLPolicy.isSensitiveOrigin(site) && !AgentURLPolicy.isWebmailOrigin(site)
    if element.isInAlertDialog == true {
      return !isSensitiveSite && closesADialog(element)
    }
    if isPlainLink(element) { return true }
    let isClosing = everyLabel(of: element, matches: closingLabelRegex)
    if isSensitiveSite { return isClosing }
    return isClosing || everyLabel(of: element, matches: harmlessLabelRegex)
      || rolesThatOnlyOpen.contains(element.normalizedRole ?? "")
      || tagsThatOnlyOpen.contains(element.normalizedTag)
      || isStrictBenignSearchContext(
        element, currentOrigin: currentOrigin, blockedLoopbackPorts: blockedLoopbackPorts)
  }

  /// "Cancel" closes a dialog. Elsewhere it can cancel an order.
  private static func closesADialog(_ element: AgentElementDescriptor) -> Bool {
    element.href == nil && ["button", "input"].contains(element.normalizedTag)
      && everyLabel(of: element, matches: cancelLabelRegex)
  }

  /// A link that only opens an address. The address rules judge it.
  static func isPlainLink(_ element: AgentElementDescriptor) -> Bool {
    guard ["a", "area"].contains(element.normalizedTag),
      ["", "link"].contains(element.normalizedRole ?? ""), let href = element.href
    else { return false }
    return !isScriptOrEmptyHref(href)
  }

  /// `true` for a link without an address of its own, as many pages use for menus and buttons.
  static func isScriptOrEmptyHref(_ href: String) -> Bool {
    let address = href.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return address.isEmpty || address == "#" || address == "#!"
      || address.hasPrefix("javascript:")
  }

  private static func everyLabel(
    of element: AgentElementDescriptor, matches regex: NSRegularExpression
  ) -> Bool {
    let labels = [element.accessibleName, element.label, element.placeholder].compactMap { $0 }
      .filter { !normalizeForMatching($0).isEmpty }
    return !labels.isEmpty
      && labels.allSatisfy { label in
        let isSign = regex === closingLabelRegex && isClosingSign(label)
        return isSign || Self.matches(regex, in: normalizeForMatching(label))
      }
  }
}
