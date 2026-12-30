// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// The menu of a tab row. It reads the store when it is opened, so the row does not have to.
struct SidebarTabMenu: View {
  private static let maxSplitMenuCandidates = 15

  let store: BrowserStore
  let tabID: UUID
  let spaceID: UUID
  let drafts: SidebarNameDrafts
  @Environment(\.layoutDirection) private var layoutDirection

  var body: some View {
    if let space = store.session.spaces.first(where: { $0.id == spaceID }),
      let tab = space.tabs.first(where: { $0.id == tabID })
    {
      content(tab, in: space)
    }
  }

  @ViewBuilder
  private func content(_ tab: BrowserTab, in space: BrowserSpace) -> some View {
    let boundary = Self.moveBoundary(for: tab, in: space.tabs)
    Button(ShellL10n.string("Reload"), icon: .reload) {
      store.dismissCommand()
      _ = store.reloadTab(tab.id)
    }
    .disabled(!store.canReloadPage(tab.id))
    Button(ShellL10n.string("Duplicate Tab"), icon: .duplicate) {
      _ = store.duplicateTab(tab.id, in: space.id)
    }
    .disabled(!store.canDuplicateTabURL(tab.url))
    Button(ShellL10n.string("Copy URL"), icon: .copyURL) {
      _ = store.copyTabURL(tab.id, in: space.id)
    }
    .disabled(!BrowserStore.canCopyURL(tab.url))
    Divider()
    splitMenu(for: tab, in: space)
    if store.keepsPages {
      Button(ShellL10n.string("Add to Favorites"), icon: .addToFavorites) {
        store.dismissCommand()
        addToFavorites(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
      }
      .disabled(!store.canAddTabToFavorites(tab.id, in: space.id))
      Divider()
      Button(
        ShellL10n.string(tab.isPinned ? "Unpin tab" : "Pin tab"),
        icon: tab.isPinned ? .unpin : .pin
      ) { store.togglePin(tab.id) }
      .disabled(NavigationInput.isTemporaryPageURL(tab.url))
    }
    SidebarRenameButton(tab: tab, spaceID: space.id, drafts: drafts)
    Button(
      ShellL10n.string(tab.keepAlive ? "Stop keeping tab alive" : "Keep tab alive"),
      icon: tab.keepAlive ? .stopKeepAlive : .keepAlive
    ) {
      store.setKeepAlive(!tab.keepAlive, for: tab.id)
    }
    AgentTabMenu(tabID: tab.id)
    Button(ShellL10n.string("Move up"), icon: .moveUp) { shiftTab(tab, in: space, by: -1) }
      .disabled(boundary.isFirst)
    Button(ShellL10n.string("Move down"), icon: .moveDown) { shiftTab(tab, in: space, by: 1) }
      .disabled(boundary.isLast)
    Menu(ShellL10n.string("Move to Folder"), icon: .moveToFolder) {
      let folderLabels = space.folderLabelsByID()
      ForEach(space.folders) { folder in
        Button(folderLabels[folder.id] ?? folder.name, icon: .folder) {
          store.moveTab(tab.id, from: space.id, to: space.id, folderID: folder.id)
        }.disabled(tab.folderID == folder.id)
      }
      if tab.folderID != nil {
        Divider()
        Button(ShellL10n.string("Outside folders"), icon: .moveOut) {
          store.moveTabOutsideFolder(tab.id, in: space.id)
        }
      }
      if space.folders.isEmpty { ShellL10n.text("Create a folder first") }
    }
    Menu(ShellL10n.string("Move to Space"), icon: .moveToSpace) {
      let destinations = store.session.spaces.filter {
        $0.id != space.id && $0.profileID == space.profileID
      }
      if destinations.isEmpty { ShellL10n.text("No other spaces share this profile") }
      ForEach(destinations) { target in
        Button {
          store.moveTab(tab.id, from: space.id, to: target.id)
        } label: {
          Label {
            Text(target.name)
          } icon: {
            SymbolImage.forMenu(target.symbol)
          }
        }
      }
    }
    Divider()
    Button(ShellL10n.string("Close tab"), icon: .closeTab) { store.closeTab(tab.id) }
    Button(ShellL10n.string("Close Other Tabs"), icon: .closeOtherTabs) {
      _ = store.closeOtherTabs(keeping: tab.id, in: space.id)
    }
    .disabled(!store.canCloseOtherTabs(keeping: tab.id, in: space.id))
  }

  /// Arc-style: add this tab to the open split on any side, or start a new split.
  @ViewBuilder
  private func splitMenu(for tab: BrowserTab, in space: BrowserSpace) -> some View {
    if let selected = store.selectedSplit, !selected.tabIDs.contains(tab.id),
      let focused = space.selectedTabID
    {
      Menu(ShellL10n.string("Add to Split View"), icon: .splitView) {
        ForEach(SplitEdge.allCases, id: \.self) { edge in
          Button(edge.menuTitle(isRightToLeft: layoutDirection == .rightToLeft)) {
            store.addToSplit(tab.id, beside: focused, edge: edge)
          }
        }
      }
      .disabled(store.selectedSplitIsFull)
    }
    let candidates = Self.splitCandidates(
      in: space.tabs, excluding: tab.id, recency: store.splitTabRecency)
    if !candidates.isEmpty {
      Menu(ShellL10n.string("Split View with…"), icon: .splitView) {
        ForEach(candidates) { candidate in
          Button(candidate.displayName) { store.splitTabs(tab.id, candidate.id) }
        }
      }
    }
    if space.splits.contains(where: { $0.tabIDs.contains(tab.id) }) {
      Button(ShellL10n.string("Separate from Split"), icon: .separateFromSplit) {
        store.unsplitTab(tab.id)
      }
    }
  }

  private static func moveBoundary(
    for tab: BrowserTab, in tabs: [BrowserTab]
  ) -> SidebarTabMoveBoundary {
    let firstID = tabs.first { $0.isPinned == tab.isPinned && $0.folderID == tab.folderID }?.id
    let lastID = tabs.last { $0.isPinned == tab.isPinned && $0.folderID == tab.folderID }?.id
    return SidebarTabMoveBoundary(
      isFirst: firstID == nil || firstID == tab.id,
      isLast: lastID == nil || lastID == tab.id
    )
  }

  private static func splitCandidates(
    in tabs: [BrowserTab], excluding tabID: UUID, recency: [UUID],
    limit: Int = maxSplitMenuCandidates
  ) -> [BrowserTab] {
    guard !tabs.isEmpty, limit > 0 else { return [] }
    var candidates: [BrowserTab] = []
    candidates.reserveCapacity(min(limit, tabs.count))
    var included: Set<UUID> = [tabID]

    var omittedIndex: Int?
    if recency.isEmpty {
      omittedIndex = tabs.firstIndex { $0.id == tabID }
    } else {
      var tabsByID: [UUID: BrowserTab] = [:]
      tabsByID.reserveCapacity(tabs.count)
      for (index, tab) in tabs.enumerated() {
        if tab.id == tabID, omittedIndex == nil { omittedIndex = index }
        if tabsByID[tab.id] == nil { tabsByID[tab.id] = tab }
      }
      for id in recency.reversed() where candidates.count < limit {
        guard let candidate = tabsByID[id], included.insert(id).inserted else { continue }
        candidates.append(candidate)
      }
    }

    if let center = omittedIndex {
      var distance = 1
      while candidates.count < limit {
        let left = center - distance
        let right = center + distance
        guard left >= 0 || right < tabs.count else { break }
        if left >= 0 {
          let candidate = tabs[left]
          if included.insert(candidate.id).inserted {
            candidates.append(candidate)
          }
        }
        if candidates.count < limit, right < tabs.count {
          let candidate = tabs[right]
          if included.insert(candidate.id).inserted {
            candidates.append(candidate)
          }
        }
        distance += 1
      }
    } else {
      for candidate in tabs where candidates.count < limit {
        if included.insert(candidate.id).inserted {
          candidates.append(candidate)
        }
      }
    }

    return candidates
  }

  private func shiftTab(_ tab: BrowserTab, in space: BrowserSpace, by offset: Int) {
    let group = space.tabs.filter { $0.isPinned == tab.isPinned && $0.folderID == tab.folderID }
    guard let index = group.firstIndex(where: { $0.id == tab.id }),
      group.indices.contains(index + offset)
    else { return }
    let before = group.insertionAnchor(movingIndex: index, by: offset)
    store.moveTab(tab.id, from: space.id, to: space.id, before: before, folderID: tab.folderID)
  }

  private func addToFavorites(tabID: UUID, spaceID: UUID, profileID: UUID) {
    guard store.sheet == nil,
      store.session.selectedSpaceID == spaceID,
      let space = store.session.spaces.first(where: { $0.id == spaceID }),
      space.profileID == profileID,
      let tab = space.tabs.first(where: { $0.id == tabID }),
      NavigationInput.isWebURL(tab.url)
    else { return }
    store.perform(.tab(space: spaceID, tab: tabID))
    guard store.session.selectedPage?.tab.id == tabID, store.canFavoriteCurrentPage else { return }
    _ = store.addCurrentPageAsFavorite()
  }
}

/// The menu of one tab in a split row. Like the menu of a tab row, it reads the store when opened.
struct SidebarSplitMemberMenu: View {
  let store: BrowserStore
  let tabID: UUID
  let spaceID: UUID
  let drafts: SidebarNameDrafts

