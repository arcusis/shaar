// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

extension BrowserSession {
  /// Changes something without showing it. Every Space goes on showing what it did, as far as that
  /// is still there.
  public mutating func changeBehind<Result>(_ change: (inout BrowserSession) -> Result) -> Result {
    let before = self
    let result = change(&self)
    if spaces.contains(where: { $0.id == before.selectedSpaceID }) {
      selectedSpaceID = before.selectedSpaceID
    }
    for space in before.spaces { showAgain(space) }
    return result
  }

  private mutating func showAgain(_ before: BrowserSpace) {
    guard let index = spaces.firstIndex(where: { $0.id == before.id }) else { return }
    if let favorite = before.selectedFavoriteID {
      if favoritePage(for: favorite) != nil { spaces[index].selectedFavoriteID = favorite }
    } else if spaces[index].tabs.contains(where: { $0.id == before.selectedTabID }) {
      spaces[index].selectedTabID = before.selectedTabID
      spaces[index].selectedFavoriteID = nil
    }
  }

  /// The pages that end when this Space goes away or to another profile. The favorites of a profile
  /// are open only while it has a Space.
  public func pagesThatGo(withSpace id: UUID) -> Set<UUID> {
    guard let space = spaces.first(where: { $0.id == id }) else { return [] }
    let tabs = Set(space.tabs.map(\.id))
    let isLast = !spaces.contains { $0.id != id && $0.profileID == space.profileID }
    guard isLast else { return tabs }
    let favorites = favoritePages.map(\.tab.id).filter {
      profileID(forTabID: $0) == space.profileID
    }
    return tabs.union(favorites)
  }
}
