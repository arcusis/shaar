// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import CoreLocation

/// AppKit responder helpers for embedded Chromium web views.
///
/// Chromium's `WebContentsViewCocoa` container does not accept first responder; its visible
/// `RenderWidgetHostViewCocoa` descendant owns keyboard input and Blink focus.
@MainActor
enum PageFocusTarget {
  /// Returns the deepest visible descendant that accepts first responder, or `root` itself when it
  /// accepts first responder directly.
  static func preferredResponder(in root: NSView) -> NSView? {
    guard !root.isHidden else { return nil }
    for subview in root.subviews where !subview.isHidden {
      if let nested = preferredResponder(in: subview) { return nested }
    }
    return root.acceptsFirstResponder ? root : nil
  }

  /// True when the window is key with no attached sheet and first responder is absent, on the
  /// window/hosting shell, hidden/detached, or stranded on the non-focusable page container.
  /// Returns false when an active visible control outside the page (such as a sidebar field,
  /// DevTools view, or extension panel) owns focus.
  static func shouldRestorePageFocus(in window: NSWindow, pageView: NSView) -> Bool {
    guard window.isKeyWindow, window.attachedSheet == nil,
      pageView.window === window, !pageView.isHiddenOrHasHiddenAncestor
    else { return false }
    guard let responder = window.firstResponder else { return true }
    if responder === window { return true }
    guard let responderView = responder as? NSView else { return false }
    if responderView.window !== window || responderView.isHiddenOrHasHiddenAncestor {
      return true
    }
    if responderView === pageView || responderView.isDescendant(of: pageView) {
      guard let target = preferredResponder(in: pageView) else { return false }
      return !responderView.isDescendant(of: target)
    }
    return NSStringFromClass(type(of: responderView)).contains("NSHostingView")
  }

  /// Moves first responder to the focusable descendant of `pageView` when needed.
  @discardableResult
  static func focus(_ pageView: NSView, in window: NSWindow) -> Bool {
    guard window.isKeyWindow, window.attachedSheet == nil,
      pageView.window === window, !pageView.isHiddenOrHasHiddenAncestor
    else { return false }
    let target = preferredResponder(in: pageView) ?? pageView
    if let responderView = window.firstResponder as? NSView,
      responderView.isDescendant(of: target)
    {
      return true
    }
    return window.makeFirstResponder(target)
  }
}

/// Restores a key browser window when macOS activates Shaar with no key or modal window (#4025).
@MainActor
final class AppActivationKeyWindowRestorer {
  private struct WeakWindow {
    weak var window: NSWindow?
  }

  var candidateWindow: () -> NSWindow?
  private let notifications: NotificationCenter
  private let isAppActive: () -> Bool
  private let currentKeyWindow: () -> NSWindow?
  private let currentModalWindow: () -> NSWindow?
  private let giveKeyboard: (NSWindow) -> Void
  private var recentKeyWindows: [WeakWindow] = []
  private var observer: NSObjectProtocol?

  init(
    candidateWindow: @escaping () -> NSWindow? = { nil },
    notifications: NotificationCenter = .default,
    isAppActive: @escaping () -> Bool = { NSApp.isActive },
    currentKeyWindow: @escaping () -> NSWindow? = { NSApp.keyWindow },
    currentModalWindow: @escaping () -> NSWindow? = { NSApp.modalWindow },
    giveKeyboard: @escaping (NSWindow) -> Void = { $0.makeKeyAndOrderFront(nil) }
  ) {
    self.candidateWindow = candidateWindow
    self.notifications = notifications
    self.isAppActive = isAppActive
    self.currentKeyWindow = currentKeyWindow
    self.currentModalWindow = currentModalWindow
    self.giveKeyboard = giveKeyboard
  }

  isolated deinit { stop() }

  /// Records a managed browser, Mini, or Private window as the most recently key window.
  func recordKeyWindow(_ window: NSWindow) {
    recentKeyWindows.removeAll { $0.window == nil || $0.window === window }
    recentKeyWindows.insert(WeakWindow(window: window), at: 0)
  }

