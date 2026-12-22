// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

public enum SensitiveActionCategory: String, Codable, Equatable, Hashable, Sendable {
  case credentialOrPayment
  case purchase
  case send
  case delete
  case fileUpload
  case unlabeledControl
  case crossOriginNav
  case privilegedSideEffect
  /// The control has a name, but is not known to be harmless.
  case unrecognizedControl
  /// An item of a list, such as a mail. The user can allow all items of this list for the session.
  case openListItem
  /// A key that may do something on the page, without a known element that takes it.
  case pageShortcut
}

public enum AgentClassifierAction: String, Codable, Equatable, Sendable {
  case click
  case fill
  case press
  case upload
  case navigate
  case inspect
}

/// Facts about one element on a page. A yes/no fact that is `nil` was not collected and always
/// leads to a question. A text that is `nil` means the element has none.
public struct AgentElementDescriptor: Codable, Equatable, Sendable {
  public var tagName: String
  public var role: String?
  public var inputType: String?
  public var autocomplete: String?
  public var webkitTextSecurity: String?
  public var hasBeenPasswordField: Bool?
  public var accessibleName: String?
  public var label: String?
  public var name: String?
  public var id: String?
  public var placeholder: String?
  public var href: String?
  public var formAction: String?
  public var formMethod: String?
  public var formRole: String?
  public var hasFileInputInForm: Bool?
  public var hasCredentialFieldInForm: Bool?
  public var hasMultilineComposer: Bool?
  public var isInAlertDialog: Bool?
  public var isDestructiveStyled: Bool?
  public var isCrossOriginSensitiveFrame: Bool?
  public var adjacentSingleCharNumericCount: Int?
  public var isSameOriginSearchForm: Bool?
  public var hasNonSearchInputsInForm: Bool?
  public var hasHiddenInputsInForm: Bool?
  public var isContentEditable: Bool?
  public var tabIndex: Int?
  public var owningFormVerified: Bool?
  public var hasAnyControlFormActionOrMethodOverride: Bool?
  public var formTextFieldCount: Int?
  /// Every visible word is part of the name. Also `true` if the element shows no words.
  public var nameMatchesVisibleText: Bool?
  /// Every word of the name is visible, so that a long name is what the user reads. Without this
  /// fact nobody is asked more than before, only a link may need a question.
  public var nameAddsNothing: Bool?
  /// Another button, link or field lies inside this element, or this element lies inside another
  /// button or link, so that a click can also reach that one.
  public var containsOtherControl: Bool?
  /// Inside a dialog of the page, whatever kind it is.
  public var isInDialog: Bool?
  /// One of several items of the same kind in a list, a table or a list box.
  public var isInList: Bool?
  /// The name of the list the element is in.
  public var listName: String?

  public init(
    tagName: String = "",
    role: String? = nil,
    inputType: String? = nil,
    autocomplete: String? = nil,
    webkitTextSecurity: String? = nil,
    hasBeenPasswordField: Bool? = nil,
    accessibleName: String? = nil,
    label: String? = nil,
    name: String? = nil,
    id: String? = nil,
    placeholder: String? = nil,
    href: String? = nil,
    formAction: String? = nil,
    formMethod: String? = nil,
    formRole: String? = nil,
    hasFileInputInForm: Bool? = nil,
    hasCredentialFieldInForm: Bool? = nil,
    hasMultilineComposer: Bool? = nil,
    isInAlertDialog: Bool? = nil,
    isDestructiveStyled: Bool? = nil,
    isCrossOriginSensitiveFrame: Bool? = nil,
    adjacentSingleCharNumericCount: Int? = nil,
    isSameOriginSearchForm: Bool? = nil,
    hasNonSearchInputsInForm: Bool? = nil,
    hasHiddenInputsInForm: Bool? = nil,
    isContentEditable: Bool? = nil,
    tabIndex: Int? = nil,
    owningFormVerified: Bool? = nil,
    hasAnyControlFormActionOrMethodOverride: Bool? = nil,
    formTextFieldCount: Int? = nil,
    nameMatchesVisibleText: Bool? = nil,
    nameAddsNothing: Bool? = nil,
    containsOtherControl: Bool? = nil,
    isInDialog: Bool? = nil,
    isInList: Bool? = nil,
    listName: String? = nil
  ) {
    self.tagName = tagName
    self.role = role
    self.inputType = inputType
    self.autocomplete = autocomplete
    self.webkitTextSecurity = webkitTextSecurity
    self.hasBeenPasswordField = hasBeenPasswordField
    self.accessibleName = accessibleName
    self.label = label
    self.name = name
    self.id = id
    self.placeholder = placeholder
    self.href = href
    self.formAction = formAction
    self.formMethod = formMethod
    self.formRole = formRole
    self.hasFileInputInForm = hasFileInputInForm
    self.hasCredentialFieldInForm = hasCredentialFieldInForm
    self.hasMultilineComposer = hasMultilineComposer
    self.isInAlertDialog = isInAlertDialog
    self.isDestructiveStyled = isDestructiveStyled
    self.isCrossOriginSensitiveFrame = isCrossOriginSensitiveFrame
    self.adjacentSingleCharNumericCount = adjacentSingleCharNumericCount
    self.isSameOriginSearchForm = isSameOriginSearchForm
    self.hasNonSearchInputsInForm = hasNonSearchInputsInForm
    self.hasHiddenInputsInForm = hasHiddenInputsInForm
    self.isContentEditable = isContentEditable
    self.tabIndex = tabIndex
    self.owningFormVerified = owningFormVerified
    self.hasAnyControlFormActionOrMethodOverride = hasAnyControlFormActionOrMethodOverride
    self.formTextFieldCount = formTextFieldCount
    self.nameMatchesVisibleText = nameMatchesVisibleText
    self.nameAddsNothing = nameAddsNothing
    self.containsOtherControl = containsOtherControl
    self.isInDialog = isInDialog
    self.isInList = isInList
    self.listName = listName
  }

  private enum CodingKeys: String, CodingKey {
    case tagName, role, inputType, autocomplete, webkitTextSecurity, hasBeenPasswordField
    case accessibleName, label, name, id, placeholder, href, formAction, formMethod, formRole
    case hasFileInputInForm, hasCredentialFieldInForm, hasMultilineComposer, isInAlertDialog
    case isDestructiveStyled, isCrossOriginSensitiveFrame, adjacentSingleCharNumericCount
    case isSameOriginSearchForm, hasNonSearchInputsInForm, hasHiddenInputsInForm
    case isContentEditable, tabIndex, owningFormVerified
    case hasAnyControlFormActionOrMethodOverride, formTextFieldCount
    case nameMatchesVisibleText, nameAddsNothing, containsOtherControl, isInDialog, isInList
    case listName
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    func text(_ key: CodingKeys) throws -> String? {
      try container.decodeIfPresent(String.self, forKey: key)
    }
    func fact(_ key: CodingKeys) throws -> Bool? {
      try container.decodeIfPresent(Bool.self, forKey: key)
    }
    func number(_ key: CodingKeys) throws -> Int? {
      try container.decodeIfPresent(Int.self, forKey: key)
    }
    tagName = try text(.tagName) ?? ""
    role = try text(.role)
    inputType = try text(.inputType)
    autocomplete = try text(.autocomplete)
    webkitTextSecurity = try text(.webkitTextSecurity)
    hasBeenPasswordField = try fact(.hasBeenPasswordField)
    accessibleName = try text(.accessibleName)
    label = try text(.label)
    name = try text(.name)
    id = try text(.id)
    placeholder = try text(.placeholder)
    href = try text(.href)
    formAction = try text(.formAction)
    formMethod = try text(.formMethod)
    formRole = try text(.formRole)
    hasFileInputInForm = try fact(.hasFileInputInForm)
    hasCredentialFieldInForm = try fact(.hasCredentialFieldInForm)
    hasMultilineComposer = try fact(.hasMultilineComposer)
    isInAlertDialog = try fact(.isInAlertDialog)
    isDestructiveStyled = try fact(.isDestructiveStyled)
    isCrossOriginSensitiveFrame = try fact(.isCrossOriginSensitiveFrame)
    adjacentSingleCharNumericCount = try number(.adjacentSingleCharNumericCount)
    isSameOriginSearchForm = try fact(.isSameOriginSearchForm)
    hasNonSearchInputsInForm = try fact(.hasNonSearchInputsInForm)
    hasHiddenInputsInForm = try fact(.hasHiddenInputsInForm)
    isContentEditable = try fact(.isContentEditable)
    tabIndex = try number(.tabIndex)
    owningFormVerified = try fact(.owningFormVerified)
    hasAnyControlFormActionOrMethodOverride = try fact(.hasAnyControlFormActionOrMethodOverride)
    formTextFieldCount = try number(.formTextFieldCount)
    nameMatchesVisibleText = try fact(.nameMatchesVisibleText)
    nameAddsNothing = try fact(.nameAddsNothing)
    containsOtherControl = try fact(.containsOtherControl)
    isInDialog = try fact(.isInDialog)
    isInList = try fact(.isInList)
    listName = try text(.listName)
  }
}

public struct SensitiveActionAssessment: Equatable, Sendable {
  public var isSensitive: Bool
  public var categories: [SensitiveActionCategory]
  public var matchedSignals: [String]
  public var requiresHardRefusal: Bool
  public var redactionKind: String?
  /// What a yes covers if the question is about the items of a list with a name. Without it, a yes
  /// counts once.
  public var listItems: AgentListItems?

  public init(
    isSensitive: Bool,
    categories: [SensitiveActionCategory],
    matchedSignals: [String],
    requiresHardRefusal: Bool,
    redactionKind: String?
  ) {
    self.isSensitive = isSensitive
    self.categories = categories
    self.matchedSignals = matchedSignals
    self.requiresHardRefusal = requiresHardRefusal
    self.redactionKind = redactionKind
  }

