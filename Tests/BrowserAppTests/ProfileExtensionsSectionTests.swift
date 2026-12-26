// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import SwiftUI
import XCTest

@testable import ArcusisBrowser

@MainActor
final class ProfileExtensionsSectionTests: XCTestCase {
  func testExtensionToolbarButtonNamesItsProfileInBothLanguages() {
    XCTAssertEqual(
      ExtensionToolbar.accessibilityLabel(profileName: "Work", language: .english),
      "Extensions for Work")
    XCTAssertEqual(
      ExtensionToolbar.accessibilityLabel(profileName: "Work", language: .hebrew),
      "תוספים עבור \u{2068}Work\u{2069}")
  }

  func testExtensionManagerTitleIsVoiceOverHeading() {
    XCTAssertEqual(ExtensionManagerPanel.headingTraits, .isHeader)
  }

  func testExtensionDetailsSectionsAreVoiceOverHeadings() {
    XCTAssertEqual(ExtensionDetails.detailsHeadingTraits, .isHeader)
  }

  func testExtensionPopupNameIsVoiceOverHeading() {
    XCTAssertTrue(ExtensionToolbar.popupTitleTraits.contains(.isHeader))
  }

  func testSharedExtensionRetryLabelNamesTheExtensionAndProfile() {
    XCTAssertEqual(
      InstalledExtensionAccessibility.retryLabel(
        extensionName: "Notes", profileName: "Work", language: .english),
      "Retry installing Notes for Work")
    XCTAssertEqual(
      InstalledExtensionAccessibility.retryLabel(
        extensionName: "Notes", profileName: "Work", language: .hebrew),
      "ניסיון חוזר להתקנת התוסף \u{2068}Notes\u{2069} בפרופיל \u{2068}Work\u{2069}")
  }

  func testSharedExtensionToggleLabelsNameTheExtensionAndProfile() {
    XCTAssertEqual(
      InstalledExtensionAccessibility.switchLabel(
        extensionName: "Notes", profileName: "Work", language: .english),
      "Extension Notes for profile Work")
    XCTAssertEqual(
      InstalledExtensionAccessibility.switchLabel(
        extensionName: "Notes", profileName: "Work", language: .hebrew),
      "התוסף \u{2068}Notes\u{2069} בפרופיל \u{2068}Work\u{2069}")
  }

  func testPinnedExtensionsOnlyIncludesEnabledItems() {
    let enabled = sample("Enabled", enabled: true)
    let disabled = sample("Disabled", enabled: false)
    let model = ExtensionManagerModel(
      profileID: UUID(), extensions: [enabled, disabled], pinnedIDs: [enabled.id, disabled.id])

    XCTAssertEqual(model.pinnedExtensions.map(\.id), [enabled.id])
  }

  func testTheProfileSaysHowManyExtensionsItHasAndLeadsToThem() throws {
    let model = ExtensionManagerModel(
      profileID: UUID(),
      extensions: [
        sample("Bitwarden Password Manager", enabled: true), sample("Grammarly", enabled: false),
      ])
    var opened = 0
    let page = UnseenPage(
      Form { ProfileExtensionsSection(model: model) { opened += 1 } }.formStyle(.grouped),
      size: NSSize(width: 560, height: 160))
    defer { page.close() }

    XCTAssertTrue(
      page.has(SettingsL10n.format("%lld installed, %lld on", .integer(2), .integer(1))))
    page.press(try XCTUnwrap(page.element("settings.profileExtensions"))) { opened == 1 }
    XCTAssertEqual(opened, 1)
    XCTAssertEqual(
      ProfileExtensionsSection(model: nil, manage: {}).summary,
      SettingsL10n.string("No Extensions"))
  }

