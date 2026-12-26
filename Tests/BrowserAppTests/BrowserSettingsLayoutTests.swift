// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI
import XCTest

@testable import ArcusisBrowser

@MainActor
final class BrowserSettingsLayoutTests: XCTestCase {
  func testLanguageRestartPromptTitleIsVoiceOverHeading() {
    XCTAssertTrue(BrowserLanguageRestartPrompt.headingTraits.contains(.isHeader))
  }

  func testSearchSettingsSectionRemoved() {
    XCTAssertFalse(BrowserSettingsSection.allCases.contains { $0.rawValue == "search" })
  }

  /// The window decides about its size, so a page must fit instead of asking for more.
  func testEveryPageFitsTheUsualAndTheSmallestWindow() throws {
    for section in BrowserSettingsSection.allCases {
      let state = try SettingsFixture.fullState()
      state.navigation.show(section)
      for size in [SettingsWindowShell.size, SettingsWindowShell.minimumSize] {
        let host = layout(BrowserSettingsView(state: state), size: size)
        XCTAssertEqual(host.bounds.size, size, "\(section)")
        XCTAssertEqual(state.navigation.section, section)
      }
    }
  }

  func testQuestionsShareOneWidthAndHaveAHeading() throws {
    let profiles = ["Personal", "Work"].map {
      BrowserSettingsProfile(id: UUID(), name: $0, spaces: [])
    }
    let questions: [(title: String, view: AnyView)] = [
      (
        SettingsL10n.format("Delete %@?", .string("Personal")),
        AnyView(
          ProfileDeletionConfirmation(
            profile: profiles[0], profiles: profiles, onDeleteProfile: { _, _ in }, onDismiss: {}))
      ),
      (
        SettingsL10n.string("Clear all history for this profile?"),
        AnyView(ClearHistoryQuestion(ranges: [.everything], onClear: { _ in }, onDismiss: {}))
      ),
      (
        SettingsL10n.string("Rename Profile"),
        AnyView(
          ProfileNameEditor(
            title: "Rename Profile", initialName: "Work", onCancel: {}, onSave: { _ in true }))
      ),
    ]
    for (title, view) in questions {
      let page = UnseenPage(view, size: NSSize(width: 400, height: 420))
      defer { page.close() }
      XCTAssertEqual(page.host.fittingSize.width, 400, title)
      XCTAssertTrue(
        page.elements.contains { $0.role?.rawValue == "AXHeading" && $0.text == title }, title)
    }
  }

  private func layout<V: View>(_ view: V, size: NSSize) -> NSHostingView<V> {
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    return host
  }
}
