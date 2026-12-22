// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Secrets: which fields an agent may neither read nor fill in, and which values it may not see.
extension AgentSensitiveActionClassifier {
  // MARK: - Words for secret fields

  /// Hebrew letters that join the front of a word, as in "the", "to" and "in".
  private static let hebrewPrefix = "[ובלמכש]{0,2}ה?"

  private static let passwordLabelRegex = compile(
    wordLeft
      + #"(?:passwords?|password\d+|passwd|pwd|user\s*pass|passphrase|passcodes?"#
      + #"|(?:secret|seed|recovery|backup|mnemonic|wallet)\s*(?:phrase|words?)|bip[\s-]*39|unlock\s*pattern"#
      // Keys, tokens and secrets of accounts and programs.
      + #"|(?:access|account|api|app|backup|client|decryption|encryption|license|master|private|recovery|secret|security|signing|ssh)\s*keys?"#
      + #"|(?:access|api|app|auth(?:entication|orization)?|bearer|id|login|personal|refresh|secret|security|session)\s*tokens?"#
      + #"|(?:api|app|application|client|consumer|jwt|oauth|shared|signing|webhook)\s*secrets?|secret\s*(?:answer|code|question|value)"#
      + #"|(?:access|entry|door|gate|alarm|lock)\s*codes?|security\s*answers?|(?:mother'?s\s+maiden|memorable)\s+(?:name|word|date|place)"#
      + "|" + hebrewPrefix + "סיסמ(?:ה|א|ת|אות)|" + hebrewPrefix
      + #"(?:קוד(?:י|ים)?\s*ה?(?:סודי|סודיים|גישה|כניסה)|מפתח(?:ות)?\s*ה?(?:פרטי|api|גישה|הצפנה|שחזור|אבטחה|סודי)|אסימון\s*ה?(?:גישה|אבטחה)|ביטוי\s*ה?שחזור|מיל(?:ות|ים)\s*ה?(?:שחזור|סודיות)|תשובת\s*ה?אבטחה|שם\s*ה?נעורים)"#
      + ")" + wordRight
  )

  /// In an identifier these words are short enough to stand alone, as in `txtSecret`.
  private static let secretIdentifierRegex = compile(
    wordLeft + #"(?:secret|pass|passw|psw|pword|cvn)$"#, options: .anchorsMatchLines
  )

  /// "PIN" is also a word for a needle, a place on a map and a favorite, so only a label that says
  /// nothing else counts.
  private static let pinLabelRegex = compile(
    #"^(?:(?:enter|your|the|new|confirm|current|old|repeat|account|app|atm|bank|card|login|mobile|phone|secret|security|sim|sms|transaction|user|\d[\s-]*digit)\s+){0,4}pin(?:\s*(?:code|number))?(?:\s*\(?\d(?:\s*-\s*\d)?[\s-]*(?:digits?|numbers?)\)?)?[\s:*]*$|"#
      + wordLeft + #"(?:pin\s*(?:code|number)|personal\s+identification\s+(?:number|code))"#
      + wordRight,
    options: .anchorsMatchLines
  )

  private static let otpLabelRegex = compile(
    wordLeft
      + #"(?:one[\s-]*time(?:\s*codes?|\s*pass(?:word|code))?|otp|2fa|mfa|totp"#
      + #"|(?:auth(?:entication|enticator|orization)?|backup|log[\s-]*in|recovery|reset|security|sign[\s-]*in|sms|two[\s-]*(?:factor|step)|2[\s-]*(?:factor|step)|unlock|verification)\s*codes?"#
      + #"|(?:\d|four|five|six|seven|eight)[\s-]*digit\s+code"#
      + #"|codes?\s+(?:that\s+)?(?:(?:we|you|was|just|has|have|been)\s+){0,3}(?:sent|texted|emailed|received|got)"#
      + #"|codes?\s+(?:from|in|on)\s+(?:(?:your|the|an?|our)\s+)?(?:app|authenticator|device|email|e-mail|mail|message|phone|sms|text)|"#
      + hebrewPrefix
      + #"קוד(?:י|ים)?[\s-]*(?:ה[\s-]?)?(?:אימות|גיבוי|שחזור|זיהוי|חד[\s-]*פעמי(?:ים)?|אבטחה|סמס|sms|ש(?:נשלח|שלחנו|קיבלת|קיבלתם)|מה(?:אפליקציה|הודעה|מייל|טלפון)|בן\s+\d+\s+ספרות)|"#
      + hebrewPrefix + #"אימות\s*דו[\s-]*שלבי)"#
      + wordRight
  )

