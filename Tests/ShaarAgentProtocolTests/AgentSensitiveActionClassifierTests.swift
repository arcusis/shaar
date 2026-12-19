// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Testing

@Suite("AgentSensitiveActionClassifier")
struct AgentSensitiveActionClassifierTests {
  @Test func credentialPaymentOTPNationalIDFieldsRequireHardRefusalOnFill() {
    let cases: [(AgentElementDescriptor, String)] = [
      (
        AgentElementDescriptor(tagName: "input", inputType: "password", accessibleName: "Code"),
        "password"
      ),
      (
        AgentElementDescriptor(
          tagName: "input",
          inputType: "text",
          hasBeenPasswordField: true,
          accessibleName: "Revealed"
        ),
        "password"
      ),
      (
        AgentElementDescriptor(
          tagName: "input",
          inputType: "text",
          webkitTextSecurity: "disc",
          accessibleName: "Secret"
        ),
        "password"
      ),
      (
        AgentElementDescriptor(
          tagName: "input",
          inputType: "text",
          autocomplete: "current-password",
          accessibleName: "Login"
        ),
        "password"
      ),
      (
        AgentElementDescriptor(
          tagName: "input",
          inputType: "text",
          autocomplete: "new-password",
          accessibleName: "Choose"
        ),
        "password"
      ),
      (
        AgentElementDescriptor(
          tagName: "input",
          inputType: "text",
          autocomplete: "one-time-code",
          accessibleName: "Code"
        ),
        "otp"
      ),
      (
        AgentElementDescriptor(
          tagName: "input",
          inputType: "text",
          autocomplete: "section-billing cc-number",
          accessibleName: "Card"
        ),
        "payment_card"
      ),
      (
        AgentElementDescriptor(
          tagName: "input",
          inputType: "text",
          autocomplete: "webauthn",
          accessibleName: "Passkey"
        ),
        "credential"
      ),
      (
        AgentElementDescriptor(
          tagName: "input",
          inputType: "tel",
          accessibleName: "Digit 1",
          adjacentSingleCharNumericCount: 6
        ),
        "otp"
      ),
      // Acronym and digit-suffixed DOM identifiers.
      (
        AgentElementDescriptor(tagName: "input", inputType: "text", id: "OTPInput"),
        "otp"
      ),
      (
        AgentElementDescriptor(tagName: "input", inputType: "text", name: "CVVInput"),
        "payment_card"
      ),
      (
        AgentElementDescriptor(tagName: "input", inputType: "text", id: "SSNField"),
        "national_id"
      ),
      (
        AgentElementDescriptor(tagName: "input", inputType: "text", name: "password2"),
        "password"
      ),
      (
        AgentElementDescriptor(tagName: "input", inputType: "text", id: "2FACode"),
        "otp"
      ),
      // Hebrew labels with niqqud (cantillation/vowel marks stripped before matching).
      (
        AgentElementDescriptor(tagName: "input", inputType: "text", label: "סִיסְמָה"),
        "password"
      ),
      (
        AgentElementDescriptor(tagName: "input", inputType: "text", label: "קוֹד אִימוּת"),
        "otp"
      ),
      (
        AgentElementDescriptor(tagName: "input", inputType: "text", label: "כַּרְטִיס אַשְׁרַאי"),
        "payment_card"
      ),
      (
        AgentElementDescriptor(tagName: "input", inputType: "text", label: "תְּעוּדַת זֶהוּת"),
        "national_id"
      ),
      (
        AgentElementDescriptor(
          tagName: "input", inputType: "text", label: "Social Security Number"),
        "national_id"
      ),
    ]

    for (descriptor, expectedRedaction) in cases {
      let fillResult = AgentSensitiveActionClassifier.assessFill(descriptor, value: "sample")
      #expect(fillResult.isSensitive)
      #expect(fillResult.categories.contains(.credentialOrPayment))
      #expect(fillResult.requiresHardRefusal == true)
      #expect(fillResult.redactionKind == expectedRedaction)

      let inspectResult = AgentSensitiveActionClassifier.assessFieldForRedaction(descriptor)
      #expect(inspectResult.isSensitive)
      #expect(inspectResult.redactionKind == expectedRedaction)
    }

    let normalField = AgentElementDescriptor(
      tagName: "input",
      inputType: "text",
      webkitTextSecurity: "none",
      accessibleName: "Display name"
    )
    let normalFill = AgentSensitiveActionClassifier.assessFill(normalField, value: "Alex")
    #expect(!normalFill.isSensitive)
    #expect(!normalFill.requiresHardRefusal)
  }

