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
  static let splitHeight: CGFloat = 36
  static let folderHeight: CGFloat = 32
  /// A folder without contents has a second line, which asks for tabs.
  static let emptyFolderHeight: CGFloat = 47

  static func indentation(_ depth: Int) -> CGFloat { CGFloat(min(depth, 12)) * 10 }

  let id: String
  private(set) var items: [PinnedSidebarItem]
  /// The height of a row that is in no run.
  private let singleHeight: CGFloat?

  var isRun: Bool { singleHeight == nil }

  /// The height of one item with the gap that belongs to it.
  var itemHeight: CGFloat { isRun ? Self.rowPitch : Self.rowHeight }

  var runHeight: CGFloat {
    CGFloat(items.count) * Self.rowPitch - Self.rowSpacing
  }

  var height: CGFloat { singleHeight ?? runHeight }

  /// How far below the top of the group a tab's row starts.
  func rowOffset(of tabID: UUID) -> CGFloat? {
    items.firstIndex { $0.tabID == tabID }.map { CGFloat($0) * Self.rowPitch }
  }

  func contains(_ rowID: UUID) -> Bool { items.contains { $0.rowID == rowID } }

  /// Whether both stand for the same rows, whatever is written in them.
  func hasSameRows(as other: Self) -> Bool {
    id == other.id && items.elementsEqual(other.items) { $0.rowID == $1.rowID }
  }

  /// A run is named after its section and the folder it stands in, or the split above it there. So
  /// it stays the same view when its tabs change, and when a folder above it opens, closes or goes.
  static func groups(
    _ items: [PinnedSidebarItem], in section: SidebarSection, tabIndex: SidebarTabIndex,
    folderRowIndex: SidebarFolderRowIndex? = nil
  ) -> [Self] {
    var groups: [Self] = []
    /// The folder of each level, or the last split in it.
    var heads = ["start"]
    /// The level of the run that can still grow.
    var openLevel: Int?
    for item in items {
      switch item {
      case .folder(let folder, let depth):
        let isEmpty = folderRowIndex?.hasContents(folder.id) == false
        groups.append(
          Self(id: item.id, item: item, height: isEmpty ? emptyFolderHeight : folderHeight))
        heads = heads.prefix(depth + 1) + [item.id]
        openLevel = nil
      case .tab(let tab, let depth):
        guard tabIndex.isSplitRowLeader(tab.id) else { continue }
        let level = min(depth, heads.count - 1)
        if tabIndex.split(ledBy: tab.id) != nil {
          groups.append(Self(id: item.id, item: item, height: splitHeight))
          heads[level] = item.id
          openLevel = nil
        } else if openLevel == level {
          groups[groups.count - 1].items.append(item)
        } else {
          groups.append(Self(id: "\(section)-after-\(heads[level])", item: item, height: nil))
          openLevel = level
        }
      }
    }
    return groups
  }

  private init(id: String, item: PinnedSidebarItem, height: CGFloat?) {
    self.id = id
    items = [item]
    singleHeight = height
  }
}

extension PinnedSidebarItem {
  /// The folder or tab itself, wherever its row stands.
  var rowID: UUID {
    switch self {
    case .folder(let folder, _): folder.id
    case .tab(let tab, _): tab.id
    }
  }

  var tabID: UUID? {
    guard case .tab(let tab, _) = self else { return nil }
    return tab.id
  }
}
