// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI
import XCTest

@testable import ArcusisBrowser

@MainActor
final class SpaceIconPickerVisualTests: XCTestCase {
  nonisolated override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipUnless(
      SidebarVisualCaptureSupport.enabled,
      "Icon picker capture requires explicitly enabled GitHub Actions macOS CI")
  }

  func testPickerShowsEveryColumnInLightAndDark() async throws {
    let root = try SidebarVisualCaptureSupport.prepare()
    for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
      let picker = SymbolPicker(symbol: .constant("house"))
      let mounted = try MountedChromeSidebar(
        view: picker, size: SymbolPicker.popoverSize, appearance: appearance)
      defer { mounted.close() }
      // At 1x the search field and General header sit above five rows of symbols.
      // Read Work below the grid, keeping the full capture for layout checks.
      _ = try await mounted.capture(
        to: root.appendingPathComponent("space-icon-picker-\(name).png"),
        requiredText: ["Search icons", "General", "Work"], textBands: [0..<80, 286..<326])
    }
  }
}