  public static let benign = SensitiveActionAssessment(
    isSensitive: false,
    categories: [],
    matchedSignals: [],
    requiresHardRefusal: false,
    redactionKind: nil
  )
}

public enum AgentSensitiveActionClassifier: Sendable {
  // MARK: - Compiled Patterns

  static let wordLeft = #"(?<![\p{L}\p{N}])"#
  static let wordRight = #"(?![\p{L}\p{N}])"#

  static func compile(_ pattern: String, options: NSRegularExpression.Options = [])
    -> NSRegularExpression
  {
    do {
      return try NSRegularExpression(pattern: pattern, options: options)
    } catch {
      preconditionFailure("Invalid static regex pattern: \(error)")
    }
  }

  static let purchaseCTARegex = compile(
    #"^pay$|^pay\s+(?:bills?|(?:the|this|my|your)\s|invoices?|with|by|for|online|here|securely|rent|fees?|fines?|balance|total|amount|in|[$€£¥₪\d])|"#
      + wordLeft
      + #"(?:buy(?:\s+now)?|purchase(?:\s+now)?|place\s+(?:my\s+|your\s+)?order|complete\s+(?:my\s+|your\s+)?order|confirm\s+(?:my\s+|your\s+)?order|confirm\s+purchase|check[\s-]*out|pay\s+now|(?:to|and|&)\s+pay|complete\s+payment|submit\s+payment|authorize\s+payment|subscribe(?:\s+now)?|start\s+subscription|upgrade\s+plan|donate(?:\s+now)?|wire\s+transfer|(?:transfer|wire)\s+(?:funds|money|payment|balance|now|[$€£¥₪]\s*\d+(?:,\d{3})*(?:[.,]\d{1,2})?|\d+(?:,\d{3})*(?:[.,]\d{1,2})?\s*(?:[$€£¥₪]|usd|eur|gbp|ils|nis))|send\s+money|order\s+now|קנה|קנו|לקנות|קנייה|קניית|רכוש|רכשו|לרכוש|רכישה|רכישת|בצעו?\s+הזמנה|אשר\s+הזמנה|השלם\s+הזמנה|תשלום|לתשלום|שלם|שלמו|לשלם|המשך\s+לתשלום|הירשם\s+למנוי|הרשם\s+למנוי|תרום|תרומה|העבירו?\s+כסף|העבר\s+כסף|בצעו?\s+העברה|לבצע\s+העברה|ביצוע\s+העברה|העברה\s+בנקאית|העברת)"#
      + wordRight,
    options: .anchorsMatchLines
  )

  private static let currencyAmountRegex = compile(
    #"(?:[$€£¥₪]\s*\d+(?:,\d{3})*(?:[.,]\d{1,2})?|\d+(?:,\d{3})*(?:[.,]\d{1,2})?\s*(?:[$€£¥₪]|usd|eur|gbp|ils|nis))"#
  )

  private static let checkoutFormHintRegex = compile(
    wordLeft + #"(?:checkout|payment|billing|order|purchase|pay|cart|קופה|תשלום|הזמנה)"#
      + wordRight
  )

  private static let explicitSendCTARegex = compile(
    #"^post$|^post\s+(?:it|to|a|an|this|as|update|status|photo|video)(?![\p{L}\p{N}])|"#
      + #"^(?:העבר|העבירו|להעביר)(?!\s+ל(?:דף|עמוד|תמונה|שקופית)\s+ה(?:בא|קודם))(?:\s+\S+){0,3}$|"#
      + wordLeft
      + #"(?:send(?:\s+(?:message|email|mail|now|reply|invite))?|post\s+(?:comment|reply|now|message)|publish(?:\s+now)?|reply(?:\s+all)?|forward|invite(?:\s+(?:user|member|people))?|broadcast|שלחו?(?:\s+(?:הודעה|תגובה|טופס|מייל))?|לשלוח|שליחה|שליחת|פרסם|פרסמו|לפרסם|פרסום|הגב|הגיבו|להגיב|תגובה|השב|השיבו|להשיב|הזמן\s+משתמש|הזמינו\s+משתמש|אשר\s+ושלח)"#
      + wordRight,
    options: .anchorsMatchLines
  )

  private static let mailRuleOrForwardingCTARegex = compile(
    wordLeft
      + #"(?:forwarding(?:\s+rule)?|auto[\s-]*forward(?:ing)?|create\s+(?:a\s+)?(?:mail\s+|email\s+)?filter|(?:mail|email|inbox)\s+(?:rule|filter)|העברה\s+אוטומטית|כלל\s+(?:דואר|מייל|העברה|תיבת\s+דואר)|כללי\s+(?:דואר|מייל|העברה)|מסנן\s+(?:דואר|מייל|העברה)|צור\s+(?:מסנן|כלל)|יצירת\s+(?:מסנן|כלל))"#
      + wordRight
  )

  static let oauthConsentCTARegex = compile(
    wordLeft
      + #"(?:approve(?:\s+(?:access|request|login|sign[\s-]*in))?|grant(?:\s+(?:access|permissions?))?|authorize(?:\s+(?:app|access|application))?|אשר(?:\s+(?:גישה|הרשאה|התחברות))?)"#
      + wordRight
  )

  private static let extensionInstallCTARegex = compile(
    wordLeft
      + #"(?:install\s+(?:this\s+|the\s+)?(?:extension|add[\s-]*on|plugin|plug[\s-]*in)|add\s+to\s+(?:chrome|shaar|browser|chromium|edge|firefox|brave|safari)|get\s+(?:this\s+|the\s+)?(?:extension|add[\s-]*on)|התקן\s+(?:תוסף|הרחבה)|להתקין\s+(?:תוסף|הרחבה)|התקנת\s+(?:תוסף|הרחבה)|הוסף\s+(?:לדפדפן|לכרום|לשער|תוסף)|להוסיף\s+(?:לדפדפן|לכרום|לשער|תוסף)|הוספת\s+תוסף)"#
      + wordRight
  )

  private static let genericSubmitCTARegex = compile(
    wordLeft + #"submit(?:\s+form)?"# + wordRight
  )

  static let deleteCTARegex = compile(
    wordLeft
      + #"(?:delete(?:\s+(?:permanently|account|all|forever))?|remove(?:\s+(?:permanently|all|account|item|member|user))?|permanently\s+(?:delete|remove)|erase|destroy|purge|wipe(?:\s+(?:all|data))?|empty\s+(?:trash|bin)|(?:move|send)\s+to\s+(?:trash|bin|recycle\s+bin)|discard(?:\s+(?:draft|changes|message|email|all))?|revoke(?:\s+(?:access|token|key))?|deactivate(?:\s+account)?|close\s+(?:my\s+|your\s+)?account|terminate(?:\s+account)?|cancel\s+(?:my\s+|your\s+)?(?:order|booking|reservation|appointment|transfer|payment|subscription|membership|plan)|reset\s+all|factory\s+reset|unpublish|מחקו?(?:\s+(?:לצמיתות|הכל|חשבון|טיוטה))?|למחוק|מחיקה|מחיקת|הסר(?:\s+לצמיתות)?|הסירו(?:\s+לצמיתות)?|להסיר(?:\s+לצמיתות)?|הסרה|בטל\s+(?:מנוי|טיוטה)|לבטל\s+מנוי|ביטול\s+מנוי|רוקן\s+אשפה|ריקון\s+אשפה|העבירו?\s+לאשפה|העבר\s+לאשפה|השלך\s+לאשפה|אפס\s+הכל|איפוס\s+הכל|סגור\s+חשבון|השבת\s+חשבון|בטל\s+גישה|שלול\s+גישה)"#
      + wordRight
  )

  private static let benignDismissalLabelRegex = compile(
    "^"
      + #"(?:close|dismiss|cancel|hide|collapse|minimize|skip|not\s+now|maybe\s+later|no\s+thanks|got\s+it|back|done|סגור|בטל|ביטול|דלג|הסתר|לא\s+עכשיו|אחר\s+כך|חזרה)"#
      + "$"
  )

  static let alertDialogAffirmativeRegex = compile(
    wordLeft
      + #"(?:yes|ok|okay|confirm|continue|proceed|accept|allow|agree|i\s+understand|do\s+it|כן|אישור|אשר|המשך|מאשר|מסכים|בצע)"#
      + wordRight
  )

  private static let fileUploadLabelRegex = compile(
    wordLeft
      + #"(?:upload(?:\s+files?)?|attach\s+files?|choose\s+files?|select\s+files?|browse\s+files?|add\s+attachment|import\s+file|העלה(?:\s+קובץ)?|העלאה|העלאת\s+(?:קובץ|קבצים)|צרף\s+קובץ|בחר\s+קובץ|צירוף\s+קובץ)"#
      + wordRight
  )

  private static let interactiveTags: Set<String> = [
    "button", "a", "input", "select", "textarea", "summary",
  ]

  private static let interactiveRoles: Set<String> = [
    "button", "link", "menuitem", "menuitemcheckbox", "menuitemradio", "tab", "checkbox", "radio",
    "switch", "option", "combobox", "slider", "spinbutton", "textbox", "searchbox",
  ]

  private static let navigationOnlyKeys: Set<String> = [
    "tab", "escape", "esc",
  ]

  private static let movementKeys: Set<String> = [
    "arrowup", "arrowdown", "arrowleft", "arrowright", "up", "down", "left", "right", "home", "end",
    "pageup", "pagedown",
  ]

  private static let editingKeys: Set<String> = [
    "backspace", "delete", "forwarddelete", "space", "spacebar",
  ]

  private static let nonTextInputTypes: Set<String> = [
    "submit", "image", "button", "checkbox", "radio", "file", "reset", "range", "color", "hidden",
  ]

  private static let textRoles: Set<String> = ["textbox", "searchbox", "combobox", "spinbutton"]
  private static let rolesWithoutText = interactiveRoles.subtracting(textRoles)

