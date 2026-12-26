// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The plate behind a row that is selected or under the pointer.
///
/// Only the strength of a plate fades. Its place follows the row, which can move at the same time by
/// a spring of its own.
struct SidebarRowHighlight: View {
  static let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)

  let isSelected: Bool
  let isHovered: Bool
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.sidebarReduceMotion) private var reduceMotion

  static func fill(isSelected: Bool, scheme: ColorScheme) -> Color {
    switch (isSelected, scheme) {
    case (true, .dark): .white.opacity(0.20)
    case (true, _): .primary.opacity(0.13)
    case (false, .dark): .white.opacity(0.08)
    case (false, _): .primary.opacity(0.06)
    }
  }

  var body: some View {
    let motion = SidebarMotion.highlight(reduceMotion: reduceMotion)
    ZStack {
      Self.shape
        .fill(Self.fill(isSelected: false, scheme: colorScheme))
        .animation(motion) { $0.opacity(isHovered && !isSelected ? 1 : 0) }
      Self.shape
        .fill(Self.fill(isSelected: true, scheme: colorScheme))
        .strokeBorder(
          colorScheme == .dark ? .white.opacity(0.14) : .primary.opacity(0.10), lineWidth: 0.5
        )
        .animation(motion) { $0.opacity(isSelected ? 1 : 0) }
    }
  }
}
