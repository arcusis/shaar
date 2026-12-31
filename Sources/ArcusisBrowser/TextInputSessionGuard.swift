// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Carbon.HIToolbox
import Foundation
import IOKit
import os

/// Snapshot of macOS Secure Event Input state used by the second-line-of-defense check.
struct SecureInputSnapshot: Equatable, Sendable {
  let isEnabled: Bool
  let holderPID: Int32?
  let autoFillPanelPIDs: Set<Int32>
}

/// Abstracted AppKit/system surface so every transition and counter-test runs deterministically in unit tests.
@MainActor
protocol TextInputSessionEnvironment: AnyObject {
  var isAppActive: Bool { get }
  var isSecureInputEnabled: Bool { get }
  var currentPID: Int32 { get }
  var hasCurrentInputContext: Bool { get }
  var allWindows: [NSWindow] { get }

  func isFirstResponderOwned(by pageView: NSView, in window: NSWindow) -> Bool
  func currentInputContextBelongs(to pageView: NSView) -> Bool
  func currentInputContextBelongs(to window: NSWindow) -> Bool
  func deactivateCurrentInputContext()
  func activateCurrentInputContext()
  func discardMarkedTextInCurrentInputContext()
  func endEditing(in window: NSWindow)
  func resignFirstResponder(in window: NSWindow)
  func updateWindows()
  func readSecureInputSnapshot() -> SecureInputSnapshot
  func logWarning(_ message: String)
}

@MainActor
final class LiveTextInputSessionEnvironment: TextInputSessionEnvironment {
  private static let logger = Logger(
    subsystem: "com.arcusis.browser", category: "TextInputSessionGuard")
  private static let autoFillServiceNames: Set<String> = [
    "AutoFillPanelService",
    "LocalAuthenticationRemoteService",
  ]

  var isAppActive: Bool { NSApp?.isActive ?? false }
  var isSecureInputEnabled: Bool { IsSecureEventInputEnabled() }
  var currentPID: Int32 { getpid() }
  var hasCurrentInputContext: Bool { NSTextInputContext.current != nil }
  var allWindows: [NSWindow] { NSApp?.windows ?? [] }

  func isFirstResponderOwned(by pageView: NSView, in window: NSWindow) -> Bool {
    guard let responder = window.firstResponder as? NSView else { return false }
    return responder === pageView || responder.isDescendant(of: pageView)
  }

  func currentInputContextBelongs(to pageView: NSView) -> Bool {
    guard let clientView = NSTextInputContext.current?.client as? NSView else { return false }
    return clientView === pageView || clientView.isDescendant(of: pageView)
  }

  func currentInputContextBelongs(to window: NSWindow) -> Bool {
    guard let clientView = NSTextInputContext.current?.client as? NSView else { return false }
    return clientView.window === window
  }

  func deactivateCurrentInputContext() {
    NSTextInputContext.current?.deactivate()
  }

  func activateCurrentInputContext() {
    NSTextInputContext.current?.activate()
  }

  func discardMarkedTextInCurrentInputContext() {
    NSTextInputContext.current?.discardMarkedText()
  }

  func endEditing(in window: NSWindow) {
    window.endEditing(for: nil)
  }

  func resignFirstResponder(in window: NSWindow) {
    if window.firstResponder !== window {
      _ = window.makeFirstResponder(nil)
    }
  }

  func updateWindows() {
    NSApp?.updateWindows()
  }

  func readSecureInputSnapshot() -> SecureInputSnapshot {
    let enabled = IsSecureEventInputEnabled()
    let holder = Self.readSecureInputPID()
    let panelPIDs = Self.runningAutoFillPanelPIDs()
    return SecureInputSnapshot(isEnabled: enabled, holderPID: holder, autoFillPanelPIDs: panelPIDs)
  }

  func logWarning(_ message: String) {
    Self.logger.warning("\(message, privacy: .public)")
  }

