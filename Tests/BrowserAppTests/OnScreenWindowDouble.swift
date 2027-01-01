// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// Answers as a window on screen would, and records what the app asks of it.
final class OnScreenWindowDouble: FieldTestWindow {
  var shown = true
  var key = true
  var acceptsKey = true
  var acceptsMain = true
  var drawn = true
  var elsewhere = false
  var fullscreen = false
  var toggles = 0
  private(set) var escapes = 0
  /// Runs before this window becomes key. macOS takes the keyboard from the other window first.
  var beforeKey: (() -> Void)?
  /// Grows with every window that becomes key, so a test can tell which was last.
  private(set) var keyOrder = 0
  private static var lastKeyOrder = 0
  /// Chosen as the next key and main window without being ordered in front of anything.
  private(set) var isNextKey = false
  private(set) var isNextMain = false
  override var isVisible: Bool { shown }
  override var claimsKeyboard: Bool { key }
  override var canBecomeKey: Bool { acceptsKey }
  override var canBecomeMain: Bool { acceptsMain }
  override var isOnActiveSpace: Bool { !elsewhere }
  override var occlusionState: NSWindow.OcclusionState { drawn ? .visible : [] }
  override var styleMask: NSWindow.StyleMask {
    get { fullscreen ? super.styleMask.union(.fullScreen) : super.styleMask }
    set { super.styleMask = newValue }
  }
  override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
  override func makeKeyAndOrderFront(_ sender: Any?) {
    beforeKey?()
    key = true
    Self.lastKeyOrder += 1
    keyOrder = Self.lastKeyOrder
  }
  override func makeKey() { isNextKey = true }
  override func makeMain() { isNextMain = true }
  override func toggleFullScreen(_ sender: Any?) { toggles += 1 }
  override func cancelOperation(_ sender: Any?) { escapes += 1 }

  func loseKeyboard() {
    key = false
    report(NSWindow.didResignKeyNotification)
  }

  func report(_ names: Notification.Name...) {
    for name in names { NotificationCenter.default.post(name: name, object: self) }
  }

  func finishEntry() {
    report(NSWindow.willEnterFullScreenNotification)
    fullscreen = true
    report(NSWindow.didEnterFullScreenNotification)
  }

  func finishExit() {
    report(NSWindow.willExitFullScreenNotification)
    fullscreen = false
    report(NSWindow.didExitFullScreenNotification)
  }
}

/// Lets work that waits for the next turns of the main queue run.
@MainActor
func mainQueueTurns(_ count: Int = 3) async {
  for _ in 0..<count {
    await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
  }
}
