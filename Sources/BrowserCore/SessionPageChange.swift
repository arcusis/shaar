// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// How far a window update reached into the workspace.
public enum WorkspaceChange: Equatable, Sendable {
  /// Only the pages shown in existing tabs, the selection or collapsed folders changed.
  case pages
  /// Tabs, folders, splits, Spaces, profiles or Favorites changed.
  case structure
}

extension BrowserSession {
  /// The tabs whose page changed since `previous`, a valid session. Nil when anything besides
  /// pages, selection and collapsed folders changed, or when a changed part is not valid; the
  /// caller then validates the whole session. Spaces that did not change share their storage with
  /// `previous`, so comparing them costs nothing.
  func changedPages(since previous: BrowserSession) -> [BrowserTab]? {
    guard withoutPages == previous.withoutPages,
      favoritePages.map(\.favoriteID) == previous.favoritePages.map(\.favoriteID),
      spaces.count == previous.spaces.count,
      spaces.contains(where: { $0.id == selectedSpaceID })
    else { return nil }
    guard
      var changed = Self.changedPages(
        favoritePages.map(\.tab), since: previous.favoritePages.map(\.tab)),
      changed.allSatisfy(Self.canHoldFavoritePage)
    else { return nil }
    for (space, old) in zip(spaces, previous.spaces) where space != old {
      guard space.withoutPages == old.withoutPages, hasValidSelection(space),
        let pages = Self.changedPages(space.tabs, since: old.tabs),
        pages.allSatisfy(Self.canHoldTab)
      else { return nil }
      changed += pages
    }
    return changed
  }

  /// Everything besides the Spaces, the open Favorite pages and the selection.
  private var withoutPages: BrowserSession {
    var session = self
    session.spaces = []
    session.favoritePages = []
    session.selectedSpaceID = BrowserSession.noSpaceID
    return session
  }

  private static let noSpaceID = UUID()

  private static func changedPages(_ tabs: [BrowserTab], since old: [BrowserTab]) -> [BrowserTab]? {
    guard tabs.count == old.count else { return nil }
    var changed: [BrowserTab] = []
    for (tab, previous) in zip(tabs, old) where tab != previous {
      guard tab.id == previous.id, tab.isPinned == previous.isPinned,
        tab.folderID == previous.folderID, tab.keepAlive == previous.keepAlive,
        tab.givenName == previous.givenName,
        !tab.isPinned || tab.fileBookmark == previous.fileBookmark
      else { return nil }
      changed.append(tab)
    }
    return changed
  }

  private func hasValidSelection(_ space: BrowserSpace) -> Bool {
    if let id = space.selectedTabID, !space.tabs.contains(where: { $0.id == id }) { return false }
    guard let id = space.selectedFavoriteID else { return true }
    return favoritePage(for: id) != nil
      && favorites.contains { $0.id == id && $0.profileID == space.profileID }
  }
}

extension BrowserSpace {
  /// The Space as every window shares it, without its tabs.
  fileprivate var withoutPages: BrowserSpace {
    var space = self
    space.tabs = []
    space.selectedTabID = nil
    space.selectedFavoriteID = nil
    for index in space.folders.indices { space.folders[index].isCollapsed = false }
    return space
  }
}