  private static let controlModifierTokens: Set<String> = [
    "ctrl", "control", "controlleft", "controlright", "lctrl", "rctrl",
    "leftcontrol", "rightcontrol", "leftctrl", "rightctrl", "ctrlleft", "ctrlright",
  ]

  private static let shiftModifierTokens: Set<String> = [
    "shift", "shiftleft", "shiftright", "lshift", "rshift", "leftshift", "rightshift",
  ]

  private static let recognizedChordModifiers: Set<String> =
    controlModifierTokens
    .union(shiftModifierTokens)
    .union([
      "alt", "option", "altleft", "altright", "lalt", "ralt",
      "leftalt", "rightalt", "optionleft", "optionright", "leftoption", "rightoption",
    ])

  // MARK: - Normalization

  public static func normalizeForMatching(_ text: String) -> String {
    // Map cross-script confusables before NFKC, after NFKC, and after lowercasing + canonical
    // decomposition + `.nonspacingMark` stripping so Turkish `İ` (`U+0130` -> `i\u{0307}` -> `i`),
    // combining diacritics, Hebrew niqqud, and uppercase/lowercase confusables all fold cleanly.
    var preMapped = String.UnicodeScalarView()
    preMapped.reserveCapacity(text.unicodeScalars.count)
    for scalar in text.unicodeScalars {
      preMapped.append(AgentProfileSelector.confusableMap[scalar] ?? scalar)
    }

    let nfkc = String(preMapped).precomposedStringWithCompatibilityMapping
    var scalars = String.UnicodeScalarView()
    scalars.reserveCapacity(nfkc.unicodeScalars.count)

    for scalar in nfkc.unicodeScalars {
      let value = scalar.value
      // Strip Hebrew cantillation marks / niqqud and general nonspacing combining marks.
      if (value >= 0x0591 && value <= 0x05C7)
        || scalar.properties.generalCategory == .nonspacingMark
      {
        continue
      }
      // Strip Braille Pattern Blank (U+2800), default-ignorable code points, and Unicode format chars.
      if value == 0x2800
        || scalar.properties.isDefaultIgnorableCodePoint
        || scalar.properties.generalCategory == .format
      {
        continue
      }
      scalars.append(AgentProfileSelector.confusableMap[scalar] ?? scalar)
    }

    // Lowercase BEFORE canonical decomposition and `.nonspacingMark` stripping so `İ` (U+0130 ->
    // `i` + U+0307) and accented capitals fold cleanly to their base Latin scalars.
    let lowercased = String(scalars).lowercased().decomposedStringWithCanonicalMapping
    var postLowerMapped = String.UnicodeScalarView()
    postLowerMapped.reserveCapacity(lowercased.unicodeScalars.count)
    for scalar in lowercased.unicodeScalars {
      let value = scalar.value
      if (value >= 0x0591 && value <= 0x05C7)
        || scalar.properties.generalCategory == .nonspacingMark
        || value == 0x2800
        || scalar.properties.isDefaultIgnorableCodePoint
        || scalar.properties.generalCategory == .format
      {
        continue
      }
      postLowerMapped.append(AgentProfileSelector.confusableMap[scalar] ?? scalar)
    }
    let cleaned = String(postLowerMapped).lowercased()
    return cleaned.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
  }

  private static func stripIgnorablesForIdentifier(_ text: String) -> String {
    func filterScalars(_ input: String) -> String {
      var view = String.UnicodeScalarView()
      view.reserveCapacity(input.unicodeScalars.count)
      for scalar in input.unicodeScalars {
        let v = scalar.value
        if (v <= 0x1F && !scalar.properties.isWhitespace)
          || v == 0x7F
          || v == 0x2800
          || AgentStringSanitizer.isZeroWidthOrInvisible(v)
          || AgentStringSanitizer.isBiDiControl(v)
          || AgentStringSanitizer.isAlwaysStrippedInvisible(v)
          || AgentStringSanitizer.isVariationSelector(v)
          || scalar.properties.isDefaultIgnorableCodePoint
          || scalar.properties.generalCategory == .format
        {
          continue
        }
        view.append(scalar)
      }
      return String(view)
    }
    let stripped = filterScalars(text)
    return filterScalars(stripped.precomposedStringWithCompatibilityMapping)
  }

  static func normalizeIdentifierForMatching(_ text: String) -> String {
    // Strip zero-width and ignorable characters BEFORE camelCase splitting so e.g.
    // `user\u{200B}Password` still splits into `user Password`.
    let cleanedIdentifier = stripIgnorablesForIdentifier(text)
    let chars = Array(cleanedIdentifier)
    var spaced = ""
    spaced.reserveCapacity(chars.count + 8)

    for i in chars.indices {
      let ch = chars[i]
      if ch == "_" || ch == "-" || ch == "." || ch == "/" {
        spaced.append(" ")
        continue
      }

      if i > 0 {
        let prev = chars[i - 1]
        let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil
        let prevIsLower = prev.isLowercase
        let prevIsUpper = prev.isUppercase
        let prevIsLetter = prev.isLetter
        let prevIsDigit = prev.isNumber
        let currIsUpper = ch.isUppercase
        let currIsDigit = ch.isNumber
        let nextIsLower = next?.isLowercase ?? false

        // Split lower -> upper ("creditCard" -> "credit Card")
        // Split acronym -> Title ("OTPInput" -> "OTP Input", "2FACode" -> "2FA Code")
        // Split letter -> digit ("password2" -> "password 2", "cvv2" -> "cvv 2")
        // Split digit -> Title ("2Code" -> "2 Code") while preserving "2FA" / "2fa"
        if (prevIsLower && currIsUpper)
          || (prevIsUpper && currIsUpper && nextIsLower)
          || (prevIsLetter && currIsDigit)
          || (prevIsDigit && currIsUpper && nextIsLower)
        {
          spaced.append(" ")
        }
      }
      spaced.append(ch)
    }
    return normalizeForMatching(spaced)
  }

  // MARK: - Action Assessments

  /// Convenience wrapper forwarding to the shared `containsForbiddenCommandModifier` helper.
  public static func containsForbiddenCommandModifier(
    key: String,
    modifiers: Set<String> = []
  ) -> Bool {
    AgentParameterValidation.containsForbiddenCommandModifier(key: key, modifiers: modifiers)
  }

  /// Returns `true` when a window/tab lifecycle method does not require an `.ask` confirmation
  /// prompt because it creates or closes an agent-owned window or tab (or opens a clean URL
  /// subject to `assessNavigation`). Closing user-owned or pinned tabs still prompts under `.ask`.
  public static func isAgentOwnedLifecycleActionExemptFromAsk(
    method: AgentMethod,
    isAgentOwnedTarget: Bool,
    isPinned: Bool = true
  ) -> Bool {
    switch method {
    case .windowsCreate, .open:
      return true
    case .windowsClose:
      return isAgentOwnedTarget
    case .closeTab:
      return isAgentOwnedTarget && !isPinned
    default:
      return false
    }
  }

  public static func assess(
    action: AgentClassifierAction,
    element: AgentElementDescriptor? = nil,
    value: String? = nil,
    submit: Bool = false,
    key: String? = nil,
    modifiers: Set<String> = [],
    currentOrigin: String? = nil,
    targetURL: URL? = nil,
    session: AgentSessionKnowledge = .unknown,
    blockedLoopbackPorts: Set<Int> = []
  ) -> SensitiveActionAssessment {
    switch action {
    case .inspect:
      return assessFieldForRedaction(element ?? AgentElementDescriptor(), value: value)
    case .fill:
      guard let element else {
        let payloadAssessment = value.map(assessPayload) ?? .benign
        var categories = payloadAssessment.categories
        var signals = payloadAssessment.matchedSignals
        if submit { appendUnique(.send, to: &categories) }
        appendUnique(.unlabeledControl, to: &categories)
        signals.append("fill_without_target_element")
        return SensitiveActionAssessment(
          isSensitive: true,
          categories: categories,
          matchedSignals: signals,
          requiresHardRefusal: payloadAssessment.requiresHardRefusal,
          redactionKind: payloadAssessment.redactionKind
        )
      }
      return assessFill(
        element,
        value: value,
        submit: submit,
        currentOrigin: currentOrigin,
        session: session,
        blockedLoopbackPorts: blockedLoopbackPorts
      )
    case .click:
      guard let element else {
        return SensitiveActionAssessment(
          isSensitive: true,
          categories: [.unlabeledControl],
          matchedSignals: ["click_without_target_element"],
          requiresHardRefusal: false,
          redactionKind: nil
        )
      }
      return assessClick(
        element,
        currentOrigin: currentOrigin,
        session: session,
        blockedLoopbackPorts: blockedLoopbackPorts
      )
    case .press:
      return assessPress(
        key: key ?? "",
        modifiers: modifiers,
        element: element,
        currentOrigin: currentOrigin,
        session: session,
        blockedLoopbackPorts: blockedLoopbackPorts
      )
    case .upload:
      guard let element else {
        return SensitiveActionAssessment(
          isSensitive: true,
          categories: [.fileUpload],
          matchedSignals: ["upload_action"],
          requiresHardRefusal: false,
          redactionKind: nil
        )
      }
      return assessUpload(element)
    case .navigate:
      guard let targetURL else {
        return SensitiveActionAssessment(
          isSensitive: true,
          categories: [.crossOriginNav],
          matchedSignals: ["navigate_without_target_url"],
          requiresHardRefusal: false,
          redactionKind: nil
        )
      }
      let assessment = assessNavigation(
        from: currentOrigin,
        to: targetURL,
        session: session,
        blockedLoopbackPorts: blockedLoopbackPorts
      )
      // Even a short address can carry a code that was read in a mail.
      guard !assessment.isSensitive,
        session.hasReadPrivateSites(besides: originString(for: targetURL))
      else { return assessment }
      return question(.crossOriginNav, "address_made_up_after_private_reading")
    }
  }

