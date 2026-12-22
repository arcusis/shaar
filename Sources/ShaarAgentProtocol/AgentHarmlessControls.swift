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
    \.hasAnyControlFormActionOrMethodOverride, \.nameMatchesVisibleText, \.containsOtherControl,
    \.isInDialog, \.isInList,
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
      + #"(?:close|dismiss|hide|collapse|minimi[sz]e)(?:\s+(?:this|the))?(?:\s+(?:menu|dialog|window|panel|sidebar|popup|banner|message|notification|preview|details))?|(?:hide|collapse|minimi[sz]e)\s+all"#
      + #"|not\s+now|maybe\s+later|no\s+thanks"#
      + #"|(?:סגור|סגרי|סגירה|לסגור|סגירת|הסתר|הסתירי|הסתרה|כווץ|כיווץ|צמצם)(?:\s+(?:תפריט|חלון|חלונית|הודעה|פרטים))?|(?:הסתר|הסתרה|כווץ|כיווץ|צמצם)\s+הכל"#
      + #"|לא\s+עכשיו|אחר\s+כך|לא,?\s+תודה"#
      + ")$"
  )

  private static let sortWords =
    #"a|added|alphabetical|alphabetically|and|artist|asc|ascending|author|best|created|date|default|desc|descending|discount|distance|downloads|duration|featured|first|height|high|higher|highest|last|latest|length|likes|low|lower|lowest|match|matches|modified|most|name|nearest|new|newest|old|oldest|order|popular|popularity|price|rated|rating|ratings|recent|recently|recommended|relevance|relevant|review|reviews|sales|sellers|selling|size|status|time|title|to|top|trending|type|updated|viewed|views|year|z"#

  private static let hebrewSortWords =
    #"א|אורך|ביותר|ביקורות|גבוה|גודל|דירוג|הכי|ועד|חדש|חדשים|יורד|ישן|ישנים|כותרת|לגבוה|לנמוך|מהגבוה|מהחדש|מהישן|מהנמוך|מומלץ|מומלצים|מחיר|מכירות|מרחק|נמוך|נמכרים|סוג|סטטוס|עד|עולה|פופולרי|פופולריים|פופולריות|רלוונטיות|שם|שנה|ת|תאריך"#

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
      // Move in time or in a list of posts.
      + #"|today|this\s+(?:day|week|month|year)|(?:older|newer|earlier|later)(?:\s+(?:posts|messages|comments|entries|results|items))?|היום|(?:השבוע|החודש)(?:\s+הזה)?"#
      // Sort, with words for the order and nothing else.
      + #"|sort(?:ed)?(?:\s+by)?(?:[\s:,/()&-]+(?:"# + sortWords + #"))*[\s)]*"#
      + #"|(?:מיין|מיון|למיין|סדר)(?:\s+לפי)?(?:[\s:,/()&-]+(?:"# + hebrewSortWords + #"))*[\s)]*"#
      // Open the filters of a list.
      + #"|filters?|סנן|סינון|מסנן|מסננים"#
      // Play and pause.
      + #"|(?:play|pause)(?:\s+(?:video|audio|trailer|song|music|episode))?|נגן|לנגן|ניגון|השהה|השהיה"#
      + #"|(?:un)?mute|השתק|השתקה|בטל\s+השתקה"#
      + #"|(?:(?:enter|exit|toggle|open|leave)\s+)?full[\s-]*screen(?:\s+mode)?|(?:(?:יציאה\s+מ|עבור\s+ל)?מסך\s+מלא)"#
      + ")$"
  )

  /// "Next" without a word for what comes next can be a step of a payment.
  private static let nextStepRegex = compile(
    #"^(?:(?:go\s+to\s+)?(?:the\s+)?next|(?:(?:ל|ה)?שלב\s+)?הבאה?)$"#)

  /// What closes a dialog. "Cancel" can cancel an order elsewhere.
  private static let dialogClosingLabelRegex = compile(
    #"^(?:cancel|close|dismiss|ביטול|בטל|סגור|סגרי|סגירה|לסגור)$"#)

  /// Signs people draw instead of the word "close". A heavy cross can also mean "no".
  private static let closingSigns: Set<String> = ["×", "✕", "✖", "⨯", "⨉"]

  private static let tagsThatOnlyOpen: Set<String> = ["summary", "select"]
  private static let rolesThatOnlyOpen: Set<String> = ["tab", "combobox"]

  /// A name with more words than this is a title, such as the sender and the subject of a mail. A
  /// link is one only if it shows its whole name, because that name can hide that the page shows
  /// only "Pay".
  private static let maxWordsOfACommand = 6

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
    guard !element.isMissingAFact, element.containsOtherControl == false,
      let site = siteURL(currentOrigin)
    else { return false }
    if isTextEntryControl(element) { return true }
    let isInQuestion = element.isInAlertDialog == true
    if isPlainLink(element) && !isInQuestion { return !hasEffectWordInIdentifiers(element) }
    if isStrictBenignSearchContext(
      element, currentOrigin: currentOrigin, blockedLoopbackPorts: blockedLoopbackPorts)
    {
      return true
    }
    guard element.nameMatchesVisibleText == true, !identifiersNameAnEffect(element) else {
      return false
    }
    let isSensitiveSite = isSensitiveOtherThanMail(site)
    if isInQuestion { return !isSensitiveSite && closesADialog(element) }
    if everyLabel(of: element, matches: closingLabelRegex) { return true }
    guard !isSensitiveSite else { return false }
    if element.isInDialog == true && closesADialog(element) { return true }
    if everyLabel(of: element, matches: nextStepRegex) { return !isInFormWithOtherFields(element) }
    return everyLabel(of: element, matches: harmlessLabelRegex)
      || (onlyOpens(element) && !nameShowsAnEffect(element))
  }

  /// The list of a mail, a row, a choice or another item without any sign of an effect. The user is
  /// asked once whether the agent may open the items of this list. `nil` for anything else, and
  /// for the choices in a dialog.
  static func listOfItem(
    _ element: AgentElementDescriptor, currentOrigin: String?
  ) -> AgentListItems? {
    guard !element.isMissingAFact, element.isInList == true, element.isInAlertDialog == false,
      element.isInDialog == false, element.containsOtherControl == false,
      element.nameMatchesVisibleText == true,
      element.isDestructiveStyled == false, element.formAction == nil,
      !isInFormWithOtherFields(element), !identifiersNameAnEffect(element),
      !normalizedControlText(element).isEmpty, !nameShowsAnEffect(element),
      let kind = AgentListItems.Kind(element),
      let currentOrigin, let site = siteURL(currentOrigin), !isSensitiveOtherThanMail(site)
    else { return nil }
    return AgentListItems(site: currentOrigin, kind: kind, listName: element.listName)
  }

  private static func siteURL(_ origin: String?) -> URL? {
    origin.flatMap { URL(string: $0) }.flatMap { $0.host == nil ? nil : $0 }
  }

  private static func isSensitiveOtherThanMail(_ site: URL) -> Bool {
    AgentURLPolicy.isSensitiveOrigin(site) && !AgentURLPolicy.isWebmailOrigin(site)
  }

  private static func closesADialog(_ element: AgentElementDescriptor) -> Bool {
    element.href == nil && ["button", "input"].contains(element.normalizedTag)
      && everyLabel(of: element, matches: dialogClosingLabelRegex)
  }

  private static func isInFormWithOtherFields(_ element: AgentElementDescriptor) -> Bool {
    element.hasNonSearchInputsInForm != false || element.hasCredentialFieldInForm != false
      || (element.formTextFieldCount ?? 0) > 0
  }

  /// A tab, a list to choose from or a line that opens a text. An `input` is none of these,
  /// whatever its role says.
  private static func onlyOpens(_ element: AgentElementDescriptor) -> Bool {
    let role = element.normalizedRole ?? ""
    guard element.normalizedTag != "input" else { return false }
    return rolesThatOnlyOpen.contains(role)
      || (role.isEmpty && tagsThatOnlyOpen.contains(element.normalizedTag))
  }

  /// A command is short or starts with its verb. In a longer name such a word is part of a title.
  private static func nameShowsAnEffect(_ element: AgentElementDescriptor) -> Bool {
    let text = normalizedControlText(element)
    let isLink = AgentListItems.Kind(element) == .link
    let mayBeATitle = !isLink || element.nameAddsNothing == true
    return text.split(separator: "\n").contains { line in
      let words = AgentEffectWords.words(in: String(line))
      if mayBeATitle && words.count > maxWordsOfACommand {
        return AgentEffectWords.containsVerb(words.prefix(1))
          || (isLink && namesAHeavyEffect(String(line), words))
      }
      return AgentEffectWords.containsVerb(words) || hasEffectWord(in: String(line))
        || matches(alertDialogAffirmativeRegex, in: String(line))
    }
  }

  /// Links are commands more often than rows are. So a payment, a deletion or a right given to
  /// somebody counts anywhere in the name of a link.
  private static func namesAHeavyEffect(_ line: String, _ words: [String]) -> Bool {
    AgentEffectWords.containsHeavyVerb(words)
      || [purchaseCTARegex, deleteCTARegex, oauthConsentCTARegex].contains { matches($0, in: line) }
  }

  /// An identifier such as `withdraw` or `confirmBtn` says more than the label "Next". `close` and
  /// `cancel` alone only repeat what the label says.
  private static func identifiersNameAnEffect(_ element: AgentElementDescriptor) -> Bool {
    if hasEffectWordInIdentifiers(element) { return true }
    return identifierText(element).split(separator: "\n").contains { line in
      let words = AgentEffectWords.words(in: String(line))
        .filter { !["cancel", "close"].contains($0) }
      return AgentEffectWords.containsVerb(words) || AgentEffectWords.isEffect(words.joined())
    }
  }

  /// A link that only opens an address. The address rules judge it.
  static func isPlainLink(_ element: AgentElementDescriptor) -> Bool {
    guard ["a", "area"].contains(element.normalizedTag),
      ["", "link"].contains(element.normalizedRole ?? ""), let href = element.href
    else { return false }
    // `<a href="#withdraw">Withdraw</a>` runs a script, `#part-2` is a place on the page.
    let isNamedLikeACommand =
      href.contains("#") && AgentEffectWords.isEffect(normalizedControlText(element))
    return !isScriptOrEmptyHref(href) && !isNamedLikeACommand
  }

  /// `true` for a link without an address of its own, as many pages use for menus and buttons. The
  /// browser reports `href="#"` as the full address of the page with an empty end.
  static func isScriptOrEmptyHref(_ href: String) -> Bool {
    let address = href.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !address.isEmpty, !address.hasPrefix("javascript:") else { return true }
    guard let hash = address.firstIndex(of: "#") else { return false }
    return fragmentsWithoutAPlace.contains(String(address[address.index(after: hash)...]))
  }

  private static let fragmentsWithoutAPlace: Set<String> = [
    "", "!", "0", "void", "null", "none", "undefined",
  ]

  private static func everyLabel(
    of element: AgentElementDescriptor, matches regex: NSRegularExpression
  ) -> Bool {
    let labels = [element.accessibleName, element.label, element.placeholder].compactMap { $0 }
      .filter { !normalizeForMatching($0).isEmpty }
    return !labels.isEmpty
      && labels.allSatisfy { label in
        let isSign =
          (regex === closingLabelRegex || regex === dialogClosingLabelRegex) && isClosingSign(label)
        return isSign || Self.matches(regex, in: withoutDecoration(normalizeForMatching(label)))
      }
  }

  /// "Play (k)" is "Play", and "Next ›" and "...more" are "Next" and "more".
  private static func withoutDecoration(_ label: String) -> String {
    let withoutKey = label.replacing(
      /\s*\((?:(?:shift|alt|option)\s*\+\s*)?(?:[a-z]|esc|space)\)$/, with: "")
    return withoutKey.trimmingCharacters(in: decorations)
  }

  private static let decorations = CharacterSet(charactersIn: " .…›»‹«→←↑↓▶▸▾▼▲")
}
