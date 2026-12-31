// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ChromiumBridge
import OSLog
import QuartzCore
import SwiftUI

/// Hosting view for regular browser windows that skips display-cycle SwiftUI layout
/// passes while the window is leaving the screen so `CATransaction.flush()` commits
/// window removal without running an inactive-state AttributeGraph / AX rebuild.
@MainActor
final class BrowserWindowHostingView: NSHostingView<BrowserWindow?> {
  var defersLayoutWhileOffScreen = false
  private(set) var skippedLayoutCount = 0
  private(set) var completedLayoutCount = 0
  private(set) var lastLayoutAlpha: CGFloat?

  override func layout() {
    guard !defersLayoutWhileOffScreen else {
      skippedLayoutCount += 1
      return
    }
    lastLayoutAlpha = window?.alphaValue
    super.layout()
    completedLayoutCount += 1
  }
}

extension NSWindow {
  fileprivate func setOffScreenLayoutDeferred(_ deferred: Bool) {
    guard let contentView else { return }
    for case let hosting as BrowserWindowHostingView in contentView.subviews {
      hosting.defersLayoutWhileOffScreen = deferred
      if !deferred {
        hosting.needsLayout = true
        hosting.layoutSubtreeIfNeeded()
      }
    }
  }
}

/// A closing window leaves the screen before its first page ends and returns for questions.
struct ClosingOffScreen {
  /// When the window left. Windows can end in another order than they were closed in.
  var since: ContinuousClock.Instant?
  /// Preserve even a transparent host's original opacity across a cancelled close.
  var opacity: CGFloat = 1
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
    let clock = ProcessInfo.processInfo
    let entry = clock.systemUptime
    guard !hasLeftScreen, let window = hostWindow, window.isVisible,
      !window.styleMask.contains(.fullScreen),
      store?.leaveQuestions.isEmpty == true, !isClosedByAgent
    else { return false }
    let number = window.windowNumber
    let animation = window.animationBehavior
    window.animationBehavior = .none
    offScreen.since = .now
    // Ordering out can be committed with a later AppKit update. Publish the hidden
    // state before closing any renderer, even if Chromium reorders the native host.
    offScreen.opacity = window.alphaValue
    window.alphaValue = 0
    // Resigning key can synchronously notify every hosted view. Commit transparency
    // before orderOut enters those callbacks, even on a window with hundreds of tabs.
    CATransaction.flush()
    window.setOffScreenLayoutDeferred(true)
    let beforeOrder = clock.systemUptime
    if liveTabs.isEmpty {
      window.orderOut(nil)
    } else {
      let notify = ARCOrderOutClosingWindow(window)
      if hasLeftScreen { windowClose.notifyRemoval = notify }
    }
    let afterOrder = clock.systemUptime
    CATransaction.flush()
    let flushed = clock.systemUptime
    window.animationBehavior = animation
    // One record per successful hide, on the same monotonic clock as the desktop probe.
    let times = [entry, beforeOrder, afterOrder, flushed].map { String($0) }.joined(separator: " ")
    Logger(subsystem: "com.arcusis.browser", category: "window-close").notice(
      "Hide window \(number, privacy: .public) uptime \(times, privacy: .public)"
    )
    return hasLeftScreen
  }

  func returnToScreen() { returnToScreen(givingKeyboard: true) }

  private func returnToScreen(givingKeyboard: Bool) {
    stopWaiting()
    guard hasLeftScreen else { return }
    windowClose.notifyRemoval = nil
    offScreen.since = nil
    guard let window = hostWindow else { return }
    window.setOffScreenLayoutDeferred(false)
    window.alphaValue = offScreen.opacity
    window.showForPage(givingKeyboard: givingKeyboard)
  }

  /// A sheet gives the keyboard to its window, whatever window the user is typing in, and Return
  /// answers it with Leave. So the question waits then. A quit waits for every answer, so there it
  /// comes at once.
  func returnToAsk(_ id: UUID) -> Bool {
    if !hasLeftScreen {
      if runtime.isQuitting { return true }
      guard offScreen.waits == nil else { return false }
      // A Mini window can lose focus while its single page is deciding whether to ask.
      if !windowClose.keepsFocus || hostWindow?.isKeyWindow == true { return true }
    }
    let comesNow = runtime.isQuitting || mayTakeKeyboard()
    returnToScreen(givingKeyboard: comesNow)
    // The window can become key during its return, before a waiting question exists.
    if comesNow || hostWindow?.isKeyWindow == true { return true }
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