  public static func assessFill(
    _ element: AgentElementDescriptor,
    value: String? = nil,
    submit: Bool = false,
    currentOrigin: String? = nil,
    session: AgentSessionKnowledge = .unknown,
    blockedLoopbackPorts: Set<Int> = []
  ) -> SensitiveActionAssessment {
    var categories: [SensitiveActionCategory] = []
    var signals: [String] = []
    var requiresHardRefusal = false
    var redactionKind: String?

    if isKnownToTakeNoInput(element) {
      appendUnique(.unrecognizedControl, to: &categories)
      signals.append("fill_without_text_field")
      requiresHardRefusal = true
    }

    let fieldCheck = detectCredentialOrPaymentField(element)
    if !fieldCheck.signals.isEmpty {
      appendUnique(.credentialOrPayment, to: &categories)
      signals.append(contentsOf: fieldCheck.signals)
      requiresHardRefusal = true
      redactionKind = fieldCheck.redactionKind
    }

    if element.isCrossOriginSensitiveFrame == true {
      appendUnique(.crossOriginNav, to: &categories)
      appendUnique(.credentialOrPayment, to: &categories)
      signals.append("cross_origin_sensitive_frame")
      requiresHardRefusal = true
      redactionKind = redactionKind ?? "credential"
    }

    if let value {
      let payloadCheck = assessPayload(value)
      if payloadCheck.isSensitive {
        for category in payloadCheck.categories {
          appendUnique(category, to: &categories)
        }
        signals.append(contentsOf: payloadCheck.matchedSignals)
        requiresHardRefusal = requiresHardRefusal || payloadCheck.requiresHardRefusal
        redactionKind = redactionKind ?? payloadCheck.redactionKind
      }
    }

    if value?.isEmpty == false && session.hasReadBeyond(currentOrigin) {
      appendUnique(.crossOriginNav, to: &categories)
      signals.append("text_for_another_site")
    }

    if isFileInput(element) {
      appendUnique(.fileUpload, to: &categories)
      signals.append("input_type_file")
    }

    if submit {
      let tag = element.tagName.trimmingCharacters(in: .whitespaces).lowercased()
      let role = element.role?.trimmingCharacters(in: .whitespaces).lowercased()
      let isStrictSearch = isStrictBenignSearchContext(
        element,
        currentOrigin: currentOrigin,
        blockedLoopbackPorts: blockedLoopbackPorts
      )

      if element.hasCredentialFieldInForm == true {
        appendUnique(.credentialOrPayment, to: &categories)
        signals.append("fill_submit_in_credential_form")
        redactionKind = redactionKind ?? "credential"
      }
      if element.hasFileInputInForm == true {
        appendUnique(.fileUpload, to: &categories)
        signals.append("fill_submit_in_file_upload_form")
      }
      if element.hasMultilineComposer == true || tag == "textarea"
        || element.isContentEditable == true
        || role == "textbox"
      {
        appendUnique(.send, to: &categories)
        signals.append("fill_submit_in_multiline_composer")
      }
      if isMutatingFormMethod(element.formMethod) {
        appendUnique(.send, to: &categories)
        signals.append("mutating_form_method")
      }
      if !isStrictSearch {
        appendUnique(.send, to: &categories)
        signals.append("fill_submit_non_search_form")
      }
      if let rawAction = element.formAction, !rawAction.isEmpty {
        if let actionURL = resolveElementURL(rawAction, currentOrigin: currentOrigin) {
          let navCheck = assessNavigation(
            from: currentOrigin,
            to: actionURL,
            session: session,
            blockedLoopbackPorts: blockedLoopbackPorts
          )
          if navCheck.isSensitive {
            for cat in navCheck.categories {
              appendUnique(cat, to: &categories)
            }
            signals.append(contentsOf: navCheck.matchedSignals)
            requiresHardRefusal = requiresHardRefusal || navCheck.requiresHardRefusal
            redactionKind = redactionKind ?? navCheck.redactionKind
          }
          let isCrossOriginAction: Bool
          if let currentOrigin, !currentOrigin.isEmpty,
            let actionOrigin = originString(for: actionURL)
          {
            isCrossOriginAction = currentOrigin.lowercased() != actionOrigin.lowercased()
          } else {
            isCrossOriginAction = true
          }
          if isCrossOriginAction {
            appendUnique(.crossOriginNav, to: &categories)
            signals.append("cross_origin_form_action")
          }
        } else if case .block = AgentURLPolicy.validateOpenURL(
          rawAction, blockedLoopbackPorts: blockedLoopbackPorts)
        {
          appendUnique(.crossOriginNav, to: &categories)
          signals.append("blocked_open_url")
          requiresHardRefusal = true
        }
      }
    }

    if categories.isEmpty && isUnlabeledInteractiveControl(element) {
      appendUnique(.unlabeledControl, to: &categories)
      signals.append("unlabeled_interactive_control")
    }
    if categories.isEmpty && element.isMissingAFact {
      appendUnique(.unlabeledControl, to: &categories)
      signals.append("missing_fact")
    }

    return SensitiveActionAssessment(
      isSensitive: !categories.isEmpty,
      categories: categories,
      matchedSignals: signals,
      requiresHardRefusal: requiresHardRefusal,
      redactionKind: redactionKind
    )
  }

