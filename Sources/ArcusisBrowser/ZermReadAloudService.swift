// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Foundation

/// Discovers and invokes Zerm's macOS "Read Aloud with Zerm" service without touching the user's
/// general clipboard (`NSPasteboard.general`).
struct ZermReadAloudService: Sendable {
  static let bundleIdentifier = "com.arcusis.zerm"
  static let serviceName = "Read Aloud with Zerm"
  static let privatePasteboardName = NSPasteboard.Name("com.arcusis.browser.zerm-read-aloud")

  static let live = ZermReadAloudService()

  private let locateApp: @Sendable (String) -> URL?
  private let performService: @MainActor @Sendable (String, NSPasteboard) -> Bool

  init(
    locateApp: @escaping @Sendable (String) -> URL? = {
      NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
    },
    performService: @escaping @MainActor @Sendable (String, NSPasteboard) -> Bool = {
      NSPerformService($0, $1)
    }
  ) {
    self.locateApp = locateApp
    self.performService = performService
  }

  /// True only when `com.arcusis.zerm` is installed AND its `Info.plist` `NSServices` declares
  /// `"Read Aloud with Zerm"`.
  var isAvailable: Bool {
    guard let appURL = locateApp(Self.bundleIdentifier) else { return false }
    return Self.bundleDeclaresService(at: appURL, named: Self.serviceName)
  }

  static func bundleDeclaresService(at appURL: URL, named serviceName: String) -> Bool {
    let infoPlistURL = appURL.appending(path: "Contents/Info.plist")
    guard let data = try? Data(contentsOf: infoPlistURL),
      let plist = try? PropertyListSerialization.propertyList(
        from: data, options: [], format: nil) as? [String: Any],
      let services = plist["NSServices"] as? [[String: Any]]
    else { return false }
    return services.contains { entry in
      guard let menuItem = entry["NSMenuItem"] as? [String: Any] else { return false }
      return menuItem["default"] as? String == serviceName
    }
  }

  @MainActor @discardableResult
  func readAloud(_ text: String) -> Bool {
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
    let pasteboard = NSPasteboard(name: Self.privatePasteboardName)
    pasteboard.clearContents()
    guard pasteboard.setString(text, forType: .string) else { return false }
    return performService(Self.serviceName, pasteboard)
  }
}
