// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

extension BrowserStore {
  var profileFavorites: [BrowserFavorite] {
    session.favorites(for: session.selectedSpace.profileID)
  }

  var canFavoriteCurrentPage: Bool { !commandIsOpen && currentPageAllowsFavorite }

  /// Also while the panel is open: the menu of a tab closes it first.
  func canAddTabToFavorites(_ tabID: UUID, in spaceID: UUID) -> Bool {
    guard keepsPages, sheet == nil, session.selectedSpaceID == spaceID,
      let tab = session.selectedSpace.tabs.first(where: { $0.id == tabID })
    else { return false }
    return NavigationInput.isWebURL(tab.url)
  }

  /// Whether the page could become a Favorite, ignoring the open launcher.
  var currentPageAllowsFavorite: Bool {
    guard keepsPages, sheet == nil, let page = session.selectedPage, case .tab(let tab) = page
    else { return false }
    return NavigationInput.isWebURL(tab.url)
  }

  @discardableResult
  func addCurrentPageAsFavorite() -> Bool {
    guard canFavoriteCurrentPage, case .tab(let tab) = session.selectedPage else { return false }
    let tabID = tab.id
    let icon = favicon(forPage: tabID)
    guard profileFavorites.count < BrowserSession.maximumFavoritesPerProfile else {
      sidebarNotice = ShellL10n.string("Favorites are full (12). Remove one to add another.")
      return false
    }
    guard session.promoteTabToFavorite(tabID, in: session.selectedSpaceID) != nil else {
      return false
    }
    save()
    carryFavicon(icon, toTab: tabID)
    return true
  }

  @discardableResult
  func selectFavorite(_ id: UUID) -> Bool {
    guard sheet == nil, !commandIsOpen,
      session.favorites.contains(where: {
        $0.id == id && $0.profileID == session.selectedSpace.profileID
      }), session.selectFavorite(id, in: session.selectedSpaceID)
    else { return false }
    showsHistoryPage = false
    dismissPageFind()
    engine?.dismissExtensionList()
    save(deferred: true)
    return true
  }

  @discardableResult
  func removeFavorite(_ id: UUID) -> Bool {
    let pageID = session.favoritePages.first { $0.favoriteID == id }?.tab.id
    let icon = pageID.flatMap { favicon(forPage: $0) }
    guard sheet == nil, !commandIsOpen,
      session.favorites.contains(where: {
        $0.id == id && $0.profileID == session.selectedSpace.profileID
      }), session.removeFavorite(id, disposition: .preserveAsTab)
    else { return false }
    save()
    if let pageID { carryFavicon(icon, toTab: pageID) }
    return true
  }

  @discardableResult
  func restoreFavoriteAsTab(
    _ id: UUID, in spaceID: UUID, before tabID: UUID? = nil,
    pinned: Bool, folderID: UUID? = nil
  ) -> Bool {
    guard sheet == nil, !commandIsOpen,
      let space = session.spaces.first(where: { $0.id == spaceID }),
      session.favorites.contains(where: { $0.id == id && $0.profileID == space.profileID }),
      let pageID = session.favoritePages.first(where: { $0.favoriteID == id })?.tab.id
    else { return false }
    let icon = favicon(forPage: pageID)
    var draft = session
    let selectedSpaceID = draft.selectedSpaceID
    guard draft.selectFavorite(id, in: spaceID),
      draft.removeFavorite(id, disposition: .preserveAsTab)
    else { return false }
    if tabID != nil || folderID != nil || pinned {
      guard
        draft.moveTab(
          pageID, from: spaceID, to: spaceID, before: tabID, pinned: pinned, folderID: folderID)
      else { return false }
    }
    draft.selectSpace(selectedSpaceID)
    session = draft
    save()
    carryFavicon(icon, toTab: pageID)
    return true
  }