  private static let paymentCardLabelRegex = compile(
    wordLeft
      + #"(?:credit\s*card|debit\s*card|(?:card|cc)\s*(?:number|num|no|nr)|card\s*holder|cv[vcn]\s*2?|csc|(?:card|cc)\s*(?:security|verification)\s*(?:code|digits|number|value)|(?:\d|three|four)\s*digits?\s+(?:on|at|from)\s+(?:the\s+)?(?:back|front)|(?:card|cc)\s*expir(?:y|ation)(?:\s*date)?|iban|routing\s*number|bank\s*account|sort\s*code|"#
      + hebrewPrefix
      + #"כרטיס\s*ה?אשראי|(?:מספר|מס['׳.]?)\s*ה?כרטיס|בעל\s*ה?כרטיס|תוקף\s*ה?כרטיס|ספרות\s+(?:\p{L}+\s+)?ב?גב\s+ה?כרטיס|חשבון\s*ה?בנק|מספר\s*ה?חשבון)"#
      + wordRight + #"|"# + wordLeft + #"(?:card|cc)\s*#|(?<![\p{L}\p{N}/.-])mm\s*[/-]\s*(?:yy)?yy"#
      + wordRight
  )

  private static let expiryLabelRegex = compile(
    #"^(?:exp(?:ir(?:y|ation|es))?\.?(?:\s*(?:date|month|year))?|תוקף)[\s:*]*$"#,
    options: .anchorsMatchLines
  )

  private static let nationalIDLabelRegex = compile(
    wordLeft
      + #"(?:ssn|nino|(?:social|national)\s*(?:security|insurance)(?:\s*(?:number|no|nr))?|tax\s*id|(?:national|personal)\s*id(?:entity)?(?:\s*(?:number|no|nr|card))?|(?:identity|id)\s*card\s*(?:number|no|nr)|passport\s*(?:number|num|no|nr|id)|passport\s*#|driver'?s?\s*licen[cs]e|"#
      + hebrewPrefix
      + #"תעודת\s*ה?זהות|(?:מספר|מס['׳.]?)\s*ה?(?:זהות|דרכון)|מספר\s*ביטוח\s*לאומי|ת\s?["״'׳.]{1,2}\s?ז)"#
      + wordRight
  )

  /// Short for a tax number, but also ordinary words in other languages.
  private static let taxNumberLabelRegex = compile(
    #"^(?:(?:enter|your)\s+){0,2}(?:tin|ein)(?:\s+number)?[\s:*]*$"#, options: .anchorsMatchLines
  )

  /// Words that ask for something of the user, which a search for a topic does not do.
  private static let wordsAskingForInputRegex = compile(
    wordLeft
      + #"(?:by|enter|my|our|provide|type|using|with|your|באמצעות|הזן|הזינו|הקלד|הקלידו|לפי|שלי|שלך|שלכם|עם)"#
      + wordRight
  )

  private static let searchWordRegex = compile(
    wordLeft + #"(?:search|find|חיפוש|חפש|חפשו|לחפש)"# + wordRight
  )

  // MARK: - Secret values

