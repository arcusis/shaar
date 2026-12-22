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
  private let notifications = NotificationCenter()
  private var isActive = true

  init(status: CLAuthorizationStatus = .notDetermined) {
    question = LocationQuestion(
      notifications: notifications, isAppActive: { [unowned self] in isActive },
      keyWindow: { [unowned self] in isActive ? window : nil },
      returnTo: { [unowned self] in returns.append($0) })
    question.observeShaar()
    question.statusChanged(status)
  }

  func shaarLeaves() {
    notifications.post(name: NSApplication.willResignActiveNotification, object: nil)
    isActive = false
    notifications.post(name: NSApplication.didResignActiveNotification, object: nil)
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

  init() {
    super.init(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
    isReleasedWhenClosed = false
  }

  override var isVisible: Bool { onScreen }
}