  func testDeveloperModeRefusalRendersInLightAndDark() async throws {
    let runtime = RefusingDeveloperModeRuntime()
    let profileID = UUID()
    let preferences = BrowserPreferencesStore()
    let model = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: profileID)
    let output = URL(fileURLWithPath: "build/ci/extension-section-refusal", isDirectory: true)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let size = NSSize(width: 560, height: 260)
    let view = Form { UnpackedExtensionSettings(model: model, load: {}) }
      .formStyle(.grouped)
      .background(Color(nsColor: .windowBackgroundColor))
    for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
      let image = output.appending(path: "unpacked-extensions-before-\(name).png")
      _ = try VisualCapture.renderOffscreen(view, size: size, appearance: appearance, to: image)
      let text = try await VisualTextRecognition.lines(in: image).joined(separator: " ")
      XCTAssertTrue(text.localizedCaseInsensitiveContains("Developer mode"), text)
      XCTAssertFalse(
        text.localizedCaseInsensitiveContains(ExtensionInstallNotice.needsNewerEngine), text)
    }

    let page = UnseenPage(view, size: size)
    defer { page.close() }
    page.press(try XCTUnwrap(page.element("settings.extensions.developerMode"))) {
      model.status != nil
    }
    page.settle()
    XCTAssertFalse(model.developerMode)
    XCTAssertFalse(preferences.extensionDeveloperMode(for: profileID))
    XCTAssertEqual(runtime.actions, ["setDeveloperMode"])
    XCTAssertEqual(page.element("settings.extensions.developerMode")?.isOn, false)
    XCTAssertEqual(
      page.element("settings.extensions.status")?.text, ExtensionInstallNotice.needsNewerEngine)
    XCTAssertNil(page.element("settings.extensions.loadUnpacked"))

    for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
      let image = output.appending(path: "unpacked-extensions-after-\(name).png")
      _ = try VisualCapture.renderOffscreen(view, size: size, appearance: appearance, to: image)
      let text = try await VisualTextRecognition.lines(in: image).joined(separator: " ")
      XCTAssertTrue(
        text.localizedCaseInsensitiveContains(ExtensionInstallNotice.needsNewerEngine),
        "The refusal was not visible in the \(name) render: \(text)")
    }
  }

  func testUnpackedExtensionsCanBeLoadedInDeveloperMode() throws {
    let model = ExtensionManagerModel(profileID: UUID(), extensions: [], developerMode: true)
    var loads = 0
    let page = UnseenPage(
      Form { UnpackedExtensionSettings(model: model) { loads += 1 } }.formStyle(.grouped),
      size: NSSize(width: 560, height: 260))
    defer { page.close() }
    page.press(try XCTUnwrap(page.element("settings.extensions.loadUnpacked"))) { loads == 1 }
    XCTAssertEqual(loads, 1)
  }

  func testExtensionDetailsShowsPrivateWindowsDisabledStatusInBothLanguages() {
    XCTAssertEqual(
      ExtensionDetails.privateWindowsStatusSummary(language: .english),
      "Extensions are disabled in private windows.")
    XCTAssertEqual(
      ExtensionDetails.privateWindowsStatusSummary(language: .hebrew),
      "תוספים מושבתים בחלונות פרטיים.")
  }

  func testExtensionDetailsShowsInlinePrivateWindowsDisabledStatusWithoutToggle() async throws {
    let profileID = UUID()
    let item = ManagedExtension(
      id: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", name: "Dark Reader", version: "4.9.100",
      description: "Dark mode for every website", enabled: true, mayDisable: true,
      permissions: ["storage"], hostPermissions: ["<all_urls>"],
      incognitoEnabled: false)
    let model = ExtensionManagerModel(profileID: profileID, extensions: [item])
    let output = FileManager.default.temporaryDirectory.appending(
      path: "extension-details-private-status-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: output) }
    let view = ExtensionDetails(
      model: model, item: item,
      pageOrigin: { "https://example.com" },
      selectedTabID: { UUID() },
      back: {}
    )
    .frame(width: 440, height: 480, alignment: .topLeading)
    .background(Color(nsColor: .windowBackgroundColor))

    for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
      let image = output.appending(path: "extension-details-\(name).png")
      let bitmap = try VisualCapture.renderOffscreen(
        view, size: NSSize(width: 440, height: 480), appearance: appearance, to: image)
      XCTAssertGreaterThan(bitmap.pixelsWide, 0)
      let visibleText = try await VisualTextRecognition.lines(in: image).joined(separator: " ")
      XCTAssertTrue(
        visibleText.localizedCaseInsensitiveContains("Private Windows"),
        "Private Windows heading was not visible in the \(name) render: \(visibleText)")
      XCTAssertTrue(
        visibleText.localizedCaseInsensitiveContains(
          ExtensionDetails.privateWindowsStatusSummary(language: .english)),
        "Private Windows status summary was not visible in the \(name) render: \(visibleText)")
      XCTAssertTrue(
        visibleText.localizedCaseInsensitiveContains("Disabled"),
        "Disabled status was not visible in the \(name) render: \(visibleText)")
      XCTAssertFalse(
        visibleText.localizedCaseInsensitiveContains("Allow in private windows"),
        "Broken Allow in private windows toggle was still visible in the \(name) render: \(visibleText)"
      )
    }
  }

  func testExtensionDetailsRendersOffscreenWithHostSummaryAndPermissions() {
    let profileID = UUID()
    let allSitesItem = ManagedExtension(
      id: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", name: "Bitwarden", version: "2026.1.0",
      description: "Password manager", enabled: true, mayDisable: true,
      permissions: ["tabs", "storage"], hostPermissions: ["<all_urls>"],
      incognitoEnabled: true)
    let scopedItem = ManagedExtension(
      id: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", name: "Scoped", version: "1.0",
      description: "", enabled: false, mayDisable: true,
      permissions: [], hostPermissions: ["https://example.com/*", "https://arcusis.com/*"],
      incognitoEnabled: false)
    let model = ExtensionManagerModel(profileID: profileID, extensions: [allSitesItem, scopedItem])

    for item in [allSitesItem, scopedItem] {
      let host = NSHostingView(
        rootView: ExtensionDetails(
          model: model, item: item,
          pageOrigin: { "https://example.com" },
          selectedTabID: { UUID() },
          back: {}))
      host.frame = NSRect(x: 0, y: 0, width: 440, height: 640)
      host.layoutSubtreeIfNeeded()
      let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)
      XCTAssertNotNil(rep)
      if let rep { host.cacheDisplay(in: host.bounds, to: rep) }
    }
  }

  private func sample(_ name: String, enabled: Bool) -> ManagedExtension {
    ManagedExtension(
      id: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        .padding(toLength: 32, withPad: "a", startingAt: 0),
      name: name, version: "1.0", description: "", enabled: enabled, mayDisable: true,
      permissions: [], hostPermissions: [])
  }
}

@MainActor
private final class RefusingDeveloperModeRuntime: ARCShaarRuntime {
  nonisolated(unsafe) var actions: [String] = []

  override func submitExtensionManage(
    forProfileID profileID: String, tabID: String?, payload: [String: Any],
    completion: @escaping (String?, Int) -> Void
  ) {
    actions.append(payload["action"] as? String ?? "")
    completion(nil, 1)
  }
}
