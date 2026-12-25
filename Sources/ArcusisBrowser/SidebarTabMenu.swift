// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// The menu of a tab row. It reads the store when it is opened, so the row does not have to.
struct SidebarTabMenu: View {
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
    let boundary = SidebarTabIndex(tabs: space.tabs).boundary(for: tab.id)
    Button(ShellL10n.string("Reload")) {
      store.dismissCommand()
      _ = store.reloadTab(tab.id)
    }
    .disabled(!store.canReloadPage(tab.id))
    Button(ShellL10n.string("Duplicate Tab")) {
      _ = store.duplicateTab(tab.id, in: space.id)
    }
    .disabled(!store.canDuplicateTabURL(tab.url))
    Button(ShellL10n.string("Copy URL")) {
      _ = store.copyTabURL(tab.id, in: space.id)
    }
    .disabled(!BrowserStore.canCopyURL(tab.url))
    Divider()
    splitMenu(for: tab, in: space)
    if store.keepsPages {
      Button(ShellL10n.string("Add to Favorites")) {
        store.dismissCommand()
        addToFavorites(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
      }
      .disabled(!store.canAddTabToFavorites(tab.id, in: space.id))
      Divider()
      Button(ShellL10n.string(tab.isPinned ? "Unpin tab" : "Pin tab")) { store.togglePin(tab.id) }
        .disabled(NavigationInput.isTemporaryPageURL(tab.url))
    }
    SidebarRenameButton(tab: tab, spaceID: space.id, drafts: drafts)
    Button(ShellL10n.string(tab.keepAlive ? "Stop keeping tab alive" : "Keep tab alive")) {
      store.setKeepAlive(!tab.keepAlive, for: tab.id)
    }
    AgentTabMenu(tabID: tab.id)
    Button(ShellL10n.string("Move up")) { shiftTab(tab, in: space, by: -1) }.disabled(
      boundary.isFirst)
    Button(ShellL10n.string("Move down")) { shiftTab(tab, in: space, by: 1) }.disabled(
      boundary.isLast)
    Menu(ShellL10n.string("Move to Folder")) {
      ForEach(space.folders) { folder in
        Button(space.folderLabel(folder.id)) {
          store.moveTab(tab.id, from: space.id, to: space.id, folderID: folder.id)
        }.disabled(tab.folderID == folder.id)
      }
      if tab.folderID != nil {
        Divider()
        Button(ShellL10n.string("Outside folders")) {
          store.moveTabOutsideFolder(tab.id, in: space.id)
        }
      }
      if space.folders.isEmpty { ShellL10n.text("Create a folder first") }
    }
    Menu(ShellL10n.string("Move to Space")) {
      let destinations = store.session.spaces.filter {
        $0.id != space.id && $0.profileID == space.profileID
      }
      if destinations.isEmpty { ShellL10n.text("No other spaces share this profile") }
      ForEach(destinations) { target in
        Button(target.name) { store.moveTab(tab.id, from: space.id, to: target.id) }
      }
    }
    Divider()
    Button(ShellL10n.string("Close tab")) { store.closeTab(tab.id) }
    Button(ShellL10n.string("Close Other Tabs")) {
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
      Menu(ShellL10n.string("Add to Split View")) {
        ForEach(SplitEdge.allCases, id: \.self) { edge in
          Button(edge.menuTitle(isRightToLeft: layoutDirection == .rightToLeft)) {
            store.addToSplit(tab.id, beside: focused, edge: edge)
          }
        }
      }
      .disabled(store.selectedSplitIsFull)
    }
    let candidateRanges = SidebarSplitMenuCandidateRanges(tabs: space.tabs, excluding: tab.id)
    if !candidateRanges.before.isEmpty || !candidateRanges.after.isEmpty {
      Menu(ShellL10n.string("Split View with…")) {
        ForEach(candidateRanges.before, id: \.self) { index in
          let candidate = space.tabs[index]
          Button(candidate.displayName) { store.splitTabs(tab.id, candidate.id) }
        }
        ForEach(candidateRanges.after, id: \.self) { index in
          let candidate = space.tabs[index]
          Button(candidate.displayName) { store.splitTabs(tab.id, candidate.id) }
        }
      }
    }
    if space.splits.contains(where: { $0.tabIDs.contains(tab.id) }) {
      Button(ShellL10n.string("Separate from Split")) { store.unsplitTab(tab.id) }
    }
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
    Button(ShellL10n.string("Reload")) {
      store.dismissCommand()
      _ = store.reloadTab(tab.id)
    }
    .disabled(!store.canReloadPage(tab.id))
    Button(ShellL10n.string("Duplicate Tab")) {
      _ = store.duplicateTab(tab.id, in: space.id)
    }
    .disabled(!store.canDuplicateTabURL(tab.url))
    Button(ShellL10n.string("Copy URL")) {
      _ = store.copyTabURL(tab.id, in: space.id)
    }
    .disabled(!BrowserStore.canCopyURL(tab.url))
    Divider()
    if store.keepsPages {
      Button(ShellL10n.string("Add to Favorites")) {
        store.dismissCommand()
        _ = store.acceptFavoritesDrop(
          .tab(sessionID: store.dragSessionID, sourceSpaceID: space.id, tabID: tab.id))
      }
      .disabled(!store.canAddTabToFavorites(tab.id, in: space.id))
    }
    Menu(ShellL10n.string("Move to Folder")) {
      ForEach(space.folders) { folder in
        Button(space.folderLabel(folder.id)) {
          _ = store.moveSplitMemberToFolder(tab.id, in: space.id, folderID: folder.id)
        }
        .disabled(tab.folderID == folder.id)
      }
      if space.folders.isEmpty { ShellL10n.text("Create a folder first") }
    }
    Button(ShellL10n.string("Separate from Split")) { store.unsplitTab(tab.id) }
    SidebarRenameButton(tab: tab, spaceID: space.id, drafts: drafts)
    Button(ShellL10n.string(tab.keepAlive ? "Stop keeping tab alive" : "Keep tab alive")) {
      store.setKeepAlive(!tab.keepAlive, for: tab.id)
    }
    AgentTabMenu(tabID: tab.id)
    Divider()
    Button(ShellL10n.string("Close tab")) { store.closeTab(tab.id) }
    Button(ShellL10n.string("Close Other Tabs")) {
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
      Button(ShellL10n.string("Rename Tab…")) {
        drafts.begin(SidebarNameDraft(tab: tab, spaceID: spaceID))
      }
    }
  }
}

extension BrowserSpace {
  fileprivate func folderLabel(_ id: UUID) -> String {
    folderPath(to: id).reversed().map(\.name).joined(separator: " / ")
  }
}
