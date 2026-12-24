// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The gap above or below the tabs of a section. A drop there puts the tab into that section.
struct SidebarSectionDropTarget: View {
  let store: BrowserStore
  let pinned: Bool
  var isFooter = false
  var height: CGFloat = 12
  var hint: String?
  let targets: SidebarDropTargets
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.browserChromeAccessibilityOverrides) private var accessibilityOverrides

  private var sidebarReduceMotion: Bool {
    accessibilityOverrides.reduceMotionEnabled(systemSetting: reduceMotion)
  }

  private var sidebarMotion: Animation? {
    sidebarReduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.82)
  }

  private var zone: String {
    if isFooter { return "end" }
    return pinned ? "pinned" : "tabs"
  }

  var body: some View {
    let showsHint = hint != nil && store.tabDrag != nil
    let isTargeted = targets.section == zone
    Color.clear
      .frame(maxWidth: .infinity)
      .frame(height: dropHeight(showsHint: showsHint))
      .overlay {
        if showsHint, let hint {
          SidebarDropHint(title: hint, symbol: "pin", isTargeted: isTargeted)
        }
      }
      .contentShape(Rectangle())
      .overlay(alignment: .center) {
        if isTargeted {
          Capsule().fill(Color.accentColor).frame(height: 2)
        }
      }
      .dropDestination(for: SidebarTransfer.self) { items, _ in
        guard items.count == 1, let item = items.first else { return false }
        return store.acceptSidebarDrop(item, into: store.session.selectedSpaceID, pinned: pinned)
      } isTargeted: { targeted in
        targets.section = targets.section.updatingTarget(zone, isActive: targeted)
      }
      .animation(sidebarReduceMotion ? nil : .easeOut(duration: 0.12), value: isTargeted)
      .animation(sidebarMotion, value: showsHint)
      .accessibilityHidden(true)
  }

  private func dropHeight(showsHint: Bool) -> CGFloat {
    if showsHint { return SidebarDropHint.height }
    return isFooter ? 32 : height
  }
}
