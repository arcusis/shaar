// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import BrowserCore
  import ShaarAgentProtocol
  import Synchronization
  import Testing

  @testable import ArcusisBrowser

  private typealias Samples = AgentApprovalSamples

  final class AgentTestClock: Sendable {
    private let instant = Mutex(ContinuousClock.now)

    var now: ContinuousClock.Instant { instant.withLock { $0 } }
    func pass(_ time: Duration) { instant.withLock { $0 += time } }
  }

  /// One question with a clock, a screen and an app that are played by the test. No window shows up.
  @MainActor final class AgentTestQuestion {
    let clock = AgentTestClock()
    let notifications = NotificationCenter()
    var isActive = true
    var isInFront = true
    var screen = NSRect(x: 0, y: 0, width: 1_440, height: 900)
    private(set) var calls = 0
    private(set) var appearances = 0
    private(set) var marks: [Int] = []
    private(set) var decisions: [AgentApprovalDecision] = []
    private let page: AgentTestPage?
    private(set) var controller: AgentApprovalWindowController!

    init(
      _ request: AgentApprovalRequest,
      page: AgentTestPage? = AgentTestPage(isOnScreen: true),
      language: BrowserLanguage = .english
    ) {
      self.page = page
      controller = AgentApprovalWindowController(
        request: request, page: page?.closures, texts: AgentApprovalTexts(language: language),
        app: app,
        now: { [clock] in clock.now }, notifications: notifications,
        onDecision: { [weak self] in self?.decisions.append($0) })
    }

    var model: AgentApprovalModel { controller.model }
    var window: NSWindow { controller.window }

    var app: AgentQuestionApp {
      AgentQuestionApp(
        isActive: { [unowned self] in isActive },
        requestAttention: { [unowned self] in calls += 1 },
        mark: { [weak self] in self?.marks.append($0) },
        present: { [unowned self] _ in appearances += 1 },
        isInFront: { [unowned self] _ in isInFront },
        screen: { [unowned self] _ in screen })
    }

    func pass(_ time: Duration = AgentApprovalModel.readingTime) {
      clock.pass(time)
      model.refresh()
    }

    func key(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) -> Bool {
      let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: characters,
        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
      return window.performKeyEquivalent(with: event)
    }

    /// Lets SwiftUI put the buttons in place.
    func layOut() {
      RunLoop.main.run(until: Date().addingTimeInterval(0.05))
      window.contentView?.layoutSubtreeIfNeeded()
    }

    func scroll(toEnd: Bool) throws {
      let scroll = try #require(window.contentView?.firstScrollView)
      let document = try #require(scroll.documentView)
      let end = document.frame.height - scroll.contentView.bounds.height
      scroll.contentView.scroll(to: NSPoint(x: 0, y: toEnd == document.isFlipped ? end : 0))
      scroll.reflectScrolledClipView(scroll.contentView)
      layOut()
    }
  }

  extension NSView {
    fileprivate var firstScrollView: NSScrollView? {
      self as? NSScrollView ?? subviews.lazy.compactMap(\.firstScrollView).first
    }
  }

  extension NSBitmapImageRep {
    /// Lines whose first ink from the right is a dot on the baseline.
    fileprivate var linesThatStartWithAFullStop: Int {
      runs(in: 0..<pixelsHigh) { y in (0..<pixelsWide).contains { isInk($0, y) } }
        .count(where: startsWithAFullStop)
    }

    private func startsWithAFullStop(_ line: Range<Int>) -> Bool {
      let glyphs = runs(in: 0..<pixelsWide) { x in line.contains { isInk(x, $0) } }
      guard let first = glyphs.last, first.count <= 3 else { return false }
      let ink = line.filter { y in first.contains { isInk($0, y) } }
      return ink.count <= 3 && ink[0] > line.lowerBound + line.count / 2
    }

    /// Black and grey text on a light ground. Symbols have a colour.
    private func isInk(_ x: Int, _ y: Int) -> Bool {
      guard let data = bitmapData else { return false }
      let pixel = data + y * bytesPerRow + x * samplesPerPixel
      let (low, high) = (min(pixel[0], pixel[1], pixel[2]), max(pixel[0], pixel[1], pixel[2]))
      return high < 200 && high - low < 30
    }

    private func runs(in range: Range<Int>, where hasInk: (Int) -> Bool) -> [Range<Int>] {
      var found: [Range<Int>] = []
      for place in range where hasInk(place) {
        if let last = found.last, last.upperBound == place {
          found[found.count - 1] = last.lowerBound..<place + 1
        } else {
          found.append(place..<place + 1)
        }
      }
      return found
    }
  }

  @Suite(.serialized) @MainActor struct AgentApprovalWindowTests {
    private func shown(_ request: AgentApprovalRequest = .action(Samples.action()))
      -> AgentTestQuestion
    {
      let question = AgentTestQuestion(request)
      question.controller.show()
      return question
    }

    // MARK: - Allow

    @Test func allowNeedsTimeToRead() {
      let question = shown()
      question.controller.allow()
      question.pass(AgentApprovalModel.readingTime - .milliseconds(1))
      question.controller.allow()
      #expect(question.decisions.isEmpty)
      #expect(!question.model.isReady)
      question.pass(.milliseconds(1))
      #expect(question.model.isReady)
      question.controller.allow()
      #expect(question.decisions == [.allowedOnce])
    }

    /// The button may still look ready. What counts is where the window is at the click.
    @Test func allowNeedsAQuestionInFront() {
      let question = shown()
      question.pass()
      question.isInFront = false
      question.controller.allow()
      #expect(question.decisions.isEmpty)
      question.isInFront = true
      question.controller.update()
      question.controller.allow()
      #expect(question.decisions.isEmpty, "the time to read starts again")
      question.pass()
      question.controller.allow()
      #expect(question.decisions == [.allowedOnce])
    }

    @Test func allowNeedsAQuestionThatCanBeSeenAsAWhole() {
      let question = shown()
      question.pass()
      question.window.setFrameOrigin(NSPoint(x: -200, y: 100))
      #expect(question.model.obstacle == .notInFullView)
      question.pass()
      question.controller.allow()
      #expect(question.decisions.isEmpty)
      question.window.setFrameOrigin(NSPoint(x: 100, y: 100))
      question.pass()
      question.controller.allow()
      #expect(question.decisions == [.allowedOnce])
    }

    /// A moved or resized window puts "Allow" under a pointer that was meant for something else.
    @Test(arguments: [true, false])
    func aMovedOrResizedWindowIsReadAgain(moves: Bool) {
      let question = shown()
      question.pass()
      #expect(question.model.isReady)
      var frame = question.window.frame
      if moves { frame.origin.x += 40 } else { frame.size.height -= 40 }
      question.window.setFrame(frame, display: false)
      #expect(!question.model.isReady)
      question.controller.allow()
      #expect(question.decisions.isEmpty)
      question.pass()
      #expect(question.model.isReady)
    }

    @Test func returnNeverSaysYesAndEscapeSaysNo() {
      for request in [.action(Samples.action()), AgentApprovalRequest.initial(Samples.initial())] {
        let question = shown(request)
        question.pass()
        question.layOut()
        #expect(question.model.isReady)
        #expect(!question.key("\r", code: 36))
        #expect(!question.key("\u{3}", code: 76))
        #expect(question.decisions.isEmpty)
        #expect(question.key("\u{1b}", code: 53))
        #expect(question.decisions == [.denied])
      }
    }

    // MARK: - What a yes says

    @Test func theAnswerIsWhatTheUserChose() {
      let question = shown(.initial(Samples.initial()))
      #expect(question.model.level == .ask)
      #expect(question.model.lifetime == .untilQuit)
      question.model.level = .read
      question.model.lifetime = .always
      question.pass()
      question.controller.allow()
      #expect(question.decisions == [.approvedInitial(level: .read, lifetime: .always)])
    }

    @Test func alwaysIsNotGivenWhereItIsNotOffered() {
      for request in [
        Samples.initial(Samples.signedApp), Samples.initial(canKeepPermissions: false),
      ] {
        let question = shown(.initial(request))
        question.model.lifetime = .always
        question.pass()
        question.controller.allow()
        #expect(question.decisions == [.approvedInitial(level: .ask, lifetime: .untilQuit)])
      }
    }

    // MARK: - Every other end

    @Test func everyOtherWayOutIsANo() {
      let ways: [(AgentTestQuestion) -> Void] = [
        { $0.model.deny() },
        { #expect(!$0.controller.windowShouldClose($0.window)) },
        { #expect($0.key("w", code: 13, modifiers: .command)) },
      ]
      for leave in ways {
        let question = shown()
        question.pass()
        leave(question)
        #expect(question.decisions == [.denied])
      }
    }

    @Test func aWithdrawnQuestionIsNoAnswer() {
      let question = shown()
      question.pass()
      question.controller.withdraw()
      question.controller.allow()
      #expect(question.decisions == [.withdrawn])
    }

    @Test func aForgottenQuestionIsNoYes() {
      var decisions: [AgentApprovalDecision] = []
      let app = AgentTestQuestion(.action(Samples.action())).app
      autoreleasepool {
        let controller = AgentApprovalWindowController(
          request: .action(Samples.action()), page: nil, app: app,
          onDecision: { decisions.append($0) })
        #expect(controller.model.decision == nil)
      }
      #expect(decisions == [.withdrawn])
    }

    /// The user was in another app all the time. That is not a no.
    @Test func aQuestionThatNobodySawExpires() {
      let question = AgentTestQuestion(.action(Samples.action()))
      question.isActive = false
      question.controller.show()
      question.pass(AgentApprovalModel.lifetime)
      #expect(question.appearances == 0)
      #expect(question.decisions == [.expired])
    }

    @Test func aQuestionEndsOnceAndByItself() {
      let question = shown()
      question.pass(AgentApprovalModel.lifetime - .milliseconds(1))
      question.controller.show()
      #expect(question.decisions.isEmpty)
      question.pass(.milliseconds(1))
      question.controller.allow()
      question.model.deny()
      #expect(question.decisions == [.expired])
    }

    @Test func aLateClickFindsAnExpiredQuestion() {
      let question = shown()
      question.pass()
      question.clock.pass(AgentApprovalModel.lifetime)
      question.controller.allow()
      #expect(question.decisions == [.expired])
    }

    @Test func theTimersRunWithoutATest() async throws {
      let model = AgentApprovalModel(request: .action(Samples.action()))
      model.start()
      model.update(nil)
      for _ in 0..<200 where !model.isReady { try await Task.sleep(for: .milliseconds(20)) }
      #expect(model.isReady)
    }

    @Test func onlyAPasswordOrAPaymentCanBeTakenOver() {
      let payment = shown(.action(Samples.action(.fill, .credentialOrPayment)))
      payment.model.takeOver()
      #expect(payment.decisions == [.takeOver])
      let mail = shown()
      mail.model.takeOver()
      #expect(mail.decisions.isEmpty)
    }

    // MARK: - Not in the way of the user

    @Test func aQuestionWaitsUntilTheUserComesToShaar() {
      let question = AgentTestQuestion(.action(Samples.action()))
      question.isActive = false
      question.controller.show()
      question.pass()
      #expect(question.calls == 1)
      #expect(question.appearances == 0)
      #expect(!question.model.isReady)
      for _ in 1...2 {
        question.notifications.post(
          name: NSApplication.didBecomeActiveNotification, object: nil)
      }
      #expect(question.appearances == 1)
    }

    @Test func theDockSaysHowManyQuestionsWait() {
      let first = AgentTestQuestion(.action(Samples.action()))
      first.isActive = false
      first.controller.show()
      let second = shown()
      #expect(second.calls == 0)
      #expect(second.marks.last == (first.marks.last ?? 0) + 1)
      second.model.deny()
      #expect(second.marks.last == first.marks.last)
      first.model.deny()
      #expect(first.marks.last == (second.marks.last ?? 0) - 1)
    }

    @Test func theWindowStaysInShaar() {
      let window = shown().window
      #expect(window.hidesOnDeactivate, "never in front of another app")
      #expect(window.collectionBehavior.contains([.moveToActiveSpace, .fullScreenAuxiliary]))
    }

    // MARK: - Size

    @Test(arguments: [BrowserLanguage.english, .hebrew], [700.0, 1_400])
    func aLongQuestionStaysOnTheScreen(language: BrowserLanguage, height: Double) {
      let question = AgentTestQuestion(Samples.manyFiles, language: language)
      question.screen = NSRect(x: 1_440, y: -200, width: 1_024, height: height)
      question.controller.show()
      question.layOut()
      #expect(question.screen.contains(question.window.frame))
      #expect(
        abs(question.window.frame.height - AgentApprovalWindowController.maxHeight) < 1)
    }

    @Test func allowNeedsTheEndOfALongQuestion() throws {
      let question = shown(Samples.manyFiles)
      question.layOut()
      question.pass()
      question.controller.allow()
      #expect(question.decisions.isEmpty)
      #expect(question.model.obstacle == .endNotSeen)

      question.isInFront = false
      try question.scroll(toEnd: true)
      try question.scroll(toEnd: false)
      question.isInFront = true
      question.controller.update()
      #expect(question.model.obstacle == .endNotSeen, "nobody saw it")

      try question.scroll(toEnd: true)
      question.controller.allow()
      #expect(question.decisions.isEmpty, "the time to read starts with the end")
      try question.scroll(toEnd: false)
      question.pass()
      question.controller.allow()
      #expect(question.decisions == [.allowedOnce])
    }

    // MARK: - Hebrew

    /// A Hebrew sentence that is laid out from left to right has its full stop at the right end.
    @Test func hebrewIsWrittenFromRightToLeft() throws {
      let named = ["agent-tool", "agent כלי", "כלי agent", "עוזר"].flatMap(Samples.named)
      let file = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
      defer { try? FileManager.default.removeItem(at: file) }
      // A question that scrolls ends in a line that is cut, and half a line has no baseline.
      for request in Samples.pictures.map(\.1) + named where request != Samples.manyFiles {
        let question = AgentTestQuestion(request, language: .hebrew)
        question.window.appearance = NSAppearance(named: .aqua)
        question.controller.show()
        question.layOut()
        let content = try #require(question.window.contentView)
        let picture = try VisualCapture.render(content, to: file)
        #expect(picture.linesThatStartWithAFullStop == 0, "\(request)")
        question.model.deny()
      }
    }

    @Test func aQuestionFollowsASmallerScreen() {
      let question = shown()
      let frame = question.window.frame
      func changeScreen(to screen: NSRect) {
        question.screen = screen
        question.notifications.post(
          name: NSApplication.didChangeScreenParametersNotification, object: nil)
      }
      changeScreen(to: NSRect(x: 0, y: 0, width: 1_920, height: 1_080))
      #expect(question.window.frame == frame)
      changeScreen(to: NSRect(x: 0, y: 0, width: 600, height: 500))
      #expect(question.screen.contains(question.window.frame))
    }

    @Test func aShortQuestionNeedsNoScrolling() throws {
      let question = shown()
      question.layOut()
      let content = try #require(question.window.contentView)
      let scroll = try #require(content.firstScrollView)
      #expect(abs(scroll.contentSize.height - (scroll.documentView?.frame.height ?? 0)) < 1)
      #expect(question.window.frame.height > 200)
      #expect(question.window.frame.height < 480)
    }

    /// "Delete" alone does not say which mail.
    @Test func theRowOfAButtonIsShown() {
      func height(in surroundings: AgentTargetSurroundings?) -> CGFloat {
        let target = AgentActionTarget(role: "button", label: "Delete", in: surroundings)
        let question = shown(.action(Samples.action(.click, .delete, target: target)))
        question.layOut()
        return question.window.frame.height
      }
      let alone = height(in: nil)
      #expect(height(in: AgentTargetSurroundings(.row, "Invoice")) > alone + 10)
      #expect(height(in: AgentTargetSurroundings(.dialog, "Invoice")) > alone + 10)
    }

    @Test func theSizeOfAFileKeepsItsOrder() {
      let file = AgentApprovalFileItem(path: "/Users/test/report.pdf", byteSize: 42_500)
      #expect(AgentApprovalTexts(language: .hebrew).size(file) == "\u{2068}42 kB\u{2069}")
    }

    // MARK: - Pictures

    /// Writes pictures of the questions for a person to look at. No window shows up.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SHAAR_APPROVAL_CAPTURE"] != nil))
    func pictures() throws {
      let folder = URL(
        fileURLWithPath: ProcessInfo.processInfo.environment["SHAAR_APPROVAL_CAPTURE"] ?? "")
      let whole = AgentTestPage(
        isOnScreen: false, frame: NSRect(x: 0, y: 0, width: 1_440, height: 900))
      whole.window.isInFullScreen = true
      let pages = ["11-show-page": AgentTestPage(isOnScreen: false), "12-full-screen": whole]
      let waiting = pages.keys.sorted().map { ($0, AgentApprovalRequest.action(Samples.action())) }
      for (name, request) in Samples.pictures + waiting {
        for language in [BrowserLanguage.english, .hebrew] {
          for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let page = pages[name] ?? AgentTestPage(isOnScreen: true)
            let question = AgentTestQuestion(request, page: page, language: language)
            question.window.appearance = NSAppearance(named: appearance)
            question.controller.show()
            if page === whole { question.controller.showPage() }
            question.pass()
            question.layOut()
            question.layOut()
            let content = try #require(question.window.contentView)
            _ = try VisualCapture.render(
              content, to: folder.appending(path: "\(name)-\(language.rawValue)-\(look).png"))
            question.model.deny()
          }
        }
      }
    }
  }
#endif