  /// Returns recorded windows in most-recently-key order, pruning any released references.
  func recentWindows(matching allowed: [NSWindow]) -> [NSWindow] {
    recentKeyWindows.removeAll { $0.window == nil }
    return recentKeyWindows.compactMap(\.window).filter { candidate in
      allowed.contains { $0 === candidate }
    }
  }

  static func selectCandidate(
    preferred: NSWindow?, recent: [NSWindow] = [], others: [NSWindow]
  ) -> NSWindow? {
    let ordered = recent + [preferred].compactMap { $0 } + others
    return ordered.first {
      $0.isVisible && !$0.isMiniaturized && $0.isOnActiveSpace && $0.canBecomeKey
        && $0.attachedSheet == nil
    }
  }

  func start() {
    guard observer == nil else { return }
    observer = notifications.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.applicationDidBecomeActive() }
    }
  }

  func stop() {
    if let observer { notifications.removeObserver(observer) }
    observer = nil
  }

  private func applicationDidBecomeActive() {
    guard isAppActive(), currentKeyWindow() == nil, currentModalWindow() == nil,
      let target = candidateWindow()
    else { return }
    giveKeyboard(target)
  }
}

/// Reactivates the requesting browser window once macOS's one-time CoreLocation prompt finishes
/// (#4025).
///
/// Clicking Allow in `CoreLocationAgent` deactivates Shaar while leaving Shaar's menu bar visible,
/// and macOS can leave the browser window inactive after the dialog closes. Observing CoreLocation
/// authorization changes without requesting authorization lets Shaar restore its window immediately
/// when the user answers, without stealing focus if the user switched to another regular app.
@MainActor
final class LocationPromptWindowRestorer {
  struct FrontmostApplicationState: Sendable, Equatable {
    let pid: pid_t
    let bundleIdentifier: String?
    let isRegular: Bool

    init(pid: pid_t, bundleIdentifier: String?, isRegular: Bool) {
      self.pid = pid
      self.bundleIdentifier = bundleIdentifier
      self.isRegular = isRegular
    }

    init(_ app: NSRunningApplication) {
      self.pid = app.processIdentifier
      self.bundleIdentifier = app.bundleIdentifier
      self.isRegular = app.activationPolicy == .regular
    }
  }

  private static let locationAgentBundleID = "com.apple.CoreLocationAgent"

  private let authorizationStatus: () -> CLAuthorizationStatus
  private let startObservingAuthorization:
    @MainActor (@escaping @Sendable (CLAuthorizationStatus) -> Void) -> () -> Void
  private let isAppActive: () -> Bool
  private let currentModalWindow: () -> NSWindow?
  private let frontmostApp: () -> FrontmostApplicationState?
  private let currentPID: pid_t
  private let activateApp: () -> Void
  private let giveKeyboard: (NSWindow) -> Void
  var onWindowRestored: (NSWindow) -> Void
  private let workspaceNotifications: NotificationCenter
  private let settleDelay: Duration
  private let timeout: Duration

  private weak var targetWindow: NSWindow?
  private var stopAuthorizationObserver: (() -> Void)?
  private var workspaceObserver: NSObjectProtocol?
  private var timeoutTask: Task<Void, Never>?
  private var settleTask: Task<Void, Never>?

  init(
    authorizationStatus: @escaping () -> CLAuthorizationStatus = {
      CLLocationManager().authorizationStatus
    },
    startObservingAuthorization:
      @escaping @MainActor (@escaping @Sendable (CLAuthorizationStatus) -> Void) -> () -> Void =
      LocationPromptWindowRestorer.liveAuthorizationObserver,
    isAppActive: @escaping () -> Bool = { NSApp.isActive },
    currentModalWindow: @escaping () -> NSWindow? = { NSApp.modalWindow },
    frontmostApp: @escaping () -> FrontmostApplicationState? = {
      NSWorkspace.shared.frontmostApplication.map(FrontmostApplicationState.init)
    },
    currentPID: pid_t = ProcessInfo.processInfo.processIdentifier,
    activateApp: @escaping () -> Void = { NSApp.activate() },
    giveKeyboard: @escaping (NSWindow) -> Void = { $0.makeKeyAndOrderFront(nil) },
    onWindowRestored: @escaping (NSWindow) -> Void = { _ in },
    workspaceNotifications: NotificationCenter = NSWorkspace.shared.notificationCenter,
    settleDelay: Duration = .milliseconds(150),
    timeout: Duration = .seconds(60)
  ) {
    self.authorizationStatus = authorizationStatus
    self.startObservingAuthorization = startObservingAuthorization
    self.isAppActive = isAppActive
    self.currentModalWindow = currentModalWindow
    self.frontmostApp = frontmostApp
    self.currentPID = currentPID
    self.activateApp = activateApp
    self.giveKeyboard = giveKeyboard
    self.onWindowRestored = onWindowRestored
    self.workspaceNotifications = workspaceNotifications
    self.settleDelay = settleDelay
    self.timeout = timeout
  }

