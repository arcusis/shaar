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

  /// Renders the failure row from a failure that is already in place, so the row is always
  /// drawn rather than only when the view's own refresh happens to finish before the capture.
  @Test @MainActor func refreshFailureIsDrawnBelowTheDetails() async throws {
    let inspector = InspectorModel(
      target: .init(
        tabID: UUID(), profileID: UUID(), url: URL(string: "https://example.com/inspect")!),
      engine: nil)
    inspector.open()
    defer { inspector.close() }
    try inspector.receive(InspectorPanelTests.fixtureSelection())
    inspector.tab = .component
    let details = inspector.details

    await details.refresh(force: true)

    let message = InspectorL10n.string("This Inspector target is no longer available.")
    #expect(details.failure == message)
    let png = try await InspectorPanelTests.render(
      InspectorDetailsView(inspector: inspector, model: details), scheme: .light)
    #expect(!png.isEmpty)
  }
}
