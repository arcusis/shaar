// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Where a group of tabs goes. What is `nil` stays as it is for each tab.
public struct TabDestination: Equatable, Sendable {
  public enum Folder: Equatable, Sendable {
    case outside
    case inside(UUID)
  }

  public var space: UUID?
  /// A folder decides this for the tabs in it.
  public var isPinned: Bool?
  public var folder: Folder?
  /// The place among the tabs that stay there, from 0. `nil` is the end.
  public var index: Int?

  public init(space: UUID? = nil, isPinned: Bool? = nil, folder: Folder? = nil, index: Int? = nil) {
    self.space = space
    self.isPinned = isPinned
    self.folder = folder
    self.index = index
  }
}

/// One list of tabs in the sidebar: the pinned or the other ones of a Space, or those of a folder.
private struct TabList: Equatable {
  let space: UUID
  var isPinned: Bool
  var folder: UUID?

  func holds(_ tab: BrowserTab) -> Bool { tab.isPinned == isPinned && tab.folderID == folder }
}

extension BrowserSession {
  /// Moves these tabs in their order, or none of them if one cannot go there. A closed folder stays
  /// closed, and a Split View whose tabs all go to the same list stays together.
  public mutating func moveTabs(_ ids: [UUID], to destination: TabDestination) -> Bool {
    let moving = Set(ids)
    guard moving.count == ids.count else { return false }
    var draft = self
    for id in ids {
      guard let from = list(of: id), let goal = list(from, goingTo: destination) else {
        return false
      }
      draft.moveTab(
        id, from: from.space, to: goal.space,
        before: tab(at: destination.index, in: goal, without: moving), pinned: goal.isPinned,
        folderID: goal.folder)
      guard draft.list(of: id) == goal else { return false }
    }
    draft.keepSplits(of: self, among: moving)
    draft.keepFoldersClosed(as: self)
    self = draft
    return true
  }

  private func list(of id: UUID) -> TabList? {
    for space in spaces {
      guard let tab = space.tabs.first(where: { $0.id == id }) else { continue }
      return TabList(space: space.id, isPinned: tab.isPinned, folder: tab.folderID)
    }
    return nil
  }

  private func list(_ from: TabList, goingTo destination: TabDestination) -> TabList? {
    let space = destination.space ?? from.space
    let isPinned = destination.isPinned ?? from.isPinned
    switch destination.folder {
    case .inside(let id):
      let folder = spaces.first { $0.id == space }?.folders.first { $0.id == id }
      return folder.map { TabList(space: space, isPinned: $0.isPinned, folder: id) }
    case .outside:
      return TabList(space: space, isPinned: isPinned, folder: nil)
    case nil:
      // A folder belongs to one Space, and to the pinned or to the other tabs there.
      let isSame = space == from.space && isPinned == from.isPinned
      return TabList(space: space, isPinned: isPinned, folder: isSame ? from.folder : nil)
    }
  }

  private func tab(at index: Int?, in list: TabList, without moving: Set<UUID>) -> UUID? {
    guard let index, let space = spaces.first(where: { $0.id == list.space }) else { return nil }
    let others = space.tabs.filter { list.holds($0) && !moving.contains($0.id) }
    return others.indices.contains(index) ? others[index].id : nil
  }

  private mutating func keepSplits(of before: BrowserSession, among moving: Set<UUID>) {
    for split in before.spaces.flatMap(\.splits) where moving.isSuperset(of: split.tabIDs) {
      let lists = split.tabIDs.map(list)
      guard let list = lists.first ?? nil, lists.allSatisfy({ $0 == list }),
        let space = spaces.firstIndex(where: { $0.id == list.space }),
        !spaces[space].splits.contains(where: { $0.id == split.id })
      else { continue }
      spaces[space].splits.append(split)
    }
  }

  private mutating func keepFoldersClosed(as before: BrowserSession) {
    let closed = Set(before.spaces.flatMap(\.folders).filter(\.isCollapsed).map(\.id))
    for space in spaces.indices {
      for folder in spaces[space].folders.indices
      where closed.contains(spaces[space].folders[folder].id) {
        spaces[space].folders[folder].isCollapsed = true
      }
    }
  }
}
