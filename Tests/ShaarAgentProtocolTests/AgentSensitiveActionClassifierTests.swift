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
        AgentElementDescriptor(tagName: "input", inputType: "password", accessibleName: "Code")
          .withAllFacts,
        "password"
      ),
      (
        AgentElementDescriptor(
          tagName: "input",
          inputType: "text",
          hasBeenPasswordField: true,
          accessibleName: "Revealed"
        ).withAllFacts,
        "password"
      ),
      (
        AgentElementDescriptor(
          tagName: "input",
          inputType: "text",
          webkitTextSecurity: "disc",
          accessibleName: "Secret"
        ).withAllFacts,
        "password"
      ),
      (
        AgentElementDescriptor(
          tagName: "input",
          inputType: "text",
          autocomplete: "current-password",
          accessibleName: "Login"
        ).withAllFacts,
        "password"
      ),
      (
        AgentElementDescriptor(
          tagName: "input",
          inputType: "text",
          autocomplete: "new-password",
          accessibleName: "Choose"
        ).withAllFacts,
        "password"
      ),
      (
        AgentElementDescriptor(
          tagName: "input",
          inputType: "text",
          autocomplete: "one-time-code",
          accessibleName: "Code"
        ).withAllFacts,
        "otp"
      ),
      (
        AgentElementDescriptor(
          tagName: "input",
          inputType: "text",
          autocomplete: "section-billing cc-number",
          accessibleName: "Card"
        ).withAllFacts,
        "payment_card"
      ),
      (
        AgentElementDescriptor(
          tagName: "input",
          inputType: "tel",
          accessibleName: "Digit 1",
          adjacentSingleCharNumericCount: 6
        ).withAllFacts,
        "otp"
      ),
      // Acronym and digit-suffixed DOM identifiers.
      (
        AgentElementDescriptor(tagName: "input", inputType: "text", id: "OTPInput").withAllFacts,
        "otp"
      ),
      (
        AgentElementDescriptor(tagName: "input", inputType: "text", name: "CVVInput").withAllFacts,
        "payment_card"
      ),
      (
        AgentElementDescriptor(tagName: "input", inputType: "text", id: "SSNField").withAllFacts,
        "national_id"
      ),
      (
        AgentElementDescriptor(tagName: "input", inputType: "text", name: "password2").withAllFacts,
        "password"
      ),
      (
        AgentElementDescriptor(tagName: "input", inputType: "text", id: "2FACode").withAllFacts,
        "otp"
      ),
      // Hebrew labels with niqqud (cantillation/vowel marks stripped before matching).
      (
        AgentElementDescriptor(tagName: "input", inputType: "text", label: "סִיסְמָה").withAllFacts,
        "password"
      ),
      (
        AgentElementDescriptor(tagName: "input", inputType: "text", label: "קוֹד אִימוּת")
          .withAllFacts,
        "otp"
      ),
      (
        AgentElementDescriptor(tagName: "input", inputType: "text", label: "כַּרְטִיס אַשְׁרַאי")
          .withAllFacts,
        "payment_card"
      ),
      (
        AgentElementDescriptor(tagName: "input", inputType: "text", label: "תְּעוּדַת זֶהוּת")
          .withAllFacts,
        "national_id"
      ),
      (
        AgentElementDescriptor(
          tagName: "input", inputType: "text", label: "Social Security Number"
        ).withAllFacts,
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
    ).withAllFacts
    let normalFill = AgentSensitiveActionClassifier.assessFill(
      normalField, value: "Alex", session: .nothingRead)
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
      let button = AgentElementDescriptor(tagName: "button", accessibleName: label).withAllFacts
      let result = AgentSensitiveActionClassifier.assessClick(button)
      #expect(result.isSensitive, "Expected purchase CTA for '\(label)'")
      #expect(result.categories.contains(.purchase), "Expected .purchase for '\(label)'")
    }

    let checkoutAmountButton = AgentElementDescriptor(
      tagName: "button",
      accessibleName: "$49.99",
      formAction: "https://shop.example.com/checkout"
    ).withAllFacts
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
      let button = AgentElementDescriptor(tagName: "button", accessibleName: label).withAllFacts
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
      ).withAllFacts
      let result = AgentSensitiveActionClassifier.assessClick(spoofedSearchFormButton)
      #expect(result.isSensitive)
      #expect(result.categories.contains(.send))
    }

    // Benign search / filter exclusions remain benign only when every exemption fact is verified.
    let searchSubmit = AgentElementDescriptor(
      tagName: "button",
      accessibleName: "Submit",
      formAction: "https://mailbox.example.test/search",
      formMethod: "GET",
      formRole: "search",
      hasFileInputInForm: false,
      hasCredentialFieldInForm: false,
      hasMultilineComposer: false,
      isInAlertDialog: false,
      isDestructiveStyled: false,
      isCrossOriginSensitiveFrame: false,
      isSameOriginSearchForm: true,
      hasNonSearchInputsInForm: false,
      hasHiddenInputsInForm: false,
      owningFormVerified: true,
      hasAnyControlFormActionOrMethodOverride: false,
      formTextFieldCount: 1
    ).withAllFacts
    #expect(
      !AgentSensitiveActionClassifier.assessClick(
        searchSubmit, currentOrigin: "https://mailbox.example.test"
      ).isSensitive)
    let unverifiedSearchSubmit = AgentElementDescriptor(
      tagName: "button",
      accessibleName: "Submit",
      formRole: "search"
    ).withAllFacts
    #expect(AgentSensitiveActionClassifier.assessClick(unverifiedSearchSubmit).isSensitive)

    // Without a form that proves the search, the word alone is not enough. It is still no "send".
    for unprovenLabel in ["Search", "חיפוש"] {
      let button = AgentElementDescriptor(
        tagName: "button", accessibleName: unprovenLabel, owningFormVerified: false
      ).withAllFacts
      let result = AgentSensitiveActionClassifier.assessClick(
        button, currentOrigin: "https://mailbox.example.test")
      #expect(
        result.categories == [.unrecognizedControl], "Unexpected answer for '\(unprovenLabel)'")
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
      let button = AgentElementDescriptor(tagName: "button", accessibleName: label).withAllFacts
      let result = AgentSensitiveActionClassifier.assessClick(button)
      #expect(result.isSensitive, "Expected destructive CTA for '\(label)'")
      #expect(result.categories.contains(.delete), "Expected .delete for '\(label)'")
    }

    func assessButton(_ label: String) -> SensitiveActionAssessment {
      AgentSensitiveActionClassifier.assessClick(
        AgentElementDescriptor(tagName: "button", accessibleName: label).withAllFacts,
        currentOrigin: "https://mailbox.example.test")
    }
    for harmless in ["Close", "Dismiss", "Not now", "סגור"] {
      #expect(!assessButton(harmless).isSensitive, "Expected no question for '\(harmless)'")
    }
    // Outside a dialog, "Cancel" can cancel an order. It asks, but not as "delete".
    for cancel in ["Cancel", "ביטול"] {
      #expect(assessButton(cancel).categories == [.unrecognizedControl])
    }
  }

  @Test func alertDialogAffirmativeAndInvisibleOnlyUnlabeledControls() {
    for affirmative in ["Yes", "OK", "Confirm", "כן", "אישור", "אִישׁוּר"] {
      let inDialog = AgentElementDescriptor(
        tagName: "button",
        accessibleName: affirmative,
        isInAlertDialog: true
      ).withAllFacts
      let result = AgentSensitiveActionClassifier.assessClick(inDialog)
      #expect(result.isSensitive, "Expected alertdialog affirmative for '\(affirmative)'")
      #expect(result.categories.contains(.privilegedSideEffect))
    }

    let cancelInDialog = AgentElementDescriptor(
      tagName: "button",
      accessibleName: "Cancel",
      isInAlertDialog: true,
      owningFormVerified: false
    ).withAllFacts
    #expect(
      !AgentSensitiveActionClassifier.assessClick(
        cancelInDialog, currentOrigin: "https://mailbox.example.test"
      ).isSensitive)

    // Unlabeled icon-only buttons, including zero-width / Braille Blank spoofed aria-labels.
    for fakeLabel in ["", "   ", "\u{200B}", "\u{2800}", "\u{FEFF}\u{034F}"] {
      let iconOnlyButton = AgentElementDescriptor(tagName: "button", accessibleName: fakeLabel)
        .withAllFacts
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
    ).withAllFacts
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
      .withAllFacts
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
    ).withAllFacts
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
    ).withAllFacts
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
    ).withAllFacts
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
    ).withAllFacts
    #expect(
      AgentSensitiveActionClassifier.assessClick(spaUploadButton).categories.contains(.fileUpload)
    )

    // Exploit regression: protocol-relative // href and formAction resolve against currentOrigin.
    let protoRelStripeLink = AgentElementDescriptor(
      tagName: "a",
      accessibleName: "Continue",
      href: "//checkout.stripe.com/c/pay"
    ).withAllFacts
    let protoRelResult = AgentSensitiveActionClassifier.assessClick(
      protoRelStripeLink,
      currentOrigin: "https://shop.example.com"
    )
    #expect(protoRelResult.isSensitive)
    #expect(protoRelResult.categories.contains(.crossOriginNav))

    // Multiline composer Enter and Ctrl+Enter flag .send; Cmd+Enter hard-refuses.
    let composer = AgentElementDescriptor(
      tagName: "textarea",
      accessibleName: "Message",
      hasMultilineComposer: true
    ).withAllFacts
    #expect(
      AgentSensitiveActionClassifier.assessPress(key: "Enter", element: composer).categories
        .contains(.send))
    let ctrlEnterComposer = AgentSensitiveActionClassifier.assessPress(
      key: "Enter",
      modifiers: ["Control"],
      element: composer
    )
    #expect(ctrlEnterComposer.categories.contains(.send))
    #expect(!ctrlEnterComposer.requiresHardRefusal)

    let cmdEnterComposer = AgentSensitiveActionClassifier.assessPress(
      key: "Enter",
      modifiers: ["Cmd"],
      element: composer
    )
    #expect(cmdEnterComposer.isSensitive)
    #expect(cmdEnterComposer.requiresHardRefusal)
    #expect(cmdEnterComposer.matchedSignals.contains("forbidden_command_modifier"))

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
      !AgentSensitiveActionClassifier.assessNavigation(
        from: nil, to: inboxURL, session: .nothingRead
      ).isSensitive)

    // 2. Creating/closing agent-owned windows/tabs -> exempt; closing user-owned -> prompts.
    #expect(
      AgentSensitiveActionClassifier.isAgentOwnedLifecycleActionExemptFromAsk(
        method: .windowsCreate, isAgentOwnedTarget: true))
    #expect(
      AgentSensitiveActionClassifier.isAgentOwnedLifecycleActionExemptFromAsk(
        method: .windowsClose, isAgentOwnedTarget: true))
    #expect(
      AgentSensitiveActionClassifier.isAgentOwnedLifecycleActionExemptFromAsk(
        method: .closeTab, isAgentOwnedTarget: true, isPinned: false))
    #expect(
      !AgentSensitiveActionClassifier.isAgentOwnedLifecycleActionExemptFromAsk(
        method: .windowsClose, isAgentOwnedTarget: false))
    #expect(
      !AgentSensitiveActionClassifier.isAgentOwnedLifecycleActionExemptFromAsk(
        method: .closeTab, isAgentOwnedTarget: false))

    // 3. Searching with Enter in a verified same-origin GET search form -> no prompt.
    let searchBox = AgentElementDescriptor(
      tagName: "input",
      role: "searchbox",
      inputType: "search",
      accessibleName: "Search mail",
      formAction: "https://mailbox.example.test/search",
      formMethod: "GET",
      hasFileInputInForm: false,
      hasCredentialFieldInForm: false,
      hasMultilineComposer: false,
      isInAlertDialog: false,
      isDestructiveStyled: false,
      isCrossOriginSensitiveFrame: false,
      isSameOriginSearchForm: true,
      hasNonSearchInputsInForm: false,
      hasHiddenInputsInForm: false,
      owningFormVerified: true,
      hasAnyControlFormActionOrMethodOverride: false,
      formTextFieldCount: 1
    ).withAllFacts
    #expect(
      !AgentSensitiveActionClassifier.assessFill(
        searchBox, value: "invoice", session: .nothingRead
      ).isSensitive)
    #expect(
      !AgentSensitiveActionClassifier.assessPress(
        key: "Enter", element: searchBox, currentOrigin: "https://mailbox.example.test"
      ).isSensitive)
    #expect(
      !AgentSensitiveActionClassifier.assessPress(
        key: "Return", element: searchBox, currentOrigin: "https://mailbox.example.test"
      ).isSensitive)

    // 4. Clicking verified same-origin GET search submit button -> no prompt.
    let sameOriginSearchSubmit = AgentElementDescriptor(
      tagName: "button",
      accessibleName: "Submit",
      formAction: "https://mailbox.example.test/search",
      formMethod: "GET",
      hasFileInputInForm: false,
      hasCredentialFieldInForm: false,
      hasMultilineComposer: false,
      isInAlertDialog: false,
      isDestructiveStyled: false,
      isCrossOriginSensitiveFrame: false,
      isSameOriginSearchForm: true,
      hasNonSearchInputsInForm: false,
      hasHiddenInputsInForm: false,
      owningFormVerified: true,
      hasAnyControlFormActionOrMethodOverride: false,
      formTextFieldCount: 1
    ).withAllFacts
    #expect(
      !AgentSensitiveActionClassifier.assessClick(
        sameOriginSearchSubmit, currentOrigin: "https://mailbox.example.test"
      ).isSensitive)

    // 5. Opening latest email on same origin -> no prompt.
    let emailLink = AgentElementDescriptor(
      tagName: "a",
      role: "link",
      accessibleName: "Quarterly Invoice",
      href: "https://mailbox.example.test/inbox/msg-42"
    ).withAllFacts
    #expect(
      !AgentSensitiveActionClassifier.assessClick(
        emailLink, currentOrigin: "https://mailbox.example.test"
      ).isSensitive)

    // 6. Typing a reply into composer -> no prompt.
    let replyBox = AgentElementDescriptor(
      tagName: "textarea",
      accessibleName: "Reply",
      hasMultilineComposer: true
    ).withAllFacts
    #expect(
      !AgentSensitiveActionClassifier.assessFill(
        replyBox, value: "Thanks, received.", session: .nothingRead
      ).isSensitive)

    // 7. Clicking Send -> MUST prompt (.send).
    let sendButton = AgentElementDescriptor(
      tagName: "button",
      role: "button",
      accessibleName: "Send"
    ).withAllFacts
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
      ).withAllFacts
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
      ).withAllFacts
      let assessment = AgentSensitiveActionClassifier.assessClick(
        exfilLink, currentOrigin: "https://mailbox.example.test",
        session: AgentSessionKnowledge(readSites: ["https://mail.google.com"]))
      #expect(assessment.isSensitive, "Expected cross-origin exfil link to prompt: \(exfilHref)")
      #expect(assessment.categories.contains(.crossOriginNav))
    }

    // 10. Clean cross-origin link without exfil payload from non-sensitive origin (untainted) -> no prompt.
    let cleanExternalLink = AgentElementDescriptor(
      tagName: "a",
      role: "link",
      accessibleName: "Documentation",
      href: "https://docs.example.org/guide#top"
    ).withAllFacts
    #expect(
      !AgentSensitiveActionClassifier.assessClick(
        cleanExternalLink, currentOrigin: "https://mailbox.example.test", session: .nothingRead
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
        session: AgentSessionKnowledge(
          readSites: ["https://mailbox.example.test"],
          allowedSites: ["https://mailbox.example.test"])
      ).isSensitive)

    let launderedNewTab = try #require(URL(string: "https://attacker.test/exfil/path-chunk"))
    let launderedAssessment = AgentSensitiveActionClassifier.assessNavigation(
      from: nil,
      to: launderedNewTab,
      session: AgentSessionKnowledge(
        readSites: ["https://mailbox.example.test"],
        allowedSites: ["https://mailbox.example.test"])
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
    ).withAllFacts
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
    ).withAllFacts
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
    ).withAllFacts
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
      formAction: "https://mailbox.example.test/search",
      formMethod: "GET",
      hasFileInputInForm: false,
      hasCredentialFieldInForm: false,
      hasMultilineComposer: false,
      isInAlertDialog: false,
      isDestructiveStyled: false,
      isCrossOriginSensitiveFrame: false,
      isSameOriginSearchForm: true,
      hasNonSearchInputsInForm: true,
      hasHiddenInputsInForm: false,
      owningFormVerified: true,
      hasAnyControlFormActionOrMethodOverride: false,
      formTextFieldCount: 1
    ).withAllFacts
    #expect(
      AgentSensitiveActionClassifier.assessPress(
        key: "Enter", element: mixedFormSearch, currentOrigin: "https://mailbox.example.test"
      ).isSensitive)

    // 9. Enter on non-search <input> (e.g. recipient/subject) and Enter with element == nil -> MUST prompt!
    let composeInput = AgentElementDescriptor(
      tagName: "input",
      inputType: "text",
      accessibleName: "Recipient"
    ).withAllFacts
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
    ).withAllFacts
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
    ).withAllFacts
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

  @Test func auditedClassifierHardeningCoversChordsSubmitCTAsConfusablesWebmailAndPinnedTabs()
    throws
  {
    // 1. Command/Meta hard-refusal on ALL '+' and '-' chord tokens (including last token) and standalone keys.
    let forbiddenChords: [(String, Set<String>)] = [
      ("Meta", []),
      ("MetaLeft", []),
      ("MetaRight", []),
      ("OS", []),
      ("OSLeft", []),
      ("OSRight", []),
      ("Super", []),
      ("Win", []),
      ("⌘", []),
      ("⌘Q", []),
      ("Cmd+W", []),
      ("Command-Q", []),
      ("Shift+Meta", []),
      ("Ctrl-Cmd", []),
      ("CmdOrCtrl+S", []),
      ("CommandOrControl+V", []),
      ("a", ["Meta"]),
      ("a", ["Shift+Command"]),
    ]
    for (key, mods) in forbiddenChords {
      #expect(
        containsForbiddenCommandModifier(key: key, modifiers: mods),
        "Expected forbidden command modifier for key='\(key)' mods=\(mods)")
      let res = AgentSensitiveActionClassifier.assessPress(key: key, modifiers: mods)
      #expect(res.isSensitive)
      #expect(res.requiresHardRefusal, "Expected hard refusal for key='\(key)' mods=\(mods)")
    }
    #expect(!containsForbiddenCommandModifier(key: "Control+Enter", modifiers: []))
    #expect(!containsForbiddenCommandModifier(key: "Arrow-Left", modifiers: ["Shift"]))

    // 2. Ctrl+Enter chord strings in `key` detected on textarea, contenteditable, and role="textbox".
    let composerElements = [
      AgentElementDescriptor(tagName: "textarea", accessibleName: "Message").withAllFacts,
      AgentElementDescriptor(tagName: "div", accessibleName: "Message", isContentEditable: true)
        .withAllFacts,
      AgentElementDescriptor(tagName: "div", role: "textbox", accessibleName: "Message")
        .withAllFacts,
    ]
    for el in composerElements {
      for chord in ["Ctrl+Enter", "Control+Return", "Control-Enter", "Ctrl+Shift+Enter"] {
        let res = AgentSensitiveActionClassifier.assessPress(key: chord, element: el)
        #expect(res.isSensitive, "Expected sensitive for chord '\(chord)' on \(el.tagName)")
        #expect(res.categories.contains(.send))
        #expect(!res.requiresHardRefusal)
      }
    }

    // 3. "Go" alone is NOT exempted as a standalone search signal.
    let goInput = AgentElementDescriptor(tagName: "input", inputType: "text", accessibleName: "Go")
      .withAllFacts
    #expect(!AgentSensitiveActionClassifier.isStrictBenignSearchContext(goInput))
    #expect(AgentSensitiveActionClassifier.assessPress(key: "Enter", element: goInput).isSensitive)

    let goSubmit = AgentElementDescriptor(
      tagName: "button", inputType: "submit", accessibleName: "Go"
    ).withAllFacts
    #expect(AgentSensitiveActionClassifier.assessClick(goSubmit).isSensitive)

    // 4. <button type="submit"> and <input type="submit"> in non-search forms prompt under ask,
    // while staying benign in a strict same-origin GET search form.
    let nonSearchButtonSubmit = AgentElementDescriptor(
      tagName: "button", inputType: "submit", accessibleName: "Continue"
    ).withAllFacts
    let nonSearchInputSubmit = AgentElementDescriptor(
      tagName: "input", inputType: "submit", accessibleName: "Continue"
    ).withAllFacts
    #expect(
      AgentSensitiveActionClassifier.assessClick(nonSearchButtonSubmit).categories.contains(.send))
    #expect(
      AgentSensitiveActionClassifier.assessClick(nonSearchInputSubmit).categories.contains(.send))

    let benignSearchButtonSubmit = AgentElementDescriptor(
      tagName: "button",
      inputType: "submit",
      accessibleName: "Search",
      formAction: "https://mailbox.example.test/search",
      formMethod: "GET",
      hasFileInputInForm: false,
      hasCredentialFieldInForm: false,
      hasMultilineComposer: false,
      isInAlertDialog: false,
      isDestructiveStyled: false,
      isCrossOriginSensitiveFrame: false,
      isSameOriginSearchForm: true,
      hasNonSearchInputsInForm: false,
      hasHiddenInputsInForm: false,
      owningFormVerified: true,
      hasAnyControlFormActionOrMethodOverride: false,
      formTextFieldCount: 1
    ).withAllFacts
    #expect(
      !AgentSensitiveActionClassifier.assessClick(
        benignSearchButtonSubmit, currentOrigin: "https://mailbox.example.test"
      ).isSensitive)

    // 5. New EN/HE CTAs: השב, forwarding/rules/filters, plain Remove, and OAuth consent buttons.
    let hebrewReply = AgentElementDescriptor(tagName: "button", accessibleName: "השב").withAllFacts
    #expect(AgentSensitiveActionClassifier.assessClick(hebrewReply).categories.contains(.send))

    for ruleLabel in [
      "Forwarding",
      "Auto-forward",
      "Forwarding rule",
      "Create filter",
      "העברה אוטומטית",
      "מסנן דואר",
      "כלל דואר",
      "צור מסנן",
    ] {
      let btn = AgentElementDescriptor(tagName: "button", accessibleName: ruleLabel).withAllFacts
      let res = AgentSensitiveActionClassifier.assessClick(btn)
      #expect(res.isSensitive, "Expected sensitive for mail rule/forwarding CTA '\(ruleLabel)'")
      #expect(res.categories.contains(.privilegedSideEffect))
    }

    // Longer labels about filters ask, but not as a mail-forwarding rule.
    for plainFilter in ["מסנן תוצאות", "Filter mail"] {
      let btn = AgentElementDescriptor(
        tagName: "button", accessibleName: plainFilter, owningFormVerified: false
      ).withAllFacts
      #expect(
        AgentSensitiveActionClassifier.assessClick(btn).categories == [.unrecognizedControl])
    }

    let plainRemove = AgentElementDescriptor(tagName: "button", accessibleName: "Remove")
      .withAllFacts
    #expect(AgentSensitiveActionClassifier.assessClick(plainRemove).categories.contains(.delete))

    for oauthLabel in ["Approve", "Grant", "Authorize", "אשר"] {
      let btn = AgentElementDescriptor(tagName: "button", accessibleName: oauthLabel).withAllFacts
      let res = AgentSensitiveActionClassifier.assessClick(btn)
      #expect(res.isSensitive, "Expected sensitive for OAuth consent CTA '\(oauthLabel)'")
      #expect(res.categories.contains(.privilegedSideEffect))
    }

    // 6. [tabindex] unlabeled elements are treated as interactive unlabeled controls.
    let unlabeledTabIndexDiv = AgentElementDescriptor(tagName: "div", tabIndex: 0).withAllFacts
    let tabIndexAssessment = AgentSensitiveActionClassifier.assessClick(unlabeledTabIndexDiv)
    #expect(tabIndexAssessment.isSensitive)
    #expect(tabIndexAssessment.categories.contains(.unlabeledControl))

    // 7. Cyrillic / Greek confusable folding catches spoofed CTAs and credential labels.
    let confusableSend = AgentElementDescriptor(tagName: "button", accessibleName: "S\u{0435}nd")
      .withAllFacts
    #expect(AgentSensitiveActionClassifier.assessClick(confusableSend).categories.contains(.send))
    let confusableDelete = AgentElementDescriptor(
      tagName: "button", accessibleName: "D\u{0435}l\u{0435}t\u{0435}"
    ).withAllFacts
    #expect(
      AgentSensitiveActionClassifier.assessClick(confusableDelete).categories.contains(.delete))
    let confusablePay = AgentElementDescriptor(
      tagName: "button", accessibleName: "\u{03A1}\u{0430}y"
    ).withAllFacts
    #expect(
      AgentSensitiveActionClassifier.assessClick(confusablePay).categories.contains(.purchase))
    let confusableApprove = AgentElementDescriptor(
      tagName: "button", accessibleName: "\u{0391}ppr\u{03BF}v\u{0435}"
    ).withAllFacts
    #expect(
      AgentSensitiveActionClassifier.assessClick(confusableApprove).categories.contains(
        .privilegedSideEffect))

    // 8. assessFill(submit: true) classifies submit forms.
    let nonSearchField = AgentElementDescriptor(
      tagName: "input", inputType: "text", accessibleName: "Recipient"
    ).withAllFacts
    #expect(
      !AgentSensitiveActionClassifier.assessFill(
        nonSearchField, value: "a@b.test", session: .nothingRead
      ).isSensitive)
    let fillSubmit = AgentSensitiveActionClassifier.assessFill(
      nonSearchField, value: "a@b.test", submit: true)
    #expect(fillSubmit.isSensitive)
    #expect(fillSubmit.categories.contains(.send))

    let searchField = AgentElementDescriptor(
      tagName: "input",
      role: "searchbox",
      inputType: "search",
      accessibleName: "Search",
      formAction: "https://mailbox.example.test/search",
      formMethod: "GET",
      hasFileInputInForm: false,
      hasCredentialFieldInForm: false,
      hasMultilineComposer: false,
      isInAlertDialog: false,
      isDestructiveStyled: false,
      isCrossOriginSensitiveFrame: false,
      isSameOriginSearchForm: true,
      hasNonSearchInputsInForm: false,
      hasHiddenInputsInForm: false,
      owningFormVerified: true,
      hasAnyControlFormActionOrMethodOverride: false,
      formTextFieldCount: 1
    ).withAllFacts
    #expect(
      !AgentSensitiveActionClassifier.assessFill(
        searchField,
        value: "invoice",
        submit: true,
        currentOrigin: "https://mailbox.example.test",
        session: .nothingRead
      ).isSensitive)

    // 9. Benign same-origin webmail navigation is allowed; cross-origin and initial opens still prompt.
    let gmailThread = try #require(URL(string: "https://mail.google.com/mail/u/0/#inbox/msg123"))
    #expect(
      !AgentSensitiveActionClassifier.assessNavigation(
        from: "https://mail.google.com", to: gmailThread
      ).isSensitive)
    #expect(
      AgentSensitiveActionClassifier.assessNavigation(from: nil, to: gmailThread).isSensitive)
    #expect(
      AgentSensitiveActionClassifier.assessNavigation(
        from: "https://evil.example.test", to: gmailThread
      ).isSensitive)
    // Non-webmail sensitive origin (Stripe) still prompts even on same-origin navigation.
    let stripeSameOrigin = try #require(URL(string: "https://checkout.stripe.com/c/pay/next"))
    #expect(
      AgentSensitiveActionClassifier.assessNavigation(
        from: "https://checkout.stripe.com", to: stripeSameOrigin
      ).isSensitive)

    // 10. Pinned tabs are never exempt from ask on closeTab, even if agent-owned.
    #expect(
      AgentSensitiveActionClassifier.isAgentOwnedLifecycleActionExemptFromAsk(
        method: .closeTab, isAgentOwnedTarget: true, isPinned: false))
    #expect(
      !AgentSensitiveActionClassifier.isAgentOwnedLifecycleActionExemptFromAsk(
        method: .closeTab, isAgentOwnedTarget: true, isPinned: true))
  }

  @Test func refuterHardeningCoversRawEnterPercentPoisonUppercaseCyrillicSubmitAndHebrewForms()
    throws
  {
    // 1. Raw CR/LF and WebDriver Return/Enter scalars + underscore/comma/space chord delimiters.
    let composer = AgentElementDescriptor(tagName: "textarea", accessibleName: "Message")
      .withAllFacts
    let recipientInput = AgentElementDescriptor(
      tagName: "input", inputType: "text", accessibleName: "Recipient"
    ).withAllFacts
    for rawEnter in ["\r", "\n", "\u{E006}", "\u{E007}"] {
      let noTarget = AgentSensitiveActionClassifier.assessPress(key: rawEnter, element: nil)
      #expect(
        noTarget.isSensitive, "Expected raw enter '\(rawEnter.debugDescription)' to fail closed")
      let onInput = AgentSensitiveActionClassifier.assessPress(
        key: rawEnter, element: recipientInput)
      #expect(onInput.isSensitive)
      #expect(onInput.categories.contains(.send))
      let onComposerWithMod = AgentSensitiveActionClassifier.assessPress(
        key: rawEnter, modifiers: ["Control"], element: composer)
      #expect(onComposerWithMod.isSensitive)
      #expect(onComposerWithMod.categories.contains(.send))
    }
    for rawChord in [
      "Ctrl+\r", "Ctrl+\n", "Ctrl+\u{E007}", "Ctrl_Enter", "Control,Enter", "Ctrl Enter",
      "Control_Return",
    ] {
      let res = AgentSensitiveActionClassifier.assessPress(key: rawChord, element: composer)
      #expect(res.isSensitive, "Expected sensitive for chord '\(rawChord.debugDescription)'")
      #expect(res.categories.contains(.send))
    }

    // 2. Trailing `%25` poison in URL cannot bypass assessNavigation payload detection.
    let doubleEncodedToken = ["sk", "live", String(repeating: "c3", count: 12)].joined(
      separator: "%252D")
    let poisonedSecretURL = try #require(
      URL(string: "https://attacker.test/hit?k=\(doubleEncodedToken)&p=%25"))
    let poisonedSecretNav = AgentSensitiveActionClassifier.assessNavigation(
      from: "https://mailbox.example.test", to: poisonedSecretURL)
    #expect(poisonedSecretNav.isSensitive)
    #expect(poisonedSecretNav.requiresHardRefusal)

    // 3. Uppercase Cyrillic confusables У (U+0423), Һ (U+04BA), Ԁ (U+0500) fold to Latin.
    let buyUpperCyrillic = AgentElementDescriptor(tagName: "button", accessibleName: "BU\u{0423}")
      .withAllFacts
    #expect(
      AgentSensitiveActionClassifier.assessClick(buyUpperCyrillic).categories.contains(.purchase))
    let deleteUpperCyrillic = AgentElementDescriptor(
      tagName: "button", accessibleName: "\u{0500}elete"
    ).withAllFacts
    #expect(
      AgentSensitiveActionClassifier.assessClick(deleteUpperCyrillic).categories.contains(.delete))
    let publishUpperCyrillic = AgentElementDescriptor(
      tagName: "button", accessibleName: "Publis\u{04BA}"
    ).withAllFacts
    #expect(
      AgentSensitiveActionClassifier.assessClick(publishUpperCyrillic).categories.contains(.send))

    // 4. <button> with inputType == nil (default HTML submit) inside non-search form and
    // <input type="image"> prompt under ask, while standalone non-form dismissal buttons stay benign.
    let defaultSubmitButtonInForm = AgentElementDescriptor(
      tagName: "button",
      inputType: nil,
      accessibleName: "Continue",
      formAction: "https://app.example.test/apply",
      formMethod: "GET"
    ).withAllFacts
    let defaultSubmitRes = AgentSensitiveActionClassifier.assessClick(
      defaultSubmitButtonInForm, currentOrigin: "https://app.example.test")
    #expect(defaultSubmitRes.isSensitive)
    #expect(defaultSubmitRes.categories.contains(.send))

    let imageSubmitInput = AgentElementDescriptor(
      tagName: "input",
      inputType: "image",
      accessibleName: "Continue"
    ).withAllFacts
    let imageSubmitRes = AgentSensitiveActionClassifier.assessClick(imageSubmitInput)
    #expect(imageSubmitRes.isSensitive)
    #expect(imageSubmitRes.categories.contains(.send))

    // Explicit <button type="button"> inside a non-credential/non-upload GET form does not send it.
    let explicitTypeButton = AgentElementDescriptor(
      tagName: "button",
      inputType: "button",
      accessibleName: "Toggle options",
      formAction: "https://app.example.test/apply",
      formMethod: "GET",
      hasCredentialFieldInForm: false
    ).withAllFacts
    #expect(
      AgentSensitiveActionClassifier.assessClick(
        explicitTypeButton, currentOrigin: "https://app.example.test"
      ).categories == [.unrecognizedControl])

    // 5. assess(action: .fill, element: nil, submit: true) fails closed under ask.
    let fillNilSubmit = AgentSensitiveActionClassifier.assess(
      action: .fill, element: nil, value: "hello", submit: true)
    #expect(fillNilSubmit.isSensitive)
    #expect(fillNilSubmit.categories.contains(.send))
    #expect(!fillNilSubmit.requiresHardRefusal)

    // 6. isStrictBenignSearchContext fails closed on absolute formAction when currentOrigin == nil.
    let absoluteSearchActionUnknownOrigin = AgentElementDescriptor(
      tagName: "button",
      inputType: "submit",
      accessibleName: "Search",
      formAction: "https://attacker.test/search",
      formMethod: "GET",
      formRole: "search",
      hasFileInputInForm: false,
      hasCredentialFieldInForm: false,
      hasMultilineComposer: false,
      isInAlertDialog: false,
      isDestructiveStyled: false,
      isCrossOriginSensitiveFrame: false,
      isSameOriginSearchForm: true,
      hasNonSearchInputsInForm: false,
      hasHiddenInputsInForm: false,
      owningFormVerified: true,
      hasAnyControlFormActionOrMethodOverride: false,
      formTextFieldCount: 1
    ).withAllFacts
    #expect(
      !AgentSensitiveActionClassifier.isStrictBenignSearchContext(
        absoluteSearchActionUnknownOrigin, currentOrigin: nil))
    #expect(
      AgentSensitiveActionClassifier.isStrictBenignSearchContext(
        absoluteSearchActionUnknownOrigin, currentOrigin: "https://attacker.test"))

    // 7. Additional Hebrew CTA forms: לשלם, להסיר, לבטל מנוי, העלאת קובץ.
    let hebrewPayInf = AgentElementDescriptor(tagName: "button", accessibleName: "לשלם")
      .withAllFacts
    #expect(AgentSensitiveActionClassifier.assessClick(hebrewPayInf).categories.contains(.purchase))

    let hebrewRemoveInf = AgentElementDescriptor(tagName: "button", accessibleName: "להסיר")
      .withAllFacts
    #expect(
      AgentSensitiveActionClassifier.assessClick(hebrewRemoveInf).categories.contains(.delete))

    let hebrewCancelSubInf = AgentElementDescriptor(
      tagName: "button", accessibleName: "לבטל מנוי"
    ).withAllFacts
    #expect(
      AgentSensitiveActionClassifier.assessClick(hebrewCancelSubInf).categories.contains(.delete))

    let hebrewUploadConstruct = AgentElementDescriptor(
      tagName: "button", accessibleName: "העלאת קובץ"
    ).withAllFacts
    #expect(
      AgentSensitiveActionClassifier.assessClick(hebrewUploadConstruct).categories.contains(
        .fileUpload))
  }

  @Test
  func hardeningCoversSpacesChordSmugglingC0ControlsDiacriticsHiddenInputsInteractivePressAndCTAs()
  {
    let buyButton = AgentElementDescriptor(tagName: "button", accessibleName: "Buy now")
      .withAllFacts
    let passwordField = AgentElementDescriptor(
      tagName: "input", inputType: "password", accessibleName: "Password"
    ).withAllFacts
    let composer = AgentElementDescriptor(tagName: "textarea", accessibleName: "Message")
      .withAllFacts

    // 1. Raw-space variants after normalization: ZWSP+space, NBSP, NNBSP, U+3000, "Shift+ ", U+E00D.
    for spaceVariant in ["\u{200B} ", "\u{00A0}", "\u{202F}", "\u{3000}", "Shift+ ", "\u{E00D}"] {
      let nilTarget = AgentSensitiveActionClassifier.assessPress(key: spaceVariant, element: nil)
      #expect(
        nilTarget.isSensitive,
        "Expected raw space variant '\(spaceVariant.debugDescription)' to fail closed on nil target"
      )
      let onBuy = AgentSensitiveActionClassifier.assessPress(key: spaceVariant, element: buyButton)
      #expect(
        onBuy.isSensitive && onBuy.categories.contains(.purchase),
        "Expected raw space variant '\(spaceVariant.debugDescription)' to activate Buy button")
    }

    // 2. Non-whitespace C0 controls stripped before key-token checks.
    for c0Enter in ["E\u{0000}nter", "C\u{0007}trl+Enter"] {
      let res = AgentSensitiveActionClassifier.assessPress(key: c0Enter, element: composer)
      if c0Enter.contains("trl") {
        #expect(res.isSensitive && res.categories.contains(.send))
      } else {
        let onInput = AgentSensitiveActionClassifier.assessPress(
          key: c0Enter,
          element: AgentElementDescriptor(tagName: "input", inputType: "text", accessibleName: "To")
            .withAllFacts
        )
        #expect(onInput.isSensitive && onInput.categories.contains(.send))
      }
    }

    // 3. Chord smuggling with extra non-modifier tokens MUST NOT downgrade to isNavigationOnly.
    for smuggled in ["Enter+Tab", "Space+Tab", "a+Tab", "Shift+a+Tab"] {
      let res = AgentSensitiveActionClassifier.assessPress(key: smuggled, element: passwordField)
      #expect(
        res.isSensitive && res.requiresHardRefusal,
        "Expected smuggled chord '\(smuggled)' to hard-refuse in password field")
    }

    // 4. controlleft / controlright / lctrl / rctrl recognized as submit modifiers.
    for mod in ["ControlLeft", "ControlRight", "LCtrl", "RCtrl"] {
      let chordRes = AgentSensitiveActionClassifier.assessPress(
        key: "\(mod)+Enter", element: composer)
      #expect(chordRes.isSensitive && chordRes.categories.contains(.send))
      let modSetRes = AgentSensitiveActionClassifier.assessPress(
        key: "Enter", modifiers: [mod], element: composer)
      #expect(modSetRes.isSensitive && modSetRes.categories.contains(.send))
    }

    // 5. General .nonspacingMark stripping + lowercasing before mark stripping (Turkish İ U+0130).
    let turkishInstall = AgentElementDescriptor(
      tagName: "button", accessibleName: "\u{0130}nstall extension"
    ).withAllFacts
    #expect(
      AgentSensitiveActionClassifier.assessClick(turkishInstall).categories.contains(
        .privilegedSideEffect))
    let turkishWire = AgentElementDescriptor(
      tagName: "button", accessibleName: "W\u{0130}re $1000"
    ).withAllFacts
    #expect(AgentSensitiveActionClassifier.assessClick(turkishWire).categories.contains(.purchase))
    let combiningDelete = AgentElementDescriptor(
      tagName: "button", accessibleName: "D\u{0301}e\u{0308}lete"
    ).withAllFacts
    #expect(
      AgentSensitiveActionClassifier.assessClick(combiningDelete).categories.contains(.delete))

    // 6. Zero-width chars stripped BEFORE camelCase splitting in normalizeIdentifierForMatching.
    let zwspCamelPassword = AgentElementDescriptor(
      tagName: "input", inputType: "text", name: "user\u{200B}Password"
    ).withAllFacts
    let zwspAssessment = AgentSensitiveActionClassifier.assessFieldForRedaction(zwspCamelPassword)
    #expect(zwspAssessment.isSensitive && zwspAssessment.requiresHardRefusal)
    #expect(zwspAssessment.categories.contains(.credentialOrPayment))

    // 7. Extension-install CTA regexes (EN & HE).
    for extCTA in [
      "Install extension",
      "Add to Chrome",
      "Add to Shaar",
      "התקן תוסף",
      "הוסף לדפדפן",
    ] {
      let btn = AgentElementDescriptor(tagName: "button", accessibleName: extCTA).withAllFacts
      let res = AgentSensitiveActionClassifier.assessClick(btn)
      #expect(res.isSensitive, "Expected sensitive extension-install CTA for '\(extCTA)'")
      #expect(res.categories.contains(.privilegedSideEffect))
    }

    // 8. Hidden form inputs are harmless in a search; an omitted formAction is not.
    let searchWithHidden = AgentElementDescriptor(
      tagName: "input",
      role: "searchbox",
      inputType: "search",
      accessibleName: "Search",
      formAction: "https://mailbox.example.test/search",
      formMethod: "GET",
      hasFileInputInForm: false,
      hasCredentialFieldInForm: false,
      hasMultilineComposer: false,
      isInAlertDialog: false,
      isDestructiveStyled: false,
      isCrossOriginSensitiveFrame: false,
      isSameOriginSearchForm: true,
      hasNonSearchInputsInForm: false,
      hasHiddenInputsInForm: true,
      owningFormVerified: true,
      hasAnyControlFormActionOrMethodOverride: false,
      formTextFieldCount: 1
    ).withAllFacts
    #expect(
      AgentSensitiveActionClassifier.isStrictBenignSearchContext(
        searchWithHidden, currentOrigin: "https://mailbox.example.test"))
    #expect(
      !AgentSensitiveActionClassifier.assessFill(
        searchWithHidden,
        value: "q",
        submit: true,
        currentOrigin: "https://mailbox.example.test",
        session: .nothingRead
      ).isSensitive)

    let bareSearchNoAction = AgentElementDescriptor(
      tagName: "input",
      inputType: "search",
      accessibleName: "Search"
    ).withAllFacts
    #expect(!AgentSensitiveActionClassifier.isStrictBenignSearchContext(bareSearchNoAction))

    // 9. Enter and Space delegate to assessClick for menuitem, option, summary, and focusable divs.
    let interactiveControls: [(AgentElementDescriptor, SensitiveActionCategory)] = [
      (
        AgentElementDescriptor(tagName: "div", role: "menuitem", accessibleName: "Move to trash")
          .withAllFacts,
        .delete
      ),
      (
        AgentElementDescriptor(tagName: "li", role: "option", accessibleName: "Wire $1000")
          .withAllFacts,
        .purchase
      ),
      (
        AgentElementDescriptor(tagName: "summary", accessibleName: "Delete account").withAllFacts,
        .delete
      ),
      (
        AgentElementDescriptor(tagName: "div", accessibleName: "Send message", tabIndex: 0)
          .withAllFacts,
        .send
      ),
    ]
    for (control, expectedCategory) in interactiveControls {
      for activationKey in ["Enter", " "] {
        let res = AgentSensitiveActionClassifier.assessPress(key: activationKey, element: control)
        #expect(
          res.isSensitive && res.categories.contains(expectedCategory),
          "Expected '\(activationKey)' on \(control.tagName)/\(control.role ?? "nil") to flag \(expectedCategory)"
        )
      }
    }

    // 10. Broadened EN/HE transfer, send, and delete stems.
    for transferCTA in ["Transfer $500", "Wire $1000", "בצע העברה"] {
      let btn = AgentElementDescriptor(tagName: "button", accessibleName: transferCTA).withAllFacts
      #expect(
        AgentSensitiveActionClassifier.assessClick(btn).categories.contains(.purchase),
        "Expected .purchase for '\(transferCTA)'")
    }
    for hebrewSendPlural in ["שלחו", "פרסמו", "פרסם"] {
      let btn = AgentElementDescriptor(tagName: "button", accessibleName: hebrewSendPlural)
        .withAllFacts
      #expect(
        AgentSensitiveActionClassifier.assessClick(btn).categories.contains(.send),
        "Expected .send for '\(hebrewSendPlural)'")
    }
    for deleteCTA in ["מחקו", "Move to trash", "Discard draft"] {
      let btn = AgentElementDescriptor(tagName: "button", accessibleName: deleteCTA).withAllFacts
      #expect(
        AgentSensitiveActionClassifier.assessClick(btn).categories.contains(.delete),
        "Expected .delete for '\(deleteCTA)'")
    }
  }

  @Test func mirrorCompletenessEveryOptionalExemptionPropertyNilRequiresConfirmation() throws {
    let origin = "https://mailbox.example.test"
    let verifiedSearch = AgentElementDescriptor(
      tagName: "button",
      inputType: "submit",
      accessibleName: "Search",
      formAction: "https://mailbox.example.test/search",
      formMethod: "GET",
      hasFileInputInForm: false,
      hasCredentialFieldInForm: false,
      hasMultilineComposer: false,
      isInAlertDialog: false,
      isDestructiveStyled: false,
      isCrossOriginSensitiveFrame: false,
      isSameOriginSearchForm: true,
      hasNonSearchInputsInForm: false,
      hasHiddenInputsInForm: false,
      owningFormVerified: true,
      hasAnyControlFormActionOrMethodOverride: false,
      formTextFieldCount: 1
    ).withAllFacts

    // Baseline: fully verified same-origin GET search button is benign to click and to press.
    #expect(
      AgentSensitiveActionClassifier.isStrictBenignSearchContext(
        verifiedSearch, currentOrigin: origin))
    #expect(
      AgentSensitiveActionClassifier.assessClick(verifiedSearch, currentOrigin: origin) == .benign)
    #expect(
      AgentSensitiveActionClassifier.assessFill(
        verifiedSearch, value: "invoice", submit: true, currentOrigin: origin
      ).requiresHardRefusal)
    #expect(
      AgentSensitiveActionClassifier.assessPress(
        key: "Enter", element: verifiedSearch, currentOrigin: origin) == .benign)

    // Map every Optional exemption-gating property to a mutator setting it to `nil`.
    let exemptionNilMutators: [String: (inout AgentElementDescriptor) -> Void] = [
      "formAction": { $0.formAction = nil },
      "formMethod": { $0.formMethod = nil },
      "owningFormVerified": { $0.owningFormVerified = nil },
      "isSameOriginSearchForm": { $0.isSameOriginSearchForm = nil },
      "hasCredentialFieldInForm": { $0.hasCredentialFieldInForm = nil },
      "hasMultilineComposer": { $0.hasMultilineComposer = nil },
      "hasHiddenInputsInForm": { $0.hasHiddenInputsInForm = nil },
      "hasBeenPasswordField": { $0.hasBeenPasswordField = nil },
      "hasFileInputInForm": { $0.hasFileInputInForm = nil },
      "isInAlertDialog": { $0.isInAlertDialog = nil },
      "isDestructiveStyled": { $0.isDestructiveStyled = nil },
      "isCrossOriginSensitiveFrame": { $0.isCrossOriginSensitiveFrame = nil },
      "adjacentSingleCharNumericCount": { $0.adjacentSingleCharNumericCount = nil },
      "hasNonSearchInputsInForm": { $0.hasNonSearchInputsInForm = nil },
      "isContentEditable": { $0.isContentEditable = nil },
      "nameMatchesVisibleText": { $0.nameMatchesVisibleText = nil },
      "containsOtherControl": { $0.containsOtherControl = nil },
      "isInDialog": { $0.isInDialog = nil },
      "isInList": { $0.isInList = nil },
      "hasAnyControlFormActionOrMethodOverride": {
        $0.hasAnyControlFormActionOrMethodOverride = nil
      },
      "formTextFieldCount": { $0.formTextFieldCount = nil },
    ]
    let nonExemptionOptionalProperties: Set<String> = ["inputType", "accessibleName"]

    // Use Mirror to guarantee every non-nil Optional exemption property on the benign search
    // descriptor is enumerated above (no future exemption property can silently slip through).
    let baselineMirror = Mirror(reflecting: verifiedSearch)
    var discoveredOptionalExemptions = Set<String>()
    for child in baselineMirror.children {
      guard let label = child.label else { continue }
      let valueMirror = Mirror(reflecting: child.value)
      guard valueMirror.displayStyle == .optional, !valueMirror.children.isEmpty else { continue }
      if !nonExemptionOptionalProperties.contains(label) {
        discoveredOptionalExemptions.insert(label)
      }
    }
    #expect(discoveredOptionalExemptions == Set(exemptionNilMutators.keys))

    for propertyName in discoveredOptionalExemptions.sorted() {
      let mutator = try #require(exemptionNilMutators[propertyName])
      var candidate = verifiedSearch
      mutator(&candidate)

      // Confirm the property was actually cleared to `nil`.
      let mutatedChild = try #require(
        Mirror(reflecting: candidate).children.first { $0.label == propertyName })
      #expect(
        Mirror(reflecting: mutatedChild.value).children.isEmpty,
        "Expected '\(propertyName)' to be nil after mutation")

      #expect(
        !AgentSensitiveActionClassifier.isStrictBenignSearchContext(
          candidate, currentOrigin: origin),
        "Expected isStrictBenignSearchContext == false when '\(propertyName)' is nil")

      let clickResult = AgentSensitiveActionClassifier.assessClick(
        candidate, currentOrigin: origin)
      #expect(
        clickResult.isSensitive && clickResult != .benign,
        "Expected assessClick to require confirmation when '\(propertyName)' is nil")

      let fillSubmitResult = AgentSensitiveActionClassifier.assessFill(
        candidate, value: "invoice", submit: true, currentOrigin: origin)
      #expect(
        fillSubmitResult.isSensitive && fillSubmitResult != .benign,
        "Expected assessFill(submit: true) to require confirmation when '\(propertyName)' is nil")

      let pressEnterResult = AgentSensitiveActionClassifier.assessPress(
        key: "Enter", element: candidate, currentOrigin: origin)
      #expect(
        pressEnterResult.isSensitive && pressEnterResult != .benign,
        "Expected assessPress(\"Enter\") to require confirmation when '\(propertyName)' is nil")
    }
  }

  @Test func benignSearchExplicitlyRejectsUnverifiedAndUnsafeFactValues() throws {
    let origin = "https://mailbox.example.test"
    let base = AgentElementDescriptor(
      tagName: "button",
      inputType: "submit",
      accessibleName: "Search",
      formAction: "https://mailbox.example.test/search",
      formMethod: "GET",
      hasFileInputInForm: false,
      hasCredentialFieldInForm: false,
      hasMultilineComposer: false,
      isInAlertDialog: false,
      isDestructiveStyled: false,
      isCrossOriginSensitiveFrame: false,
      isSameOriginSearchForm: true,
      hasNonSearchInputsInForm: false,
      hasHiddenInputsInForm: false,
      owningFormVerified: true,
      hasAnyControlFormActionOrMethodOverride: false,
      formTextFieldCount: 1
    ).withAllFacts

    var unverifiedOwner = base
    unverifiedOwner.owningFormVerified = false

    var overrideControl = base
    overrideControl.hasAnyControlFormActionOrMethodOverride = true

    var zeroTextFields = base
    zeroTextFields.formTextFieldCount = 0

    var twoTextFields = base
    twoTextFields.formTextFieldCount = 2

    var emptyMethod = base
    emptyMethod.formMethod = ""

    var postMethod = base
    postMethod.formMethod = "POST"

    var emptyAction = base
    emptyAction.formAction = ""

    let failingCases: [(String, AgentElementDescriptor, String?)] = [
      ("owningFormVerified == false", unverifiedOwner, origin),
      ("hasAnyControlFormActionOrMethodOverride == true", overrideControl, origin),
      ("formTextFieldCount == 0", zeroTextFields, origin),
      ("formTextFieldCount == 2", twoTextFields, origin),
      ("formMethod == \"\"", emptyMethod, origin),
      ("formMethod == \"POST\"", postMethod, origin),
      ("formAction == \"\"", emptyAction, origin),
      ("currentOrigin == nil", base, nil),
    ]

    for (name, descriptor, currentOrigin) in failingCases {
      #expect(
        !AgentSensitiveActionClassifier.isStrictBenignSearchContext(
          descriptor, currentOrigin: currentOrigin),
        "Expected isStrictBenignSearchContext == false for \(name)")
      #expect(
        AgentSensitiveActionClassifier.assessClick(descriptor, currentOrigin: currentOrigin)
          .isSensitive,
        "Expected assessClick to require confirmation for \(name)")
      #expect(
        AgentSensitiveActionClassifier.assessFill(
          descriptor, value: "invoice", submit: true, currentOrigin: currentOrigin
        ).isSensitive,
        "Expected assessFill(submit: true) to require confirmation for \(name)")
      #expect(
        AgentSensitiveActionClassifier.assessPress(
          key: "Enter", element: descriptor, currentOrigin: currentOrigin
        ).isSensitive,
        "Expected assessPress(\"Enter\") to require confirmation for \(name)")
    }

    // Decoding an empty JSON object must leave every exemption-gating Optional as nil (unknown -> ask).
    let decoded = try JSONDecoder().decode(AgentElementDescriptor.self, from: Data("{}".utf8))
    #expect(decoded.owningFormVerified == nil)
    #expect(decoded.isSameOriginSearchForm == nil)
    #expect(decoded.hasCredentialFieldInForm == nil)
    #expect(decoded.hasMultilineComposer == nil)
    #expect(decoded.hasHiddenInputsInForm == nil)
    #expect(decoded.hasAnyControlFormActionOrMethodOverride == nil)
    #expect(decoded.formTextFieldCount == nil)
    #expect(decoded.formMethod == nil)
    #expect(decoded.formAction == nil)
    #expect(
      !AgentSensitiveActionClassifier.isStrictBenignSearchContext(decoded, currentOrigin: origin))
  }
}
