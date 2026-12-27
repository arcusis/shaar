// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct TabSwitcherPanelTests {
  @Test func changingSpacesCancelsThePendingTabChoice() throws {
    let store = BrowserStore()
    let originalSpaceID = store.session.selectedSpaceID
    let profileID = store.session.selectedSpace.profileID
    store.perform(.open(URL(string: "https://first.example")!))
    store.perform(.open(URL(string: "https://second.example")!))
    #expect(store.createSpace(name: "Other", sharingProfile: profileID, tint: .ocean))
    let otherSpaceID = store.session.selectedSpaceID
    store.perform(.space(originalSpaceID))

    let controller = TabSwitcherController()
    controller.advance(store: store, reverse: false)
    #expect(controller.choices.count == 2)

    store.perform(.space(otherSpaceID))
    controller.record(store: store)
    #expect(controller.choices.isEmpty)

    controller.commit(store: store)
    #expect(store.session.selectedSpaceID == otherSpaceID)
  }

  @Test func visibleChoiceRangeLimitsAndSlidesTwentyRowWindow() {
    #expect(TabSwitcherPanel.maxVisibleChoices == 20)
    #expect(TabSwitcherPanel.visibleChoiceRange(count: 0, selectedIndex: 0) == 0..<0)
    #expect(TabSwitcherPanel.visibleChoiceRange(count: 10, selectedIndex: 2, limit: 0) == 0..<0)
    #expect(TabSwitcherPanel.visibleChoiceRange(count: 12, selectedIndex: 6) == 0..<12)
    #expect(TabSwitcherPanel.visibleChoiceRange(count: 100, selectedIndex: 0) == 0..<20)
    #expect(TabSwitcherPanel.visibleChoiceRange(count: 100, selectedIndex: 5) == 0..<20)
    #expect(TabSwitcherPanel.visibleChoiceRange(count: 100, selectedIndex: 50) == 40..<60)
    #expect(TabSwitcherPanel.visibleChoiceRange(count: 100, selectedIndex: 99) == 80..<100)
    #expect(TabSwitcherPanel.visibleChoiceRange(count: 100, selectedIndex: -3) == 0..<20)
    #expect(TabSwitcherPanel.visibleChoiceRange(count: 100, selectedIndex: 150) == 80..<100)
  }

  @Test func tabsByIDResolvesSelectedSpaceFavoritesAndOtherSpaces() throws {
    let store = BrowserStore()
    let originalSpaceID = store.session.selectedSpaceID
    let profileID = store.session.selectedSpace.profileID
    #expect(TabSwitcherPanel.tabsByID(for: [], in: store.session).isEmpty)

    store.perform(.open(URL(string: "https://selected.example")!))
    let selectedTabID = try #require(store.session.selectedPage?.tab.id)
    store.perform(.open(URL(string: "https://favorite.example")!))
    let favoriteTabID = try #require(store.session.selectedPage?.tab.id)
    #expect(store.addCurrentPageAsFavorite())

    #expect(store.createSpace(name: "Other", sharingProfile: profileID, tint: .ocean))
    store.perform(.open(URL(string: "https://other.example")!))
    let otherTabID = try #require(store.session.selectedPage?.tab.id)
    store.perform(.space(originalSpaceID))

    let resolved = TabSwitcherPanel.tabsByID(
      for: [selectedTabID, favoriteTabID, otherTabID, UUID()], in: store.session)
    #expect(resolved.count == 3)
    #expect(resolved[selectedTabID]?.url.absoluteString == "https://selected.example")
    #expect(resolved[favoriteTabID]?.url.absoluteString == "https://favorite.example")
    #expect(resolved[otherTabID]?.url.absoluteString == "https://other.example")
  }
}