  var body: some View {
    if let space = store.session.spaces.first(where: { $0.id == spaceID }),
      let tab = space.tabs.first(where: { $0.id == tabID })
    {
      content(tab, in: space)
    }
  }

  @ViewBuilder
  private func content(_ tab: BrowserTab, in space: BrowserSpace) -> some View {
    Button(ShellL10n.string("Reload"), icon: .reload) {
      store.dismissCommand()
      _ = store.reloadTab(tab.id)
    }
    .disabled(!store.canReloadPage(tab.id))
    Button(ShellL10n.string("Duplicate Tab"), icon: .duplicate) {
      _ = store.duplicateTab(tab.id, in: space.id)
    }
    .disabled(!store.canDuplicateTabURL(tab.url))
    Button(ShellL10n.string("Copy URL"), icon: .copyURL) {
      _ = store.copyTabURL(tab.id, in: space.id)
    }
    .disabled(!BrowserStore.canCopyURL(tab.url))
    Divider()
    if store.keepsPages {
      Button(ShellL10n.string("Add to Favorites"), icon: .addToFavorites) {
        store.dismissCommand()
        _ = store.acceptFavoritesDrop(
          .tab(sessionID: store.dragSessionID, sourceSpaceID: space.id, tabID: tab.id))
      }
      .disabled(!store.canAddTabToFavorites(tab.id, in: space.id))
    }
    Menu(ShellL10n.string("Move to Folder"), icon: .moveToFolder) {
      let folderLabels = space.folderLabelsByID()
      ForEach(space.folders) { folder in
        Button(folderLabels[folder.id] ?? folder.name, icon: .folder) {
          _ = store.moveSplitMemberToFolder(tab.id, in: space.id, folderID: folder.id)
        }
        .disabled(tab.folderID == folder.id)
      }
      if space.folders.isEmpty { ShellL10n.text("Create a folder first") }
    }
    Button(ShellL10n.string("Separate from Split"), icon: .separateFromSplit) {
      store.unsplitTab(tab.id)
    }
    SidebarRenameButton(tab: tab, spaceID: space.id, drafts: drafts)
    Button(
      ShellL10n.string(tab.keepAlive ? "Stop keeping tab alive" : "Keep tab alive"),
      icon: tab.keepAlive ? .stopKeepAlive : .keepAlive
    ) {
      store.setKeepAlive(!tab.keepAlive, for: tab.id)
    }
    AgentTabMenu(tabID: tab.id)
    Divider()
    Button(ShellL10n.string("Close tab"), icon: .closeTab) { store.closeTab(tab.id) }
    Button(ShellL10n.string("Close Other Tabs"), icon: .closeOtherTabs) {
      _ = store.closeOtherTabs(keeping: tab.id, in: space.id)
    }
    .disabled(!store.canCloseOtherTabs(keeping: tab.id, in: space.id))
  }
}

/// Only pinned tabs get names. One that was unpinned keeps its name, so it can still be changed there.
private struct SidebarRenameButton: View {
  let tab: BrowserTab
  let spaceID: UUID
  let drafts: SidebarNameDrafts

