// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SwiftUI
import Testing

@testable import ArcusisBrowser

struct InspectorDetailsViewTests {
  @Test func selectedComponentRowExposesSelectedAccessibilityTrait() {
    #expect(InspectorComponentRowAccessibility.traits(isSelected: true).contains(.isSelected))
  }

  @Test func unselectedComponentRowDoesNotExposeSelectedAccessibilityTrait() {
    #expect(!InspectorComponentRowAccessibility.traits(isSelected: false).contains(.isSelected))
  }

  /// Draws the failure row from a failure that is already in place, so the row is always
  /// drawn rather than only when the view's own refresh happens to finish before the capture.
  /// The selection is unlocked before rendering, so the view shows static text and its own
  /// refresh never runs; the only difference between the two renders is the failure row.
  @Test @MainActor func refreshFailureIsDrawnBelowTheDetails() async throws {
    let failed = try Self.inspector()
    defer { failed.close() }
    try failed.receive(InspectorPanelTests.fixtureSelection())
    failed.tab = .component
    await failed.details.refresh(force: true)
    #expect(
      failed.details.failure
        == InspectorL10n.string("This Inspector target is no longer available."))
    try failed.receive(InspectorPanelTests.fixtureSelection(locked: false))
    let clean = try Self.inspector()
    defer { clean.close() }
    try clean.receive(InspectorPanelTests.fixtureSelection(locked: false))
    #expect(clean.details.failure == nil)

    let withRow = try await InspectorPanelTests.render(
      InspectorDetailsView(inspector: failed, model: failed.details), scheme: .light)
    let withoutRow = try await InspectorPanelTests.render(
      InspectorDetailsView(inspector: clean, model: clean.details), scheme: .light)

    #expect(failed.details.failure != nil)
    #expect(withRow != withoutRow)
  }

  @MainActor private static func inspector() throws -> InspectorModel {
    let inspector = InspectorModel(
      target: .init(
        tabID: UUID(), profileID: UUID(), url: URL(string: "https://example.com/inspect")!),
      engine: nil)
    inspector.open()
    inspector.tab = .component
    return inspector
  }
}
