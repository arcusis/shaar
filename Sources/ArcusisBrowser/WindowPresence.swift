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
  /// Another normal window (or another app's modal panel) sits in front of this window on screen.
  var hasNormalWindowInFront = true

  /// The user turned to another window on the only display: either another normal window or
  /// another app's modal panel sits in front of this one, or this window is already covered or on
  /// another Space without the keyboard.
  var lostKeyboard: Bool {
    isOrderedIn && !isKey && !hasOtherDisplays
      && (hasNormalWindowInFront || !isDrawn || !isOnActiveSpace)
  }
  var isOnScreen: Bool {
    guard !isMiniaturized else { return false }
    return !isOrderedIn || (isDrawn && isOnActiveSpace && !lostKeyboard)
  }
}

extension WindowReport {
  @MainActor
  init(_ window: NSWindow?, checkFrontWindow: Bool = true) {
    guard let window else {
      self.init(isOrderedIn: false)
      return
    }
    let isOrderedIn = window.isVisible
    let isMiniaturized = window.isMiniaturized
    let isKey = window.isKeyWindow
    let isDrawn = window.occlusionState.contains(.visible)
    let isOnActiveSpace = window.isOnActiveSpace
    let hasOtherDisplays = NSScreen.screens.count > 1
    let needsFrontCheck =
      checkFrontWindow && isOrderedIn && !isMiniaturized && !isKey && !hasOtherDisplays && isDrawn
      && isOnActiveSpace
    let hasNormalWindowInFront =
      needsFrontCheck ? Self.hasNormalWindowInFront(of: window) : true
    self.init(
      isOrderedIn: isOrderedIn, isMiniaturized: isMiniaturized,
      isKey: isKey, isDrawn: isDrawn,
      isOnActiveSpace: isOnActiveSpace, hasOtherDisplays: hasOtherDisplays,
      hasNormalWindowInFront: hasNormalWindowInFront)
  }

  /// Whether any visible normal-layer window (excluding this window's own sheet and child
  /// windows) or another app's modal panel sits above `window` on screen. Fails closed to `true`
  /// when the window has no WindowServer ID or the window list cannot be read.
  @MainActor
  static func hasNormalWindowInFront(of window: NSWindow) -> Bool {
    guard let windowID = CGWindowID(exactly: window.windowNumber), windowID != kCGNullWindowID
    else { return true }
    let list =
      CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow, .excludeDesktopElements], windowID)
      as? [[String: Any]]
    return hasNormalWindowInFront(in: list, excluding: ownedWindowNumbers(of: window))
  }

  /// The sheet and child windows of `window`, and those that they show in turn.
  @MainActor
  static func ownedWindowNumbers(of window: NSWindow) -> Set<Int> {
    var numbers = Set<Int>()
    for owned in (window.childWindows ?? []) + [window.attachedSheet].compactMap({ $0 }) {
      numbers.insert(owned.windowNumber)
      numbers.formUnion(ownedWindowNumbers(of: owned))
    }
    return numbers
  }

  static func hasNormalWindowInFront(
    in list: [[String: Any]]?, excluding ownWindowNumbers: Set<Int> = [],
    ownPID: pid_t = ProcessInfo.processInfo.processIdentifier
  ) -> Bool {
    guard let list else { return true }
    let modalPanelLayer = Int(CGWindowLevelForKey(.modalPanelWindow))
    for entry in list {
      if (entry[kCGWindowIsOnscreen as String] as? Bool) == false { continue }
      let alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
      guard alpha > 0 else { continue }
      guard let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
        let rect = CGRect(dictionaryRepresentation: bounds),
        rect.width > 1, rect.height > 1
      else { continue }
      guard let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue else { continue }
      if layer == 0 {
        let number = (entry[kCGWindowNumber as String] as? NSNumber)?.intValue
        if let number, ownWindowNumbers.contains(number) { continue }
        return true
      }
      if layer == modalPanelLayer {
        let ownerPID = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
        if ownerPID != ownPID { return true }
      }
    }
    return false
  }
}

/// Whether the user has left a window. One report from macOS does not decide that, because
/// occlusion and Space reports arrive early, late and out of order around native fullscreen.
struct WindowPresence {
  /// Visual developer tools have nothing to refresh while all app windows
  /// are covered. Wait for AppKit instead of waking each inspector on a timer.
  @MainActor static func waitUntilVisible() async {
    guard let app = NSApp, app.activationPolicy() == .regular,
      !app.occlusionState.contains(.visible)
    else { return }
    let changes = NotificationCenter.default.notifications(
      named: NSApplication.didChangeOcclusionStateNotification, object: app
    ).map { _ in () }
    for await _ in changes {
      if Task.isCancelled || app.occlusionState.contains(.visible) { return }
    }
  }

  /// How long a window must stay covered or on another Space before that counts.
  static let settleTime = Duration.milliseconds(150)
  /// Bounded recheck after Space or app activation changes; macOS can activate Finder or Shaar
  /// ~240 ms before showing the browser window's Space.
  static let spaceReturnRecheckDelay = Duration.milliseconds(350)
  /// Short step between bounded front-window checks after key resignation or app activation while
  /// waiting for a newly launched app's window to commit to WindowServer.
  static let frontWindowRecheckInterval = Duration.milliseconds(50)
  /// Maximum number of short-step front-window checks (12 x 50 ms = 600 ms).
  static let frontWindowRecheckMaxSteps = 12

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

/// Observes AppKit window and workspace notifications that affect whether a browser window's
/// active page is on screen. Shared by main browser windows and Mini windows.
@MainActor
final class WindowPresenceObservers {
  private var windowObservers: [NSObjectProtocol] = []
  private var workspaceObservers: [NSObjectProtocol] = []

  init(window: NSWindow, engine: BrowserEngine) {
    let center = NotificationCenter.default
    for name in [
      NSWindow.didBecomeKeyNotification, NSWindow.didMiniaturizeNotification,
      NSWindow.didDeminiaturizeNotification, NSWindow.didChangeOcclusionStateNotification,
    ] {
      windowObservers.append(
        center.addObserver(forName: name, object: window, queue: .main) { [weak engine] _ in
          MainActor.assumeIsolated { engine?.handOffPictureInPicture() }
        })
    }
    windowObservers.append(
      center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) {
        [weak engine] _ in
        MainActor.assumeIsolated { engine?.showWaitingQuestion() }
      })
    windowObservers.append(
      center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) {
        [weak engine] _ in
        MainActor.assumeIsolated { engine?.windowResignedKey() }
      })
    let workspaceCenter = NSWorkspace.shared.notificationCenter
    workspaceObservers.append(
      workspaceCenter.addObserver(
        forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
      ) { [weak engine] _ in
        MainActor.assumeIsolated { engine?.spaceOrActivationChanged(appActivated: false) }
      })
    workspaceObservers.append(
      workspaceCenter.addObserver(
        forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
      ) { [weak engine] _ in
        MainActor.assumeIsolated { engine?.spaceOrActivationChanged(appActivated: true) }
      })
  }

  isolated deinit {
    stop()
  }

  func stop() {
    let center = NotificationCenter.default
    for observer in windowObservers { center.removeObserver(observer) }
    windowObservers.removeAll()
    let workspaceCenter = NSWorkspace.shared.notificationCenter
    for observer in workspaceObservers { workspaceCenter.removeObserver(observer) }
    workspaceObservers.removeAll()
  }
}
