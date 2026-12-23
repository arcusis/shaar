// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

@Suite struct CommandSearchWorkTests {
  @Test func aFilterAsksAboutEachRowOnceAndStopsAtTheLimit() {
    var asked = 0
    let few = (0..<3_000).firstMatches(20) { value in
      asked += 1
      return value % 1_000 == 0
    }
    #expect(few == [0, 1_000, 2_000])
    #expect(asked == 3_000)

    asked = 0
    let many = (0..<3_000).firstMatches(20) { _ in
      asked += 1
      return true
    }
    #expect(many == Array(0..<20))
    #expect(asked == 20)
  }

  @Test func theTabsChipFindsTitlesAddressesAndNestedFoldersAcrossSpaces() throws {
    let profile = BrowserProfile(name: "Profile")
    let outer = BrowserFolder(name: "Travel")
    let inner = BrowserFolder(name: "Hotels", parentID: outer.id)
    let nested = BrowserTab(
      url: URL(string: "https://example.com/a")!, title: "Booking", isPinned: true,
      folderID: inner.id)
    let titled = BrowserTab(url: URL(string: "https://example.com/b")!, title: "Travel plans")
    let addressed = BrowserTab(url: URL(string: "https://travel.example/")!, title: "Home")
    let other = BrowserTab(url: URL(string: "https://example.com/c")!, title: "News")
    let spaces = [
      BrowserSpace(
        profileID: profile.id, name: "One", symbol: "house", tint: .ocean, tabs: [other, titled]),
      BrowserSpace(
        profileID: profile.id, name: "Two", symbol: "house", tint: .ocean,
        tabs: [nested, addressed], folders: [outer, inner]),
    ]
    let session = try BrowserSession(
      profiles: [profile], spaces: spaces, selectedSpaceID: spaces[0].id)

    let rows = CommandLauncher.tabSections(for: "travel", in: session)[0].results
    #expect(
      rows.map(\.action) == [
        .tab(space: spaces[0].id, tab: titled.id), .tab(space: spaces[1].id, tab: nested.id),
        .tab(space: spaces[1].id, tab: addressed.id),
      ])
  }
}