  private static let secretSKRegex = compile(
    #"(?<![A-Za-z0-9_-])sk(?:-(?:proj-|live-|test-)?[A-Za-z0-9_-]{16,}|_(?:live|test)_[A-Za-z0-9]{16,})"#
  )
  private static let secretGitHubRegex = compile(
    #"(?<![A-Za-z0-9_-])(?:gh[pousr]_[A-Za-z0-9_]{20,}|github_pat_[A-Za-z0-9_]{20,})"#
  )
  private static let secretAWSRegex = compile(
    #"(?<![A-Za-z0-9])(?:AKIA|ASIA)[0-9A-Z]{16}(?![A-Za-z0-9])"#
  )
  private static let secretPEMRegex = compile(
    #"-----BEGIN\s+[A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----"#
  )
  /// Keys of well-known services that start with a fixed text.
  private static let secretServiceTokenRegex = compile(
    #"(?<![A-Za-z0-9_-])(?:(?:xox[abeoprs]|xapp)-[A-Za-z0-9-]{10,}|gl(?:pat|rt|dt|ptt)-[A-Za-z0-9_-]{20,}|AIza[A-Za-z0-9_-]{35}"#
      + #"|[rp]k_(?:live|test)_[A-Za-z0-9]{16,}|whsec_[A-Za-z0-9+/]{20,}|(?:npm|hf|sbp|ntn)_[A-Za-z0-9]{24,}"#
      + #"|ya29\.[A-Za-z0-9_.-]{20,}|1//0[A-Za-z0-9_-]{30,}|do[opr]_v1_[A-Za-z0-9]{40,}|pypi-[A-Za-z0-9_-]{30,}"#
      + #"|SG\.[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{16,}|shp(?:at|ca|pa|ss)_[A-Fa-f0-9]{32}|dckr_pat_[A-Za-z0-9_-]{20,}"#
      + #"|hv[sb]\.[A-Za-z0-9_-]{24,}|lin_api_[A-Za-z0-9]{32,}|fig[dpur]_[A-Za-z0-9_-]{30,}|AGE-SECRET-KEY-1[A-Z0-9]{40,}"#
      + #"|\d{8,10}:AA[A-Za-z0-9_-]{32,})"#
  )
  private static let secretJWTRegex = compile(
    #"(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]{6,}\.eyJ[A-Za-z0-9_-]{6,}(?:\.[A-Za-z0-9_-]*)?"#
  )
  /// Digits with a few separators in between, however a card number is written.
  private static let digitRunRegex = compile(#"\d+(?:[\s\p{Pd}\p{Pc}./]{1,8}\d+)*"#)

  /// The same sign between all four groups, as in a table or a list. Loose signs between other
  /// numbers are too common to look at.
  private static let cardInATableRegex = compile(
    #"(?<!\d)(\d{4})(\s*[|,;:•·∙*+]\s*)(\d{4})\2(\d{4})\2(\d{4})(?!\d)"#)

  private static func normalizePayloadForMatching(_ value: String) -> String {
    let nfkc = value.precomposedStringWithCompatibilityMapping
    var scalars = String.UnicodeScalarView()
    scalars.reserveCapacity(nfkc.unicodeScalars.count)
    for scalar in nfkc.unicodeScalars {
      if scalar.properties.isDefaultIgnorableCodePoint
        || scalar.properties.generalCategory == .format
      {
        continue
      }
      scalars.append(scalar)
    }
    return String(scalars)
  }

  public static func isValidLuhnPAN(_ candidate: String) -> Bool {
    isValidLuhn(decimalDigits(in: candidate))
  }

  /// All decimal digits, also the ones of other scripts.
  private static func decimalDigits(in text: some StringProtocol) -> [Int] {
    text.unicodeScalars.compactMap { scalar in
      guard scalar.properties.numericType == .decimal else { return nil }
      return scalar.properties.numericValue.map { Int($0) }
    }
  }

  private static func isValidLuhn(_ digits: [Int]) -> Bool {
    guard (13...19).contains(digits.count) else { return false }
    if Set(digits).count <= 1 { return false }

    var sum = 0
    var shouldDouble = false
    for digit in digits.reversed() {
      var value = digit
      if shouldDouble {
        value *= 2
        if value > 9 { value -= 9 }
      }
      sum += value
      shouldDouble.toggle()
    }
    return sum % 10 == 0
  }

  public static func assessPayload(_ value: String) -> SensitiveActionAssessment {
    guard !value.isEmpty else { return .benign }
    let normalized = normalizePayloadForMatching(value)
    guard !normalized.isEmpty else { return .benign }

    var signals: [String] = []
    var redactionKind: String?

    if containsCardNumber(normalized) {
      signals.append("payload_luhn_pan")
      redactionKind = "payment_card"
    }
    if matches(secretSKRegex, in: normalized) {
      signals.append("payload_secret_sk")
      redactionKind = redactionKind ?? "secret_token"
    }
    if matches(secretGitHubRegex, in: normalized) {
      signals.append("payload_secret_github")
      redactionKind = redactionKind ?? "secret_token"
    }
    if matches(secretAWSRegex, in: normalized) {
      signals.append("payload_secret_aws")
      redactionKind = redactionKind ?? "secret_token"
    }
    if matches(secretServiceTokenRegex, in: normalized) {
      signals.append("payload_secret_service_token")
      redactionKind = redactionKind ?? "secret_token"
    }
    if matches(secretPEMRegex, in: normalized) {
      signals.append("payload_private_key")
      redactionKind = redactionKind ?? "private_key"
    }
    if matches(secretJWTRegex, in: normalized) {
      signals.append("payload_secret_jwt")
      redactionKind = redactionKind ?? "jwt_token"
    }

    guard !signals.isEmpty else { return .benign }
    return SensitiveActionAssessment(
      isSensitive: true,
      categories: [.credentialOrPayment],
      matchedSignals: signals,
      requiresHardRefusal: true,
      redactionKind: redactionKind
    )
  }

  // MARK: - Field Redaction Assessment

  /// What an agent may not fill in, it may not read either. A field that was not looked at closely
  /// enough to know is hidden too.
  public static func assessFieldForRedaction(
    _ element: AgentElementDescriptor, value: String? = nil
  ) -> SensitiveActionAssessment {
    let field = detectCredentialOrPaymentField(element)
    let payload = value.map(assessPayload) ?? .benign
    var signals = field.signals + payload.matchedSignals
    if element.isCrossOriginSensitiveFrame == true {
      signals.append("cross_origin_sensitive_frame")
    }
    if element.tagName.isEmpty || element.hasBeenPasswordField == nil
      || element.isCrossOriginSensitiveFrame == nil || element.adjacentSingleCharNumericCount == nil
    {
      signals.append("missing_fact")
    }
    guard !signals.isEmpty else { return .benign }
    return SensitiveActionAssessment(
      isSensitive: true,
      categories: [.credentialOrPayment],
      matchedSignals: signals,
      requiresHardRefusal: true,
      redactionKind: field.redactionKind ?? payload.redactionKind ?? "credential"
    )
  }

  static func detectCredentialOrPaymentField(_ element: AgentElementDescriptor) -> (
    signals: [String], redactionKind: String?
  ) {
    var signals: [String] = []
    var redactionKind: String?

    if element.inputType?.trimmingCharacters(in: .whitespaces).lowercased() == "password" {
      signals.append("input_type_password")
      redactionKind = redactionKind ?? "password"
    }

    if element.hasBeenPasswordField == true {
      signals.append("has_been_password_field")
      redactionKind = redactionKind ?? "password"
    }

    if let securityStyle = element.webkitTextSecurity?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased(),
      !securityStyle.isEmpty, securityStyle != "none"
    {
      signals.append("webkit_text_security")
      redactionKind = redactionKind ?? "password"
    }

    if let autocomplete = element.autocomplete {
      let tokens = autocomplete.lowercased().split(whereSeparator: { $0.isWhitespace })
      for token in tokens {
        if token == "current-password" || token == "new-password" {
          signals.append("autocomplete_password")
          redactionKind = redactionKind ?? "password"
        } else if token == "one-time-code" {
          signals.append("autocomplete_otp")
          redactionKind = redactionKind ?? "otp"
        } else if token.hasPrefix("cc-") {
          signals.append("autocomplete_payment")
          redactionKind = redactionKind ?? "payment_card"
        }
      }
    }

    if (element.adjacentSingleCharNumericCount ?? 0) >= 4 {
      signals.append("split_otp_boxes")
      redactionKind = redactionKind ?? "otp"
    }

    if isProvenSearchField(element) { return (signals, redactionKind) }
    let visible = normalizedControlText(element)
    let identifiers = identifierText(element)
    let all = [visible, identifiers].filter { !$0.isEmpty }.joined(separator: "\n")
    let shortWords = visible.isEmpty ? identifiers : visible
    let checks: [(NSRegularExpression, String, signal: String, kind: String)] = [
      (passwordLabelRegex, all, "label_password", "password"),
      (pinLabelRegex, all, "label_password", "password"),
      (secretIdentifierRegex, identifiers, "label_password", "password"),
      (otpLabelRegex, all, "label_otp", "otp"),
      (paymentCardLabelRegex, all, "label_payment_card", "payment_card"),
      (expiryLabelRegex, shortWords, "label_payment_card", "payment_card"),
      (nationalIDLabelRegex, all, "label_national_id", "national_id"),
      (taxNumberLabelRegex, shortWords, "label_national_id", "national_id"),
    ]
    for check in checks where !signals.contains(check.signal) && matches(check.0, in: check.1) {
      signals.append(check.signal)
      redactionKind = redactionKind ?? check.kind
    }

    return (signals, redactionKind)
  }

  /// A field that says it searches, alone in a form that only reads from the same site. People
  /// search for "credit card offers", so the words in its label say nothing about a secret, unless
  /// the label asks for something of the user, as in "Search by card number".
  private static func isProvenSearchField(_ element: AgentElementDescriptor) -> Bool {
    let inputType = element.inputType?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
    return element.normalizedTag == "input" && ["text", "search", ""].contains(inputType)
      && !element.isMissingAFact
      && element.owningFormVerified == true && element.isSameOriginSearchForm == true
      && element.hasCredentialFieldInForm == false && element.hasNonSearchInputsInForm == false
      && element.hasFileInputInForm == false && element.formTextFieldCount == 1
      && element.formMethod?.trimmingCharacters(in: .whitespaces).lowercased() == "get"
      && matches(searchWordRegex, in: normalizedControlText(element))
      && !matches(wordsAskingForInputRegex, in: normalizedControlText(element))
  }

  private static func containsCardNumber(_ text: String) -> Bool {
    let wholeText = text as NSString
    let wholeRange = NSRange(location: 0, length: wholeText.length)
    let isInATable = cardInATableRegex.matches(in: text, range: wholeRange).contains { match in
      startsCardNumber([decimalDigits(in: wholeText.substring(with: match.range))])
    }
    if isInATable { return true }
    return digitRunRegex.matches(in: text, range: wholeRange)
      .filter { $0.range.length >= 14 }
      .contains { run in
        let groups = wholeText.substring(with: run.range)
          .split { !$0.isNumber }.map { decimalDigits(in: $0) }
        return groups.indices.contains { startsCardNumber(groups[$0...]) }
      }
  }

  /// Looks at whole groups only, so that a card number is found next to a date or a code.
  private static func startsCardNumber(_ groups: ArraySlice<[Int]>) -> Bool {
    var digits: [Int] = []
    for group in groups {
      digits += group
      if digits.count > 19 { return false }
      if hasCardLengthAndPrefix(digits) && isValidLuhn(digits) { return true }
    }
    return false
  }

  private static func hasCardLengthAndPrefix(_ digits: [Int]) -> Bool {
    guard digits.count >= 14 else { return false }
    let four = digits.prefix(4).reduce(0) { $0 * 10 + $1 }
    let two = four / 100
    switch digits.count {
    case 14: return [36, 38, 39].contains(two) || (300...305).contains(four / 10)
    case 15: return two == 34 || two == 37
    case 16:
      return four / 1000 == 4 || (51...55).contains(two) || (2221...2720).contains(four)
        || four == 6011 || (3528...3589).contains(four) || (644...649).contains(four / 10)
        || two == 65 || two == 62
    default: return two == 62
    }
  }
}