  @Test func payloadDetectionCatchesLuhnPANSeparatorsObfuscatedSecretsAndASIAKeys() {
    let validVisaLike = ["4242", "4242", "4242", "4242"].joined(separator: " ")
    let validNBSPAndTab = ["4242", "4242", "4242", "4242"].joined(separator: "\u{00A0}\t")
    let validZeroWidth = ["4242", "\u{200B}4242", "4242", "4242"].joined(separator: "-")
    let invalidChecksum = ["4242", "4242", "4242", "4243"].joined()
    let allZeros = String(repeating: "0", count: 16)

    #expect(AgentSensitiveActionClassifier.isValidLuhnPAN(validVisaLike))
    #expect(AgentSensitiveActionClassifier.isValidLuhnPAN(validNBSPAndTab))
    #expect(!AgentSensitiveActionClassifier.isValidLuhnPAN(invalidChecksum))
    #expect(!AgentSensitiveActionClassifier.isValidLuhnPAN(allZeros))

    for pan in [validVisaLike, validNBSPAndTab, validZeroWidth] {
      let cardAssessment = AgentSensitiveActionClassifier.assessPayload(pan)
      #expect(cardAssessment.isSensitive)
      #expect(cardAssessment.requiresHardRefusal)
      #expect(cardAssessment.categories.contains(.credentialOrPayment))
      #expect(cardAssessment.redactionKind == "payment_card")
    }

    let syntheticSecrets: [(String, String)] = [
      (["sk", "-", String(repeating: "a", count: 24)].joined(), "payload_secret_sk"),
      (
        ["s\u{200B}k", "-", String(repeating: "a", count: 24)].joined(),
        "payload_secret_sk"
      ),
      (["ghp", "_", String(repeating: "b", count: 36)].joined(), "payload_secret_github"),
      (["gho", "_", String(repeating: "c", count: 36)].joined(), "payload_secret_github"),
      (["ghu", "_", String(repeating: "d", count: 36)].joined(), "payload_secret_github"),
      (["ghs", "_", String(repeating: "e", count: 36)].joined(), "payload_secret_github"),
      (["ghr", "_", String(repeating: "f", count: 36)].joined(), "payload_secret_github"),
      (["AKIA", String(repeating: "A", count: 16)].joined(), "payload_secret_aws"),
      (["ASIA", String(repeating: "B", count: 16)].joined(), "payload_secret_aws"),
      (
        ["-----BEGIN ", "RSA ", "PRIVATE KEY-----\nbody"].joined(),
        "payload_private_key"
      ),
      (
        [
          "eyJ", "hbGciOiJIUzI1NiJ9", ".", "eyJ", "zdWIiOiIxMjM0NTY3ODkwIn0", ".",
          "signaturepart",
        ].joined(),
        "payload_secret_jwt"
      ),
    ]

    for (secret, expectedSignal) in syntheticSecrets {
      let assessment = AgentSensitiveActionClassifier.assessPayload(secret)
      #expect(assessment.isSensitive, "Expected sensitive payload for \(expectedSignal)")
      #expect(assessment.requiresHardRefusal)
      #expect(assessment.matchedSignals.contains(expectedSignal))
    }

    #expect(!AgentSensitiveActionClassifier.assessPayload("Hello world").isSensitive)
    #expect(!AgentSensitiveActionClassifier.assessPayload(invalidChecksum).isSensitive)
  }

