// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Test @MainActor func inspectorNotesSectionTitlesAreHeadings() {
  #expect(InspectorNotesView.sectionHeadingTraits.contains(.isHeader))
}

@Test @MainActor func inspectorNotesViewRendersEmptyAndWithFeedbackOffscreen() {
  let inspector = InspectorModel(
    target: .init(tabID: UUID(), profileID: UUID(), url: URL(string: "https://example.com")!),
    engine: nil)
  let model = inspector.aiCopy
  model.feedback = "Adjust spacing"
  let host = NSHostingView(rootView: InspectorNotesView(model: model))
  host.frame = NSRect(x: 0, y: 0, width: 340, height: 500)
  host.layoutSubtreeIfNeeded()
  let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)
  #expect(rep != nil)
  if let rep {
    host.cacheDisplay(in: host.bounds, to: rep)
  }
}
