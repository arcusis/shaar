// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  private typealias Samples = AgentApprovalSamples

  /// A page that is played by the test. Its window never shows up.
  @MainActor final class AgentTestPage {
    var isOnScreen: Bool
    var isUnchanged = true
    var frame: NSRect {
      didSet { window.setFrame(frame, display: false) }
    }
    private(set) var shows = 0
    let window = PageWindow(
      contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)

    /// Beside the question, which appears in the middle of the screen.
    init(isOnScreen: Bool, frame: NSRect = NSRect(x: 1_000, y: 0, width: 440, height: 460)) {
      self.isOnScreen = isOnScreen
      self.frame = frame
      window.isReleasedWhenClosed = false
      window.setFrame(frame, display: false)
    }

    var closures: AgentQuestionPage {
      AgentQuestionPage(
        isOnScreen: { [unowned self] in isOnScreen },
        isUnchanged: { [unowned self] in isUnchanged },
        show: { [unowned self] in
          shows += 1
          isOnScreen = true
        },
        window: { [window] in window })
    }

    final class PageWindow: NSWindow {
      var staysWhereItIs = false
      var isInFullScreen = false

      override var styleMask: NSWindow.StyleMask {
        get { isInFullScreen ? super.styleMask.union(.fullScreen) : super.styleMask }
        set { super.styleMask = newValue }
      }

      override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        if !staysWhereItIs { super.setFrame(frameRect, display: flag) }
      }
    }
  }

  /// "Show Page": the user sees what a question is about, and nobody else makes windows move.
  @Suite(.serialized) @MainActor struct AgentQuestionPageTests {
    private func shown(_ page: AgentTestPage?, _ method: AgentMethod = .click)
      -> AgentTestQuestion
    {
      let question = AgentTestQuestion(.action(Samples.action(method)), page: page)
      question.controller.show()
      return question
    }

    // MARK: - Allow

    @Test func allowNeedsAPageThatWasOnTheScreen() {
      let page = AgentTestPage(isOnScreen: false)
      let question = shown(page)
      question.pass()
      question.controller.allow()
      #expect(question.decisions.isEmpty)
      #expect(question.model.obstacle == .pageNotSeen)

      question.controller.showPage()
      #expect(page.shows == 1)
      question.controller.allow()
      #expect(question.decisions.isEmpty, "the time to read starts with the page")
      question.pass()
      page.isOnScreen = false
      question.controller.allow()
      #expect(question.decisions == [.allowedOnce])
    }

    @Test func aPageThatIsOnTheScreenNeedsNoButton() {
      let page = AgentTestPage(isOnScreen: true)
      let question = shown(page)
      question.pass()
      #expect(question.model.isReady)
      #expect(page.shows == 0)
    }

    /// It was on the screen, but nobody could compare it with a question that was not there yet.
    @Test func aPageSeenBeforeTheQuestionDoesNotCount() {
      let page = AgentTestPage(isOnScreen: true)
      let question = AgentTestQuestion(.action(Samples.action()), page: page)
      question.isActive = false
      question.isInFront = false
      question.controller.show()
      question.controller.update()
      page.isOnScreen = false
      question.isActive = true
      question.isInFront = true
      question.notifications.post(name: NSApplication.didBecomeActiveNotification, object: nil)
      question.pass()
      #expect(question.model.obstacle == .pageNotSeen)
    }

    /// Whoever forgets to hand over the page does not get a yes without it.
    @Test func aQuestionWithoutItsPageCannotBeAllowed() {
      for method in AgentMethod.allCases {
        let question = shown(nil, method)
        question.pass()
        question.controller.showPage()
        question.controller.allow()
        let needsNone: Set<AgentMethod> = [.open, .windowsCreate, .downloadGet, .downloadWait]
        #expect(question.decisions.isEmpty == !needsNone.contains(method), "\(method)")
        question.model.deny()
      }
    }

    // MARK: - A changed page

    @Test func aChangedPageEndsTheQuestion() {
      let page = AgentTestPage(isOnScreen: true)
      let question = shown(page)
      question.pass()
      page.isUnchanged = false
      question.controller.allow()
      #expect(question.decisions == [.pageChanged])
    }

    @Test func aPageThatChangedIsNotBroughtToTheFront() {
      let page = AgentTestPage(isOnScreen: false)
      let question = shown(page)
      page.isUnchanged = false
      question.controller.showPage()
      #expect(page.shows == 0)
      #expect(question.decisions == [.pageChanged])
    }

    @Test func theQuestionNoticesByItself() async throws {
      let page = AgentTestPage(isOnScreen: false)
      let question = shown(page)
      page.isOnScreen = true
      for _ in 0..<200 where question.model.obstacle != nil {
        try await Task.sleep(for: .milliseconds(20))
      }
      #expect(question.model.obstacle == nil)
      page.isUnchanged = false
      for _ in 0..<200 where question.decisions.isEmpty {
        try await Task.sleep(for: .milliseconds(20))
      }
      #expect(question.decisions == [.pageChanged])
    }

    // MARK: - Side by side

    @Test func aQuestionThatHidesThePageMovesAside() {
      let page = AgentTestPage(
        isOnScreen: true, frame: NSRect(x: 100, y: 50, width: 1_120, height: 800))
      let question = shown(page)
      question.pass()
      #expect(question.model.obstacle == .pageNotSeen)

      question.controller.showPage()
      #expect(!question.window.frame.intersects(page.window.frame))
      #expect(question.screen.contains(question.window.frame))
      question.pass()
      #expect(question.model.isReady)
      question.layOut()
      #expect(!question.window.frame.intersects(page.window.frame), "it does not jump back")
    }

    @Test func aQuestionThatCannotMoveAsideSaysWhatToDo() {
      let page = AgentTestPage(
        isOnScreen: true, frame: NSRect(x: 0, y: 0, width: 1_440, height: 900))
      page.window.staysWhereItIs = true
      let question = shown(page)
      question.controller.showPage()
      question.window.setFrameOrigin(NSPoint(x: 400, y: 300))
      question.pass()
      #expect(question.model.obstacle == .pageHidden)

      page.window.staysWhereItIs = false
      page.frame = NSRect(x: 0, y: 0, width: 380, height: 460)
      question.controller.update()
      question.pass()
      #expect(question.model.isReady)
    }

    @Test func aPageInFullScreenKeepsItsSize() {
      let page = AgentTestPage(
        isOnScreen: true, frame: NSRect(x: 0, y: 0, width: 1_440, height: 900))
      page.window.isInFullScreen = true
      let question = shown(page)
      let frame = question.window.frame
      question.controller.showPage()
      question.pass()
      #expect(page.window.frame == page.frame)
      #expect(question.window.frame == frame)
      #expect(question.model.obstacle == .pageHidden)
    }

    /// Pages at the left, at the right, over the whole screen and in the middle, also on screens
    /// beside the main one.
    @Test(
      arguments: [
        NSRect(x: 20, y: 100, width: 700, height: 600),
        NSRect(x: 700, y: 100, width: 320, height: 600),
        NSRect(x: 0, y: 0, width: 1_024, height: 900),
        NSRect(x: 200, y: 300, width: 640, height: 460),
      ], [0.0, -1_920, 1_440])
    func theQuestionAndThePageFitSideBySide(page: NSRect, left: Double) {
      for width in [1_024.0, 1_440] {
        let screen = NSRect(x: left, y: 0, width: width, height: 900)
        let page = page.offsetBy(dx: left, dy: 0)
        let frames = AgentQuestionPage.sideBySide(
          question: NSRect(x: 300, y: 300, width: 480, height: 420), page: page, in: screen,
          margin: 16)
        #expect(!frames.question.intersects(frames.page))
        #expect(screen.contains(frames.question) && screen.contains(frames.page))
        #expect(frames.question.size == NSSize(width: 480, height: 420))
        #expect(frames.page.width >= min(page.width, 480))
      }
    }

    @Test func nothingMovesOnAScreenThatIsTooNarrow() {
      let question = NSRect(x: 60, y: 100, width: 480, height: 420)
      let page = NSRect(x: 0, y: 0, width: 640, height: 480)
      let frames = AgentQuestionPage.sideBySide(
        question: question, page: page, in: page, margin: 16)
      #expect(frames == (question, page))
    }

    // MARK: - Not in the way of the user

    /// An agent that asks again and again, with the limits for questions and with an answer to each
    /// one: the page is never shown, and no window but the question appears.
    @Test func askingAgainAndAgainMakesNoWindowJump() throws {
      let page = AgentTestPage(isOnScreen: false)
      let peer = Samples.ourTool.peer
      let profile = UUID()
      var rules = AgentApprovalStateMachine()
      let isKnown = rules.setLevel(
        peerKey: peer.peerKey, profileID: profile, level: .ask, trustTier: peer.trustTier)
      #expect(isKnown)
      var appearances = 0
      for attempt in 0..<50 {
        let now = Date(timeIntervalSince1970: 1_000 + Double(attempt) / 10)
        guard
          case .enqueued(let pending) = rules.enqueueActionConfirmation(
            peerKey: peer.peerKey, trustTier: peer.trustTier, profileID: profile, tabID: nil,
            origin: nil, documentGeneration: 1, actionDigestHex: String(format: "%04x", attempt),
            category: "send", summary: "click", now: now)
        else { continue }
        let question = shown(page)
        question.pass()
        appearances += question.appearances
        question.model.deny()
        _ = rules.resolveConfirmation(requestID: pending.id, decision: .deny, now: now)
      }
      #expect(appearances == 1)
      #expect(page.shows == 0)
      #expect(page.window.frame == page.frame)
    }

    @Test func onlyTheButtonShowsThePage() {
      let page = AgentTestPage(
        isOnScreen: false, frame: NSRect(x: 100, y: 50, width: 1_120, height: 800))
      let question = shown(page)
      question.layOut()
      question.pass()
      question.controller.allow()
      question.isInFront = false
      question.controller.update()
      question.notifications.post(name: NSApplication.didBecomeActiveNotification, object: nil)
      question.notifications.post(
        name: NSApplication.didChangeScreenParametersNotification, object: nil)
      question.controller.show()
      question.model.deny()
      #expect(page.shows == 0)
      #expect(page.window.frame == page.frame)
    }
  }
#endif