  var body: some View {
    if tab.isPinned || tab.givenName != nil {
      Button(ShellL10n.string("Rename Tab…"), icon: .rename) {
        drafts.begin(SidebarNameDraft(tab: tab, spaceID: spaceID))
      }
    }
  }
}

extension BrowserSpace {
  fileprivate func folderLabelsByID() -> [UUID: String] {
    guard !folders.isEmpty else { return [:] }
    let foldersByID = Dictionary(
      folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var resolvedLabels: [UUID: String] = [:]
    var labelsByID: [UUID: String] = [:]
    resolvedLabels.reserveCapacity(foldersByID.count)
    labelsByID.reserveCapacity(foldersByID.count)

    for folder in folders {
      let id = folder.id
      if labelsByID[id] != nil { continue }

      var chain: [BrowserFolder] = []
      var visited: Set<UUID> = []
      var next: UUID? = id
      var prefix: String?
      var hitCycle = false

      while let current = next {
        if let cached = resolvedLabels[current] {
          prefix = cached
          break
        }
        guard visited.insert(current).inserted else {
          hitCycle = true
          break
        }
        guard let currentFolder = foldersByID[current] else { break }
        chain.append(currentFolder)
        next = currentFolder.parentID
      }

      if hitCycle {
        labelsByID[id] = chain.reversed().map(\.name).joined(separator: " / ")
      } else {
        var currentLabel = prefix
        for node in chain.reversed() {
          let nextLabel = currentLabel.map { "\($0) / \(node.name)" } ?? node.name
          resolvedLabels[node.id] = nextLabel
          labelsByID[node.id] = nextLabel
          currentLabel = nextLabel
        }
      }
    }

    return labelsByID
  }
}
