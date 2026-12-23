// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct ClosedTabArchiveStoreTests {
  private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

  private func archive() -> ClosedTabArchive {
    ClosedTabArchive(url: folder.appending(path: "closed-tabs.sqlite"))
  }

  private func open(_ name: String, in store: BrowserStore) throws -> UUID {
    store.perform(.open(URL(string: "https://example.com/\(name)")!))
    return try #require(store.session.selectedSpace.selectedTabID)
  }

  private func titles(_ archive: ClosedTabArchive) async throws -> Set<String> {
    Set(try await archive.tabs().map(\.closed.tab.url.lastPathComponent))
  }

  @Test func theArchiveKeepsMoreThanTheWorkspaceAndPutsATabBackIntoItsSpace() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let archive = archive()
    let manager = try BrowserWorkspaceStore(closedTabArchive: archive)
    let store = try #require(manager.stores.values.first)
    let space = store.session.selectedSpaceID
    for index in 0..<30 { store.nativeTabClosed(try open("\(index)", in: store)) }

    #expect(store.session.closedTabs.count == BrowserSession.closedTabLimitPerSpace)
    let tabs = try await archive.tabs()
    #expect(tabs.count == 30)
    let oldest = try #require(tabs.first { $0.closed.tab.url.path() == "/0" })
    store.cycleSpace(by: 1)
    #expect(store.session.selectedSpaceID != space)
    #expect(store.reopenClosedTab(oldest))
    #expect(store.session.selectedSpaceID == space)
    #expect(store.session.selectedSpace.selectedTab?.url.path() == "/0")
    #expect(store.reopenLastClosedTab())
    #expect(try await archive.tabs().count == 28)
  }

  @Test func clearingFollowsRecentlyClosedAndProfiles() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let archive = archive()
    let manager = try BrowserWorkspaceStore(closedTabArchive: archive)
    let store = try #require(manager.stores.values.first)
    let first = store.session.selectedSpace
    store.nativeTabClosed(try open("first", in: store))
    store.cycleSpace(by: 1)
    let second = store.session.selectedSpace
    #expect(first.profileID != second.profileID)
    store.nativeTabClosed(try open("second", in: store))
    #expect(try await titles(archive) == ["first", "second"])

    try await manager.clearClosedTabs(ofProfile: first.profileID)
    #expect(try await titles(archive) == ["second"])
    #expect(store.session.closedTabs.map(\.spaceID) == [second.id])

    #expect(store.clearClosedTabs(in: second.id))
    #expect(try await titles(archive).isEmpty)

    store.nativeTabClosed(try open("third", in: store))
    #expect(try await titles(archive) == ["third"])
    try manager.deleteProfile(second.profileID, movingSpacesTo: first.profileID)
    try await manager.forgetDeletedProfile(second.profileID)
    #expect(try await titles(archive).isEmpty)
  }

  @Test func aTabOfARemovedSpaceComesBackInASpaceOfItsProfile() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let archive = archive()
    let manager = try BrowserWorkspaceStore(closedTabArchive: archive)
    let store = try #require(manager.stores.values.first)
    let removed = store.session.selectedSpace
    store.nativeTabClosed(try open("page", in: store))
    #expect(store.createSpace(name: "Second", sharingProfile: removed.profileID, tint: .ocean))
    let second = store.session.selectedSpaceID
    #expect(second != removed.id)
    let spaceIsGone = store.session.removeSpace(removed.id)
    #expect(spaceIsGone)
    store.save()

    let tab = try #require(try await archive.tabs().first)
    #expect(store.reopenClosedTab(tab))
    #expect(store.session.selectedSpaceID == second)
    #expect(store.session.selectedSpace.selectedTab?.url.path() == "/page")
    #expect(try await archive.tabs().isEmpty)
  }

  @Test func pagesClosedInAMiniWindowAreKept() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let archive = archive()
    let manager = try BrowserWorkspaceStore(closedTabArchive: archive)
    let store = try #require(manager.stores.values.first)
    let space = store.session.selectedSpace
    let page = BrowserTab(url: URL(string: "https://example.com/mini")!)
    #expect(store.receiveMiniTab(page, in: space.id, profileID: space.profileID, archive: true))
    #expect(try await titles(archive) == ["mini"])
  }

  @Test func theTabsOfAClosedWindowAreKeptUntilItComesBack() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let archive = archive()
    let manager = try BrowserWorkspaceStore(closedTabArchive: archive)
    let id = try manager.newWindow()
    let store = try #require(manager.stores[id])
    _ = try open("first", in: store)
    store.cycleSpace(by: 1)
    _ = try open("second", in: store)
    let window = try #require(manager.workspace.window(id))
    let closed = window.tabsOfItsOwn
    manager.recordClosedWindow(window)
    try manager.removeWindow(id)

    #expect(Set(try await archive.tabs().map(\.id)) == Set(closed.map(\.id)))
    #expect(try await titles(archive).isSuperset(of: ["first", "second"]))
    let again = try manager.restoreWindow(try #require(manager.lastClosedWindow))
    #expect(manager.workspace.window(again)?.tabsOfItsOwn.map(\.id) == closed.map(\.id))
    #expect(try await archive.tabs().isEmpty)
  }

  @Test func clearHistoryReachesTheWindowThatWasClosedLast() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = WorkspaceFile(
      url: folder.appending(path: "workspace.json"),
      legacySessionURL: folder.appending(path: "session.json"))
    let manager = try BrowserWorkspaceStore(file: file, closedTabArchive: archive())
    let id = try manager.newWindow()
    let store = try #require(manager.stores[id])
    let first = store.session.selectedSpace.profileID
    store.nativeTabClosed(try open("closed", in: store))
    _ = try open("first", in: store)
    store.cycleSpace(by: 1)
    let second = store.session.selectedSpace.profileID
    #expect(first != second)
    _ = try open("second", in: store)
    manager.recordClosedWindow(try #require(manager.workspace.window(id)))
    try manager.removeWindow(id)

    try await manager.clearClosedTabs(ofProfile: first)
    let kept = try #require(file.loadLastClosedWindow())
    #expect(kept == manager.lastClosedWindow)
    #expect(kept.session.closedTabs.isEmpty)
    #expect(Set(kept.tabsOfItsOwn.map(\.profileID)) == [second])
    #expect(kept.tabsOfItsOwn.contains { $0.tab.url.path() == "/second" })

    try await manager.clearClosedTabs(ofProfile: second)
    #expect(manager.lastClosedWindow == nil)
    #expect(file.loadLastClosedWindow() == nil)
  }

  @Test func privateWindowsHaveNoArchive() throws {
    let session = try BrowserSession.privateWindow(sourceProfileID: UUID(), firstTabID: UUID())
    let store = BrowserStore(privateSession: session)
    store.nativeTabClosed(try open("private", in: store))
    #expect(store.closedTabArchive == nil)
  }

  @Test func temporaryWindowsDoNotTouchTheArchive() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let archive = archive()
    archive.record(
      ClosedBrowserTab(
        tab: BrowserTab(url: URL(string: "https://example.com/saved")!), spaceID: UUID(),
        profileID: UUID(), index: 0))
    _ = try await archive.tabs()
    let workspace = folder.appending(path: "workspace.json")
    try Data("damaged".utf8).write(to: workspace)
    let manager = try BrowserWorkspaceStore(
      file: WorkspaceFile(
        url: workspace, legacySessionURL: folder.appending(path: "session.json")),
      closedTabArchive: archive)
    let store = try #require(manager.stores.values.first)
    #expect(manager.storageNotice != nil)
    store.nativeTabClosed(try open("temporary", in: store))
    try manager.createProfile(name: "Temporary")
    #expect(try await titles(archive) == ["saved"])
  }
}
