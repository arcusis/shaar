// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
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

  func testRowsShowTheirStateInLightAndDark() async throws {
    let root = try SidebarVisualCaptureSupport.prepare()
    let model = InstalledExtensionsModel(profiles: [], manager: { _ in nil }, shared: nil)
    let items = [
      sample("Bitwarden Password Manager", .on), sample("Surfshark VPN", .on),
      sample("Grammarly", .off),
    ]
    let size = NSSize(width: 560, height: 240)
    let view = Form {
      ForEach(items) { item in
        InstalledExtensionRow(
          model: model, item: item, onlyProfileID: item.places[0].profileID, isOpen: false,
          toggle: {})
      }
    }
    .formStyle(.grouped)
    .frame(width: size.width, height: size.height)
    .background(Color(nsColor: .windowBackgroundColor))
    for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
      let mounted = try MountedChromeSidebar(view: view, size: size, appearance: appearance)
      defer { mounted.close() }
      _ = try await mounted.capture(
        to: root.appendingPathComponent("extension-manager-\(name).png"),
        requiredText: ["Bitwarden", "Surfshark", "Grammarly"])
    }
  }

  private func sample(_ name: String, _ state: ExtensionPlace.State) -> InstalledExtension {
    InstalledExtension(
      id: name, name: name, version: "1.0", isInAllProfiles: false,
      places: [
        ExtensionPlace(profileID: UUID(), profileName: "Work", state: state, mayDisable: true)
      ])
  }
}
