// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ChromiumBridge

/// Chromium's picture-in-picture windows, and the browser window each of them belongs to (#3986).
///
/// A floating window can hold the keyboard but has no tabs, so the browser's shortcuts act on its
/// owner. The engine does not name the owner of a picture-in-picture document. A page needs a
/// click to open one, so the owner is the browser window that had the keyboard just before. The
/// title, which Chromium copies from the page, corrects this when the user moved on meanwhile.
@MainActor
final class FloatingPageWindows {
  /// A browser window that can own a floating one.
  struct Owner {
    let window: NSWindow
    let hasPageTitle: @MainActor (String) -> Bool
    /// The floating video window that the engine reports for a tab of this window.
    var video: NSWindow?
  }

  var owners: () -> [Owner]
  private let notifications: NotificationCenter
  private let isAppActive: () -> Bool
  private let giveKeyboard: (NSWindow) -> Void
  private let openers = NSMapTable<NSWindow, NSWindow>.weakToWeakObjects()
  private weak var lastKeyOwner: NSWindow?
  private var observers: [NSObjectProtocol] = []

  init(
    owners: @escaping () -> [Owner] = { [] },
    notifications: NotificationCenter = .default,
    isAppActive: @escaping () -> Bool = { NSApp?.isActive ?? false },
    giveKeyboard: @escaping (NSWindow) -> Void = { $0.makeKeyAndOrderFront(nil) }
  ) {
    self.owners = owners
    self.notifications = notifications
    self.isAppActive = isAppActive
    self.giveKeyboard = giveKeyboard
  }

  isolated deinit { stop() }

  static func root(of window: NSWindow?) -> NSWindow? {
    var window = window
    while let parent = window?.sheetParent { window = parent }
    return window
  }

  /// Whether the user is using a floating window right now, as its Back to Tab needs. `event` is the
  /// one that the app is handling, and it stays the last one while a page acts on its own.
  static func isInUse(
    event: NSEvent? = NSApp?.currentEvent, keyWindow: NSWindow? = NSApp?.keyWindow,
    now: TimeInterval = ProcessInfo.processInfo.systemUptime
  ) -> Bool {
    if let key = root(of: keyWindow), ARCIsPictureInPictureWindow(key) { return true }
    guard let event, [.leftMouseDown, .leftMouseUp, .keyDown, .keyUp].contains(event.type),
      now - event.timestamp < 1, let window = root(of: event.window)
    else { return false }
    return ARCIsPictureInPictureWindow(window)
  }

  /// The floating window that has the keyboard, if `key` is one.
  func floatingWindow(for key: NSWindow?) -> NSWindow? {
    Self.root(of: key).flatMap { ARCIsPictureInPictureWindow($0) ? $0 : nil }
  }

  /// The window that browser commands act on while `key` has the keyboard.
  func commandWindow(for key: NSWindow?) -> NSWindow? {
    guard let floating = floatingWindow(for: key) else { return Self.root(of: key) }
    return owner(of: floating)
  }

  /// Nil when several windows could be the owner. A guess could send a private window's command
  /// to a regular one.
  func owner(of floating: NSWindow) -> NSWindow? {
    let owners = owners()
    if let playing = owners.first(where: { $0.video === floating }) { return playing.window }
    let opener = openers.object(forKey: floating) ?? lastKeyOwner
    let titled = owners.filter { $0.hasPageTitle(floating.title) }
    let candidates = titled.isEmpty ? owners : titled
    if let opener = candidates.first(where: { $0.window === opener }) { return opener.window }
    return titled.count == 1 ? titled[0].window : nil
  }

  func start() {
    guard observers.isEmpty else { return }
    observe(NSWindow.didBecomeKeyNotification) { $0.windowBecameKey($1) }
    observe(NSWindow.didChangeOcclusionStateNotification) { $0.noteOpener(of: $1) }
    observe(NSWindow.didResignKeyNotification) { $0.windowResignedKey($1) }
  }

  func stop() {
    for observer in observers { notifications.removeObserver(observer) }
    observers.removeAll()
  }

  private func observe(
    _ name: Notification.Name,
    _ action: @escaping @MainActor (FloatingPageWindows, NSWindow) -> Void
  ) {
    observers.append(
      notifications.addObserver(forName: name, object: nil, queue: nil) {
        [weak self] note in
        let window = note.object as? NSWindow
        if Thread.isMainThread {
          MainActor.assumeIsolated {
            if let self, let window { action(self, window) }
          }
        } else {
          DispatchQueue.main.async { [weak self] in
            if let self, let window { action(self, window) }
          }
        }
      })
  }

  private func windowBecameKey(_ window: NSWindow) {
    if ARCIsPictureInPictureWindow(window) {
      noteOpener(of: window)
      return
    }
    lastKeyOwner = window
  }

  private func noteOpener(of window: NSWindow) {
    guard ARCIsPictureInPictureWindow(window), openers.object(forKey: window) == nil else { return }
    guard let lastKeyOwner, owners().contains(where: { $0.window === lastKeyOwner }) else { return }
    openers.setObject(lastKeyOwner, forKey: window)
  }

  /// A floating window that closes while it has the keyboard returns it to its owner. AppKit would
  /// pick any window. One that only loses the keyboard, to another window or app, changes nothing.
  private func windowResignedKey(_ window: NSWindow) {
    guard ARCIsPictureInPictureWindow(window), let owner = owner(of: window) else { return }
    Task { [weak self] in
      guard let self, !window.isVisible, self.isAppActive(), owner.isVisible,
        owner.isOnActiveSpace
      else { return }
      self.giveKeyboard(owner)
    }
  }
}
