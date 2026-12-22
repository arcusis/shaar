// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ChromiumBridge
import CoreLocation
import Testing

@testable import ArcusisBrowser

/// #4025: macOS makes the process that shows the question the active app when the user clicks it.
@Suite @MainActor
struct LocationQuestionTests {
  /// Shaar makes its browser host first. The engine makes the app object when it starts to run.
  @Test func theBrowserHostNeedsNoAppObject() async {
    await #expect(processExitsWith: .success) { @MainActor in
      try #require(NSApp == nil)
      let runtime = ARCChromiumRuntime()
      let host = NativeBrowserHost(
        events: BrowserRuntimeEvents(runtime: runtime), workspace: try BrowserWorkspaceStore())
      let privateHost = PrivateBrowserHost(runtime: runtime, sourceProfileID: { nil })
      // Both look for the window in front.
      try #require(!host.canPerform(.checkForUpdates))
      try #require(!privateHost.hasActiveWindow)
      try #require(NSApp == nil)
      host.detach()
    }
  }

  enum Step { case questionComesForward, shaarLeaves, answer }

  /// The three reach Shaar within milliseconds, and nothing promises their order.
  @Test(
    arguments: [CLAuthorizationStatus.authorizedAlways, .denied],
    [
      [Step.questionComesForward, .shaarLeaves, .answer],
      [.questionComesForward, .answer, .shaarLeaves],
      [.answer, .questionComesForward, .shaarLeaves],
      [.answer, .shaarLeaves, .questionComesForward],
      [.shaarLeaves, .questionComesForward, .answer],
      [.shaarLeaves, .answer, .questionComesForward],
    ])
  func shaarReturnsOnceAfterTheAnswer(status: CLAuthorizationStatus, order: [Step]) {
    let mac = PretendMac()
    defer { mac.cleanUp() }
    for step in order {
      #expect(mac.returns.isEmpty)
      switch step {
      case .questionComesForward: mac.question.cameForward(.question)
      case .shaarLeaves: mac.shaarLeaves()
      case .answer: mac.question.statusChanged(status)
      }
    }
    #expect(mac.returns == [mac.window])

    mac.shaarComesBack()
    mac.question.cameForward(.question)
    mac.shaarLeaves()
    #expect(mac.returns.count == 1)
  }

  @Test func nothingHappensWhileTheQuestionIsOpen() {
    let mac = PretendMac()
    defer { mac.cleanUp() }
    mac.question.cameForward(.question)
    mac.shaarLeaves()
    mac.question.statusChanged(.notDetermined)
    #expect(mac.returns.isEmpty)
  }

  @Test func shaarStaysBehindWhenTheUserWentToAnotherAppBeforeTheAnswer() {
    let mac = PretendMac()
    defer { mac.cleanUp() }
    mac.question.cameForward(.other)
    mac.shaarLeaves()
    mac.question.cameForward(.question)
    mac.question.statusChanged(.authorizedAlways)
    #expect(mac.returns.isEmpty)
  }

  @Test func shaarStaysBehindWhenTheUserGoesToAnotherAppWhileAnswering() {
    let mac = PretendMac()
    defer { mac.cleanUp() }
    mac.question.cameForward(.question)
    mac.shaarLeaves()
    mac.question.cameForward(.other)
    mac.question.statusChanged(.denied)
    mac.question.cameForward(.question)
    #expect(mac.returns.isEmpty)
  }

  @Test func anAnswerThatNeverTookTheKeyboardIsForgottenInTheNextApp() {
    let mac = PretendMac()
    defer { mac.cleanUp() }
    mac.question.statusChanged(.authorizedAlways)
    mac.question.cameForward(.other)
    mac.shaarLeaves()
    mac.question.cameForward(.question)
    #expect(mac.returns.isEmpty)
  }

  @Test func shaarStaysBehindWhenItsWindowClosedMeanwhile() {
    let mac = PretendMac()
    defer { mac.cleanUp() }
    mac.question.cameForward(.question)
    mac.shaarLeaves()
    mac.window.onScreen = false
    mac.question.statusChanged(.authorizedAlways)
    #expect(mac.returns.isEmpty)
  }

  @Test(arguments: [0, 1, 2])
  func aRepeatedStatusDoesNotClearTheAnswer(repetitions: Int) {
    let mac = PretendMac()
    defer { mac.cleanUp() }
    for _ in 0...repetitions { mac.question.statusChanged(.denied) }
    mac.question.cameForward(.question)
    mac.shaarLeaves()
    #expect(mac.returns == [mac.window])
  }

  /// macOS promises nothing when an app asks to become active.
  @Test func shaarAsksThreeMoreTimesInTwoSecondsAndThenGivesUp() async {
    let mac = PretendMac()
    defer { mac.cleanUp() }
    await mac.answer()
    #expect(mac.returns == Array(repeating: mac.window, count: 4))
    #expect(mac.pauses.count == 3)
    #expect(mac.pauses.reduce(.zero, +) == .seconds(2))
  }

  @Test func aRepeatedStatusStartsNoSecondRow() async {
    let mac = PretendMac()
    defer { mac.cleanUp() }
    await mac.answer { if $0 == 1 { mac.question.statusChanged(.denied) } }
    #expect(mac.returns.count == 4)
  }

  enum End: CaseIterable {
    case shaarIsActive, anotherAppIsActive, windowClosed, anotherSpace, newQuestion, quit
    /// Shaar was active in between, and the question came forward again.
    case shaarWasActive
  }

  @Test(arguments: End.allCases, [1, 2, 3])
  func shaarAsksNoMoreOnce(end: End, pause: Int) async {
    let mac = PretendMac()
    defer { mac.cleanUp() }
    await mac.answer { if $0 == pause { mac.happens(end) } }
    #expect(mac.returns.count == pause)
  }

  /// A click goes elsewhere, and most shortcuts of macOS need a modifier key.
  @Test(
    arguments: [
      CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown, .flagsChanged,
    ], [1, 2, 3])
  func shaarAsksNoMoreAfter(event: CGEventType, pause: Int) async {
    let mac = PretendMac()
    defer { mac.cleanUp() }
    await mac.answer { if $0 == pause { mac.events[event, default: 0] += 1 } }
    #expect(mac.returns.count == pause)
  }

  /// Somebody who types right after the answer is waiting for the keyboard.
  @Test func typingDoesNotEndTheRequests() async {
    let mac = PretendMac()
    defer { mac.cleanUp() }
    await mac.answer { _ in
      mac.events[.keyDown, default: 0] += 1
      mac.events[.keyUp, default: 0] += 1
    }
    #expect(mac.returns.count == 4)
  }

  @Test func aDecisionFromEarlierIsNotAnAnswer() {
    let mac = PretendMac(status: .authorizedAlways)
    defer { mac.cleanUp() }
    mac.question.cameForward(.question)
    mac.shaarLeaves()
    mac.question.statusChanged(.denied)
    #expect(mac.returns.isEmpty)
  }
}

