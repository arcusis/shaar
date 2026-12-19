// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// What AppKit says about a window at one moment.
struct WindowReport: Equatable {
  /// False for a hidden verification window, which is never ordered in.
  var isOrderedIn = true
  var isMiniaturized = false
  var isKey = true
  /// Some part of the window is drawn; false while other windows cover it.
  var isDrawn = true
  var isOnActiveSpace = true
  var hasOtherDisplays = false

  /// The user turned to another window, and no other display can still show this one.
  var lostKeyboard: Bool { isOrderedIn && !isKey && !hasOtherDisplays }
  var isOnScreen: Bool {
    guard !isMiniaturized else { return false }
    return !isOrderedIn || (isDrawn && isOnActiveSpace && !lostKeyboard)
  }
}

extension WindowReport {
  @MainActor
  init(_ window: NSWindow?) {
    guard let window else {
      self.init(isOrderedIn: false)
      return
    }
    self.init(
      isOrderedIn: window.isVisible, isMiniaturized: window.isMiniaturized,
      isKey: window.isKeyWindow, isDrawn: window.occlusionState.contains(.visible),
      isOnActiveSpace: window.isOnActiveSpace, hasOtherDisplays: NSScreen.screens.count > 1)
  }
}

/// Whether the user has left a window. One report from macOS does not decide that, because
/// occlusion and Space reports arrive early, late and out of order around native fullscreen.
struct WindowPresence {
  /// How long a window must stay covered or on another Space before that counts.
  static let settleTime = Duration.milliseconds(150)

  private(set) var isOnScreen = true
  /// Native fullscreen moved the window, and macOS has not shown it again yet.
  private var awaitsArrival = false
  private var unseenSince: ContinuousClock.Instant?
  /// The window looks covered or elsewhere, and has to be checked again after `settleTime`.
  var needsRecheck: Bool { unseenSince != nil }

  mutating func update(
    _ report: WindowReport, isTransitioning: Bool = false, now: ContinuousClock.Instant = .now
  ) {
    guard !report.isMiniaturized else { return settle(false) }
    guard !isTransitioning else {
      unseenSince = nil
      return
    }
    guard !report.isOnScreen else { return settle(true) }
    guard isOnScreen else { return }
    // The window still has the keyboard, so macOS is late to show it. This has no time limit.
    if awaitsArrival && report.isKey { return }
    guard !report.lostKeyboard else { return settle(false) }
    let since = unseenSince ?? now
    unseenSince = since
    if now - since >= Self.settleTime { settle(false) }
  }

  /// macOS finishes a native fullscreen animation before it shows the window in its new place.
  mutating func transitionEnded() {
    awaitsArrival = isOnScreen
    unseenSince = nil
  }

  private mutating func settle(_ isOnScreen: Bool) {
    self.isOnScreen = isOnScreen
    awaitsArrival = false
    unseenSince = nil
  }
}
