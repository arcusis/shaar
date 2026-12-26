// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Whether a saved window has to forget what a tab showed. The second value is its profile.
public typealias ForgottenPage = (BrowserTab, UUID) -> Bool

extension BrowserWorkspace {
  /// The address that each open tab and each Favorite page shows. Should an ID ever stand twice,
  /// its first address counts.
  public var openAddresses: [UUID: URL] {
    let tabs = windows.flatMap { window in
      window.session.spaces.flatMap(\.tabs) + window.session.favoritePages.map(\.tab)
    }
    return Dictionary(tabs.map { ($0.id, $0.url) }, uniquingKeysWith: { first, _ in first })
  }

  /// Takes pages out of an older copy, whether their tabs were open or closed in it.
  public mutating func forgetPages(where isForgotten: ForgottenPage) {
    let pins = catalog.pinDefinitions
    for index in windows.indices { windows[index].forgetPages(pins: pins, where: isForgotten) }
  }
}

extension WorkspaceWindow {
  /// The window to keep for reopening without these pages. Nil if no tab of its own is left.
  public func forgettingPages(
    in catalog: WorkspaceCatalog, where isForgotten: ForgottenPage
  ) -> WorkspaceWindow? {
    var saved = self
    saved.forgetPages(pins: catalog.pinDefinitions, where: isForgotten)
    return saved.tabsOfItsOwn.isEmpty ? nil : saved
  }

  fileprivate mutating func forgetPages(
    pins definitions: [UUID: BrowserTab], where isForgotten: ForgottenPage
  ) {
    let closed = session.closedTabs.filter { !isForgotten($0.tab, $0.profileID) }
    for tab in tabsOfItsOwn where isForgotten(tab.tab, tab.profileID) { session.closeTab(tab.id) }
    session.closedTabs = closed
    returnPins(to: definitions, where: isForgotten)
    returnFavorites(where: isForgotten)
  }

  /// A pinned tab stays, at the address that it was pinned with. Without its pin it goes.
  private mutating func returnPins(
    to definitions: [UUID: BrowserTab], where isForgotten: ForgottenPage
  ) {
    for space in session.spaces.indices {
      let profileID = session.spaces[space].profileID
      for tab in session.spaces[space].tabs where tab.isPinned && isForgotten(tab, profileID) {
        let pinID = pins.first { $0.tabID == tab.id }?.pinID
        guard let pin = pinID.flatMap({ definitions[$0] }),
          let index = session.spaces[space].tabs.firstIndex(where: { $0.id == tab.id })
        else {
          forgetPin(tab.id)
          continue
        }
        session.spaces[space].tabs[index].show(pin)
      }
    }
  }

  private mutating func forgetPin(_ tabID: UUID) {
    let closed = session.closedTabs
    session.closeTab(tabID)
    session.closedTabs = closed
    pins.removeAll { $0.tabID == tabID }
  }

  private mutating func returnFavorites(where isForgotten: ForgottenPage) {
    for index in session.favoritePages.indices {
      let page = session.favoritePages[index]
      guard let favorite = session.favorites.first(where: { $0.id == page.favoriteID }),
        isForgotten(page.tab, favorite.profileID)
      else { continue }
      session.favoritePages[index].tab.show(
        BrowserTab(url: favorite.originalURL, title: favorite.title))
    }
  }
}

extension WorkspaceCatalog {
  fileprivate var pinDefinitions: [UUID: BrowserTab] {
    Dictionary(
      spaces.flatMap(\.tabs).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
  }
}

extension BrowserTab {
  /// Takes over the page of another tab, and nothing else of it.
  fileprivate mutating func show(_ other: BrowserTab) {
    url = other.url
    title = other.title
    fileBookmark = other.fileBookmark
  }
}