  public static func assessClick(
    _ element: AgentElementDescriptor,
    currentOrigin: String? = nil,
    session: AgentSessionKnowledge = .unknown,
    blockedLoopbackPorts: Set<Int> = []
  ) -> SensitiveActionAssessment {
    var categories: [SensitiveActionCategory] = []
    var signals: [String] = []
    var requiresHardRefusal = false
    var redactionKind: String?

    let primaryLabel = normalizedPrimaryLabel(element)
    let allText = normalizedControlText(element)
    // The name of a mail is a title: "please send me the photos" sends nothing.
    let itemKind = kindOfItem(element, currentOrigin: currentOrigin)
    let commandText = itemKind == nil ? allText : ""

    // 1. Credential / payment field or form signals
    let fieldCheck = detectCredentialOrPaymentField(element)
    if !fieldCheck.signals.isEmpty {
      appendUnique(.credentialOrPayment, to: &categories)
      signals.append(contentsOf: fieldCheck.signals)
      redactionKind = fieldCheck.redactionKind
    }
    if element.hasCredentialFieldInForm == true && isFormSubmitTrigger(element) {
      appendUnique(.credentialOrPayment, to: &categories)
      signals.append("submit_in_credential_form")
      redactionKind = redactionKind ?? "credential"
    } else if element.hasCredentialFieldInForm == nil && isFormSubmitTrigger(element)
      && isInsideForm(element)
    {
      appendUnique(.credentialOrPayment, to: &categories)
      signals.append("submit_in_unverified_form")
      redactionKind = redactionKind ?? "credential"
    }
    if element.isCrossOriginSensitiveFrame == true {
      appendUnique(.crossOriginNav, to: &categories)
      appendUnique(.credentialOrPayment, to: &categories)
      signals.append("cross_origin_sensitive_frame")
      requiresHardRefusal = true
    }

    // 2. File upload signals
    if isFileInput(element) {
      appendUnique(.fileUpload, to: &categories)
      signals.append("input_type_file")
    } else if matches(fileUploadLabelRegex, in: commandText) {
      appendUnique(.fileUpload, to: &categories)
      signals.append("upload_label")
    } else if element.hasFileInputInForm == true && isFormSubmitTrigger(element) {
      appendUnique(.fileUpload, to: &categories)
      signals.append("submit_in_file_upload_form")
    }

    // 3. Purchase CTAs (EN + Hebrew + currency amounts in checkout forms)
    if matches(purchaseCTARegex, in: commandText) {
      appendUnique(.purchase, to: &categories)
      signals.append("purchase_cta")
    } else if matches(currencyAmountRegex, in: commandText) && isCheckoutContext(element) {
      appendUnique(.purchase, to: &categories)
      signals.append("purchase_currency_in_checkout_form")
    }

    let tag = element.tagName.trimmingCharacters(in: .whitespaces).lowercased()
    let inputType = element.inputType?.trimmingCharacters(in: .whitespaces).lowercased()
    let isExplicitSubmitControl =
      (tag == "button" && inputType == "submit")
      || (tag == "input" && (inputType == "submit" || inputType == "image"))
    let isDefaultFormSubmitButton =
      tag == "button"
      && inputType != "button"
      && inputType != "reset"
      && isInsideForm(element)

    // 4. Delete / destructive CTAs + benign UI-dismissal exclusion outside alertdialog
    let isBenignDismissal =
      element.isInAlertDialog == false
      && !primaryLabel.isEmpty
      && matches(benignDismissalLabelRegex, in: primaryLabel)
      && !isExplicitSubmitControl
      && !isDefaultFormSubmitButton
      && element.formAction == nil
      && !isMutatingFormMethod(element.formMethod)
      && element.href == nil
      && !matches(deleteCTARegex, in: identifierText(element))

    if matches(deleteCTARegex, in: commandText) {
      appendUnique(.delete, to: &categories)
      signals.append("delete_cta")
    } else if element.isDestructiveStyled == true && !isBenignDismissal {
      appendUnique(.delete, to: &categories)
      signals.append("destructive_styling")
    }

    // 5. Send / publish CTAs, explicit submit controls, mail rules/forwarding, OAuth consent,
    // and mutating formMethod; strict search allowlist suppresses only generic "submit" or
    // `<button/input type="submit">` on same-origin GET search forms without non-search inputs.
    let isStrictBenignSearch = isStrictBenignSearchContext(
      element,
      currentOrigin: currentOrigin,
      blockedLoopbackPorts: blockedLoopbackPorts
    )
    if (isExplicitSubmitControl || isDefaultFormSubmitButton)
      && isMutatingFormMethod(element.formMethod)
    {
      appendUnique(.send, to: &categories)
      signals.append("mutating_form_method")
    }
    if (isExplicitSubmitControl || isDefaultFormSubmitButton) && !isStrictBenignSearch {
      appendUnique(.send, to: &categories)
      signals.append("submit_control_in_non_search_form")
    }
    if matches(explicitSendCTARegex, in: commandText) {
      appendUnique(.send, to: &categories)
      signals.append("send_or_publish_cta")
    } else if !isStrictBenignSearch && matches(genericSubmitCTARegex, in: commandText) {
      appendUnique(.send, to: &categories)
      signals.append("send_or_publish_cta")
    }
    if matches(mailRuleOrForwardingCTARegex, in: commandText) {
      appendUnique(.privilegedSideEffect, to: &categories)
      signals.append("mail_rule_or_forwarding_cta")
    }
    if matches(oauthConsentCTARegex, in: commandText) {
      appendUnique(.privilegedSideEffect, to: &categories)
      signals.append("oauth_consent_cta")
    }
    if matches(extensionInstallCTARegex, in: commandText) {
      appendUnique(.privilegedSideEffect, to: &categories)
      signals.append("extension_install_cta")
    }

    // 6. Alertdialog affirmative amplification
    if element.isInAlertDialog == true && matches(alertDialogAffirmativeRegex, in: primaryLabel) {
      appendUnique(.privilegedSideEffect, to: &categories)
      signals.append("alertdialog_affirmative")
    }

    // 7. Navigation / URL policy via href and formAction (including protocol-relative //).
    if let rawHref = element.href, !isScriptOrEmptyHref(rawHref) {
      if hrefLeavesTheWeb(rawHref) {
        appendUnique(.crossOriginNav, to: &categories)
        signals.append("link_to_another_app_or_file")
      } else if let targetURL = resolveElementURL(rawHref, currentOrigin: currentOrigin) {
        let navCheck = assessNavigation(
          from: currentOrigin,
          to: targetURL,
          session: session,
          isShownByPage: true,
          blockedLoopbackPorts: blockedLoopbackPorts
        )
        if navCheck.isSensitive {
          for cat in navCheck.categories {
            appendUnique(cat, to: &categories)
          }
          signals.append(contentsOf: navCheck.matchedSignals)
          requiresHardRefusal = requiresHardRefusal || navCheck.requiresHardRefusal
          redactionKind = redactionKind ?? navCheck.redactionKind
        }
      } else if case .block = AgentURLPolicy.validateOpenURL(
        rawHref, blockedLoopbackPorts: blockedLoopbackPorts)
      {
        appendUnique(.crossOriginNav, to: &categories)
        signals.append("blocked_open_url")
        requiresHardRefusal = true
      }
    }

    if let rawAction = element.formAction {
      if let actionURL = resolveElementURL(rawAction, currentOrigin: currentOrigin) {
        let navCheck = assessNavigation(
          from: currentOrigin,
          to: actionURL,
          session: session,
          isShownByPage: true,
          blockedLoopbackPorts: blockedLoopbackPorts
        )
        if navCheck.isSensitive {
          for cat in navCheck.categories {
            appendUnique(cat, to: &categories)
          }
          signals.append(contentsOf: navCheck.matchedSignals)
          requiresHardRefusal = requiresHardRefusal || navCheck.requiresHardRefusal
          redactionKind = redactionKind ?? navCheck.redactionKind
        }
        // Any cross-origin formAction (GET or POST) always requires confirmation.
        let isCrossOriginAction: Bool
        if let currentOrigin, !currentOrigin.isEmpty,
          let actionOrigin = originString(for: actionURL)
        {
          isCrossOriginAction = currentOrigin.lowercased() != actionOrigin.lowercased()
        } else {
          isCrossOriginAction = true
        }
        if isCrossOriginAction {
          appendUnique(.crossOriginNav, to: &categories)
          signals.append("cross_origin_form_action")
        }
      } else if case .block = AgentURLPolicy.validateOpenURL(
        rawAction, blockedLoopbackPorts: blockedLoopbackPorts)
      {
        appendUnique(.crossOriginNav, to: &categories)
        signals.append("blocked_open_url")
        requiresHardRefusal = true
      }
    }

    // 8. Unlabeled icon-only interactive controls
    if isUnlabeledInteractiveControl(element) {
      appendUnique(.unlabeledControl, to: &categories)
      signals.append("unlabeled_interactive_control")
    }

    // 9. Everything else that is not on the short list of harmless clicks.
    if categories.isEmpty
      && !isKnownHarmlessClick(
        element, currentOrigin: currentOrigin, blockedLoopbackPorts: blockedLoopbackPorts)
    {
      if let itemKind, let currentOrigin {
        let items = AgentListItems(
          site: currentOrigin, kind: itemKind, listName: element.listName)
        return listItemAssessment(items, session: session)
      }
      appendUnique(allText.isEmpty ? .unlabeledControl : .unrecognizedControl, to: &categories)
      signals.append("not_known_to_be_harmless")
    }

    return SensitiveActionAssessment(
      isSensitive: !categories.isEmpty,
      categories: categories,
      matchedSignals: signals,
      requiresHardRefusal: requiresHardRefusal,
      redactionKind: redactionKind
    )
  }

  /// One question opens all items of one kind in a list, for this session. In a list without a name
  /// every item needs its own.
  private static func listItemAssessment(
    _ items: AgentListItems?, session: AgentSessionKnowledge
  ) -> SensitiveActionAssessment {
    if let items, session.allowedLists.contains(items) { return .benign }
    var assessment = question(.openListItem, "item_of_a_list")
    assessment.listItems = items
    return assessment
  }

  public static func assessPress(
    key: String,
    modifiers: Set<String> = [],
    element: AgentElementDescriptor? = nil,
    currentOrigin: String? = nil,
    session: AgentSessionKnowledge = .unknown,
    blockedLoopbackPorts: Set<Int> = []
  ) -> SensitiveActionAssessment {
    // Hard refusal on any Command / Meta / OS / Super / Win key or chord.
    if AgentParameterValidation.containsForbiddenCommandModifier(key: key, modifiers: modifiers) {
      return SensitiveActionAssessment(
        isSensitive: true,
        categories: [.privilegedSideEffect],
        matchedSignals: ["forbidden_command_modifier"],
        requiresHardRefusal: true,
        redactionKind: nil
      )
    }

    let parsedChord = parseKeyChord(key: key, modifiers: modifiers)
    let baseKey = parsedChord.baseKey
    let allMods = parsedChord.modifiers
    let isNavigationOnly =
      parsedChord.nonModifierTokens.count == 1
      && !parsedChord.isRawEnter
      && !parsedChord.isRawSpace
      && navigationOnlyKeys.contains(baseKey)
      && (allMods.isEmpty
        || (baseKey == "tab" && allMods.allSatisfy { shiftModifierTokens.contains($0) }))

    // Hard refusal on non-navigation keystrokes into credential/payment fields or cross-origin sensitive frames.
    if let element, !isNavigationOnly {
      let fieldCheck = detectCredentialOrPaymentField(element)
      if !fieldCheck.signals.isEmpty || element.isCrossOriginSensitiveFrame == true {
        var categories: [SensitiveActionCategory] = [.credentialOrPayment]
        var signals = fieldCheck.signals
        if element.isCrossOriginSensitiveFrame == true {
          appendUnique(.crossOriginNav, to: &categories)
          signals.append("cross_origin_sensitive_frame")
        }
        signals.append("press_in_sensitive_field")
        return SensitiveActionAssessment(
          isSensitive: true,
          categories: categories,
          matchedSignals: signals,
          requiresHardRefusal: true,
          redactionKind: fieldCheck.redactionKind ?? "credential"
        )
      }
    }

    let isEnter =
      parsedChord.isRawEnter
      || baseKey == "enter" || baseKey == "return" || baseKey == "numpadenter"
      || parsedChord.chordTokens.contains("enter")
      || parsedChord.chordTokens.contains("return")
      || parsedChord.chordTokens.contains("numpadenter")
    let isSpace =
      parsedChord.isRawSpace
      || baseKey == "space" || baseKey == "spacebar"
      || parsedChord.chordTokens.contains("space")
      || parsedChord.chordTokens.contains("spacebar")

    // Fail closed when Enter or Space is pressed without a known focused element descriptor.
    if (isEnter || isSpace) && element == nil {
      return SensitiveActionAssessment(
        isSensitive: true,
        categories: [.pageShortcut],
        matchedSignals: ["press_submit_without_target_element"],
        requiresHardRefusal: false,
        redactionKind: nil
      )
    }

    if isSpace, let element, !isTextEntryControl(element) {
      return assessClick(
        element,
        currentOrigin: currentOrigin,
        session: session,
        blockedLoopbackPorts: blockedLoopbackPorts
      )
    }

    guard isEnter else {
      return assessPlainKey(
        parsedChord.nonModifierTokens, modifiers: allMods, element: element,
        isReadBeyondSite: session.hasReadBeyond(currentOrigin))
    }

    let hasSubmitModifier = !allMods.isDisjoint(with: controlModifierTokens)
    let isShiftOnly = !allMods.isEmpty && allMods.allSatisfy { shiftModifierTokens.contains($0) }

    var categories: [SensitiveActionCategory] = []
    var signals: [String] = []
    var requiresHardRefusal = false
    var redactionKind: String?

    if let element {
      let tag = element.tagName.trimmingCharacters(in: .whitespaces).lowercased()
      let role = element.role?.trimmingCharacters(in: .whitespaces).lowercased()
      let isStrictSearch = isStrictBenignSearchContext(
        element,
        currentOrigin: currentOrigin,
        blockedLoopbackPorts: blockedLoopbackPorts
      )
      let isTextComposer =
        element.hasMultilineComposer == true || tag == "textarea"
        || element.isContentEditable == true
        || role == "textbox"

      if element.hasMultilineComposer == true || (isTextComposer && hasSubmitModifier)
        || (isTextEntryControl(element) && tag != "input" && !isShiftOnly && !isStrictSearch)
      {
        appendUnique(.send, to: &categories)
        signals.append(
          hasSubmitModifier
            ? "press_modifier_enter_in_multiline_composer"
            : "press_enter_in_multiline_composer"
        )
      }

      if element.hasCredentialFieldInForm == true {
        appendUnique(.credentialOrPayment, to: &categories)
        signals.append(
          hasSubmitModifier
            ? "press_modifier_enter_in_credential_form"
            : "press_enter_in_credential_form"
        )
        redactionKind = redactionKind ?? "credential"
      }

      if element.hasFileInputInForm == true {
        appendUnique(.fileUpload, to: &categories)
        signals.append("press_enter_in_file_upload_form")
      }

      if tag == "input" {
        if !isStrictSearch {
          appendUnique(.send, to: &categories)
          signals.append("press_enter_in_non_search_input")
        }
        if let rawAction = element.formAction, !rawAction.isEmpty {
          if let actionURL = resolveElementURL(rawAction, currentOrigin: currentOrigin) {
            let navCheck = assessNavigation(
              from: currentOrigin,
              to: actionURL,
              session: session,
              blockedLoopbackPorts: blockedLoopbackPorts
            )
            if navCheck.isSensitive {
              for cat in navCheck.categories {
                appendUnique(cat, to: &categories)
              }
              signals.append(contentsOf: navCheck.matchedSignals)
              requiresHardRefusal = requiresHardRefusal || navCheck.requiresHardRefusal
              redactionKind = redactionKind ?? navCheck.redactionKind
            }
            let isCrossOriginAction: Bool
            if let currentOrigin, !currentOrigin.isEmpty,
              let actionOrigin = originString(for: actionURL)
            {
              isCrossOriginAction = currentOrigin.lowercased() != actionOrigin.lowercased()
            } else {
              isCrossOriginAction = true
            }
            if isCrossOriginAction {
              appendUnique(.crossOriginNav, to: &categories)
              signals.append("cross_origin_form_action")
            }
          } else if case .block = AgentURLPolicy.validateOpenURL(
            rawAction, blockedLoopbackPorts: blockedLoopbackPorts)
          {
            appendUnique(.crossOriginNav, to: &categories)
            signals.append("blocked_open_url")
            requiresHardRefusal = true
          }
        }
      }

      if !isTextEntryControl(element) {
        let clickCheck = assessClick(
          element,
          currentOrigin: currentOrigin,
          session: session,
          blockedLoopbackPorts: blockedLoopbackPorts
        )
        for cat in clickCheck.categories {
          appendUnique(cat, to: &categories)
        }
        signals.append(contentsOf: clickCheck.matchedSignals)
        requiresHardRefusal = requiresHardRefusal || clickCheck.requiresHardRefusal
        redactionKind = redactionKind ?? clickCheck.redactionKind
      }
    }

    return SensitiveActionAssessment(
      isSensitive: !categories.isEmpty,
      categories: categories,
      matchedSignals: signals,
      requiresHardRefusal: requiresHardRefusal,
      redactionKind: redactionKind
    )
  }

