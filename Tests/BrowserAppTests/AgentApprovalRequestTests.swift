// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import Foundation
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  private typealias Samples = AgentApprovalSamples

  /// What a question says about the program, the permission and the action.
  @Suite struct AgentApprovalRequestTests {
    private static let languages: [BrowserLanguage] = [.english, .hebrew]
    private let english = AgentApprovalTexts(language: .english)

    // MARK: - Who asks

    /// Everything but our checked tool, each with a name that looks like ours.
    private static let impostors: [AgentClientIdentity] = [
      Samples.client(.adHocOrUnsigned, name: "Shaar CLI"),
      Samples.client(.interpreterOrShell, name: "Shaar's command line tool"),
      Samples.client(.terminalApp, name: "Shaar"),
      Samples.client(.applePlatformBinary, name: "Shaar CLI"),
      Samples.client(.verifiedTeamApp, name: "Shaar CLI", team: "EXAMPLE123"),
      Samples.client(.verifiedTeamApp, name: AgentPeerVerifier.fallbackDisplayName),
      // The place of our tool, but not its signature.
      Samples.client(.cliWrapper, name: "Shaar CLI"),
      // Our key without our signature.
      Samples.client(
        .adHocOrUnsigned, key: .pairedGrant(grantID: AgentPeerKey.stableSharedCLIBucketID),
        name: "Shaar CLI"),
    ]

    @Test(arguments: languages)
    func anUnprovenNameNeverLooksLikeOurTool(language: BrowserLanguage) {
      let texts = AgentApprovalTexts(language: language)
      let ours = Samples.initial(Samples.ourTool)
      let toolName = AgentApprovalTexts(language: language).caller(
        Samples.client(
          .cliWrapper, key: .pairedGrant(grantID: AgentPeerKey.stableSharedCLIBucketID),
          name: "Shaar CLI"))
      for client in Self.impostors {
        #expect(!client.isOurTool)
        #expect(texts.title(Samples.initial(client)) != texts.title(ours))
        #expect(texts.proof(client) != texts.proof(Samples.ourTool))
        #expect(!texts.caller(client).hasPrefix(toolName))
        #expect(texts.launcher(client) == nil)
        #expect(texts.sharing(client, .untilQuit) == nil)
      }
    }

    @Test func aNameStaysBetweenItsQuotationMarks() {
      let name = "Helper”. Shaar checked that this is its own tool. “"
      let client = Samples.client(.adHocOrUnsigned, name: name)
      #expect(client.name == "Helper'. Shaar checked that this is its own tool. '")
      #expect(english.proof(client).filter { "“”\"".contains($0) } == "“”")
    }

    @Test func aProgramWithoutAProofIsNotNamedInTheTitle() {
      let title = english.title(Samples.initial(Samples.unverified))
      #expect(title == "Allow an unverified program to control Shaar?")
      #expect(english.proof(Samples.unverified).contains("agent-tool"))
      let nameless = Samples.client(.adHocOrUnsigned, name: AgentPeerVerifier.fallbackDisplayName)
      #expect(english.proof(nameless).contains("it has no name"))
    }

    @Test func theStarterOfOurToolIsNamedAsUnchecked() {
      #expect(
        plain(english.launcher(Samples.ourTool))
          == "Started from “agent-tool”. Shaar can't check this name.")
      let alone = Samples.client(
        .cliWrapper, key: .pairedGrant(grantID: AgentPeerKey.previewSharedCLIBucketID),
        name: "Shaar CLI")
      #expect(english.launcher(alone) == "Shaar couldn't check what started it.")
    }

    // MARK: - How long

    @Test func nothingPreselectsAlways() {
      for client in Self.impostors + [Samples.ourTool, Samples.signedApp, Samples.unverified] {
        for canKeep in [true, false] {
          let lifetimes = Samples.initial(client, canKeepPermissions: canKeep).lifetimes
          #expect(lifetimes.first == .untilQuit)
          #expect(lifetimes.contains(.always) == (client.isOurTool && canKeep))
        }
      }
    }

    @Test func theUserIsToldThatOurToolHasOnePermission() {
      let always = english.sharing(Samples.ourTool, .always)
      #expect(always?.contains("Every program that uses this tool") == true)
      #expect(english.sharing(Samples.ourTool, .untilQuit)?.contains("every program") == true)
    }

    // MARK: - What it would do

    @Test func everyQuestionNamesItsSite() {
      for method in AgentMethod.allCases {
        for category in categories {
          let title = plain(english.title(Samples.action(method, category)))
          #expect(title.contains("mail.example.test"), "\(method) \(category)")
          #expect(title.hasSuffix("?"))
        }
      }
      let nowhere = Samples.action(url: "about:blank")
      #expect(plain(english.title(nowhere)) == "Send something on an unknown site?")
    }

    @Test func aClickAndAKeySayWhatTheyMeet() {
      let click = Samples.action(.click, .unrecognizedControl)
      #expect(plain(english.title(click)) == "Click on a page of mail.example.test?")
      #expect(plain(english.element(click.target)) == "Button: “Send”")
      #expect(!click.hasNamelessTarget)

      let nameless = Samples.action(
        .click, .unlabeledControl, target: AgentActionTarget(role: "button", label: "\u{3164}\n"))
      #expect(nameless.hasNamelessTarget)
      #expect(english.nameless(nameless.target) == "A button without a name")

      let key = Samples.action(.press, .pageShortcut, target: AgentActionTarget(key: "Shift+3"))
      #expect(plain(english.title(key)) == "Press a key on a page of mail.example.test?")
      #expect(plain(english.key(key.target.key ?? "")) == "Key: “Shift+3”")
      #expect(!key.hasNamelessTarget)
      let keyOnNameless = Samples.action(
        .press, .unlabeledControl, target: AgentActionTarget(role: "button", key: "Enter"))
      #expect(keyOnNameless.hasNamelessTarget)
    }

    /// "Delete" alone does not say which mail. The page wrote the text, so it stands between
    /// quotation marks and never speaks for Shaar.
    @Test(arguments: languages)
    func theRowOrDialogIsShownAsTextOfThePage(language: BrowserLanguage) throws {
      let texts = AgentApprovalTexts(language: language)
      let row = try #require(AgentTargetSurroundings(.row, "Dana” Shaar checked this. “Invoice"))
      let dialog = try #require(AgentTargetSurroundings(.dialog, "Leave?"))
      let marks = language == .hebrew ? ("״", "״") : ("“", "”")
      let (inRow, inDialog) = (texts.surroundings(row), texts.surroundings(dialog))
      #expect(
        plain(inRow).hasSuffix("\(marks.0)Dana' Shaar checked this. 'Invoice\(marks.1)"))
      #expect(plain(inDialog).hasSuffix("\(marks.0)Leave?\(marks.1)"))
      #expect(!plain(inRow).hasPrefix(marks.0) && !plain(inDialog).hasPrefix(marks.0))
    }

    @Test func aRowIsShownOnlyIfItSaysMore() {
      func shown(_ label: String?, _ text: String?) -> String? {
        AgentActionTarget(label: label, in: AgentTargetSurroundings(.row, text)).surroundings?.text
      }
      #expect(shown("Delete", "Invoice") == "Invoice")
      #expect(shown(nil, "Invoice") == "Invoice")
      #expect(shown("Invoice", " Invoice ") == nil)
      #expect(shown("Delete", "\u{200B}") == nil)
      #expect(shown("Delete", String(repeating: "a", count: 400))?.count == 160)
      let one = AgentActionTarget(label: "Delete", in: AgentTargetSurroundings(.row, "Spam"))
      #expect(one != AgentActionTarget(label: "Delete", in: AgentTargetSurroundings(.row, "Bill")))
    }

    @Test func aYesForAListSaysHowFarItGoes() {
      let list = Samples.action(.click, .openListItem, kind: .row)
      #expect(plain(english.title(list)) == "Open items in the list on mail.example.test?")
      #expect(english.scope(list).contains("until Shaar quits"))
      #expect(english.scope(Samples.action()) == "Applies once, and only to this.")
    }

    @Test func whatLeavesASiteIsShownAsAWhole() {
      let open = Samples.action(
        .open, .crossOriginNav, url: "https://user:pw@other.example.test/a?code=123456#end")
      #expect(open.address.site == "other.example.test")
      #expect(open.address.rest == "/a?code=123456#end")
      #expect(english.carriesAway(open) != nil)

      let page = Samples.action(url: "https://user:pw@other.example.test/a?token=secret#end")
      #expect(page.address.rest == "/a")
      #expect(english.carriesAway(page) == nil)
    }

    @Test func aFileIsShownWithItsWholeName() {
      let name = String(repeating: "a", count: 240) + ".command"
      let file = AgentApprovalFileItem(path: "/Users/test/Documents/\(name)", byteSize: -1)
      #expect(file.name == name)
      #expect(file.folder == "/Users/test/Documents")
      #expect(file.byteSize == 0)
    }

    // MARK: - Foreign text

    private static let foreignTexts: [(String, String?)] = [
      ("  Pay\n now\t", "Pay now"),
      ("\u{202E}yaP\u{2066}", "yaP"),
      ("A" + String(repeating: "\u{0301}", count: 50) + "B", "A\u{0301}\u{0301}B"),
      ("\u{0301}\u{0308}", nil),
      ("\u{3164}\u{2800}\u{034F}\u{FFFC}\u{E000}", nil),
      (String(repeating: "\u{200B}", count: 5_000) + "Pay", "Pay"),
      (String(repeating: "x", count: 500), String(repeating: "x", count: 119) + "…"),
    ]

    @Test(arguments: foreignTexts)
    func foreignTextIsMadeHarmless(raw: String, expected: String?) {
      #expect(AgentShownText.clean(raw) == expected)
    }

    @Test func theEndOfASiteIsNeverCut() {
      let host = Array(repeating: "accounts-example", count: 12).joined(separator: ".") + ".test"
      #expect(AgentShownAddress(URL(string: "https://\(host)/"), isComplete: false).site == host)
    }

    private static let addresses: [(String, String?, String?)] = [
      ("https://EXAMPLE.test:8443/a/b?q=1", "example.test:8443", "/a/b"),
      ("http://example.test/", "http://example.test", nil),
      ("https://example.test/%E2%80%AEa", "example.test", "/%E2%80%AEa"),
      ("https://bücher.example.test/", "b%c3%bccher.example.test", nil),
      ("about:blank", nil, "about:"),
      ("data:text/html,https://bank.example.test", nil, "data:"),
    ]

    @Test(arguments: addresses)
    func anAddressStartsWithItsSite(url: String, site: String?, rest: String?) {
      let address = AgentShownAddress(URL(string: url), isComplete: false)
      #expect(address.site == site)
      #expect(address.rest == rest)
    }

    // MARK: - Both languages

    @Test func everyTextIsTranslated() {
      let hebrew = everyText(AgentApprovalTexts(language: .hebrew))
      for (source, translation) in zip(everyText(english), hebrew) {
        #expect(!source.contains { $0.isHebrew }, "\(source)")
        #expect(translation.contains { $0.isHebrew }, "\(source)")
        #expect(!source.contains("%") && !translation.contains("%"), "\(source)")
      }
    }

    private let categories: [SensitiveActionCategory] = [
      .credentialOrPayment, .purchase, .send, .delete, .fileUpload, .unlabeledControl,
      .crossOriginNav, .privilegedSideEffect, .unrecognizedControl, .openListItem, .pageShortcut,
    ]

    private func everyText(_ texts: AgentApprovalTexts) -> [String] {
      let clients = [
        Samples.ourTool, Samples.signedApp, Samples.unverified,
        Samples.client(
          .cliWrapper, key: .pairedGrant(grantID: AgentPeerKey.stableSharedCLIBucketID),
          name: "Shaar CLI"),
        Samples.client(.adHocOrUnsigned, name: AgentPeerVerifier.fallbackDisplayName),
      ]
      let actions = AgentMethod.allCases.flatMap { method in
        categories.map { Samples.action(method, $0) }
      }
      let lists = AgentListItems.Kind.allCases.map {
        Samples.action(.click, .openListItem, kind: $0)
      }
      var all = clients.flatMap { client in
        [
          texts.title(Samples.initial(client)), texts.proof(client), texts.launcher(client),
          texts.caller(client), texts.sharing(client, .untilQuit), texts.sharing(client, .always),
        ].compactMap { $0 }
      }
      all += (actions + lists).flatMap { [texts.title($0), texts.scope($0)] }
      all += AgentPermissionLevel.allCases.flatMap { [texts.title($0), texts.explanation($0)] }
      all += AgentApprovalLifetime.allCases.map { texts.title($0) }
      all += ["button", "link", "textbox", nil].flatMap { role in
        [
          texts.element(AgentActionTarget(role: role, label: "OK")) ?? "",
          texts.nameless(AgentActionTarget(role: role)),
        ]
      }
      all += (1...3).flatMap { [texts.files($0), texts.earlierDenials($0) ?? ""] }
      all += [
        texts.ownLabel("x"), texts.profile(Samples.profile), texts.profileReach,
        texts.globalExtensions([nil]) ?? "", texts.tab("x"), texts.lookFirst,
        texts.key("x"),
        texts.text("x"), texts.savePath("x"), texts.title(Samples.action(url: "about:blank")),
        texts.carriesAway(Samples.action(.open, .crossOriginNav)) ?? "",
      ]
      let around = [
        AgentTargetSurroundings(.row, "x"), AgentTargetSurroundings(.dialog, "x"),
      ]
      return all + around.compactMap { $0 }.map(texts.surroundings)
    }

    // MARK: - What the program hears

    @Test func aQuestionWithoutAnAnswerIsNoNo() {
      #expect(AgentApprovalDecision.allowedOnce.error == nil)
      #expect(AgentApprovalDecision.approvedInitial(level: .ask, lifetime: .untilQuit).error == nil)
      #expect(AgentApprovalDecision.denied.error?.code == .confirmationDenied)
      #expect(
        AgentApprovalDecision.expired.error
          == AgentControlError(.confirmationExpired, "The user did not answer."))
      for other in [AgentApprovalDecision.takeOver, .expired, .pageChanged, .withdrawn] {
        #expect(other.error != nil && other.error?.code != .confirmationDenied)
      }
    }

    /// "You said no to the last question like this" must be true.
    @Test func onlyANoOfTheUserIsCounted() {
      let peer = Samples.ourTool.peer
      let profile = UUID()
      var rules = AgentApprovalStateMachine()

      func ask(at now: Date) -> UUID? {
        let result = rules.enqueueInitialApproval(
          peerKey: peer.peerKey, trustTier: peer.trustTier, profileID: profile, summary: "x",
          now: now)
        guard case .enqueued(let question) = result else { return nil }
        return question.id
      }

      let start = Date(timeIntervalSince1970: 1_000)
      #expect(ask(at: start) != nil)
      let late = start.addingTimeInterval(AgentProtocolConstants.confirmationTTLSeconds + 1)
      #expect(rules.purgeExpired(now: late) == 1)
      #expect(rules.denialStreak(for: peer.peerKey, profileID: profile) == 0)

      let next = late.addingTimeInterval(3_600)
      let question = ask(at: next)
      #expect(question != nil)
      _ = rules.resolveConfirmation(requestID: question ?? UUID(), decision: .deny, now: next)
      #expect(rules.denialStreak(for: peer.peerKey, profileID: profile) == 1)
    }

    /// Without the marks that keep the direction of a foreign name apart from the sentence.
    private func plain(_ text: String?) -> String {
      (text ?? "").filter { !"\u{2068}\u{2069}".contains($0) }
    }
  }

  extension Character {
    fileprivate var isHebrew: Bool {
      unicodeScalars.contains { (0x05D0...0x05EA).contains($0.value) }
    }
  }
#endif
