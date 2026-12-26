// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

/// Each profile owns multiple Spaces. The native probe visits two per profile to check both
/// storage isolation and sharing, leaving all other documents unopened.
public enum ScaleWorkspaceFixture: Int, Sendable {
  case thousand = 1_000
  case tenThousand = 10_000

  public var profileCount: Int { self == .thousand ? 5 : 10 }
  public var spaceCount: Int { rawValue / 100 }

  /// Native runs use only the authored loopback page and disable Keep Alive so startup must
  /// materialize exactly one document. The model workload also includes development URLs.
  public func session(loopbackPage: URL? = nil) throws -> BrowserSession {
    let profiles = (0..<profileCount).map { index in
      BrowserProfile(id: identity(1, index), name: "Profile \(index)")
    }
    let spaces = (0..<spaceCount).map { index in
      space(index, profile: profiles[index % profileCount], loopbackPage: loopbackPage)
    }
    if loopbackPage != nil {
      return try BrowserSession(profiles: profiles, spaces: spaces, selectedSpaceID: spaces[0].id)
    }
    let favorites = profiles.enumerated().map { index, profile in
      BrowserFavorite(
        id: identity(6, index), profileID: profile.id,
        originalURL: URL(string: "https://favorite.example/\(index)")!)
    }
    let pages = favorites.enumerated().map { index, favorite in
      BrowserFavoritePage(
        favoriteID: favorite.id,
        tab: BrowserTab(
          id: identity(7, index), url: favorite.originalURL, title: favorite.title))
    }
    var session = try BrowserSession(
      profiles: profiles, spaces: spaces, selectedSpaceID: spaces[0].id,
      favorites: favorites, favoritePages: pages)
    for index in spaces.indices { session.closeTab(identity(8, index)) }
    return session
  }

  private func space(_ index: Int, profile: BrowserProfile, loopbackPage: URL?) -> BrowserSpace {
    let folders = (0..<3).map { depth in
      BrowserFolder(
        id: identity(3, index * 3 + depth), name: "Folder \(index)-\(depth)",
        parentID: depth == 0 ? nil : identity(3, index * 3 + depth - 1))
    }
    var tabs = (0..<100).map { offset -> BrowserTab in
      let number = index * 100 + offset
      let origin = offset >= 98 ? "http://localhost:\(8000 + index)" : "https://scale.example"
      return BrowserTab(
        id: identity(4, number), url: loopbackPage ?? URL(string: "\(origin)/\(number)")!,
        title: "Scale page \(number)", isPinned: offset < 10,
        folderID: offset < 10 ? folders[min(offset / 2, 2)].id : nil,
        keepAlive: loopbackPage == nil && number.isMultiple(of: 200))
    }
    // Seed both removable and retained history without reducing the open-tab count.
    if loopbackPage == nil {
      let host = index.isMultiple(of: 2) ? "localhost:8000" : "closed.example"
      tabs.append(
        BrowserTab(id: identity(8, index), url: URL(string: "http://\(host)/closed/\(index)")!))
    }
    let splits = (0..<5).map { pair in
      BrowserSplit(
        id: identity(5, index * 5 + pair), tabIDs: [tabs[pair * 2].id, tabs[pair * 2 + 1].id])
    }
    return BrowserSpace(
      id: identity(2, index), profileID: profile.id, name: "Space \(index)", symbol: "square.stack",
      tint: SpaceTint.allCases[index % SpaceTint.allCases.count], tabs: tabs,
      selectedTabID: tabs[10 + index % 90].id, folders: folders, splits: splits)
  }

  private func identity(_ kind: Int, _ index: Int) -> UUID {
    UUID(uuidString: String(format: "%08X-0000-4000-8000-%012X", kind, index))!
  }
}