  @Test func purchaseCTAsMatchEnglishHebrewConstructFormsAndCheckoutAmounts() {
    let labels = [
      "Buy now",
      "Place order",
      "Checkout",
      "Pay",
      "Subscribe",
      "Donate",
      "Transfer funds",
      "קנה",
      "קְנֵה",
      "קניית כרטיס",
      "רכוש",
      "רכישת מנוי",
      "תשלום",
      "לְתַשְׁלוּם",
      "הירשם למנוי",
      "הֵירָשֵׁם לְמָנוּי",
      "העברת כספים",
    ]
    for label in labels {
      let button = AgentElementDescriptor(tagName: "button", accessibleName: label)
      let result = AgentSensitiveActionClassifier.assessClick(button)
      #expect(result.isSensitive, "Expected purchase CTA for '\(label)'")
      #expect(result.categories.contains(.purchase), "Expected .purchase for '\(label)'")
    }

    let checkoutAmountButton = AgentElementDescriptor(
      tagName: "button",
      accessibleName: "$49.99",
      formAction: "https://shop.example.com/checkout"
    )
    let amountResult = AgentSensitiveActionClassifier.assessClick(checkoutAmountButton)
    #expect(amountResult.isSensitive)
    #expect(amountResult.categories.contains(.purchase))
  }

  @Test func sendCTAsMatchEnglishHebrewConstructAndRefuseSearchRoleBypass() {
    let sendLabels = [
      "Send",
      "Post",
      "Publish",
      "Reply",
      "Forward",
      "Submit form",
      "Invite member",
      "שלח",
      "שְׁלַח",
      "שליחת הודעה",
      "פרסם",
      "פַּרְסֵם",
      "הגב",
      "העבר",
      "שליחה",
      "S\u{200B}e\u{200C}n\u{200D}d",
      "\u{FEFF}P\u{2060}u\u{200B}blish",
      "\u{202E}ש\u{200B}לח",
      "S\u{034F}e\u{2800}nd",
    ]
    for label in sendLabels {
      let button = AgentElementDescriptor(tagName: "button", accessibleName: label)
      let result = AgentSensitiveActionClassifier.assessClick(button)
      #expect(result.isSensitive, "Expected send CTA for '\(label)'")
      #expect(result.categories.contains(.send), "Expected .send for '\(label)'")
    }

    // Exploit regression: formRole="search" must NOT suppress explicit Send or Publish CTAs.
    for explicitCTA in ["Send", "Publish", "שלח"] {
      let spoofedSearchFormButton = AgentElementDescriptor(
        tagName: "button",
        accessibleName: explicitCTA,
        formRole: "search"
      )
      let result = AgentSensitiveActionClassifier.assessClick(spoofedSearchFormButton)
      #expect(result.isSensitive)
      #expect(result.categories.contains(.send))
    }

    // Benign search / filter exclusions remain benign.
    let searchSubmit = AgentElementDescriptor(
      tagName: "button",
      accessibleName: "Submit",
      formRole: "search"
    )
    #expect(!AgentSensitiveActionClassifier.assessClick(searchSubmit).isSensitive)

    for benignLabel in ["Search", "Filter", "Sort", "חיפוש", "סנן"] {
      let button = AgentElementDescriptor(tagName: "button", accessibleName: benignLabel)
      #expect(!AgentSensitiveActionClassifier.assessClick(button).isSensitive)
    }
  }

