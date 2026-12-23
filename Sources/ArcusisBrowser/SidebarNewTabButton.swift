// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

struct SidebarNewTabButton: View {
  let store: BrowserStore
  let drafts: SidebarFolderDrafts
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.browserChromeAccessibilityOverrides) private var accessibilityOverrides
  @Environment(\.sidebarPointer) private var pointer
  @State private var isHovered = false
  @State private var hoverID = UUID()

  var body: some View {
    Button {
      store.showCommand()
    } label: {
      HStack(spacing: 9) {
        Image(systemName: "plus")
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(.secondary)
        ShellL10n.text("New tab")
          .font(.system(size: 13))
          .foregroundStyle(.secondary)
        Spacer(minLength: 0)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .frame(minHeight: 32)
      .contentShape(Rectangle())
      .background(
        isHovered ? Color.primary.opacity(0.07) : .clear,
        in: RoundedRectangle(cornerRadius: 8)
      )
    }
    .accessibilityLabel(ShellL10n.string("New tab"))
    .onHover { inside in
      isHovered = inside
      if inside {
        pointer?.enter(hoverID) { [isHovered = $isHovered] in isHovered.wrappedValue = false }
      } else {
        pointer?.leave(hoverID)
      }
    }
    .animation(
      accessibilityOverrides.reduceMotionEnabled(systemSetting: reduceMotion)
        ? nil : .easeOut(duration: 0.12), value: isHovered
    )
    .contextMenu { SidebarNewTabMenu(store: store, drafts: drafts) }
  }
}

/// It reads the store when it is opened, so the list does not have to.
private struct SidebarNewTabMenu: View {
  let store: BrowserStore
  let drafts: SidebarFolderDrafts

  var body: some View {
    Button(ShellL10n.string("New Folder")) {
      drafts.begin(parentID: nil, section: .today, in: store.session)
    }
    Button(ShellL10n.string("Reopen last closed tab")) { store.reopenLastClosedTab() }
      .disabled(!store.canReopenClosedTab)
    Button(ShellL10n.string("Recently closed…")) { store.showRecentlyClosed() }
  }
}