  @discardableResult
  func resetFavorite(_ id: UUID) -> Bool {
    guard sheet == nil, !commandIsOpen,
      let favorite = session.favorites.first(where: {
        $0.id == id && $0.profileID == session.selectedSpace.profileID
      }), session.selectedSpace.profileID == favorite.profileID
    else { return false }
    let pageExisted = session.favoritePages.contains { $0.favoriteID == id }
    let wasSelected = session.selectedSpace.selectedFavoriteID == id
    guard session.selectFavorite(id, in: session.selectedSpaceID) else { return false }
    dismissPageFind()
    engine?.dismissExtensionList()
    if !pageExisted || !wasSelected { save(deferred: true) }
    guard let page = session.favoritePages.first(where: { $0.favoriteID == id }) else {
      return false
    }
    return onNavigatePage?(page.tab.id, favorite.profileID, favorite.originalURL) == true
  }

  @discardableResult
  func moveFavorite(_ id: UUID, before targetID: UUID?) -> Bool {
    guard sheet == nil, !commandIsOpen,
      session.moveFavorite(id, in: session.selectedSpace.profileID, before: targetID)
    else { return false }
    save()
    return true
  }

  func nativeFavoriteActivated(_ id: UUID, profileID: UUID) -> Bool {
    guard session.selectedSpace.profileID == profileID,
      let page = session.favoritePages.first(where: { $0.tab.id == id }),
      session.profileID(forTabID: id) == profileID,
      session.selectFavorite(page.favoriteID, in: session.selectedSpaceID)
    else { return false }
    save(deferred: true)
    return true
  }

  func nativeFavoritePageChanged(_ id: UUID, profileID: UUID, url: URL, title: String) {
    guard let page = session.favoritePages.first(where: { $0.tab.id == id }),
      session.profileID(forTabID: id) == profileID
    else { return }
    let providedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanTitle = providedTitle.isEmpty ? url.host() ?? url.absoluteString : providedTitle
    guard page.tab.url != url || page.tab.title != cleanTitle else { return }
    guard session.updateFavoritePage(page.favoriteID, url: url, title: title) else { return }
    save(deferred: true)
  }

  func acceptsFavoriteDrag(
    _ payload: ProfileFavoriteDrag, in spaceID: UUID, requiresSelectedSpace: Bool = true
  ) -> Bool {
    guard let space = session.spaces.first(where: { $0.id == spaceID }) else { return false }
    return payload.dragSessionID == dragSessionID && payload.profileID == space.profileID
      && payload.favoriteIDs == profileFavorites.map(\.id)
      && payload.favoriteIDs.contains(payload.favoriteID)
      && (!requiresSelectedSpace || session.selectedSpaceID == spaceID)
  }

  @discardableResult
  func acceptFavoritesDrop(_ item: SidebarTransfer, before target: UUID? = nil) -> Bool {
    guard keepsPages, sheet == nil, !commandIsOpen else { return false }
    let profile = session.selectedSpace.profileID
    guard target == nil || profileFavorites.contains(where: { $0.id == target }) else {
      return false
    }
    if let refusal = favoritesDropRefusal(for: item) {
      sidebarNotice = refusal
      return false
    }
    sidebarNotice = nil
    switch item {
    case .tab(let token, let source, let tab):
      let icon = favicon(forPage: tab)
      guard token == dragSessionID, source == session.selectedSpaceID,
        let page = session.selectedSpace.tabs.first(where: { $0.id == tab }),
        NavigationInput.isWebURL(page.url),
        let favorite = session.promoteTabToFavorite(tab, in: source)
      else { return false }
      if let target { _ = session.moveFavorite(favorite, in: profile, before: target) }
      tabDrag = nil
      save()
      carryFavicon(icon, toTab: tab)
      return true
    case .favorite(let payload):
      guard acceptsFavoriteDrag(payload, in: session.selectedSpaceID) else { return false }
      return moveFavorite(payload.favoriteID, before: target)
    case .url(let url):
      guard NavigationInput.isWebURL(url),
        profileFavorites.count < BrowserSession.maximumFavoritesPerProfile
      else { return false }
      perform(.open(url))
      guard addCurrentPageAsFavorite() else { return false }
      if let favorite = session.selectedSpace.selectedFavoriteID, let target {
        _ = session.moveFavorite(favorite, in: profile, before: target)
      }
    case .split, .folder, .space:
      return false
    }
    tabDrag = nil
    save()
    return true
  }
}
