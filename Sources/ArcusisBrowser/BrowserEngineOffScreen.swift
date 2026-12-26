// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import OSLog

/// A closing window leaves the screen before its first page ends and returns for questions.
struct ClosingOffScreen {
  /// When the window left. Windows can end in another order than they were closed in.
  var since: ContinuousClock.Instant?
  /// The page whose question waits until its window gets the keyboard.
  var waits: UUID?
}

extension BrowserEngine {
  /// Such a window counts as closed: neither a link from another app nor an agent gets it.
  var hasLeftScreen: Bool { offScreen.since != nil }

  /// Without a page the engine closes the window already.
  var canComeBack: Bool { hasLeftScreen && !liveTabs.isEmpty }

  /// Someone needs the window while its last pages end, so it stays after all.
  func bringWindowBack() {
    if canComeBack { keepWindow() }
  }

  /// An agent finds only the pages of a window on the screen, and it answers their questions.
  func leaveScreen() -> Bool {
    guard !hasLeftScreen, let window = hostWindow, window.isVisible,
      !window.styleMask.contains(.fullScreen),
      store?.leaveQuestions.isEmpty == true, !isClosedByAgent
    else { return false }
    let number = window.windowNumber
    let animation = window.animationBehavior
    window.animationBehavior = .none
    offScreen.since = .now
    window.orderOut(nil)
    window.animationBehavior = animation
    let uptime = ProcessInfo.processInfo.systemUptime
    Logger(subsystem: "com.arcusis.browser", category: "window-close").info(
      "Ordered out window \(number, privacy: .public) at uptime \(uptime, privacy: .public)"
    )
    return true
  }

  func returnToScreen() { returnToScreen(givingKeyboard: true) }

  private func returnToScreen(givingKeyboard: Bool) {
    stopWaiting()
    guard hasLeftScreen else { return }
    offScreen.since = nil
    hostWindow?.showForPage(givingKeyboard: givingKeyboard)
  }

  /// A sheet gives the keyboard to its window, whatever window the user is typing in, and Return
  /// answers it with Leave. So the question waits then. A quit waits for every answer, so there it
  /// comes at once.
  func returnToAsk(_ id: UUID) -> Bool {
    guard hasLeftScreen else { return offScreen.waits == nil || runtime.isQuitting }
    let comesNow = runtime.isQuitting || mayTakeKeyboard()
    returnToScreen(givingKeyboard: comesNow)
    guard !comesNow else { return true }
    offScreen.waits = id
    setTabNotice(
      ShellL10n.string("This page asks whether to leave it. Click its window to answer."), for: id)
    return false
  }

  private func stopWaiting() {
    if let id = offScreen.waits { clearTabNotice(for: id) }
    offScreen.waits = nil
  }

  /// The user comes to the window, or the app quits.
  func showWaitingQuestion() {
    guard offScreen.waits != nil else { return }
    stopWaiting()
    onQuitPromptPresented?()
    store?.presentNextConsent()
  }
}
