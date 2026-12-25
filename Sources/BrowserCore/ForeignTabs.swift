// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The tabs that another browser had open, in their order and not checked yet.
struct ForeignTabs: Equatable {
  struct Tab: Equatable {
    var address: String?
    var title: String?
    var isPinned = false
    var group: String?

    var isWebPage: Bool { address.flatMap(LibraryAddress.destination) != nil }
  }

  var tabs: [Tab] = []
  /// The names of tab groups by their identity.
  var groupNames: [String: String] = [:]

  /// A browser can write down a tab before its page has a title. The history knows it by then.
  func named(from history: [BrowserImportItem]) -> ForeignTabs {
    let titles = Dictionary(
      history.map { ($0.address, $0.title) }, uniquingKeysWith: { first, _ in first })
    var named = self
    for index in tabs.indices where ImportedSidebarIntake.cleanName(tabs[index].title) == nil {
      named.tabs[index].title = tabs[index].address.flatMap { titles[$0] }
    }
    return named
  }

  /// One Space for the profile. A tab group becomes a pinned folder, because a person makes a group
  /// to keep it. All other open tabs stay apart: they arrive only when the person asks for them, so
  /// they come last and have notes of their own.
  func space(
    of source: BrowserImportSource, id: String, name: String, intake: inout ImportedSidebarIntake,
    openTabNotes: inout ImportedSidebar.Notes
  ) -> ImportedSpace {
    var folders: [String: BrowserFolder] = [:]
    var order: [BrowserFolder] = []
    var pinned: [BrowserTab] = []
    var others: [Tab] = []
    for tab in tabs {
      let group = tab.isPinned ? nil : tab.group
      if let group, folders[group] == nil,
        let folder = intake.folder(named: groupNames[group], in: nil)
      {
        folders[group] = folder
        order.append(folder)
      }
      let folder = group.flatMap { folders[$0] }
      guard tab.isPinned || folder != nil else {
        others.append(tab)
        continue
      }
      if let made = intake.tab(address: tab.address, title: tab.title, in: folder?.id) {
        pinned.append(made)
      }
    }
    swap(&intake.notes, &openTabNotes)
    let open = others.compactMap {
      intake.tab(address: $0.address, title: $0.title, isPinned: false)
    }
    swap(&intake.notes, &openTabNotes)
    let used = Set(pinned.compactMap(\.folderID))
    return ImportedSpace(
      source: source, id: id, name: name, symbol: nil, color: nil,
      folders: order.filter { used.contains($0.id) },
      pinnedTabs: pinned, openTabs: open)
  }
}
