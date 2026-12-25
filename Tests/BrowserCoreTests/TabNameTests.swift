// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

private let address = URL(string: "https://example.com/inbox")!

/// A Space with one pinned tab in a folder. The tab has the name "Mail".
private func sessionWithNamedPin() -> (session: BrowserSession, tab: UUID, folder: UUID) {
  var session = BrowserSession.fresh()
  let space = session.selectedSpaceID
  let tab = session.open(address)!
  session.togglePin(tab)
  let folder = session.addFolder(name: "Work", in: space)!
  _ = session.moveTab(tab, from: space, to: space, folderID: folder)
  _ = session.renameTab(tab, to: "Mail")
  return (session, tab, folder)
}

@Suite struct TabNameTests {
  @Test func aNameStaysWhenThePageChangesItsTitle() throws {
    var (session, tab, _) = sessionWithNamedPin()

    _ = session.updateTab(tab, url: address, title: "Inbox (3)")

    let page = try #require(session.tab(tab))
    #expect(page.displayName == "Mail")
    #expect(page.title == "Inbox (3)")
  }

  @Test func anEmptyNameBringsBackTheTitleOfThePage() throws {
    var (session, tab, _) = sessionWithNamedPin()
    _ = session.updateTab(tab, url: address, title: "Inbox")

    let changed = session.renameTab(tab, to: " \n ")

    #expect(changed)
    #expect(session.tab(tab)?.givenName == nil)
    #expect(session.tab(tab)?.displayName == "Inbox")
  }

  @Test func theTitleOfThePageDoesNotBecomeANameWithoutAChange() throws {
    var (session, tab, _) = sessionWithNamedPin()
    _ = session.renameTab(tab, to: "")
    _ = session.updateTab(tab, url: address, title: "Inbox")

    let changed = session.renameTab(tab, to: "Inbox")

    #expect(!changed)
    #expect(session.tab(tab)?.givenName == nil)
  }

  @Test func aNameIsTrimmedAndTheSameNameChangesNothing() throws {
    var (session, tab, _) = sessionWithNamedPin()

    let changed = session.renameTab(tab, to: "  Post  ")
    let again = session.renameTab(tab, to: "Post")
    let unknown = session.renameTab(UUID(), to: "Post")

    #expect(changed)
    #expect(session.tab(tab)?.givenName == "Post")
    #expect(!again)
    #expect(!unknown)
    #expect(BrowserTab(url: address, givenName: " ").givenName == nil)
  }

  @Test func theFileHoldsANameOnlyWhenThereIsOne() throws {
    let named = BrowserTab(url: address, isPinned: true, givenName: "Mail")
    let plain = BrowserTab(url: address, isPinned: true)

    let data = try JSONEncoder().encode(named)
    #expect(try JSONDecoder().decode(BrowserTab.self, from: data) == named)
    let withoutName = try JSONEncoder().encode(plain)
    #expect(!String(decoding: withoutName, as: UTF8.self).contains("givenName"))
    #expect(try JSONDecoder().decode(BrowserTab.self, from: withoutName) == plain)
  }

  @Test func aNameStaysWhenTheTabIsUnpinnedAndMoved() throws {
    var (session, tab, _) = sessionWithNamedPin()
    let first = session.selectedSpaceID
    let added = session.addSpace(
      name: "Second", sharingProfile: session.selectedSpace.profileID)
    let second = try #require(added)

    _ = session.moveTab(tab, from: first, to: second)
    #expect(session.spaces.first { $0.id == second }?.tabs.map(\.id) == [tab])
    #expect(session.tab(tab)?.givenName == "Mail")
    session.selectSpace(second)
    session.togglePin(tab)
    #expect(session.tab(tab)?.isPinned == false)
    #expect(session.tab(tab)?.givenName == "Mail")
  }

  @Test func aNameComesBackWithAClosedTab() throws {
    var (session, tab, folder) = sessionWithNamedPin()
    session.closeTab(tab)

    let opened = session.reopenClosedTab(tab, in: session.selectedSpaceID)

    let reopened = try #require(opened)
    #expect(session.tab(reopened)?.givenName == "Mail")
    #expect(session.tab(reopened)?.folderID == folder)
  }

