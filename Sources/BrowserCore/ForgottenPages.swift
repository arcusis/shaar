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
    let pinIDByTabID = Dictionary(
      pins.map { ($0.tabID, $0.pinID) }, uniquingKeysWith: { first, _ in first })
    var forgottenPinIDs: [UUID] = []
    for space in session.spaces.indices {
      let profileID = session.spaces[space].profileID
      for index in session.spaces[space].tabs.indices {
        let tab = session.spaces[space].tabs[index]
        guard tab.isPinned, isForgotten(tab, profileID) else { continue }
        if let pin = pinIDByTabID[tab.id].flatMap({ definitions[$0] }) {
          session.spaces[space].tabs[index].show(pin)
        } else {
          forgottenPinIDs.append(tab.id)
        }
      }
    }
    if !forgottenPinIDs.isEmpty {
      let closed = session.closedTabs
      for tabID in forgottenPinIDs { session.closeTab(tabID) }
      session.closedTabs = closed
      let forgottenPinIDSet = Set(forgottenPinIDs)
      pins.removeAll { forgottenPinIDSet.contains($0.tabID) }
    }
  }

  private mutating func returnFavorites(where isForgotten: ForgottenPage) {
    let favoritesByID = Dictionary(
      session.favorites.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    for index in session.favoritePages.indices {
      let page = session.favoritePages[index]
      guard let favorite = favoritesByID[page.favoriteID],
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