  private static func readSecureInputPID() -> Int32? {
    let hid = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
    if hid != 0 {
      defer { IOObjectRelease(hid) }
      if let prop = IORegistryEntryCreateCFProperty(
        hid, "IOConsoleUsers" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
        let pid = pidFromConsoleUsers(prop)
      {
        return pid
      }
    }
    let root = IORegistryGetRootEntry(kIOMainPortDefault)
    if root != 0 {
      defer { IOObjectRelease(root) }
      if let prop = IORegistryEntryCreateCFProperty(
        root, "IOConsoleUsers" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
        let pid = pidFromConsoleUsers(prop)
      {
        return pid
      }
    }
    return nil
  }

  private static func pidFromConsoleUsers(_ property: Any) -> Int32? {
    guard let users = property as? [[String: Any]] else { return nil }
    let active = users.first { ($0["kCGSSessionOnConsoleKey"] as? Bool) == true } ?? users.first
    if let number = active?["kCGSSessionSecureInputPID"] as? NSNumber {
      return number.int32Value
    }
    for user in users {
      if let number = user["kCGSSessionSecureInputPID"] as? NSNumber {
        return number.int32Value
      }
    }
    return nil
  }

  private static func runningAutoFillPanelPIDs() -> Set<Int32> {
    var result: Set<Int32> = []
    for app in NSWorkspace.shared.runningApplications {
      if let name = app.localizedName, autoFillServiceNames.contains(name) {
        result.insert(app.processIdentifier)
      }
    }
    return result
  }
}

/// Manages AppKit text input sessions so macOS AutoFillPanelService / Secure Event Input
/// are never left orphaned when pages depart or Shaar leaves the foreground, without stealing
/// cursor or IME composition from Shaar UI fields or other windows.
@MainActor
final class TextInputSessionGuard {
  static let shared = TextInputSessionGuard(environment: LiveTextInputSessionEnvironment())

  private let environment: any TextInputSessionEnvironment
  private let now: () -> Date
  private var deactivatedOnResign = false
  private var observers: [NSObjectProtocol] = []

  init(
    environment: any TextInputSessionEnvironment,
    now: @escaping () -> Date = Date.init
  ) {
    self.environment = environment
    self.now = now
  }

  func installAppLifecycleObservers(in center: NotificationCenter = .default) {
    guard observers.isEmpty else { return }
    observers = [
      center.addObserver(
        forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.handleApplicationDidResignActive() }
      },
      center.addObserver(
        forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.handleApplicationDidBecomeActive() }
      },
      center.addObserver(
        forName: NSApplication.willTerminateNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.handleApplicationWillTerminate() }
      },
    ]
  }

  /// App switch: ONLY deactivate NSTextInputContext to dismiss any AutoFill panel.
  /// Never clears firstResponder, never ends editing, and never discards IME marked text
  /// so returning from Bitwarden/Mail keeps cursor position and half-typed Hebrew/Japanese text.
  func handleApplicationDidResignActive() {
    if environment.hasCurrentInputContext {
      environment.deactivateCurrentInputContext()
      deactivatedOnResign = true
    } else {
      deactivatedOnResign = false
    }
    enforceBackgroundSecureInputGuard(reason: "app-resign-active")
  }

  /// Returning to Shaar: re-activate the text input context deactivated on resign.
  func handleApplicationDidBecomeActive() {
    guard deactivatedOnResign else { return }
    deactivatedOnResign = false
    environment.activateCurrentInputContext()
  }

  /// Tab switch: old page gives up NSTextInputContext ONLY if the current context belongs to it,
  /// never touching another window's input context or Shaar UI fields.
  func deactivateForTabSwitch(departingPageView: NSView?) {
    guard let departingPageView, environment.currentInputContextBelongs(to: departingPageView)
    else {
      return
    }
    environment.deactivateCurrentInputContext()
    environment.updateWindows()
  }

  /// Departing page (new main-document commit or tab close).
  /// - If `pageView` is nil (e.g. sleeping or already-gone tab), does nothing so Shaar UI fields
  ///   such as the address bar are never disturbed.
  /// - When `onlyIfSecureInputEnabled` is true (document commit), does nothing unless macOS
  ///   Secure Event Input is currently active, avoiding spurious blur/focus/VoiceOver events.
  /// - ONLY acts if `pageView` owns the window's first responder or `NSTextInputContext.current`.
  /// Returns true when `pageView` itself owned first responder and was resigned.
  @discardableResult
  func endSessionForDepartingPage(
    _ pageView: NSView?,
    in window: NSWindow?,
    reason: String,
    onlyIfSecureInputEnabled: Bool = false
  ) -> Bool {
    _ = reason
    guard let pageView else { return false }
    if onlyIfSecureInputEnabled, !isSecureInputHeldByShaarOrAutoFill() {
      return false
    }

    let pageWasFirstResponder =
      window.map { environment.isFirstResponderOwned(by: pageView, in: $0) } ?? false
    let ownsInputContext = environment.currentInputContextBelongs(to: pageView)
    guard pageWasFirstResponder || ownsInputContext else { return false }

    if pageWasFirstResponder, let window {
      environment.endEditing(in: window)
      environment.resignFirstResponder(in: window)
    }
    if ownsInputContext {
      environment.discardMarkedTextInCurrentInputContext()
      environment.deactivateCurrentInputContext()
    }
    environment.updateWindows()
    return pageWasFirstResponder
  }

  /// Closing window: ends editing/resigns first responder in that closing window, and ONLY
  /// discards/deactivates `NSTextInputContext.current` if it belongs to that closing window.
  func endSessionForClosingWindow(_ window: NSWindow?, reason: String) {
    _ = reason
    guard let window else { return }
    let ownsInputContext = environment.currentInputContextBelongs(to: window)
    environment.endEditing(in: window)
    environment.resignFirstResponder(in: window)
    if ownsInputContext {
      environment.discardMarkedTextInCurrentInputContext()
      environment.deactivateCurrentInputContext()
    }
    environment.updateWindows()
  }

  /// App quit: tear down every open window's text input session before termination.
  func handleApplicationWillTerminate() {
    for window in environment.allWindows {
      environment.endEditing(in: window)
      environment.resignFirstResponder(in: window)
    }
    environment.discardMarkedTextInCurrentInputContext()
    environment.deactivateCurrentInputContext()
    environment.updateWindows()
  }

  /// True when macOS Secure Event Input is active and attributed to Shaar or an AutoFill panel
  /// (or when IOKit cannot attribute a holder PID). Unrelated holders such as `loginwindow` on a
  /// locked screen or Terminal Secure Keyboard Entry must not cause Shaar to resign focus on
  /// every document navigation.
  private func isSecureInputHeldByShaarOrAutoFill() -> Bool {
    guard environment.isSecureInputEnabled else { return false }
    let snapshot = environment.readSecureInputSnapshot()
    if snapshot.isEnabled, let holder = snapshot.holderPID {
      return holder == environment.currentPID || snapshot.autoFillPanelPIDs.contains(holder)
    }
    return true
  }

  /// Second line of defense: if Shaar is NOT frontmost yet Secure Event Input is held by Shaar
  /// (or AutoFillPanelService), deactivate NSTextInputContext once and log 1 line (timestamp + reason,
  /// zero URLs/addresses). Never loops and never calls raw DisableSecureEventInput().
  @discardableResult
  func enforceBackgroundSecureInputGuard(reason: String) -> Bool {
    guard !environment.isAppActive else { return false }
    let snapshot = environment.readSecureInputSnapshot()
    guard snapshot.isEnabled, let holder = snapshot.holderPID else { return false }
    let heldByShaarOrAutoFill =
      holder == environment.currentPID || snapshot.autoFillPanelPIDs.contains(holder)
    guard heldByShaarOrAutoFill else { return false }

    environment.deactivateCurrentInputContext()
    let timestamp = ISO8601DateFormatter().string(from: now())
    environment.logWarning(
      "[\(timestamp)] TextInputSessionGuard deactivated background input context (reason=\(reason))"
    )
    return true
  }
}
