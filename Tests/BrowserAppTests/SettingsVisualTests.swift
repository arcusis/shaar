// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import XCTest

@testable import ArcusisBrowser

/// Draws every page of Settings without a window on the screen, in the language of the run.
@MainActor
final class SettingsVisualTests: XCTestCase {
  private static let themes: [(name: String, scheme: ColorScheme, appearance: NSAppearance.Name)] =
    [("light", .light, .aqua), ("dark", .dark, .darkAqua)]

  private var folder: URL {
    get throws {
      let folder = URL(
        fileURLWithPath:
          "build/Verification/settings/\(BrowserLanguage.currentLaunchLanguage.localeIdentifier)",
        isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      return folder
    }
  }

  /// The whole page, higher than any window, so nothing hides below its edge.
  func testPagesShowTheirNamesInBothThemes() async throws {
    for section in BrowserSettingsSection.allCases {
      for theme in Self.themes {
        let state = try SettingsFixture.fullState()
        state.navigation.show(section)
        let page = UnseenPage(
          BrowserSettingsView(state: state).settingsLocalization()
            .environment(\.colorScheme, theme.scheme)
            .background(Color(nsColor: .windowBackgroundColor)),
          size: NSSize(width: 860, height: 1500), appearance: theme.appearance)
        defer { page.close() }
        await settle(page)
        XCTAssertTrue(page.has(section.title), "\(section) in \(theme.name)")
        try draw(page.host, "\(section.rawValue)-\(theme.name)")
      }
    }
  }

  private func settle(_ page: UnseenPage) async {
    for _ in 0..<5 {
      await Task.yield()
      page.settle()
    }
  }

  private func draw(_ view: NSView, _ name: String) throws {
    _ = try VisualCapture.render(view, to: try folder.appending(path: "\(name).png"))
  }
}