  /// Any key other than Enter and Space. Outside a text field a page can delete, archive or send
  /// with a single key, so only the keys that move around are harmless there. Without a known
  /// element an arrow key counts as scrolling, which is true only as long as the caller names the
  /// element that has the focus.
  private static func assessPlainKey(
    _ tokens: [String], modifiers: Set<String>, element: AgentElementDescriptor?,
    isReadBeyondSite: Bool
  ) -> SensitiveActionAssessment {
    let key = tokens.joined()
    let isPlain = modifiers.isSubset(of: shiftModifierTokens)
    if navigationOnlyKeys.contains(key) && isPlain { return .benign }
    if movementKeys.contains(key) && isPlain && !(element.map(changesWithArrowKeys) ?? false) {
      return .benign
    }
    guard let element, isTextEntryControl(element) else {
      return question(.pageShortcut, "page_shortcut_key")
    }
    if element.isMissingAFact { return question(.unlabeledControl, "missing_fact") }
    guard modifiers.isDisjoint(with: controlModifierTokens) else {
      return question(.pageShortcut, "page_shortcut_key")
    }
    if editingKeys.contains(key) { return .benign }
    guard tokens.count == 1 && key.count == 1 else {
      return question(.pageShortcut, "page_shortcut_key")
    }
    // Text can also be typed key by key.
    return isReadBeyondSite ? question(.crossOriginNav, "text_for_another_site") : .benign
  }

  private static func changesWithArrowKeys(_ element: AgentElementDescriptor) -> Bool {
    let inputType = element.inputType?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
    return element.normalizedTag == "select"
      || (element.normalizedTag == "input" && ["radio", "range", "number"].contains(inputType))
      || [
        "slider", "spinbutton", "radio", "radiogroup", "menuitemradio", "listbox", "option",
        "combobox",
      ]
      .contains(element.normalizedRole ?? "")
  }

  static func question(
    _ category: SensitiveActionCategory, _ signal: String
  ) -> SensitiveActionAssessment {
    SensitiveActionAssessment(
      isSensitive: true, categories: [category], matchedSignals: [signal],
      requiresHardRefusal: false, redactionKind: nil)
  }

  public static func assessUpload(_ element: AgentElementDescriptor) -> SensitiveActionAssessment {
    var categories: [SensitiveActionCategory] = [.fileUpload]
    var signals: [String] = ["upload_action"]
    var requiresHardRefusal = false

    if isFileInput(element) {
      signals.append("input_type_file")
    }
    if element.isCrossOriginSensitiveFrame == true {
      appendUnique(.crossOriginNav, to: &categories)
      signals.append("cross_origin_sensitive_frame")
      requiresHardRefusal = true
    }

    return SensitiveActionAssessment(
      isSensitive: true,
      categories: categories,
      matchedSignals: signals,
      requiresHardRefusal: requiresHardRefusal,
      redactionKind: nil
    )
  }

  /// `isShownByPage` is `true` only for an address that the page itself contains and that is still
  /// the same. The agent can choose among such addresses. It can write into one only if the page
  /// repeats something the agent sent to the same site before, such as the words of a search.
  public static func assessNavigation(
    from currentOrigin: String?,
    to targetURL: URL,
    session: AgentSessionKnowledge = .unknown,
    isShownByPage: Bool = false,
    blockedLoopbackPorts: Set<Int> = []
  ) -> SensitiveActionAssessment {
    var categories: [SensitiveActionCategory] = []
    var signals: [String] = []
    var requiresHardRefusal = false
    var redactionKind: String?

    if case .block = AgentURLPolicy.validateOpenURL(
      targetURL.absoluteString, blockedLoopbackPorts: blockedLoopbackPorts)
    {
      appendUnique(.crossOriginNav, to: &categories)
      signals.append("blocked_open_url")
      requiresHardRefusal = true
    }

    // Look at the raw address, at every decoded form of it, and at `+` read as a space, so that no
    // encoding hides a card number or a token.
    var payloadCandidates = AgentURLPolicy.percentDecodePasses(targetURL.absoluteString).passes
    let withPlusAsSpace = payloadCandidates.compactMap { candidate -> String? in
      guard candidate.contains("+") else { return nil }
      return candidate.replacingOccurrences(of: "+", with: " ")
    }
    payloadCandidates.append(contentsOf: withPlusAsSpace)

    for candidate in payloadCandidates {
      let payloadCheck = assessPayload(candidate)
      if payloadCheck.isSensitive {
        for cat in payloadCheck.categories {
          appendUnique(cat, to: &categories)
        }
        for signal in payloadCheck.matchedSignals where !signals.contains(signal) {
          signals.append(signal)
        }
        requiresHardRefusal = requiresHardRefusal || payloadCheck.requiresHardRefusal
        redactionKind = redactionKind ?? payloadCheck.redactionKind
      }
    }

    let targetOrigin = originString(for: targetURL)
    let isCrossOrigin: Bool
    if let currentOrigin, !currentOrigin.isEmpty, let targetOrigin {
      isCrossOrigin = currentOrigin.lowercased() != targetOrigin.lowercased()
    } else {
      isCrossOrigin = true
    }

    if isCrossOrigin && AgentURLPolicy.networkScope(for: targetURL) == .loopback {
      appendUnique(.crossOriginNav, to: &categories)
      signals.append("loopback_target")
    }
    if AgentURLPolicy.networkScope(for: targetURL) == .privateLAN {
      appendUnique(.crossOriginNav, to: &categories)
      signals.append("private_lan_ssrf")
    }

    if AgentURLPolicy.isURLWithEffect(targetURL) {
      appendUnique(.privilegedSideEffect, to: &categories)
      signals.append("address_with_an_effect")
    }

    if AgentURLPolicy.isAuthOrAccountFlowURL(targetURL) {
      appendUnique(.crossOriginNav, to: &categories)
      appendUnique(.credentialOrPayment, to: &categories)
      signals.append("auth_or_account_flow_url")
    } else if AgentURLPolicy.isOpenRedirectURL(targetURL) {
      appendUnique(.crossOriginNav, to: &categories)
      signals.append("open_redirect_url")
    } else if AgentURLPolicy.isSensitiveOrigin(targetURL) {
      // Allow benign same-origin navigations inside webmail (e.g. inbox/thread clicks), while
      // continuing to prompt on cross-origin entries, initial opens (currentOrigin == nil), and
      // non-webmail sensitive origins (Stripe, PayPal, SSO, cloud consoles).
      let isSameOriginWebmailNav =
        !isCrossOrigin
        && currentOrigin != nil
        && !(currentOrigin?.isEmpty ?? true)
        && AgentURLPolicy.isWebmailOrigin(targetURL)
      if !isSameOriginWebmailNav {
        appendUnique(.crossOriginNav, to: &categories)
        appendUnique(.credentialOrPayment, to: &categories)
        signals.append(
          isCrossOrigin ? "cross_origin_to_sensitive_origin" : "sensitive_origin_target")
      }
    } else if isCrossOrigin, let currentOrigin, let originURL = URL(string: currentOrigin),
      AgentURLPolicy.isSensitiveOrigin(originURL)
    {
      appendUnique(.crossOriginNav, to: &categories)
      signals.append("cross_origin_from_sensitive_origin")
    }

    // Something the agent has read could leave in an address it made up.
    let isFreeLink = isShownByPage && (!isCrossOrigin || !session.hasReadPrivateSites)
    if !isFreeLink && session.hasReadBeyond(targetOrigin)
      && AgentURLPolicy.hasCrossOriginExfilPayload(targetURL)
    {
      appendUnique(.crossOriginNav, to: &categories)
      signals.append("cross_origin_exfil_payload")
    }
    let knownSites = session.allowedSites.union(session.readSites ?? [])
    let isKnownSite = targetOrigin.map { !isCrossOrigin || knownSites.contains($0) } ?? false
    if !isFreeLink && session.hasReadAnything && !isKnownSite {
      appendUnique(.crossOriginNav, to: &categories)
      signals.append("tainted_session_cross_origin_nav")
    }

    return SensitiveActionAssessment(
      isSensitive: !categories.isEmpty,
      categories: categories,
      matchedSignals: signals,
      requiresHardRefusal: requiresHardRefusal,
      redactionKind: redactionKind
    )
  }

