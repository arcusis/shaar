// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore

/// Applies right-to-left layout direction to Shaar's own menus when Shaar runs in a right-to-left
/// language on an English macOS system, without touching Chromium `<select>` popup menus whose
/// direction belongs to the web page.
///
/// SwiftUI `.contextMenu` builds an `NSMenu` that inherits `NSApp.userInterfaceLayoutDirection`
/// (which stays left-to-right under per-app `AppleLanguages` override) instead of the view
/// environment `layoutDirection`. Observing `NSMenu.didBeginTrackingNotification` synchronously
/// (`queue: nil`) runs before `menuWillOpen(_:)` and before AppKit lays out menu items.
@MainActor
enum MenuDirection {
  private(set) static var observer: (any NSObjectProtocol)?

  /// One observer serves the whole app, however often this is called.
  static func start(for language: BrowserLanguage) {
    guard language.isRightToLeft, observer == nil else { return }
    observer = NotificationCenter.default.addObserver(
      forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil
    ) { note in
      guard Thread.isMainThread else { return }
      nonisolated(unsafe) let menu = note.object as? NSMenu
      MainActor.assumeIsolated {
        guard let menu, menu !== NSApp.mainMenu, isSwiftUIMenu(menu) else { return }
        apply(.rightToLeft, to: menu)
      }
    }
  }

  /// Only SwiftUI-owned menus (`.contextMenu` / `Menu`) are flipped globally on tracking.
  /// Web page `<select>` menus created by Chromium have no SwiftUI delegate and keep the page's
  /// own direction.
  static func isSwiftUIMenu(_ menu: NSMenu) -> Bool {
    guard let delegate = menu.delegate else { return false }
    return String(reflecting: type(of: delegate)).contains("SwiftUI")
  }

  /// Applies Shaar's launch language direction to an AppKit menu owned by Shaar (such as the
  /// browser's page or extension context menu).
  static func apply(
    to menu: NSMenu,
    language: BrowserLanguage = BrowserLanguage.currentLaunchLanguage
  ) {
    guard language.isRightToLeft else { return }
    apply(.rightToLeft, to: menu)
  }

  static func apply(_ direction: NSUserInterfaceLayoutDirection, to menu: NSMenu) {
    var visited: Set<ObjectIdentifier> = []
    apply(direction, to: menu, visited: &visited)
  }

  private static func apply(
    _ direction: NSUserInterfaceLayoutDirection, to menu: NSMenu,
    visited: inout Set<ObjectIdentifier>
  ) {
    guard visited.insert(ObjectIdentifier(menu)).inserted else { return }
    if menu.userInterfaceLayoutDirection != direction {
      menu.userInterfaceLayoutDirection = direction
    }
    for item in menu.items {
      if let submenu = item.submenu {
        apply(direction, to: submenu, visited: &visited)
      }
    }
  }

  static func resetForTesting() {
    if let observer { NotificationCenter.default.removeObserver(observer) }
    observer = nil
  }
}
