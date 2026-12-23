// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// One part of the tab list: a run of ordinary tab rows, which are all equally high, or a single
/// folder or split row with a height of its own.
///
/// Only runs are built lazily. Their height is known, so the list never has to estimate how long
/// it is, and every row can be scrolled to.
struct SidebarRowGroup: Identifiable, Equatable {
  static let rowHeight: CGFloat = 34
  static let rowSpacing: CGFloat = 4
  static let rowPitch = rowHeight + rowSpacing

  static func indentation(_ depth: Int) -> CGFloat { CGFloat(min(depth, 12)) * 10 }

  let id: String
  private(set) var items: [PinnedSidebarItem]
  let isRun: Bool

  /// The height of one item with the gap that belongs to it.
  var itemHeight: CGFloat { isRun ? Self.rowPitch : Self.rowHeight }

  var runHeight: CGFloat {
    CGFloat(items.count) * Self.rowPitch - Self.rowSpacing
  }

  /// How far below the top of the group a tab's row starts.
  func rowOffset(of tabID: UUID) -> CGFloat? {
    items.firstIndex { $0.tabID == tabID }.map { CGFloat($0) * Self.rowPitch }
  }

  /// A run is named after its section and the row above it, so it stays the same view when its
  /// tabs change.
  static func groups(
    _ items: [PinnedSidebarItem], in section: SidebarSection, tabIndex: SidebarTabIndex
  ) -> [Self] {
    var groups: [Self] = []
    for item in items {
      guard let tabID = item.tabID else {
        groups.append(Self(id: item.id, items: [item], isRun: false))
        continue
      }
      guard tabIndex.isSplitRowLeader(tabID) else { continue }
      if tabIndex.split(ledBy: tabID) != nil {
        groups.append(Self(id: item.id, items: [item], isRun: false))
      } else if groups.last?.isRun == true {
        groups[groups.count - 1].items.append(item)
      } else {
        groups.append(
          Self(id: "\(section)-after-\(groups.last?.id ?? "start")", items: [item], isRun: true))
      }
    }
    return groups
  }
}

extension PinnedSidebarItem {
  var tabID: UUID? {
    guard case .tab(let tab, _) = self else { return nil }
    return tab.id
  }
}