  // MARK: - Internal Detectors

  /// A mail or phone link, or a file the page made itself. The user can allow these.
  private static func hrefLeavesTheWeb(_ href: String) -> Bool {
    let address = href.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return ["mailto:", "tel:", "blob:"].contains { address.hasPrefix($0) }
  }

  static func isFileInput(_ element: AgentElementDescriptor) -> Bool {
    element.tagName.lowercased() == "input"
      && element.inputType?.trimmingCharacters(in: .whitespaces).lowercased() == "file"
  }

  private static func isFormSubmitTrigger(_ element: AgentElementDescriptor) -> Bool {
    let tag = element.tagName.trimmingCharacters(in: .whitespaces).lowercased()
    let inputType = element.inputType?.trimmingCharacters(in: .whitespaces).lowercased()
    let role = element.role?.trimmingCharacters(in: .whitespaces).lowercased()
    if tag == "button" && inputType != "reset" {
      return true
    }
    if tag == "input" && (inputType == "submit" || inputType == "image" || inputType == "button") {
      return true
    }
    if role == "button" { return true }
    return false
  }

  static func isInsideForm(_ element: AgentElementDescriptor) -> Bool {
    if element.owningFormVerified != false {
      return true
    }
    let hasFormAction =
      !(element.formAction?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    let hasFormMethod =
      !(element.formMethod?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    let hasFormRole =
      !(element.formRole?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    return hasFormAction
      || hasFormMethod
      || hasFormRole
      || element.hasNonSearchInputsInForm == true
      || element.hasHiddenInputsInForm == true
      || element.hasCredentialFieldInForm == true
      || element.hasFileInputInForm == true
      || element.hasAnyControlFormActionOrMethodOverride == true
      || element.formTextFieldCount != nil
      || element.isSameOriginSearchForm == true
  }

  /// The tag comes first: a button stays a button, whatever the page says about it. Elsewhere a
  /// text role is only a word. What counts is that one can type into the element.
  static func isTextEntryControl(_ element: AgentElementDescriptor) -> Bool {
    let inputType = element.inputType?.trimmingCharacters(in: .whitespaces).lowercased() ?? "text"
    guard !rolesWithoutText.contains(element.normalizedRole ?? "") else { return false }
    switch element.normalizedTag {
    case "textarea":
      return true
    case "input":
      return !nonTextInputTypes.contains(inputType)
    case "button", "a", "area", "summary", "select":
      return false
    default:
      return element.isContentEditable == true
    }
  }

  /// `true` if the facts say that the element takes neither text nor a file. Part of filling is a
  /// click, so a button must never be filled.
  private static func isKnownToTakeNoInput(_ element: AgentElementDescriptor) -> Bool {
    if isTextEntryControl(element) || isFileInput(element) { return false }
    let isKnownTag = interactiveTags.contains(element.normalizedTag)
    return isKnownTag || (!element.normalizedTag.isEmpty && element.isContentEditable != nil)
      || rolesWithoutText.contains(element.normalizedRole ?? "")
  }

  private static func isCheckoutContext(_ element: AgentElementDescriptor) -> Bool {
    if element.hasCredentialFieldInForm == true || element.isCrossOriginSensitiveFrame == true {
      return true
    }
    let hints = [element.formRole, element.formAction, element.href, element.id, element.name]
      .compactMap { $0 }
      .map(normalizeIdentifierForMatching)
      .joined(separator: " ")
    return matches(checkoutFormHintRegex, in: hints)
  }

  private static func isMutatingFormMethod(_ method: String?) -> Bool {
    guard let method = method?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
      !method.isEmpty
    else {
      return false
    }
    return method == "POST" || method == "PUT" || method == "DELETE" || method == "PATCH"
  }

  /// Strict benign search-form allowlist: permits `Enter` or generic `"Submit"` without an `.ask`
  /// prompt ONLY when the browser explicitly confirmed every exemption-gating fact:
  /// `owningFormVerified == true`, `formMethod == "get"`, `formAction` verified same-origin with
  /// `currentOrigin`, `isSameOriginSearchForm == true`, `hasHiddenInputsInForm` known (hidden
  /// fields are common in search forms and cannot do harm in a GET request to the same site),
  /// `hasAnyControlFormActionOrMethodOverride == false`, `formTextFieldCount == 1`,
  /// `hasCredentialFieldInForm == false`, `hasMultilineComposer == false`,
  /// `isDestructiveStyled == false`, no non-search/file/alertdialog/cross-origin-frame/link/href
  /// signals, and no mutating keywords across label/name/id/action.
  /// Any `nil` on any exemption-gating field returns `false` (unknown -> ask).
  public static func isStrictBenignSearchContext(
    _ element: AgentElementDescriptor,
    currentOrigin: String? = nil,
    blockedLoopbackPorts: Set<Int> = []
  ) -> Bool {
    let tag = element.tagName.trimmingCharacters(in: .whitespaces).lowercased()
    let role = element.role?.trimmingCharacters(in: .whitespaces).lowercased()
    if tag == "a" || role == "link" || element.href != nil {
      return false
    }
    guard
      element.owningFormVerified == true,
      element.isSameOriginSearchForm == true,
      element.hasCredentialFieldInForm == false,
      element.hasMultilineComposer == false,
      element.hasHiddenInputsInForm != nil,
      element.hasAnyControlFormActionOrMethodOverride == false,
      element.formTextFieldCount == 1,
      let normalizedMethod = element.formMethod?.trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased(),
      normalizedMethod == "get"
    else {
      return false
    }
    guard !element.isMissingAFact, element.hasNonSearchInputsInForm == false,
      element.hasFileInputInForm == false, element.isInAlertDialog == false,
      element.isDestructiveStyled == false, element.isCrossOriginSensitiveFrame == false
    else { return false }
    if !detectCredentialOrPaymentField(element).signals.isEmpty || isFileInput(element) {
      return false
    }

    guard
      let rawAction = element.formAction?.trimmingCharacters(in: .whitespacesAndNewlines),
      !rawAction.isEmpty,
      let actionURL = resolveElementURL(rawAction, currentOrigin: currentOrigin)
    else {
      return false
    }
    if case .block = AgentURLPolicy.validateOpenURL(
      actionURL.absoluteString, blockedLoopbackPorts: blockedLoopbackPorts)
    {
      return false
    }
    if AgentURLPolicy.isAuthOrAccountFlowURL(actionURL)
      || AgentURLPolicy.isOpenRedirectURL(actionURL)
      || AgentURLPolicy.isURLWithEffect(actionURL)
    {
      return false
    }
    guard
      let actionOrigin = originString(for: actionURL),
      let trimmedCurrentOrigin = currentOrigin?.trimmingCharacters(in: .whitespacesAndNewlines),
      !trimmedCurrentOrigin.isEmpty,
      let parsedCurrentURL = URL(string: trimmedCurrentOrigin),
      let normalizedCurrentOrigin = originString(for: parsedCurrentURL),
      normalizedCurrentOrigin == actionOrigin
    else {
      return false
    }

    let riskText = [normalizedControlText(element), identifierText(element, with: \.formAction)]
      .filter { !$0.isEmpty }.joined(separator: "\n")
    return !hasEffectWord(in: riskText)
  }

  static func hasEffectWord(in text: String) -> Bool {
    [
      explicitSendCTARegex, purchaseCTARegex, deleteCTARegex, fileUploadLabelRegex,
      mailRuleOrForwardingCTARegex, oauthConsentCTARegex, extensionInstallCTARegex,
    ].contains { matches($0, in: text) }
  }

  static func hasEffectWordInIdentifiers(_ element: AgentElementDescriptor) -> Bool {
    hasEffectWord(in: identifierText(element))
  }

  static func identifierText(
    _ element: AgentElementDescriptor, with extra: KeyPath<AgentElementDescriptor, String?>? = nil
  ) -> String {
    [element.name, element.id, extra.flatMap { element[keyPath: $0] }].compactMap { $0 }
      .map(normalizeIdentifierForMatching).filter { !$0.isEmpty }.joined(separator: "\n")
  }

  private static func isSpaceScalar(_ scalar: Unicode.Scalar) -> Bool {
    scalar == " " || scalar == "\u{E00D}" || scalar.properties.generalCategory == .spaceSeparator
  }

  private static func normalizeKeyChordInput(_ raw: String) -> String {
    func filterScalars(_ input: String) -> String {
      var view = String.UnicodeScalarView()
      view.reserveCapacity(input.unicodeScalars.count)
      for scalar in input.unicodeScalars {
        let v = scalar.value
        // Preserve raw Enter / Return / WebDriver Return+Enter+Space scalars before NFKC/trimming.
        if v == 0x0D || v == 0x0A || v == 0xE006 || v == 0xE007 || v == 0xE00D {
          view.append(scalar)
          continue
        }
        // Strip non-whitespace C0 controls (0x0000...0x001F except whitespace), DEL, zero-width,
        // BiDi, variation selectors, default-ignorable code points, and format characters.
        if (v <= 0x1F && !scalar.properties.isWhitespace)
          || v == 0x7F
          || AgentStringSanitizer.isZeroWidthOrInvisible(v)
          || AgentStringSanitizer.isBiDiControl(v)
          || AgentStringSanitizer.isAlwaysStrippedInvisible(v)
          || AgentStringSanitizer.isVariationSelector(v)
          || scalar.properties.isDefaultIgnorableCodePoint
          || scalar.properties.generalCategory == .format
        {
          continue
        }
        view.append(scalar)
      }
      return String(view)
    }

    let stripped = filterScalars(raw)
    let nfkc = stripped.precomposedStringWithCompatibilityMapping
    return filterScalars(nfkc)
  }

  private static func parseKeyChord(
    key: String,
    modifiers: Set<String>
  ) -> (
    baseKey: String,
    modifiers: Set<String>,
    chordTokens: [String],
    nonModifierTokens: [String],
    isRawSpace: Bool,
    isRawEnter: Bool
  ) {
    var cleanedKey = normalizeKeyChordInput(key)
    let isRawEnter = cleanedKey.unicodeScalars.contains { scalar in
      scalar == "\r" || scalar == "\n" || scalar == "\u{E006}" || scalar == "\u{E007}"
    }

    let isOnlySpace = !cleanedKey.isEmpty && cleanedKey.unicodeScalars.allSatisfy(isSpaceScalar)
    let containsWebDriverSpace = cleanedKey.unicodeScalars.contains { $0 == "\u{E00D}" }
    let trailingSpaceCount = cleanedKey.reversed().prefix(while: { ch in
      ch.unicodeScalars.allSatisfy(isSpaceScalar)
    }).count
    let hasTrailingDelimiterSpace: Bool
    if trailingSpaceCount > 0 {
      let beforeTrailingSpaces = cleanedKey.dropLast(trailingSpaceCount)
      if let lastChar = beforeTrailingSpaces.last,
        lastChar == "+" || lastChar == "-" || lastChar == "_" || lastChar == ","
      {
        hasTrailingDelimiterSpace = true
      } else {
        hasTrailingDelimiterSpace = false
      }
    } else {
      hasTrailingDelimiterSpace = false
    }
    let isRawSpace = isOnlySpace || containsWebDriverSpace || hasTrailingDelimiterSpace

    if isRawEnter || containsWebDriverSpace {
      var expanded = ""
      expanded.reserveCapacity(cleanedKey.count + 16)
      for scalar in cleanedKey.unicodeScalars {
        if scalar == "\r" || scalar == "\n" || scalar == "\u{E006}" || scalar == "\u{E007}" {
          expanded.append(" enter ")
        } else if scalar == "\u{E00D}" {
          expanded.append(" space ")
        } else {
          expanded.unicodeScalars.append(scalar)
        }
      }
      cleanedKey = expanded
    }
    let normalizedKey = cleanedKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

    var combinedModifiers = Set<String>()
    for modifier in modifiers {
      let normalizedMod = normalizeKeyChordInput(modifier)
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
      guard !normalizedMod.isEmpty else { continue }
      let modTokens = normalizedMod.split { ch in
        ch == "+" || ch == "-" || ch == "_" || ch == "," || ch.isWhitespace
      }.map(String.init).filter { !$0.isEmpty }
      if modTokens.isEmpty {
        combinedModifiers.insert(normalizedMod)
      } else {
        for token in modTokens {
          combinedModifiers.insert(token)
        }
      }
    }

    let chordTokens: [String]
    let hasChordDelimiter =
      normalizedKey != "+" && normalizedKey != "-" && normalizedKey != "_" && normalizedKey != ","
      && normalizedKey.contains { ch in
        ch == "+" || ch == "-" || ch == "_" || ch == "," || ch.isWhitespace
      }
    if hasChordDelimiter {
      var parts = normalizedKey.split { ch in
        ch == "+" || ch == "-" || ch == "_" || ch == "," || ch.isWhitespace
      }.map(String.init).filter { !$0.isEmpty }
      if isRawSpace && !parts.contains("space") && !parts.contains("spacebar") {
        parts.append("space")
      }
      chordTokens = parts
      for part in parts where recognizedChordModifiers.contains(part) {
        combinedModifiers.insert(part)
      }
      let nonModifiers = parts.filter { !recognizedChordModifiers.contains($0) }
      let base = nonModifiers.last ?? parts.last ?? normalizedKey
      return (base, combinedModifiers, chordTokens, nonModifiers, isRawSpace, isRawEnter)
    } else if isRawSpace {
      let base = "space"
      return (base, combinedModifiers, [base], [base], isRawSpace, isRawEnter)
    } else {
      chordTokens = normalizedKey.isEmpty ? [] : [normalizedKey]
      let nonModifiers = chordTokens.filter { !recognizedChordModifiers.contains($0) }
      return (normalizedKey, combinedModifiers, chordTokens, nonModifiers, isRawSpace, isRawEnter)
    }
  }

  private static func isUnlabeledInteractiveControl(_ element: AgentElementDescriptor) -> Bool {
    let tag = element.tagName.trimmingCharacters(in: .whitespaces).lowercased()
    let role = element.role?.trimmingCharacters(in: .whitespaces).lowercased()
    let inputType = element.inputType?.trimmingCharacters(in: .whitespaces).lowercased()

    if tag == "input" && inputType == "hidden" {
      return false
    }

    let isInteractive =
      interactiveTags.contains(tag)
      || (role.map(interactiveRoles.contains) ?? false)
      || element.tabIndex != nil
      || element.isContentEditable == true
    guard isInteractive else { return false }

    let hasAccessibleName = hasAlphanumericContent(
      normalizeForMatching(element.accessibleName ?? ""))
    let hasLabel = hasAlphanumericContent(normalizeForMatching(element.label ?? ""))
    let isSign = isClosingSign(element.accessibleName) || isClosingSign(element.label)
    return !hasAccessibleName && !hasLabel && !isSign
  }

  private static func hasAlphanumericContent(_ text: String) -> Bool {
    text.unicodeScalars.contains { scalar in
      scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }
  }

  private static func normalizedPrimaryLabel(_ element: AgentElementDescriptor) -> String {
    if let accName = element.accessibleName {
      let normalized = normalizeForMatching(accName)
      if !normalized.isEmpty { return normalized }
    }
    if let label = element.label {
      let normalized = normalizeForMatching(label)
      if !normalized.isEmpty { return normalized }
    }
    return ""
  }

  static func normalizedControlText(_ element: AgentElementDescriptor) -> String {
    var parts: [String] = []
    for text in [element.accessibleName, element.label, element.placeholder].compactMap({ $0 }) {
      let part = normalizeForMatching(text)
      if !part.isEmpty && !parts.contains(part) { parts.append(part) }
    }
    return parts.joined(separator: "\n")
  }

  private static func resolveElementURL(_ rawURLString: String, currentOrigin: String?) -> URL? {
    let trimmed = rawURLString.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if trimmed.hasPrefix("//") {
      let scheme =
        currentOrigin.flatMap { URL(string: $0)?.scheme?.lowercased() } ?? "https"
      return URL(string: "\(scheme):\(trimmed)")
    }
    if let direct = URL(string: trimmed), direct.scheme != nil {
      return direct
    }
    if let currentOrigin, let base = URL(string: currentOrigin) {
      return URL(string: trimmed, relativeTo: base)?.absoluteURL
    }
    return nil
  }

  static func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
    guard !text.isEmpty else { return false }
    let range = NSRange(text.startIndex..., in: text)
    if regex.firstMatch(in: text, options: [], range: range) != nil {
      return true
    }
    let collapsed = collapseSingleCharWhitespaceRuns(text)
    if collapsed != text {
      let collapsedRange = NSRange(collapsed.startIndex..., in: collapsed)
      return regex.firstMatch(in: collapsed, options: [], range: collapsedRange) != nil
    }
    return false
  }

  private static func collapseSingleCharWhitespaceRuns(_ text: String) -> String {
    let tokens = text.split(whereSeparator: { $0.isWhitespace })
    guard tokens.count >= 2 else { return text }
    var result: [String] = []
    result.reserveCapacity(tokens.count)
    var index = 0
    var didCollapse = false
    while index < tokens.count {
      if tokens[index].count == 1 && tokens[index].allSatisfy({ $0.isLetter || $0.isNumber }) {
        var end = index + 1
        while end < tokens.count && tokens[end].count == 1
          && tokens[end].allSatisfy({ $0.isLetter || $0.isNumber })
        {
          end += 1
        }
        if end - index >= 2 {
          result.append(tokens[index..<end].joined())
          didCollapse = true
        } else {
          result.append(String(tokens[index]))
        }
        index = end
      } else {
        result.append(String(tokens[index]))
        index += 1
      }
    }
    return didCollapse ? result.joined(separator: " ") : text
  }

  private static func originString(for url: URL) -> String? {
    guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty
    else {
      return nil
    }
    if let port = url.port {
      return "\(scheme)://\(host):\(port)"
    }
    return "\(scheme)://\(host)"
  }

  static func appendUnique(
    _ category: SensitiveActionCategory,
    to categories: inout [SensitiveActionCategory]
  ) {
    if !categories.contains(category) {
      categories.append(category)
    }
  }
}
