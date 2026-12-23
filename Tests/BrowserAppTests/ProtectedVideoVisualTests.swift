// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import XCTest

@testable import ArcusisBrowser

/// Draws the notice and the settings section without a window.
@MainActor final class ProtectedVideoVisualTests: XCTestCase {
  func testNoticeAndSettingsRenderOffscreen() throws {
    guard ProcessInfo.processInfo.environment["SHAAR_PROTECTED_VIDEO_CAPTURE"] == "1" else {
      throw XCTSkip("Offscreen capture requires SHAAR_PROTECTED_VIDEO_CAPTURE=1")
    }
    _ = NSApplication.shared
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
      .appending(path: "build/Verification/ProtectedVideo")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let profileID = UUID()
    let preferences = BrowserPreferencesStore()
    preferences.choosePageEngine(.chromium, forSite: "netflix.com", profileID: profileID)
    preferences.choosePageEngine(.webKit, forSite: "video.example", profileID: profileID)
    for (name, direction) in [("ltr", LayoutDirection.leftToRight), ("rtl", .rightToLeft)] {
      for scheme in [ColorScheme.light, .dark] {
        let appearance: NSAppearance.Name = scheme == .dark ? .darkAqua : .aqua
        let suffix = "\(name)-\(scheme == .dark ? "dark" : "light").png"
        _ = try VisualCapture.renderOffscreen(
          VStack(spacing: 0) {
            PageEngineNoticeBar(
              kind: .usesWebKit(soundNeedsPress: false), onAction: {}, onDismiss: {})
            PageEngineNoticeBar(
              kind: .usesWebKit(soundNeedsPress: true), onAction: {}, onDismiss: {})
            PageEngineNoticeBar(kind: .offersWebKit, onAction: {}, onDismiss: {})
            PageEngineNoticeBar(kind: .offersSafari, onAction: {}, onDismiss: {})
            Color.clear.frame(minHeight: 100)
          }
          .environment(\.colorScheme, scheme).environment(\.layoutDirection, direction),
          size: NSSize(width: 760, height: 340), appearance: appearance,
          to: root.appending(path: "notice-\(suffix)"))
        _ = try VisualCapture.renderOffscreen(
          Form { ProtectedVideoSettings(profileID: profileID, preferences: preferences) }
            .formStyle(.grouped)
            .environment(\.colorScheme, scheme).environment(\.layoutDirection, direction),
          size: NSSize(width: 560, height: 380), appearance: appearance,
          to: root.appending(path: "settings-\(suffix)"))
      }
    }
  }
}
