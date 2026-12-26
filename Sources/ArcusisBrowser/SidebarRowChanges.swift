// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// What the last change of a tab list did to its rows.
///
/// SwiftUI tells a row only that it comes or goes. Here it learns with which others it does, and
/// whether it goes on in another place, for example when a tab is pinned or its folder is deleted.
@MainActor
final class SidebarRowChanges {
  /// Groups side by side that come or go together, seen from one of them.
  struct Block: Equatable {
    /// How far below the top of the block the group begins.
    var offset: CGFloat = 0
    /// How far the rows below the block move.
    var height: CGFloat = 0
    var isSingleRow = false
  }

  private var before: [SidebarRowGroup] = []
  private var after: [SidebarRowGroup] = []
  private var blocks: [String: Block] = [:]

  /// Takes the rows that the list is about to show. A list that is only drawn again changes
  /// nothing here.
  func update(to groups: [SidebarRowGroup]) {
    guard !groups.elementsEqual(after, by: { $0.hasSameRows(as: $1) }) else { return }
    (before, after) = (after, groups)
    let (old, new) = (Set(before.map(\.id)), Set(after.map(\.id)))
    blocks = blocks(in: before, without: new).merging(blocks(in: after, without: old)) { $1 }
  }

  /// The block that a group came or went with.
  func block(of groupID: String) -> Block { blocks[groupID] ?? Block() }

  /// Whether the row was in the list before the change and still is.
  func keeps(_ rowID: UUID) -> Bool {
    before.contains { $0.contains(rowID) } && after.contains { $0.contains(rowID) }
  }

  /// Whether the rows of a group that came or went are still in the list.
  func keepsRows(of groupID: String) -> Bool {
    (after + before).first { $0.id == groupID }.map(keepsRows) ?? false
  }

  /// The rows of a group share a folder, so they come, go and move together.
  private func keepsRows(of group: SidebarRowGroup) -> Bool { keeps(group.items[0].rowID) }

  private func blocks(
    in groups: [SidebarRowGroup], without others: Set<String>
  ) -> [String: Block] {
    var result: [String: Block] = [:]
    for block in groups.split(whereSeparator: { others.contains($0.id) || keepsRows(of: $0) }) {
      let height = block.reduce(0) { $0 + $1.height + SidebarRowGroup.rowSpacing }
      let isSingleRow = block.reduce(0) { $0 + $1.items.count } == 1
      var offset: CGFloat = 0
      for group in block {
        result[group.id] = Block(offset: offset, height: height, isSingleRow: isSingleRow)
        offset += group.height + SidebarRowGroup.rowSpacing
      }
    }
    return result
  }
}
