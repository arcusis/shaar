// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The heading above the pinned tabs of a Space, and the place to drop a tab under it.
///
/// Without pinned tabs that place is larger during a drag. It then lies over the heading, so the
/// rows below stay where they are and a tab let go where it was taken lands on its own row.
struct SidebarPinnedHeader: View {
  let store: BrowserStore
  let drafts: SidebarFolderDrafts
  let targets: SidebarDropTargets
  let hasItems: Bool

  private static let headingHeight: CGFloat = 26
  private static let spacing: CGFloat = 4

  private var dropHeight: CGFloat { hasItems ? 12 : 8 }

  /// The larger place begins at the top of the heading. The list would cut off what is above it.
  private var overhang: CGFloat {
    SidebarDropHint.height - Self.headingHeight - Self.spacing - dropHeight
  }

  var body: some View {
    let coversHeading = !hasItems && store.tabDrag != nil
    VStack(alignment: .leading, spacing: Self.spacing) {
      heading.opacity(coversHeading ? 0 : 1)
      SidebarSectionDropTarget(
        store: store, pinned: true, height: dropHeight,
        hint: hasItems ? nil : ShellL10n.string("Drop to pin in this Space"), targets: targets
      )
      .frame(height: dropHeight, alignment: .bottom)
      .offset(y: coversHeading ? overhang : 0)
    }
  }

  private var heading: some View {
    HStack {
      ShellL10n.text("Pinned").font(.system(size: 11, weight: .semibold))
        .accessibilityAddTraits(BrowserSidebar.pinnedSectionHeadingTraits)
        .foregroundStyle(.secondary)
      Spacer()
      Button {
        drafts.begin(parentID: nil, in: store.session)
      } label: {
        Image(systemName: "folder.badge.plus")
          .frame(width: Self.headingHeight, height: Self.headingHeight)
      }
      .help(ShellL10n.string("New Folder"))
      .accessibilityLabel(ShellL10n.string("New Folder"))
      .accessibilityIdentifier("sidebar-pinned-new-folder")
    }
  }
}
