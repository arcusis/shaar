// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@testable import ArcusisBrowser

/// How the History page and the tabs of a window take turns.
@MainActor @Suite struct HistoryPageStoreTests {
  private let source = HistorySourceFixture()

  /// Two Spaces of two profiles, and one tab in the first.
  private func store(knowsHistoryByDay: Bool = true) throws -> BrowserStore {
    let store = BrowserStore(session: .fresh())
    store.perform(.open(try #require(URL(string: "https://open.test/"))))
    store.historyCommands = HistoryCommands(
      makeSource: { [source] in knowsHistoryByDay ? source : nil }, clear: {}, showSettings: {})
    return store
  }

  private func selectedTab(_ store: BrowserStore) throws -> UUID {
    try #require(store.session.selectedPage?.tab.id)
  }

  @Test func anOlderEngineOpensTheLibraryAsBefore() throws {
    let store = try store(knowsHistoryByDay: false)
    store.showHistory()
    #expect(store.historyPage == nil && !store.showsHistoryPage)
    #expect(
      store.sheet?.id
        == BrowserSheet.library(
          profileID: store.session.selectedSpace.profileID, section: .history
        ).id)
  }

  @Test func theTabBehindThePageBringsItselfToTheFront() throws {
    let store = try store()
    store.showHistory()
    #expect(store.showsHistoryPage && store.sheet == nil)
    let tab = try selectedTab(store)
    store.perform(.tab(space: store.session.selectedSpaceID, tab: tab))
    #expect(!store.showsHistoryPage && store.historyPage != nil)

    let page = store.historyPage
    store.showHistory()
    #expect(store.showsHistoryPage && store.historyPage === page)
  }

  @Test func aNewTabTakesTheFrontAndAClosedOneDoesNot() throws {
    let store = try store()
    let first = try selectedTab(store)
    store.perform(.open(try #require(URL(string: "https://second.test/"))))
    let second = try selectedTab(store)
    store.showHistory()
    store.nativeTabClosed(second)
    #expect(store.showsHistoryPage)
    #expect(try selectedTab(store) == first)

    store.perform(.open(try #require(URL(string: "https://third.test/"))))
    #expect(!store.showsHistoryPage)
  }

  @Test func theCommandsOfTheMenuAreForThePage() throws {
    let store = try store()
    store.showHistory()
    let page = try #require(store.historyPage)
    let tab = try selectedTab(store)

    #expect(store.performOnHistoryPage(.find) && page.searchRequest == 1)
    #expect(store.performOnHistoryPage(.back) && !store.showsHistoryPage)
    store.showHistory()
    #expect(store.performOnHistoryPage(.closeTab) && store.historyPage == nil)
    #expect(try selectedTab(store) == tab)
    #expect(store.canFindCurrentPage)
  }

  @Test func closingThePageDeletesWhatTheNoteStillOffers() async throws {
    source.visit("https://a.test/", daysAgo: 0)
    let store = try store()
    store.showHistory()
    store.historyPage?.delete(.page("https://a.test/"))
    #expect(source.deletions.isEmpty)
    store.closeHistoryPage()
    #expect(source.deletions == [.page("https://a.test/")])
  }

  @Test func thePageClosesWithItsProfile() throws {
    let store = try storeOfTwoProfiles()
    let home = store.session.profiles[1].id
    store.showHistory()
    store.historyPage?.show(profileID: home)
    let space = store.session.spaces[0]
    store.session = try BrowserSession(
      profiles: [store.session.profiles[0]], spaces: [space], selectedSpaceID: space.id)
    #expect(store.historyPage == nil && !store.showsHistoryPage)
  }

  private func storeOfTwoProfiles() throws -> BrowserStore {
    let work = BrowserProfile(name: "Work")
    let home = BrowserProfile(name: "Home")
    let spaces = [
      BrowserSpace(profileID: work.id, name: "Work", symbol: "briefcase", tint: .forest),
      BrowserSpace(profileID: home.id, name: "Home", symbol: "house", tint: .rose),
    ]
    let store = BrowserStore(
      session: try BrowserSession(
        profiles: [work, home], spaces: spaces, selectedSpaceID: spaces[0].id))
    store.historyCommands = HistoryCommands(
      makeSource: { [source] in source }, clear: {}, showSettings: {})
    return store
  }

  @Test func aPageOpensInASpaceOfItsProfile() throws {
    let store = try storeOfTwoProfiles()
    let home = store.session.profiles[1]
    store.showHistory()
    store.historyPage?.show(profileID: home.id)
    let page = try #require(
      HistoryDays.list(
        visits: [HistoryVisit(address: "https://a.test/", title: "A", date: Date())],
        closedTabs: [], openTabIDs: [], filter: HistoryFilter(profileID: home.id),
        times: .distantPast..<Date.distantFuture
      ).first?.pages.first)

    store.openHistoryPage(page, inBackground: true)
    #expect(store.showsHistoryPage && store.session.spaces[1].tabs.count == 1)
    store.openHistoryPage(page, inBackground: false)
    #expect(!store.showsHistoryPage && store.session.selectedSpaceID == store.session.spaces[1].id)
  }
}