  @Test func aNameGoesAlongToAnotherWindow() throws {
    var (source, tab, _) = sessionWithNamedPin()
    let space = source.selectedSpaceID
    source.togglePin(tab)
    var destination = try BrowserSession(
      profiles: source.profiles, spaces: [emptyCopy(of: source.selectedSpace)],
      selectedSpaceID: space)

    let moved = source.transferTab(tab, from: space, to: &destination, in: space)

    #expect(moved)
    #expect(destination.tab(tab)?.givenName == "Mail")
  }

  @Test func allWindowsShareTheNameOfAPinnedTab() throws {
    let (session, tab, _) = sessionWithNamedPin()
    var workspace = try BrowserWorkspace(session: session)
    let first = workspace.windows[0].id
    let second = try workspace.addWindow(from: first)
    #expect(try pinnedNames(in: second, of: workspace) == ["Mail"])

    var renamed = session
    _ = renamed.renameTab(tab, to: "Post")
    let change = try workspace.updateWindow(first, session: renamed)
    #expect(change == .structure)
    #expect(try pinnedNames(in: second, of: workspace) == ["Post"])
    #expect(workspace.catalog.spaces.flatMap(\.tabs).map(\.givenName) == ["Post"])

    _ = renamed.renameTab(tab, to: "")
    try workspace.updateWindow(first, session: renamed)
    #expect(try pinnedNames(in: second, of: workspace) == [nil])
    try workspace.validate()
  }

  @Test func theOtherWindowKeepsTheNameWhenTheTabIsUnpinned() throws {
    var (session, tab, _) = sessionWithNamedPin()
    var workspace = try BrowserWorkspace(session: session)
    let first = workspace.windows[0].id
    let second = try workspace.addWindow(from: first)

    session.togglePin(tab)
    try workspace.updateWindow(first, session: session)

    let peer = try #require(workspace.window(second)).session.spaces.flatMap(\.tabs)
    #expect(peer.map(\.isPinned) == [false])
    #expect(peer.map(\.givenName) == ["Mail"])
  }

  @Test func aNameIsThereAfterARestart() throws {
    let (session, _, _) = sessionWithNamedPin()
    let workspace = try BrowserWorkspace(session: session)

    let restored = try JSONDecoder().decode(
      BrowserWorkspace.self, from: JSONEncoder().encode(workspace))

    #expect(try pinnedNames(in: workspace.windows[0].id, of: restored) == ["Mail"])
  }

  @Test(arguments: ["mail", "inbox"])
  func searchFindsTheNameAndTheTitle(query: String) throws {
    var (session, tab, _) = sessionWithNamedPin()
    _ = session.updateTab(tab, url: address, title: "Inbox (3)")
    let space = session.selectedSpaceID

    let found = CommandSearch.results(for: query, in: session)
      .first { $0.action == .tab(space: space, tab: tab) }
    #expect(found?.title == "Mail")

    session.closeTab(tab)
    let closed = CommandSearch.results(for: query, in: session)
      .first { $0.action == .reopen(space: space, tab: tab) }
    #expect(closed?.title == "Mail")
  }

  @Test func aFavoriteTakesTheNameAndGivesItBack() throws {
    var (session, tab, _) = sessionWithNamedPin()
    _ = session.updateTab(tab, url: address, title: "Inbox (3)")

    let promoted = session.promoteTabToFavorite(tab, in: session.selectedSpaceID)

    let favorite = try #require(promoted)
    #expect(session.favorites.map(\.title) == ["Mail"])
    #expect(session.favoritePages.map(\.tab.title) == ["Inbox (3)"])
    _ = session.removeFavorite(favorite, disposition: .preserveAsTab)
    #expect(session.tab(tab)?.givenName == "Mail")
  }

  private func emptyCopy(of space: BrowserSpace) -> BrowserSpace {
    BrowserSpace(
      id: space.id, profileID: space.profileID, name: space.name, symbol: space.symbol,
      tint: space.tint)
  }

  private func pinnedNames(in window: UUID, of workspace: BrowserWorkspace) throws -> [String?] {
    try #require(workspace.window(window)).session.spaces.flatMap(\.tabs)
      .filter(\.isPinned).map(\.givenName)
  }
}

extension BrowserSession {
  fileprivate func tab(_ id: UUID) -> BrowserTab? {
    spaces.lazy.flatMap(\.tabs).first { $0.id == id }
  }
}
