// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Asks before history is deleted, and how much of it. A question of macOS has room for four
/// buttons only, so the parts of the history are in a menu.
struct ClearHistoryQuestion: View {
  /// The one that deletes least comes first and is chosen.
  let ranges: [HistoryRange]
  let onClear: (HistoryRange) -> Void
  let onDismiss: () -> Void
  @State private var range: HistoryRange

  init(
    ranges: [HistoryRange], onClear: @escaping (HistoryRange) -> Void,
    onDismiss: @escaping () -> Void
  ) {
    self.ranges = ranges
    self.onClear = onClear
    self.onDismiss = onDismiss
    _range = State(initialValue: ranges.first ?? .everything)
  }

  private var choosesRange: Bool { ranges.count > 1 }

  private var title: String {
    SettingsL10n.string(
      choosesRange
        ? "How much history of this profile do you want to clear?"
        : "Clear all history for this profile?")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(title).font(.headline).accessibilityAddTraits(.isHeader)
      if choosesRange {
        Picker(title, selection: $range) {
          ForEach(ranges, id: \.self) { Text($0.title).tag($0) }
        }
        .labelsHidden()
        .accessibilityIdentifier("settings.clearHistoryRange")
      }
      Text(
        SettingsL10n.string(
          "This deletes the visited pages and the closed tabs of this profile. Open tabs stay open."
        ))
      HStack {
        Spacer()
        Button(SettingsL10n.string("Cancel"), role: .cancel) { onDismiss() }
        Button(SettingsL10n.string("Clear History"), role: .destructive) {
          onDismiss()
          onClear(range)
        }
      }
    }
    .padding(24)
    .frame(width: 420)
  }
}
