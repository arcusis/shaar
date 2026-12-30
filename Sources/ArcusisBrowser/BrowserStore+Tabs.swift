// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

extension BrowserStore {
  func clearTodayTabs(in spaceID: UUID) {
    guard session.selectedSpaceID == spaceID,
      let space = session.spaces.first(where: { $0.id == spaceID })
    else { return }
    closeTabs(space.tabs.filter { !$0.isPinned })
  }

  func canDuplicateTabURL(_ url: URL) -> Bool {
    NavigationInput.isWebURL(url) || (!isPrivate && NavigationInput.isLocalFileURL(url))
  }

  @discardableResult
  func duplicateTab(_ id: UUID, in spaceID: UUID) -> UUID? {
    guard let space = session.spaces.first(where: { $0.id == spaceID }),
      let tab = space.tabs.first(where: { $0.id == id }),
      canDuplicateTabURL(tab.url)
    else { return nil }
    if session.selectedSpaceID != spaceID {
      session.selectSpace(spaceID)
    }
    guard let duplicatedID = session.open(tab.url, fileBookmark: tab.fileBookmark) else {
      return nil
    }
    save()
    return duplicatedID
  }

  func canCloseOtherTabs(keeping tabID: UUID, in spaceID: UUID) -> Bool {
    guard let space = session.spaces.first(where: { $0.id == spaceID }),
      space.tabs.contains(where: { $0.id == tabID })
    else { return false }
    return space.tabs.contains { !$0.isPinned && $0.id != tabID }
  }

  @discardableResult
  func closeOtherTabs(keeping tabID: UUID, in spaceID: UUID) -> Int {
    guard let space = session.spaces.first(where: { $0.id == spaceID }),
      space.tabs.contains(where: { $0.id == tabID })
    else { return 0 }
    let targets = space.tabs.filter { !$0.isPinned && $0.id != tabID }
    closeTabs(targets)
    return targets.count
  }

  func applyTidyGroups(_ groups: [SidebarTidyGroup], in spaceID: UUID) {
    guard session.selectedSpaceID == spaceID, sheet == nil else { return }
    var draft = session
    guard draft.applyTidyGroups(groups, in: spaceID) else { return }
    session = draft
    save()
  }

  @discardableResult
  func selectTabByShortcutIndex(_ index: Int) -> Bool {
    let tabs = session.selectedSpace.tabs
    guard tabs.indices.contains(index) else { return false }
    closeLibraryDrawer()
    session.selectTab(tabs[index].id, in: session.selectedSpaceID)
    save(deferred: true)
    return true
  }

  @discardableResult
  func selectNumberedPage(_ number: Int) -> Bool {
    let space = session.selectedSpace
    let tabs = space.tabs
    let favorites = session.favorites(for: space.profileID)
    let pageIDs = selectedSpacePageIDs
    let index = number == 9 ? pageIDs.count - 1 : number - 1
    guard pageIDs.indices.contains(index) else { return false }
    let pageID = pageIDs[index]
    if let tabIndex = tabs.firstIndex(where: { $0.id == pageID }) {
      return selectTabByShortcutIndex(tabIndex)
    }
    guard
      let favorite = favorites.first(where: {
        session.favoritePage(for: $0.id)?.tab.id == pageID
      }), session.selectFavorite(favorite.id, in: space.id)
    else { return false }
    closeLibraryDrawer()
    dismissPageFind()
    engine?.dismissExtensionList()
    save(deferred: true)
    return true
  }

  /// Open pages of the selected Space in sidebar order: its tabs, then its open Favorites.
  var selectedSpacePageIDs: [UUID] {
    let space = session.selectedSpace
    let favoriteIDs = session.favorites(for: space.profileID).compactMap { favorite in
      session.favoritePage(for: favorite.id)?.tab.id
    }
    return space.orderedTabs.map(\.id) + favoriteIDs
  }

  @discardableResult
  func selectAdjacentTab(by offset: Int) -> Bool {
    let space = session.selectedSpace
    let pageIDs = selectedSpacePageIDs
    guard pageIDs.count > 1, let selectedID = session.selectedPage?.tab.id,
      let index = pageIDs.firstIndex(of: selectedID)
    else { return false }
    let nextID = pageIDs[(index + offset % pageIDs.count + pageIDs.count) % pageIDs.count]
    if let tabIndex = space.tabs.firstIndex(where: { $0.id == nextID }) {
      return selectTabByShortcutIndex(tabIndex)
    }
    guard
      let favorite = session.favorites(for: space.profileID).first(where: { favorite in
        session.favoritePage(for: favorite.id)?.tab.id == nextID
      }), session.selectFavorite(favorite.id, in: space.id)
    else { return false }
    closeLibraryDrawer()
    dismissPageFind()
    engine?.dismissExtensionList()
    save(deferred: true)
    return true
  }
}