  isolated deinit { cancel() }

  var isArmed: Bool { stopAuthorizationObserver != nil }

  static func allowsActivation(
    frontmost: FrontmostApplicationState?, currentPID: pid_t
  ) -> Bool {
    guard let frontmost else { return true }
    if frontmost.pid == currentPID { return true }
    if frontmost.bundleIdentifier == locationAgentBundleID { return true }
    return !frontmost.isRegular
  }

  func arm(for window: NSWindow) {
    cancel()
    guard authorizationStatus() == .notDetermined else { return }
    targetWindow = window
    workspaceObserver = workspaceNotifications.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] note in
      let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      let state = app.map(FrontmostApplicationState.init)
      MainActor.assumeIsolated { self?.workspaceDidActivateApplication(state) }
    }
    stopAuthorizationObserver = startObservingAuthorization { [weak self] status in
      Task { @MainActor [weak self] in
        self?.handleAuthorizationStatus(status)
      }
    }
    let timeout = self.timeout
    timeoutTask = Task { [weak self] in
      do { try await Task.sleep(for: timeout) } catch { return }
      self?.cancel()
    }
  }

  func cancel() {
    stopAuthorizationObserver?()
    stopAuthorizationObserver = nil
    if let workspaceObserver { workspaceNotifications.removeObserver(workspaceObserver) }
    workspaceObserver = nil
    timeoutTask?.cancel()
    timeoutTask = nil
    settleTask?.cancel()
    settleTask = nil
    targetWindow = nil
  }

  private func workspaceDidActivateApplication(_ state: FrontmostApplicationState?) {
    guard isArmed else { return }
    let active = state ?? frontmostApp()
    if !Self.allowsActivation(frontmost: active, currentPID: currentPID) {
      cancel()
    }
  }

  private func handleAuthorizationStatus(_ status: CLAuthorizationStatus) {
    guard isArmed, status != .notDetermined else { return }
    let window = targetWindow
    cancel()
    guard let window else { return }
    restoreIfEligible(window)
    let settleDelay = self.settleDelay
    settleTask = Task { [weak self, weak window] in
      do { try await Task.sleep(for: settleDelay) } catch { return }
      guard let self, let window, !Task.isCancelled else { return }
      self.restoreIfEligible(window)
      self.settleTask = nil
    }
  }

  private func restoreIfEligible(_ window: NSWindow) {
    guard currentModalWindow() == nil,
      window.isVisible, !window.isMiniaturized, window.isOnActiveSpace,
      window.attachedSheet == nil,
      Self.allowsActivation(frontmost: frontmostApp(), currentPID: currentPID)
    else { return }
    if !isAppActive() { activateApp() }
    if !window.isKeyWindow { giveKeyboard(window) }
    onWindowRestored(window)
  }

  static func liveAuthorizationObserver(
    _ onChange: @escaping @Sendable (CLAuthorizationStatus) -> Void
  ) -> () -> Void {
    let observer = CoreLocationAuthorizationObserver(onChange: onChange)
    return { observer.stop() }
  }
}

private final class CoreLocationAuthorizationObserver: NSObject, CLLocationManagerDelegate {
  private let manager: CLLocationManager
  private let onChange: @Sendable (CLAuthorizationStatus) -> Void

  init(onChange: @escaping @Sendable (CLAuthorizationStatus) -> Void) {
    self.manager = CLLocationManager()
    self.onChange = onChange
    super.init()
    self.manager.delegate = self
  }

  func stop() {
    manager.delegate = nil
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    onChange(manager.authorizationStatus)
  }
}
