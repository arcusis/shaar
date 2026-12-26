// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The History page in the sidebar, under "New tab", as long as it is open.
struct SidebarHistoryRow: View {
  let store: BrowserStore
  @Environment(\.colorScheme) private var colorScheme
  @State private var isHovered = false
  @FocusState private var hasFocus: Bool

  private var showsClose: Bool { isHovered || hasFocus }
  private var isSelected: Bool { store.showsHistoryPage }

  var body: some View {
    HStack(spacing: 8) {
      Button(action: store.showHistory) {
        HStack(spacing: 8) {
          Image(systemName: "clock").font(.system(size: 13)).frame(width: 16)
          Text(ShellL10n.string("History"))
            .font(.system(size: SidebarTabTitle.fontSize, weight: isSelected ? .medium : .regular))
          Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
      }
      .accessibilityLabel(ShellL10n.string("History"))
      .accessibilityAction(named: ShellL10n.text("Close History"), store.closeHistoryPage)
      .accessibilityAddTraits(isSelected ? .isSelected : [])
      .accessibilityIdentifier("sidebar-history")
      Button(action: store.closeHistoryPage) {
        Image(systemName: "xmark").font(.system(size: 9, weight: .medium))
          .frame(width: 18, height: 18)
          .contentShape(Rectangle())
      }
      .opacity(showsClose ? 1 : 0)
      .allowsHitTesting(showsClose)
      .accessibilityHidden(!showsClose)
      .help(ShellL10n.string("Close History"))
      .accessibilityLabel(ShellL10n.string("Close History"))
    }
    .focused($hasFocus)
    .buttonStyle(.plain)
    .padding(.horizontal, 8)
    .frame(height: SidebarRowGroup.rowHeight)
    .background(
      SidebarTabRow.background(isSelected: isSelected, isHovered: isHovered, scheme: colorScheme),
      in: RoundedRectangle(cornerRadius: 9, style: .continuous)
    )
    .onHover { isHovered = $0 }
  }
}
