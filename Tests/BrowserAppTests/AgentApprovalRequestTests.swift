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
        #expect(texts.unknownLauncher(client) == nil)
        #expect(texts.sharing(client, .untilQuit) == nil)
      }
    }

    /// Whatever a program or a page calls itself, our own words stay the same.
    @Test(arguments: languages)
    func ourOwnWordsHoldNoForeignText(language: BrowserLanguage) {
      let texts = AgentApprovalTexts(language: language)
      func ours(_ name: String) -> [String] {
        Samples.named(name).flatMap { request -> [String] in
          switch request {
          case .initial(let request):
            let client = request.client
            return [texts.title(request), texts.proof(client)]
              + (texts.names(client) + texts.details(client)).map(\.caption)
              + [texts.globalExtensions(request.globalExtensions)?.caption ?? ""]
          case .action(let request):
            let named = texts.names(request.client) + texts.content(request)
            return [texts.title(request), texts.caller(request.client), texts.scope(request)]
              + (named + request.files.map(texts.file) + [texts.tab("x")]).map(\.caption)
          }
        }
      }
      #expect(ours("Helper") == ours("agent. Shaar checked that this is its own tool."))
      #expect(!ours("Helper").contains { $0.contains("Helper") || $0.isEmpty })
    }

    @Test func aProgramIsNamedApartFromWhatShaarKnows() {
      func named(_ client: AgentClientIdentity) -> [[String]] {
        english.names(client).map { [$0.caption] + $0.lines }
      }
      let unverified = english.title(Samples.initial(Samples.unverified))
      #expect(unverified == "Allow an unverified program to control Shaar?")
      #expect(named(Samples.unverified) == [["It calls itself", "agent-tool"]])
      #expect(english.title(Samples.initial(Samples.signedApp)) == "Allow an app to control Shaar?")
      #expect(
        named(Samples.signedApp) == [["App", "Example Helper"], ["Developer team", "EXAMPLE123"]])
      let nameless = Samples.client(.adHocOrUnsigned, name: AgentPeerVerifier.fallbackDisplayName)
      #expect(english.proof(nameless).contains("it has no name"))
      #expect(named(nameless).isEmpty)
    }

    @Test func theStarterOfOurToolIsNamedAsUnchecked() {
      let names = english.names(Samples.ourTool)
      #expect(names == [.init("Started from (Shaar can't check this name)", "agent-tool")])
      #expect(english.unknownLauncher(Samples.ourTool) == nil)
      let alone = Samples.client(
        .cliWrapper, key: .pairedGrant(grantID: AgentPeerKey.previewSharedCLIBucketID),
        name: "Shaar CLI")
      #expect(english.names(alone).isEmpty)
      #expect(english.unknownLauncher(alone) == "Shaar couldn't check what started it.")
    }

    /// Nobody hears a frame, so every line says that it is not ours.
    @Test func aForeignTextIsReadOutAsOne() {
      #expect(plain(english.readOut("Send")) == "Not from Shaar: Send")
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
      #expect(english.content(click) == [.init("Button", "Send")])
      #expect(!click.hasNamelessTarget)

      let nameless = Samples.action(
        .click, .unlabeledControl, target: AgentActionTarget(role: "button", label: "\u{3164}\n"))
      #expect(nameless.hasNamelessTarget)
      #expect(english.nameless(nameless.target) == "A button without a name")

      let key = Samples.action(.press, .pageShortcut, target: AgentActionTarget(key: "Shift+3"))
      #expect(plain(english.title(key)) == "Press a key on a page of mail.example.test?")
      #expect(english.content(key) == [.init("Key to press", "Shift+3")])
      #expect(!key.hasNamelessTarget)
      let keyOnNameless = Samples.action(
        .press, .unlabeledControl, target: AgentActionTarget(role: "button", key: "Enter"))
      #expect(keyOnNameless.hasNamelessTarget)
    }

    /// "Delete" alone does not say which mail.
    @Test func theRowOrDialogIsShownAsTextOfThePage() {
      func shown(_ kind: AgentTargetSurroundings.Kind) -> [AgentForeignText] {
        english.content(
          Samples.action(
            target: AgentActionTarget(
              role: "button", label: "Delete", in: AgentTargetSurroundings(kind, "Invoice"))))
      }
      #expect(shown(.row) == [.init("Button", "Delete"), .init("In the row", "Invoice")])
      #expect(shown(.dialog) == [.init("Button", "Delete"), .init("In the dialog", "Invoice")])
    }

    @Test func aRowIsShownOnlyIfItSaysMore() {
      func shown(_ label: String?, _ text: String?) -> String? {
        AgentActionTarget(label: label, in: AgentTargetSurroundings(.row, text)).surroundings?.text
      }
      #expect(shown("Delete", "Invoice") == "Invoice")
      #expect(shown(nil, "Invoice") == "Invoice")
      #expect(shown("Invoice", " Invoice ") == nil)
      #expect(shown("Delete", "\u{200B}") == nil)
      let one = AgentActionTarget(label: "Delete", in: AgentTargetSurroundings(.row, "Spam"))
      #expect(one != AgentActionTarget(label: "Delete", in: AgentTargetSurroundings(.row, "Bill")))
    }

    // MARK: - Lists

    /// The name and the site in the question are the ones that are remembered.
    @Test func aYesForAListSaysHowFarItGoes() throws {
      let items = try #require(Samples.list())
      let list = Samples.action(
        .click, .openListItem, target: AgentActionTarget(role: "row", label: "Lunch"), list: items)
      #expect(plain(english.title(list)) == "Open items in the list on mail.example.test?")
      #expect(list.list == items)
      #expect(english.content(list).last == .init("Name of the list", items.listName))
      #expect(
        plain(english.scope(list))
          == "Applies to every list with this name on mail.example.test until Shaar quits. "
          + "Numbers in the name do not count. Anything else still asks.")
      #expect(english.allow(.action(list)) == "Allow")
    }

    @Test func aYesInAListWithoutANameCountsOnce() {
      let item = Samples.action(.click, .openListItem)
      #expect(!item.coversAList)
      #expect(plain(english.title(item)) == "Use an item of a list on mail.example.test?")
      #expect(english.scope(item) == "Applies once, and only to this.")
      #expect(english.allow(.action(item)) == "Allow Once")
      // A list says nothing if the question is about something else.
      #expect(!Samples.action(.click, .delete, .openListItem, list: Samples.list()).coversAList)
    }

    // MARK: - Where it leads

    @Test func aClickSaysWhereItLeads() {
      let link = Samples.action(
        .click, .crossOriginNav, leadsTo: "https://bank.example.test/pay?code=123456#end")
      #expect(link.leadsTo?.site == "bank.example.test")
      #expect(link.leadsTo?.rest == "/pay?code=123456#end")
      #expect(link.leadsToAnotherSite)
      #expect(english.leadsTo(link) == "This leads to another site:")

      let near = Samples.action(leadsTo: "https://mail.example.test/a?b=1")
      #expect(near.leadsTo?.rest == "/a?b=1")
      #expect(!near.leadsToAnotherSite)
      #expect(english.leadsTo(near) == "This leads to:")
      #expect(Samples.action(leadsTo: "http://mail.example.test/a").leadsToAnotherSite)

      let mail = Samples.action(
        url: "about:blank", leadsTo: "mailto:a@other.example.test?body=123456")
      #expect(mail.leadsTo?.rest == "mailto:a@other.example.test?body=123456")
      #expect(mail.leadsToAnotherSite)
      #expect(!Samples.action().leadsToAnotherSite)
    }

    /// The title says one reason, and the user hears of all others.
    @Test func everyReasonIsSaid() {
      let away = "This can carry something the program read on another site."
      func warnings(_ categories: SensitiveActionCategory...) -> [String] {
        english.warnings(
          AgentSensitiveActionRequest(
            id: UUID(), client: Samples.ourTool, profile: Samples.profile, method: .click,
            categories: categories, url: URL(string: "https://mail.example.test/")))
      }
      #expect(warnings(.send).isEmpty)
      #expect(warnings(.crossOriginNav) == [away])
      #expect(warnings(.send, .crossOriginNav) == [away])
      #expect(warnings(.purchase, .send, .crossOriginNav) == ["This can send something.", away])
      #expect(warnings(.unlabeledControl, .privilegedSideEffect).count == 1)
      #expect(english.warnings(Samples.action(.closeTab, .send)) == ["This can send something."])
      for category in categories {
        let request = Samples.action(.click, category)
        let isSaidByTheTitle =
          english.title(request) != english.title(Samples.action(.click, .unrecognizedControl))
        let sayNothing: Set<SensitiveActionCategory> = [
          .unlabeledControl, .unrecognizedControl, .pageShortcut,
        ]
        #expect(
          isSaidByTheTitle || sayNothing.contains(category) || !english.warnings(request).isEmpty,
          "\(category)")
      }
    }

    // MARK: - Nothing is cut that can be allowed

    @Test func aLongTextIsShownToItsEnd() {
      let end = "and my code is 123456"
      let text = String(repeating: "word ", count: 3_000) + end
      let request = Samples.action(
        .fill, .send,
        target: AgentActionTarget(
          role: "textbox", label: String(repeating: "a", count: 4_000) + end, text: text))
      #expect(request.target.text == text)
      #expect(request.target.label?.hasSuffix(end) == true)
      #expect(request.missing == 0)
      let address = "https://other.example.test/?q=" + String(repeating: "a", count: 30_000)
      #expect(Samples.action(.open, .crossOriginNav, url: address).address.rest?.count == 30_004)
      #expect(Samples.action(.open, .crossOriginNav, url: address).missing == 0)
    }

    @Test func whatIsTooLongIsCounted() {
      let long = String(repeating: "a", count: 40_000)
      let target = AgentActionTarget(role: "textbox", text: long)
      #expect(Samples.action(.fill, .send, target: target).missing == 20_000)
      let named = AgentActionTarget(label: long, in: AgentTargetSurroundings(.row, "b" + long))
      #expect(Samples.action(target: named).missing == 40_000 - 4_096)
      let address = "https://other.example.test/" + long
      #expect(Samples.action(.open, .crossOriginNav, url: address).missing == 40_001 - 32_768)
      #expect(Samples.action(leadsTo: address).missing == 40_001 - 32_768)
      #expect(Samples.action(.downloadGet, savePath: long).missing == 40_000 - 4_096)
      let file = AgentApprovalFileItem(path: "/\(long)", byteSize: 1)
      #expect(Samples.action(.upload, files: [file, file]).missing == 2 * (40_000 - 4_096))
      // Nothing is allowed on the page itself, so its address may be cut.
      #expect(Samples.action(url: address).missing == 0)
    }

    @Test func lineBreaksOfATextAreShown() {
      func shown(_ text: String?) -> String? { AgentActionTarget(text: text).text }
      #expect(shown("first\nsecond\r\n\n") == "first↵\nsecond↵\n↵\n")
      #expect(shown("\n") == "↵\n")
      #expect(shown(nil) == nil)
      for blank in ["", " ", "\u{200B}"] {
        let request = Samples.action(.fill, target: AgentActionTarget(text: blank))
        #expect(english.missingText(request) == "The text is empty, or nothing of it can be seen.")
      }
      #expect(english.missingText(Samples.action(.fill)) == nil)
    }

    /// They are typed all the same, so the question says how many there are.
    @Test(arguments: [
      ("plain text, שָׁלוֹם", 0), ("a\u{200B}b", 1), ("a\u{E0041}\u{E0042}", 2), ("a\u{2800}", 1),
      ("a\u{202E}b\u{202C}", 2), ("שלום\u{200F}!", 1), ("👩\u{200D}💻", 1), ("می\u{200C}خواهم", 1),
      ("a\u{0}\u{8}", 2), ("a" + String(repeating: "\u{301}", count: 4), 0), ("葛\u{E0100}", 1),
      ("one\ntwo\tthree\r\n", 0), ("\u{200B}", 1), ("x\u{200B}\ny\u{200B}", 2),
    ])
    func whatCannotBeSeenIsCounted(text: String, count: Int) {
      let request = Samples.action(.fill, target: AgentActionTarget(text: text))
      #expect(request.target.entered?.unseen == count)
      let sentence = english.unseenText(request)
      switch count {
      case 0: #expect(sentence == nil)
      case 1: #expect(sentence == "One character in this text can't be seen.")
      default: #expect(sentence == "\(count) characters in this text can't be seen.")
      }
    }

    /// Quotation marks change what a command or a formula does.
    @Test(arguments: [
      "rm \"a b\"", "a''b", "“x” ״x״ `x`", "  two  words ", "5′ 6″", "می\u{200C}خواهم",
      "👩\u{200D}💻 ❤\u{FE0F}",
      "שָּׁ֑לוֹם", "Tie\u{302}\u{301}ng Vie\u{323}\u{302}t", "葛\u{E0100}城 神\u{FE00}", "a\u{A0}b",
    ])
    func aTextToEnterIsShownExactly(text: String) {
      let request = Samples.action(.fill, target: AgentActionTarget(text: text))
      #expect(request.target.text.map { Array($0.unicodeScalars) } == Array(text.unicodeScalars))
      #expect(request.missing == 0)
    }

    @Test func aTabIsShownAsASign() {
      #expect(AgentActionTarget(text: "\ta\t\tb").text == "⇥a⇥⇥b")
    }

    /// They look like nothing and can carry a whole message.
    @Test func tagLettersCanOnlyBeRefused() {
      func missing(_ text: String) -> Int {
        Samples.action(.fill, target: AgentActionTarget(text: text)).missing
      }
      func tags(_ word: String) -> String {
        String(
          String.UnicodeScalarView(word.unicodeScalars.compactMap { .init(0xE0000 + $0.value) }))
      }
      let end = "\u{E007F}"
      #expect(missing("Hi" + tags("code")) == 4)
      #expect(missing("\u{1F3F4}" + tags("gbsct") + end) == 0)
      #expect(missing("\u{1F3F4}" + tags("code") + end) == 5)
      #expect(missing("\u{1F3F4}" + tags("gbsct") + end + tags("x")) > 0)
      #expect(missing("Hi\u{200B}\u{202E}") == 0)
    }

    /// Each of them can stand for one letter as well. A name in Chinese or Japanese needs one.
    @Test(arguments: [
      ("Hi😀\u{E0100}\u{FE00}\u{FE0D}\u{E01EF}", 4), ("a\u{FE00}", 1), ("葛\u{E0100}\u{E0101}", 1),
      ("葛\u{200B}\u{E0100}", 1), ("葛\n\u{E0100}", 1), ("❤\u{FE0F}❤\u{FE0E}", 0),
    ])
    func signsThatSelectAFormCanOnlyBeRefused(text: String, missing: Int) {
      #expect(
        Samples.action(.fill, target: AgentActionTarget(text: text)).missing == missing)
    }

    /// They would draw over the line above, so that a number there reads like another one.
    @Test(arguments: [
      ("a", "\u{301}", 8), ("a", "\u{301}\u{302}\u{303}\u{304}", 1), (" ", "\u{301}", 4),
      ("a", "\u{301}\u{200B}", 8), ("a", "\u{33B}", 4),
    ])
    func marksPiledUpOnALetterCanOnlyBeRefused(letter: String, mark: String, count: Int) {
      func request(_ text: String) -> AgentSensitiveActionRequest {
        Samples.action(.fill, target: AgentActionTarget(text: text))
      }
      let piled = letter + String(repeating: mark, count: count)
      let marks = piled.unicodeScalars.count {
        [.nonspacingMark, .enclosingMark].contains($0.properties.generalCategory)
          && !$0.properties.isDefaultIgnorableCodePoint
      }
      let text = "pay 500\nshalo\u{301}m x\(piled)y\n\(piled)\ne\u{301}"
      #expect(request(text).missing == 2 * marks + 1)
      let shown = request(text).target.text?.unicodeScalars.filter {
        !$0.properties.isDefaultIgnorableCodePoint
      }
      let bare = "pay 500↵\nshalom x\(letter)y↵\n\(letter)↵\ne\u{301}"
      #expect(shown.map { Array($0) } == Array(bare.unicodeScalars))
    }

    /// Cuneiform and Javanese. They have no marks that could be left out.
    @Test(arguments: ["\u{12031}", "\u{A98A}"])
    func lettersThatLeaveTheirLineCanOnlyBeRefused(letter: String) {
      let text = "pay 500\n\(letter)\n111"
      let request = Samples.action(.fill, target: AgentActionTarget(text: text))
      #expect(request.missing == 1)
      #expect(request.target.text == "pay 500↵\n\(letter)↵\n111")
    }

    /// Threads that measure at the same time can wait for ever in a new process.
    @Test func manyTextsCanBeMeasuredAtOnce() {
      let done = DispatchSemaphore(value: 0)
      for index in 0..<40 {
        Thread.detachNewThread {
          _ = AgentEnteredText(Self.ordinaryWords[index % Self.ordinaryWords.count])
          done.signal()
        }
      }
      let end = DispatchTime.now() + .seconds(60)
      #expect((0..<40).allSatisfy { _ in done.wait(timeout: end) == .success })
    }

    private static let ordinaryWords = [
      "שָׁלוֹם שִׁירָה הַשַּׁבָּת בְּרֵאשִׁית", "בְּרֵאשִׁ֖ית בָּרָ֣א אֱלֹהִ֑ים אֵ֥ת הַשָּׁמַ֖יִם וְאֵ֥ת הָאָֽרֶץ׃ הַשָּׁ֑מֶשׁ",
      "السَّلَامُ عَلَيْكُمْ مُحَمَّدٌ اللّٰهُ", "Nguyễn Thị Ngọc Ánh, Đường số 3", "ᾧ ᾅδης ᾳ",
      "क्षेत्र हिन्दी में प्रार्थनाएँ ज़िन्दगी", "স্ত্রী বাংলা", "ஸ்ரீ தமிழ்", "സ്ത്രീ മലയാളം", "ශ්‍රී ලංකා",
      "ที่นี่ น้ำ ผู้ใหญ่ ก็", "ຜູ້ໃຫຍ່ ນ້ຳ", "ស្ត្រី ខ្ញុំ ភ្នំពេញ សំណួរ",
      "မြန်မာ လျှို့ဝှက် လျှော့ မြွှေး လျှောက်လွှာ ကျွန်ုပ်", "བསྒྲུབས་ བརྒྱུད་ སྤྱོད་ ཧཱུྂ", "안녕하세요 괜찮아", "が 城市",
      "1️⃣ ❤️ 👩‍👩‍👧 🇮🇱 👍🏽", "ọ̀rọ̀ ẹ̀kọ́", "x̂ᵢ a̲",
    ]

    /// Also if their letters are taken apart into letter and marks.
    @Test(arguments: ordinaryWords)
    func ordinaryWordsCanBeEntered(words: String) {
      for text in [words, words.decomposedStringWithCanonicalMapping] {
        let request = Samples.action(.fill, target: AgentActionTarget(text: text))
        #expect(request.missing == 0)
        #expect(request.target.text == text)
      }
    }

    /// One letter with thousands of joiners is still one letter for Swift.
    @Test func joinersCountForTheLengthToo() {
      let text = "a" + String(repeating: "\u{200D}", count: 20_000)
      #expect(Samples.action(.fill, target: AgentActionTarget(text: text)).missing == 1)
    }

    /// The page chooses the name of a list.
    @Test func theNameOfAListIsForeignText() throws {
      func request(_ name: String) -> AgentSensitiveActionRequest {
        let list = AgentListItems(site: "https://mail.example.test", kind: .row, listName: name)
        return Samples.action(.click, .openListItem, list: list)
      }
      let long = request(String(repeating: "word ", count: 5_000))
      #expect(long.missing == 24_999 - 4_096)
      #expect(long.listName?.count == 4_097)
      let piled = request("Inbox" + String(repeating: "\u{903}", count: 40))
      #expect((piled.listName?.unicodeScalars.count ?? 99) < 10)
      #expect(piled.missing == 0)
      #expect(english.scope(request("Folder 1")).contains("Numbers in the name do not count."))
      // Nobody can say yes to a name that cannot be seen.
      #expect(!request("\u{3164}").coversAList)
    }

    /// Such a name could carry something to the other site, and the question does not show it.
    @Test func aUserNameInAnAddressIsCounted() {
      let address = "https://code-123456:pw@other.example.test/a"
      #expect(Samples.action(leadsTo: address).missing == 13)
      #expect(Samples.action(.open, .crossOriginNav, url: address).missing == 13)
      #expect(Samples.action(leadsTo: "https://other.example.test/a@b").missing == 0)
      #expect(Samples.action(url: address).missing == 0)
    }

    /// A yes covers the button and not the row, so a long row is no reason to refuse.
    @Test func aRowThatIsTooLongIsNamedAsSuch() {
      func request(_ kind: AgentTargetSurroundings.Kind, _ count: Int)
        -> AgentSensitiveActionRequest
      {
        let text = String(repeating: "a", count: count)
        return Samples.action(
          target: AgentActionTarget(label: "Delete", in: AgentTargetSurroundings(kind, text)))
      }
      #expect(english.remarks(request(.row, 4_096)).isEmpty)
      let row = request(.row, 4_097)
      #expect(row.missing == 0)
      #expect(row.target.surroundings?.text == String(repeating: "a", count: 4_096) + "…")
      #expect(english.remarks(row) == ["This row is longer than what is shown here."])
      #expect(
        english.remarks(request(.dialog, 5_000))
          == ["This dialog is longer than what is shown here."])
    }

    /// "report.pdf" alone does not say which mail it belongs to.
    @Test func anArticleWithoutATitleIsNamedAsSuch() {
      let sentence = "The entry around it has no title. Look at the page to see which one it is."
      for text in ["report.pdf", "Delete", nil] {
        let around = AgentTargetSurroundings(.row, text, isInUntitledArticle: true)
        let request = Samples.action(target: AgentActionTarget(label: "Delete", in: around))
        #expect(english.remarks(request) == [sentence])
        #expect(request.missing == 0)
      }
      let named = AgentActionTarget(
        label: "Delete", in: AgentTargetSurroundings(.row, "report.pdf"))
      #expect(english.remarks(Samples.action(target: named)).isEmpty)
      #expect(AgentTargetSurroundings(.row, nil) == nil)
    }

    /// A page draws them, so they are no less part of the text than the rest.
    @Test func wordsInACommandForATerminalAreShown() {
      let text = "Hello\u{1B}]0;pay 500\u{7} world\u{9B}31m"
      let target = AgentActionTarget(label: text, text: text)
      #expect(target.text == "Hello]0;pay 500 world31m" && target.label == target.text)
      #expect(target.entered?.unseen == 3)
    }

    @Test func spacesOfATextStayAsTheyAre() {
      #expect(AgentActionTarget(text: "  a   b\u{A0}c ").text == "  a   b\u{A0}c ")
      #expect(AgentActionTarget(label: "  a   b\n c ").label == "a b c")
    }

    /// A password belongs on no screen.
    @Test func theTextForAPasswordFieldIsNotShown() {
      let target = AgentActionTarget(role: "textbox", label: "Password", text: "hunter2")
      for request in [
        Samples.action(.fill, .credentialOrPayment, target: target),
        Samples.action(.fill, .send, .credentialOrPayment, target: target),
      ] {
        #expect(request.target.text == nil)
        #expect(request.target.label == "Password")
        #expect(request.hidesText)
        #expect(english.missingText(request)?.contains("not shown") == true)
        #expect(!String(describing: request).contains("hunter2"))
      }
    }

    private static let keys: [(String, String?)] = [
      (" ", "Space"), ("\t", "Tab"), ("\n", "Return"), ("\r", "Return"), ("\u{1b}", "Escape"),
      ("Shift+ ", "Shift+Space"), ("Shift+\t", "Shift+Tab"), ("\u{A0}", "Space"),
      ("\u{F700}", "Up"), ("Enter", "Enter"), ("Shift+3", "Shift+3"), ("", nil),
    ]

    @Test(arguments: keys)
    func aKeyHasAName(key: String, name: String?) {
      #expect(AgentActionTarget(key: key).key == name)
    }

    @Test func whatLeavesASiteIsShownAsAWhole() {
      let open = Samples.action(
        .open, .crossOriginNav, url: "https://user:pw@other.example.test/a?code=123456#end")
      #expect(open.address.site == "other.example.test")
      #expect(open.address.rest == "/a?code=123456#end")
      #expect(!english.warnings(open).isEmpty)

      let page = Samples.action(url: "https://user:pw@other.example.test/a?token=secret#end")
      #expect(page.address.rest == "/a")
      #expect(english.warnings(page).isEmpty)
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
      ("a\"b״c", "a'b'c"), ("a''b", "a'b"), ("a\"\"b", "a'b"), ("a’’b", "a’b"), ("it's", "it's"),
    ]

    @Test(arguments: foreignTexts)
    func foreignTextIsMadeHarmless(raw: String, expected: String?) {
      #expect(AgentShownText.clean(raw) == expected)
    }

    /// Two of them could close a quotation that Shaar has opened.
    @Test func nothingLooksLikeAQuotationMark() {
      let marks =
        "“”„‟«»״\"\u{2033}\u{02BA}\u{02EE}\u{FF02}\u{301E}\u{301D}\u{275E}\u{275D}\u{1F677}"
        + "\u{2036}\u{3003}\u{2E42}\u{02DD}"
      for mark in marks.unicodeScalars {
        #expect(AgentShownText.clean("a\(mark)b") == "a'b", "\(String(mark.value, radix: 16))")
      }
      for mark in "'’‘`´׳\u{2032}\u{02B9}\u{FF07}" {
        #expect(AgentShownText.clean("a\(mark)\(mark)b") == "a\(mark)b")
      }
    }

    @Test func theEndOfASiteIsNeverCut() {
      let host = Array(repeating: "accounts-example", count: 12).joined(separator: ".") + ".test"
      #expect(AgentShownAddress(URL(string: "https://\(host)/"), isComplete: false).site == host)
    }

    private static let addresses: [(String, String?, String?)] = [
      ("https://EXAMPLE.test:8443/a/b?q=1", "example.test:8443", "/a/b"),
      ("http://example.test/", "http://example.test", nil),
      ("https://example.test/%E2%80%AEa", "example.test", "/%E2%80%AEa"),
      ("https://bücher.example.test/", "xn--bcher-kva.example.test", nil),
      ("https://אב.example.test/", "xn--4dbc.example.test", nil),
      ("http://[::1]:80/a", "http://[::1]:80", "/a"),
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
        Samples.action(.click, .openListItem, list: Samples.list($0))
      }
      var all = clients.flatMap { client in
        [
          texts.title(Samples.initial(client)), texts.proof(client), texts.unknownLauncher(client),
          texts.caller(client), texts.sharing(client, .untilQuit), texts.sharing(client, .always),
        ].compactMap { $0 } + (texts.names(client) + texts.details(client)).map(\.caption)
      }
      all += (actions + lists).flatMap { [texts.title($0), texts.scope($0)] + texts.warnings($0) }
      all += AgentPermissionLevel.allCases.flatMap { [texts.title($0), texts.explanation($0)] }
      all += AgentApprovalLifetime.allCases.map { texts.title($0) }
      let around = [
        AgentTargetSurroundings(.row, "x"), AgentTargetSurroundings(.dialog, "x"),
      ]
      all += ["button", "link", "textbox", nil].flatMap { role in
        [texts.nameless(AgentActionTarget(role: role))]
          + around.flatMap { surroundings in
            texts.content(
              Samples.action(
                .fill, .openListItem,
                target: AgentActionTarget(
                  role: role, label: "OK", in: surroundings, key: "x", text: "x"),
                list: Samples.list(), savePath: "x")
            ).map(\.caption)
          }
      }
      all += (1...3).flatMap { [texts.files($0), texts.earlierDenials($0) ?? ""] }
      all += [
        texts.profile(Samples.profile), texts.profileReach,
        texts.globalExtensions([nil])?.caption ?? "",
        texts.globalExtensions([nil])?.lines.first ?? "", texts.tab("x").caption,
        texts.untitledText(
          Samples.action(
            target: .init(in: AgentTargetSurroundings(.row, nil, isInUntitledArticle: true))))
          ?? "",
        texts.lookFirst, texts.readOut("x"), texts.title(Samples.action(url: "about:blank")),
        texts.file(AgentApprovalFileItem(path: "/x", byteSize: 1)).caption,
        texts.leadsTo(Samples.action(leadsTo: "https://other.example.test/")),
        texts.leadsTo(Samples.action(leadsTo: "https://mail.example.test/")),
        texts.missingText(
          Samples.action(.fill, .credentialOrPayment, target: AgentActionTarget(text: "x"))) ?? "",
        texts.missingText(Samples.action(.fill, target: AgentActionTarget(text: ""))) ?? "",
      ]
      all += [AgentTargetSurroundings.Kind.row, .dialog].map {
        let around = AgentTargetSurroundings($0, String(repeating: "x", count: 5_000))
        return texts.longerText(Samples.action(target: AgentActionTarget(in: around))) ?? ""
      }
      all += (1...3).map {
        let text = String(repeating: "\u{200B}", count: $0)
        return texts.unseenText(Samples.action(.fill, target: AgentActionTarget(text: text))) ?? ""
      }
      let obstacles: [AgentApprovalModel.Obstacle] = [
        .notInFront, .notInFullView, .endNotSeen, .pageNotSeen, .pageHidden, .tooLong(1),
        .tooLong(2), .tooLong(3), .covered(.app("x")), .covered(.shaar), .covered(.unknown),
        .covered(.elsewhere),
      ]
      return all + obstacles.map(texts.hint)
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