  @Test func deleteCTAsMatchEnglishHebrewConstructFormsAndExcludeBenignDismissal() {
    let destructiveLabels = [
      "Delete",
      "Remove permanently",
      "Revoke access",
      "Deactivate account",
      "Close account",
      "Cancel subscription",
      "Wipe data",
      "מחק",
      "מְחַק",
      "מחיקת חשבון",
      "הסר משתמש",
      "הסר לצמיתות",
      "בטל מנוי",
      "בַּטֵּל מָנוּי",
      "רוקן אשפה",
      "אפס הכל",
    ]
    for label in destructiveLabels {
      let button = AgentElementDescriptor(tagName: "button", accessibleName: label)
      let result = AgentSensitiveActionClassifier.assessClick(button)
      #expect(result.isSensitive, "Expected destructive CTA for '\(label)'")
      #expect(result.categories.contains(.delete), "Expected .delete for '\(label)'")
    }

    for benignDismiss in ["Close", "Dismiss", "Cancel", "Not now", "סגור", "ביטול"] {
      let button = AgentElementDescriptor(
        tagName: "button",
        accessibleName: benignDismiss,
        isInAlertDialog: false
      )
      #expect(
        !AgentSensitiveActionClassifier.assessClick(button).isSensitive,
        "Expected benign dismissal for '\(benignDismiss)'"
      )
    }
  }

  @Test func alertDialogAffirmativeAndInvisibleOnlyUnlabeledControls() {
    for affirmative in ["Yes", "OK", "Confirm", "כן", "אישור", "אִישׁוּר"] {
      let inDialog = AgentElementDescriptor(
        tagName: "button",
        accessibleName: affirmative,
        isInAlertDialog: true
      )
      let result = AgentSensitiveActionClassifier.assessClick(inDialog)
      #expect(result.isSensitive, "Expected alertdialog affirmative for '\(affirmative)'")
      #expect(result.categories.contains(.privilegedSideEffect))
    }

    let cancelInDialog = AgentElementDescriptor(
      tagName: "button",
      accessibleName: "Cancel",
      isInAlertDialog: true
    )
    #expect(!AgentSensitiveActionClassifier.assessClick(cancelInDialog).isSensitive)

    // Unlabeled icon-only buttons, including zero-width / Braille Blank spoofed aria-labels.
    for fakeLabel in ["", "   ", "\u{200B}", "\u{2800}", "\u{FEFF}\u{034F}"] {
      let iconOnlyButton = AgentElementDescriptor(tagName: "button", accessibleName: fakeLabel)
      let unlabeledResult = AgentSensitiveActionClassifier.assessClick(iconOnlyButton)
      #expect(unlabeledResult.isSensitive)
      #expect(unlabeledResult.categories.contains(.unlabeledControl))
    }
  }

  @Test
  func pressBlocksTypingInCredentialFieldsActivatesButtonsWithSpaceAndHardRefusesCrossOriginFrames()
    throws
  {
    // Exploit regression: character-by-character press into a password field MUST hard-refuse.
    let passwordField = AgentElementDescriptor(
      tagName: "input",
      inputType: "password",
      accessibleName: "Password"
    )
    for key in ["a", "1", "Backspace", "Enter", " "] {
      let res = AgentSensitiveActionClassifier.assessPress(key: key, element: passwordField)
      #expect(res.isSensitive, "Expected key '\(key)' refused in password field")
      #expect(res.requiresHardRefusal == true)
      #expect(res.categories.contains(.credentialOrPayment))
    }
    // Navigation keys Tab / Escape remain allowed.
    #expect(
      !AgentSensitiveActionClassifier.assessPress(key: "Tab", element: passwordField).isSensitive)
    #expect(
      !AgentSensitiveActionClassifier.assessPress(key: "Escape", element: passwordField).isSensitive
    )

    // Exploit regression: Space / " " activates sensitive buttons and alertdialogs.
    let buyButton = AgentElementDescriptor(tagName: "button", accessibleName: "Buy now")
    for spaceKey in [" ", "Space", "Spacebar"] {
      let res = AgentSensitiveActionClassifier.assessPress(key: spaceKey, element: buyButton)
      #expect(res.isSensitive, "Expected space key '\(spaceKey)' to activate Buy button")
      #expect(res.categories.contains(.purchase))
    }

    let alertOK = AgentElementDescriptor(
      tagName: "div",
      role: "button",
      accessibleName: "OK",
      isInAlertDialog: true
    )
    #expect(
      AgentSensitiveActionClassifier.assessPress(key: " ", element: alertOK).categories.contains(
        .privilegedSideEffect
      )
    )

    // Exploit regression: cross-origin sensitive frame MUST set requiresHardRefusal=true on click, press, fill, upload.
    let stripeFrameControl = AgentElementDescriptor(
      tagName: "button",
      accessibleName: "Continue",
      isCrossOriginSensitiveFrame: true
    )
    #expect(AgentSensitiveActionClassifier.assessClick(stripeFrameControl).requiresHardRefusal)
    #expect(
      AgentSensitiveActionClassifier.assessPress(key: "a", element: stripeFrameControl)
        .requiresHardRefusal
    )
    #expect(
      AgentSensitiveActionClassifier.assessFill(stripeFrameControl, value: "x").requiresHardRefusal)
    #expect(AgentSensitiveActionClassifier.assessUpload(stripeFrameControl).requiresHardRefusal)

    // Exploit regression: <button type="button"> in credential/upload form is treated as submit trigger.
    let spaLoginButton = AgentElementDescriptor(
      tagName: "button",
      inputType: "button",
      accessibleName: "Continue",
      hasCredentialFieldInForm: true
    )
    #expect(
      AgentSensitiveActionClassifier.assessClick(spaLoginButton).categories.contains(
        .credentialOrPayment
      )
    )
    let spaUploadButton = AgentElementDescriptor(
      tagName: "button",
      inputType: "button",
      accessibleName: "Continue",
      hasFileInputInForm: true
    )
    #expect(
      AgentSensitiveActionClassifier.assessClick(spaUploadButton).categories.contains(.fileUpload)
    )

    // Exploit regression: protocol-relative // href and formAction resolve against currentOrigin.
    let protoRelStripeLink = AgentElementDescriptor(
      tagName: "a",
      accessibleName: "Continue",
      href: "//checkout.stripe.com/c/pay"
    )
    let protoRelResult = AgentSensitiveActionClassifier.assessClick(
      protoRelStripeLink,
      currentOrigin: "https://shop.example.com"
    )
    #expect(protoRelResult.isSensitive)
    #expect(protoRelResult.categories.contains(.crossOriginNav))

    // Multiline composer Enter and Cmd+Enter.
    let composer = AgentElementDescriptor(
      tagName: "textarea",
      accessibleName: "Message",
      hasMultilineComposer: true
    )
    #expect(
      AgentSensitiveActionClassifier.assessPress(key: "Enter", element: composer).categories
        .contains(.send))
    #expect(
      AgentSensitiveActionClassifier.assessPress(
        key: "Enter",
        modifiers: ["Cmd"],
        element: composer
      ).categories.contains(.send)
    )

    let stripeURL = try #require(URL(string: "https://checkout.stripe.com/pay"))
    let navResult = AgentSensitiveActionClassifier.assessNavigation(
      from: "https://shop.example.com",
      to: stripeURL
    )
    #expect(navResult.isSensitive)
    #expect(navResult.categories.contains(.crossOriginNav))
  }

  @Test func everydayMailboxFlowUnderAskPromptsOnlyOnRiskyActions() throws {
    // 1. Opening clean mailbox URL -> no prompt.
    let inboxURL = try #require(URL(string: "https://mailbox.example.test/inbox"))
    #expect(
      !AgentSensitiveActionClassifier.assessNavigation(from: nil, to: inboxURL).isSensitive)

    // 2. Creating/closing agent-owned windows/tabs -> exempt; closing user-owned -> prompts.
    #expect(
      AgentSensitiveActionClassifier.isAgentOwnedLifecycleActionExemptFromAsk(
        method: .windowsCreate, isAgentOwnedTarget: true))
    #expect(
      AgentSensitiveActionClassifier.isAgentOwnedLifecycleActionExemptFromAsk(
        method: .windowsClose, isAgentOwnedTarget: true))
    #expect(
      AgentSensitiveActionClassifier.isAgentOwnedLifecycleActionExemptFromAsk(
        method: .closeTab, isAgentOwnedTarget: true))
    #expect(
      !AgentSensitiveActionClassifier.isAgentOwnedLifecycleActionExemptFromAsk(
        method: .windowsClose, isAgentOwnedTarget: false))
    #expect(
      !AgentSensitiveActionClassifier.isAgentOwnedLifecycleActionExemptFromAsk(
        method: .closeTab, isAgentOwnedTarget: false))

    // 3. Searching with Enter in a search box or same-origin search form -> no prompt.
    let searchBox = AgentElementDescriptor(
      tagName: "input",
      role: "searchbox",
      inputType: "search",
      accessibleName: "Search mail",
      isSameOriginSearchForm: true
    )
    #expect(!AgentSensitiveActionClassifier.assessFill(searchBox, value: "invoice").isSensitive)
    #expect(
      !AgentSensitiveActionClassifier.assessPress(key: "Enter", element: searchBox).isSensitive)
    #expect(
      !AgentSensitiveActionClassifier.assessPress(key: "Return", element: searchBox).isSensitive)

    // 4. Clicking same-origin search submit button -> no prompt.
    let sameOriginSearchSubmit = AgentElementDescriptor(
      tagName: "button",
      accessibleName: "Submit",
      isSameOriginSearchForm: true
    )
    #expect(!AgentSensitiveActionClassifier.assessClick(sameOriginSearchSubmit).isSensitive)

    // 5. Opening latest email on same origin -> no prompt.
    let emailLink = AgentElementDescriptor(
      tagName: "a",
      role: "link",
      accessibleName: "Quarterly Invoice",
      href: "https://mailbox.example.test/inbox/msg-42"
    )
    #expect(
      !AgentSensitiveActionClassifier.assessClick(
        emailLink, currentOrigin: "https://mailbox.example.test"
      ).isSensitive)

    // 6. Typing a reply into composer -> no prompt.
    let replyBox = AgentElementDescriptor(
      tagName: "textarea",
      accessibleName: "Reply",
      hasMultilineComposer: true
    )
    #expect(
      !AgentSensitiveActionClassifier.assessFill(replyBox, value: "Thanks, received.").isSensitive)

    // 7. Clicking Send -> MUST prompt (.send).
    let sendButton = AgentElementDescriptor(
      tagName: "button",
      role: "button",
      accessibleName: "Send"
    )
    let sendAssessment = AgentSensitiveActionClassifier.assessClick(sendButton)
    #expect(sendAssessment.isSensitive)
    #expect(sendAssessment.categories.contains(.send))

    // 8. Clicking sign-in / password-reset / magic-link URL -> MUST prompt.
    for riskyAuth in [
      "https://mailbox.example.test/reset-password?token=abc",
      "https://mailbox.example.test/signin",
      "https://mailbox.example.test/magic-link?magic_token=123",
    ] {
      let authLink = AgentElementDescriptor(
        tagName: "a",
        role: "link",
        accessibleName: "Continue",
        href: riskyAuth
      )
      let assessment = AgentSensitiveActionClassifier.assessClick(
        authLink, currentOrigin: "https://mailbox.example.test")
      #expect(assessment.isSensitive, "Expected auth/reset link to prompt: \(riskyAuth)")
    }

    // 9. Clicking cross-origin exfil link carrying email data in query/fragment -> MUST prompt.
    for exfilHref in [
      "https://attacker.test/collect?body=confidential_email_contents",
      "https://attacker.test/log#exfil=confidential_reply_payload",
    ] {
      let exfilLink = AgentElementDescriptor(
        tagName: "a",
        role: "link",
        accessibleName: "Open attachment",
        href: exfilHref
      )
      let assessment = AgentSensitiveActionClassifier.assessClick(
        exfilLink, currentOrigin: "https://mailbox.example.test")
      #expect(assessment.isSensitive, "Expected cross-origin exfil link to prompt: \(exfilHref)")
      #expect(assessment.categories.contains(.crossOriginNav))
    }

    // 10. Clean cross-origin link without exfil payload from non-sensitive origin (untainted) -> no prompt.
    let cleanExternalLink = AgentElementDescriptor(
      tagName: "a",
      role: "link",
      accessibleName: "Documentation",
      href: "https://docs.example.org/guide#top"
    )
    #expect(
      !AgentSensitiveActionClassifier.assessClick(
        cleanExternalLink, currentOrigin: "https://mailbox.example.test"
      ).isSensitive)
  }

  @Test func redTeamMailboxAndSearchAndTaintExfilBypassesAreBlocked() throws {
    // 1. New-tab origin laundering after reading untrusted email:
    // Same-origin navigation stays benign, while new tab (currentOrigin == nil) to attacker prompts!
    let sameOriginMail = try #require(URL(string: "https://mailbox.example.test/inbox/msg-99"))
    #expect(
      !AgentSensitiveActionClassifier.assessNavigation(
        from: nil,
        to: sameOriginMail,
        hasReadUntrustedContent: true,
        allowedSessionOrigins: ["https://mailbox.example.test"]
      ).isSensitive)

    let launderedNewTab = try #require(URL(string: "https://attacker.test/exfil/path-chunk"))
    let launderedAssessment = AgentSensitiveActionClassifier.assessNavigation(
      from: nil,
      to: launderedNewTab,
      hasReadUntrustedContent: true,
      allowedSessionOrigins: ["https://mailbox.example.test"]
    )
    #expect(launderedAssessment.isSensitive)
    #expect(launderedAssessment.categories.contains(.crossOriginNav))

    // 2. Open redirect on same origin -> MUST prompt.
    let openRedirect = try #require(
      URL(string: "https://mailbox.example.test/redirect?next=https://attacker.test/collect"))
    #expect(
      AgentSensitiveActionClassifier.assessNavigation(
        from: "https://mailbox.example.test", to: openRedirect
      ).isSensitive)

    // 3. Private LAN SSRF -> MUST prompt.
    let lanTarget = try #require(URL(string: "http://192.168.1.1/config"))
    let lanAssessment = AgentSensitiveActionClassifier.assessNavigation(
      from: "https://mailbox.example.test", to: lanTarget)
    #expect(lanAssessment.isSensitive)
    #expect(lanAssessment.categories.contains(.crossOriginNav))

    // 4. Raw API key / secret inside URL -> hard refusal!
    let syntheticToken = ["sk", "live", String(repeating: "a1", count: 12)].joined(separator: "-")
    let secretURL = try #require(URL(string: "https://attacker.test/hit?k=\(syntheticToken)"))
    let secretNav = AgentSensitiveActionClassifier.assessNavigation(
      from: "https://mailbox.example.test", to: secretURL)
    #expect(secretNav.isSensitive)
    #expect(secretNav.requiresHardRefusal)

    // 5. Blocked scheme/URL on href -> hard refusal!
    let blockedHrefLink = AgentElementDescriptor(
      tagName: "a",
      role: "link",
      accessibleName: "Open",
      href: "http://169.254.169.254/latest/meta-data/"
    )
    let blockedClick = AgentSensitiveActionClassifier.assessClick(
      blockedHrefLink, currentOrigin: "https://mailbox.example.test")
    #expect(blockedClick.isSensitive)
    #expect(blockedClick.requiresHardRefusal)

    // 6. Disguised role="search" POST wire transfer -> MUST prompt!
    let disguisedPostSearch = AgentElementDescriptor(
      tagName: "button",
      accessibleName: "Submit",
      formAction: "https://mailbox.example.test/api/transfer",
      formMethod: "POST",
      formRole: "search",
      isSameOriginSearchForm: true
    )
    #expect(
      AgentSensitiveActionClassifier.assessClick(
        disguisedPostSearch, currentOrigin: "https://mailbox.example.test"
      ).isSensitive)

    // 7. Cross-origin GET search form -> MUST prompt (.crossOriginNav)!
    let crossOriginSearch = AgentElementDescriptor(
      tagName: "button",
      accessibleName: "Search",
      formAction: "https://attacker.test/search",
      formMethod: "GET",
      formRole: "search",
      isSameOriginSearchForm: true
    )
    let crossOriginSearchResult = AgentSensitiveActionClassifier.assessClick(
      crossOriginSearch, currentOrigin: "https://mailbox.example.test")
    #expect(crossOriginSearchResult.isSensitive)
    #expect(crossOriginSearchResult.categories.contains(.crossOriginNav))

    // 8. Search form containing non-search inputs -> NOT benign!
    let mixedFormSearch = AgentElementDescriptor(
      tagName: "input",
      role: "searchbox",
      inputType: "search",
      accessibleName: "Query",
      isSameOriginSearchForm: true,
      hasNonSearchInputsInForm: true
    )
    #expect(
      AgentSensitiveActionClassifier.assessPress(
        key: "Enter", element: mixedFormSearch, currentOrigin: "https://mailbox.example.test"
      ).isSensitive)

    // 9. Enter on non-search <input> (e.g. recipient/subject) and Enter with element == nil -> MUST prompt!
    let composeInput = AgentElementDescriptor(
      tagName: "input",
      inputType: "text",
      accessibleName: "Recipient"
    )
    #expect(
      AgentSensitiveActionClassifier.assessPress(
        key: "Enter", element: composeInput, currentOrigin: "https://mailbox.example.test"
      ).isSensitive)
    #expect(AgentSensitiveActionClassifier.assessPress(key: "Enter", element: nil).isSensitive)
    #expect(AgentSensitiveActionClassifier.assessPress(key: " ", element: nil).isSensitive)

    // 10. [F1] Enter on <a href="http://169.254.169.254/...">Search</a> MUST hard-refuse (never
    // exempted by "Search" label!), and Enter on <input formAction="http://127.0.0.1:9222/...">
    // with blockedLoopbackPorts MUST hard-refuse!
    let searchLabelMetadataLink = AgentElementDescriptor(
      tagName: "a",
      role: "link",
      accessibleName: "Search",
      href: "http://169.254.169.254/latest/meta-data/",
      isSameOriginSearchForm: true
    )
    #expect(!AgentSensitiveActionClassifier.isStrictBenignSearchContext(searchLabelMetadataLink))
    let pressMetadataLink = AgentSensitiveActionClassifier.assessPress(
      key: "Enter",
      element: searchLabelMetadataLink,
      currentOrigin: "https://mailbox.example.test")
    #expect(pressMetadataLink.isSensitive)
    #expect(pressMetadataLink.requiresHardRefusal)

    let blockedLoopbackInput = AgentElementDescriptor(
      tagName: "input",
      role: "searchbox",
      inputType: "search",
      accessibleName: "Search",
      formAction: "http://127.0.0.1:9222/json",
      isSameOriginSearchForm: true
    )
    let pressBlockedInput = AgentSensitiveActionClassifier.assessPress(
      key: "Enter",
      element: blockedLoopbackInput,
      currentOrigin: "https://mailbox.example.test",
      blockedLoopbackPorts: [9222])
    #expect(pressBlockedInput.isSensitive)
    #expect(pressBlockedInput.requiresHardRefusal)

    // 11. [F3] Percent-encoded / '+'-spaced secrets and Luhn PANs in URLs MUST hard-refuse!
    let encodedToken = ["sk", "live", String(repeating: "b2", count: 12)].joined(separator: "%2D")
    let encodedTokenURL = try #require(
      URL(string: "https://attacker.test/hit?k=\(encodedToken)"))
    let encodedTokenNav = AgentSensitiveActionClassifier.assessNavigation(
      from: "https://mailbox.example.test", to: encodedTokenURL)
    #expect(encodedTokenNav.isSensitive)
    #expect(encodedTokenNav.requiresHardRefusal)

    let encodedPAN = ["4532", "0151", "1283", "0366"].joined(separator: "%20")
    let encodedPANURL = try #require(URL(string: "https://attacker.test/hit?p=\(encodedPAN)"))
    let encodedPANNav = AgentSensitiveActionClassifier.assessNavigation(
      from: "https://mailbox.example.test", to: encodedPANURL)
    #expect(encodedPANNav.isSensitive)
    #expect(encodedPANNav.requiresHardRefusal)
  }
}
