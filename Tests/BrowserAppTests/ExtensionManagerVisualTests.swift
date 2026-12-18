// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import XCTest

@testable import ArcusisBrowser

@MainActor
final class ExtensionManagerVisualTests: XCTestCase {
  nonisolated override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipUnless(
      SidebarVisualCaptureSupport.enabled,
      "Extension manager capture requires explicitly enabled GitHub Actions macOS CI")
  }

  func testRowsShowStatePinAndControlsInLightAndDark() async throws {
    let root = try SidebarVisualCaptureSupport.prepare()
    let items = [
      sample("Bitwarden Password Manager", enabled: true),
      sample("Surfshark VPN", enabled: true),
      sample("Grammarly", enabled: false),
    ]
    let view = VStack(spacing: 2) {
      ForEach(Array(items.enumerated()), id: \.offset) { index, item in
        ExtensionRow(
          item: item, icon: nil, pinned: index == 0, canRun: true,
          actions: ExtensionRowActions(
            run: {}, setPinned: { _ in }, setEnabled: { _ in }, showDetails: {}))
      }
    }
    .padding(8)
    .frame(width: 320, height: 132, alignment: .top)
    .background(Color(nsColor: .windowBackgroundColor))
    for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
      let mounted = try MountedChromeSidebar(
        view: view, size: NSSize(width: 320, height: 132), appearance: appearance)
      defer { mounted.close() }
      _ = try await mounted.capture(
        to: root.appendingPathComponent("extension-manager-\(name).png"),
        requiredText: ["Bitwarden", "Surfshark", "Grammarly"])
    }
  }

  /// The Mac App Store build swaps Add Extensions and Developer mode for a note (#3827).
  func testSettingsInstallControlsFollowTheDistributionChannel() async throws {
    let root = try SidebarVisualCaptureSupport.prepare()
    let items = [sample("Bitwarden Password Manager", enabled: true)]
    for (name, channel) in [
      ("developerid", DistributionChannel.developerID), ("appstore", .appStore),
    ] {
      let model = ExtensionManagerModel(
        profileID: UUID(), extensions: items, developerMode: true, channel: channel)
      let view = ProfileExtensionsSection(model: model, onAddExtensions: {})
        .padding(16)
        .frame(width: 420, height: 380, alignment: .top)
        .background(Color(nsColor: .windowBackgroundColor))
      let mounted = try MountedChromeSidebar(
        view: view, size: NSSize(width: 420, height: 380), appearance: .aqua)
      defer { mounted.close() }
      let url = root.appendingPathComponent("extension-install-controls-\(name).png")
      let required =
        channel.allowsExtensionInstalls
        ? ["Bitwarden", "Add Extensions", "Developer mode", "Load unpacked"]
        : ["Bitwarden", "Mac App Store"]
      _ = try await mounted.capture(to: url, requiredText: required)
      let text = try VisualTextRecognition.lines(in: url).joined(separator: " ")
      XCTAssertEqual(text.contains("Add Extensions"), channel.allowsExtensionInstalls)
      XCTAssertEqual(text.contains("Developer mode"), channel.allowsExtensionInstalls)
    }
  }

  private func sample(_ name: String, enabled: Bool) -> ManagedExtension {
    ManagedExtension(
      id: String(repeating: "a", count: 32), name: name, version: "1.0", description: "",
      enabled: enabled, mayDisable: true, permissions: [], hostPermissions: [])
  }
}