@MainActor
private final class PretendMac {
  let window = PretendWindow()
  private(set) var returns: [NSWindow] = []
  private(set) var question: LocationQuestion!
  private(set) var pauses: [Duration] = []
  var events: [CGEventType: UInt32] = [:]
  private let notifications = NotificationCenter()
  private var isActive = true
  private var duringPause: (Int) -> Void = { _ in }

  init(status: CLAuthorizationStatus = .notDetermined) {
    question = LocationQuestion(
      notifications: notifications, isAppActive: { [unowned self] in isActive },
      keyWindow: { [unowned self] in isActive ? window : nil },
      returnTo: { [unowned self] in returns.append($0) },
      eventCount: { [unowned self] in events[$0, default: 0] },
      pause: { [weak self] in
        guard let self else { return }
        pauses.append($0)
        duringPause(pauses.count)
      })
    question.observeShaar()
    question.statusChanged(status)
  }

  func shaarLeaves() {
    notifications.post(name: NSApplication.willResignActiveNotification, object: nil)
    isActive = false
    notifications.post(name: NSApplication.didResignActiveNotification, object: nil)
  }

  /// Answers the question and waits until Shaar asks no more. macOS never makes it active by itself.
  func answer(duringPause: @escaping (Int) -> Void = { _ in }) async {
    self.duringPause = duringPause
    question.cameForward(.question)
    shaarLeaves()
    question.statusChanged(.denied)
    await question.repeats?.value
  }

  func happens(_ end: LocationQuestionTests.End) {
    switch end {
    case .shaarIsActive: isActive = true
    case .anotherAppIsActive: question.cameForward(.other)
    case .windowClosed: window.onScreen = false
    case .anotherSpace: window.onThisSpace = false
    case .newQuestion: question.statusChanged(.notDetermined)
    case .quit: question.stop()
    case .shaarWasActive:
      question.cameForward(.shaar)
      question.cameForward(.question)
    }
  }

  func shaarComesBack() {
    isActive = true
    question.cameForward(.shaar)
  }

  func cleanUp() {
    question.stop()
    window.close()
  }
}

private final class PretendWindow: NSWindow {
  var onScreen = true
  var onThisSpace = true

  init() {
    super.init(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
    isReleasedWhenClosed = false
  }

  override var isVisible: Bool { onScreen }
  override var isOnActiveSpace: Bool { onThisSpace }
}
