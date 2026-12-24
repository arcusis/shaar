// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

/// 10 profiles, 30 Spaces and 3,000 tabs.
private func largeSession() throws -> BrowserSession {
  let profiles = (0..<10).map { BrowserProfile(name: "Profile \($0)") }
  let spaces = (0..<30).map { index in
    let folder = BrowserFolder(name: "Folder")
    let tabs = (0..<100).map { tab in
      BrowserTab(
        url: URL(string: "https://example.com/\(index)/\(tab)")!, isPinned: tab < 20,
        folderID: tab < 5 ? folder.id : nil)
    }
    return BrowserSpace(
      profileID: profiles[index % 10].id, name: "Space \(index)", symbol: "house", tint: .ocean,
      tabs: tabs, folders: [folder])
  }
  return try BrowserSession(profiles: profiles, spaces: spaces, selectedSpaceID: spaces[0].id)
}

@Suite struct WorkspacePageChangeTests {
  @Test func aTitleChangeChecksOneTabOfThreeThousand() throws {
    let saved = try largeSession()
    var workspace = try BrowserWorkspace(session: saved)
    let windowID = workspace.windows[0].id
    let catalog = workspace.catalog
    var session = saved
    for tab in [saved.spaces[20].tabs[2], saved.spaces[20].tabs[50]] {
      let previous = session
      _ = session.updateTab(tab.id, url: URL(string: "https://example.com/new")!, title: "New")

      #expect(session.changedPages(since: previous)?.map(\.id) == [tab.id])
      let change = try workspace.updateWindow(windowID, session: session)
      #expect(change == .pages)
    }

    #expect(workspace.windows[0].session == session)
    #expect(workspace.catalog == catalog)
    try workspace.validate()
  }

  @Test func selectingATabOrSpaceChecksNoTab() throws {
    let saved = try largeSession()
    var workspace = try BrowserWorkspace(session: saved)
    var session = saved
    session.selectTab(saved.spaces[7].tabs[3].id, in: saved.spaces[7].id)

    #expect(session.changedPages(since: saved) == [])
    let change = try workspace.updateWindow(workspace.windows[0].id, session: session)
    #expect(change == .pages)
    #expect(workspace.windows[0].session.selectedSpaceID == saved.spaces[7].id)
    try workspace.validate()
  }

  @Test func aPageChangeLeavesTheOtherWindowsAlone() throws {
    var session = try largeSession()
    _ = session.addFavorite(
      profileID: session.profiles[0].id, originalURL: URL(string: "https://example.com/star")!)
    var workspace = try BrowserWorkspace(session: session)
    let first = workspace.windows[0].id
    let second = try workspace.addWindow(from: first)
    let peer = try #require(workspace.window(second))
    let favorite = session.favorites[0].id
    _ = session.updateFavoritePage(
      favorite, url: URL(string: "https://example.com/a")!, title: "A")
    _ = session.selectFavorite(favorite, in: session.spaces[0].id)

    let change = try workspace.updateWindow(first, session: session)
    #expect(change == .pages)
    #expect(workspace.window(first)?.session == session)
    #expect(workspace.window(second) == peer)
    try workspace.validate()
  }

  @Test func changesOfTheTabListStillReachTheCatalog() throws {
    let saved = try largeSession()
    let space = saved.spaces[0]
    let changes: [(inout BrowserSession) -> Void] = [
      { $0.closeTab(space.tabs[50].id) },
      { _ = $0.open(URL(string: "https://example.com/opened")!) },
      { $0.togglePin(space.tabs[50].id) },
      { _ = $0.setKeepAlive(true, for: space.tabs[50].id) },
      { _ = $0.renameTab(space.tabs[2].id, to: "Mail") },
      {
        _ = $0.moveTab(space.tabs[50].id, from: space.id, to: space.id, before: space.tabs[30].id)
      },
      { _ = $0.renameFolder(space.folders[0].id, in: space.id, name: "Renamed") },
      { _ = $0.splitTabs(space.tabs[50].id, space.tabs[51].id, in: space.id) },
      { _ = $0.moveSpace(space.id, before: nil) },
    ]
    for edit in changes {
      var workspace = try BrowserWorkspace(session: saved)
      var session = saved
      edit(&session)
      #expect(session.changedPages(since: saved) == nil)
      let change = try workspace.updateWindow(workspace.windows[0].id, session: session)
      #expect(change == .structure)
      try workspace.validate()
    }
  }

  @Test func aPageThatCannotBeKeptIsStillRefused() throws {
    let saved = try largeSession()
    let blob = URL(string: "blob:https://example.com/1f3a")!
    let changes: [(inout BrowserSession) -> Void] = [
      { $0.spaces[3].tabs[0].url = blob },
      { $0.spaces[3].tabs[50].url = URL(string: "javascript:alert(1)")! },
      { $0.spaces[3].selectedTabID = UUID() },
      { $0.spaces[3].selectedFavoriteID = UUID() },
      { $0.selectedSpaceID = UUID() },
    ]
    for change in changes {
      var workspace = try BrowserWorkspace(session: saved)
      var session = saved
      change(&session)
      #expect(throws: SessionError.invalidState) {
        try workspace.updateWindow(workspace.windows[0].id, session: session)
      }
      #expect(workspace.windows[0].session == saved)
    }
  }
}
