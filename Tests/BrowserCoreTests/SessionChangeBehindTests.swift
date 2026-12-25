// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

@Suite final class SessionChangeBehindTests {
  private var session = BrowserSession.fresh()
  private let page = URL(string: "https://example.test")!

  private func addSpace(_ name: String) throws -> UUID {
    let profile = session.selectedSpace.profileID
    let id = session.changeBehind { $0.addSpace(name: name, sharingProfile: profile) }
    return try #require(id)
  }

  @Test func aNewSpaceIsNotShown() throws {
    let shown = session.selectedSpaceID
    let new = try addSpace("New")
    #expect(session.selectedSpaceID == shown && session.spaces.last?.id == new)
  }

  @Test func aFavoriteFromAnotherSpaceIsNotShown() throws {
    let (shown, other) = (session.selectedSpaceID, try addSpace("Other"))
    let front = session.open(page)
    let first = session.open(page, in: other, foreground: false)
    let second = session.open(page, in: other, foreground: false)
    let space = session.spaces.first { $0.id == other }
    let behind = try #require(space?.selectedTabID == first ? second : first)
    let favorite = session.changeBehind { $0.promoteTabToFavorite(behind, in: other) }
    #expect(favorite != nil && session.selectedSpaceID == shown)
    #expect(session.selectedPage?.tab.id == front)
    #expect(session.spaces.first { $0.id == other }?.selectedFavoriteID == nil)
    try session.validate()
  }

  @Test func whatIsShownStaysShownAsAFavoriteAndBack() throws {
    let front = try #require(session.open(page) as UUID?)
    let space = session.selectedSpaceID
    let favorite = session.changeBehind { $0.promoteTabToFavorite(front, in: space) }
    #expect(session.selectedPage?.tab.id == front && session.selectedSpace.tabs.isEmpty)
    let id = try #require(favorite)
    let isRemoved = session.changeBehind { $0.removeFavorite(id, disposition: .preserveAsTab) }
    #expect(isRemoved && session.selectedPage?.tab.id == front)
    try session.validate()
  }

  @Test func theFavoritesGoWithTheLastSpaceOfTheirProfile() throws {
    let front = try #require(session.open(page) as UUID?)
    let space = session.selectedSpaceID
    let behind = try #require(session.open(page, foreground: false) as UUID?)
    _ = session.promoteTabToFavorite(front, in: space)
    #expect(session.pagesThatGo(withSpace: space) == [front, behind])
    let other = try addSpace("Other")
    #expect(session.pagesThatGo(withSpace: space) == [behind])
    #expect(session.pagesThatGo(withSpace: other).isEmpty)
  }
}
