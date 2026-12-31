// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ArcusisBrowser
@testable import BrowserCore

/// Older copies of the windows that were made while a page was still open.
extension DeletedProfileFilesTests {
  private nonisolated static let closedAddress = URL(string: "https://\(closedPage)/visited")!
  private static let ownAddress = URL(string: "https://\(openPage)/own")!

  private var store: BrowserStore {
    get throws { try #require(manager.stores.values.first) }
  }

  private func open(_ url: URL, in store: BrowserStore) throws -> UUID {
    store.perform(.open(url))
    return try #require(store.session.selectedSpace.selectedTabID)
  }

  /// A write makes files that are there for a moment only. Nothing may be written while a test looks
  /// through the folder or puts files into it.
  private func waitForWrites() async throws {
    try manager.flushSaves()
    _ = try await archive.tabs()
  }

  private func savedCopies() throws -> [BrowserWorkspace] {
    try file.listBackups().map { try file.loadBackup(at: $0.url) }
  }

  /// An ordinary save queued before the pre-close capture may also have written an older copy.
  private func preCloseCopy(containing tabID: UUID) throws -> BrowserWorkspace {
    try #require(try savedCopies().first { $0.windows[0].session.page(forTabID: tabID) != nil })
  }

  @Test func clearHistoryReachesPagesThatWereOpenInAnOlderCopy() async throws {
    let store = try store
    let firstCapture = Date(timeIntervalSinceNow: -10)
    let secondCapture = firstCapture.addingTimeInterval(WorkspaceFile.repeatBackupInterval + 1)
    let staying = try open(Self.openPage, in: store)
    let closed = try open(Self.closedPage, in: store)
    manager.capturePreCloseBackup(now: firstCapture)
    store.nativeTabClosed(closed)
    #expect(store.reopenLastClosedTab())
    let reopened = try #require(store.session.selectedSpace.selectedTabID)
    #expect(reopened != closed)
    store.nativeTabClosed(reopened)
    let left = try open(Self.closedPage, in: store)
    _ = try open(Self.openPage, in: store)
    manager.capturePreCloseBackup(now: secondCapture)
    store.session.updateTab(left, url: Self.ownAddress, title: "")
    store.save()
    try await waitForWrites()
    #expect(try olderCopies(with: Self.closedPage).count >= 2)

    try await manager.clearClosedTabs(ofProfile: deleted)

    try expectNoFile(with: Self.closedPage)
    let copies = try savedCopies()
    #expect(!copies.isEmpty)
    #expect(copies.allSatisfy { $0.windows[0].tabsOfItsOwn.contains { $0.id == staying } })
  }

  @Test func restorePreviousSessionDoesNotOfferAClearedPage() async throws {
    let store = try store
    let otherWindow = try manager.newWindow()
    let page = try open(Self.closedPage, in: store)
    try manager.removeWindow(otherWindow)
    store.nativeTabClosed(page)

    try await manager.clearClosedTabs(ofProfile: deleted)

    #expect(manager.previousSessionBackup == nil)
  }

  /// A pin and a Favorite stay in every copy, at the address that they were given.
  @Test(arguments: [false, true])
  func aPinAndAFavoriteForgetOnlyWhatWasVisited(onlyThePage: Bool) async throws {
    let closedWindow = try manager.newWindow()
    let store = try #require(manager.stores[closedWindow])
    let pinned = try open(Self.ownAddress, in: store)
    store.togglePin(pinned)
    _ = try open(Self.openPage, in: store)
    let added = store.session.addFavorite(profileID: deleted, originalURL: Self.ownAddress)
    let favorite = try #require(added)
    store.save()
    store.session.updateTab(pinned, url: Self.closedAddress, title: Self.closedPage)
    store.session.updateFavoritePage(favorite, url: Self.closedAddress, title: Self.closedPage)
    store.save()
    _ = try open(Self.otherPage, in: try #require(manager.stores.values.first { $0 !== store }))
    manager.recordClosedWindow(try #require(manager.workspace.window(closedWindow)))
    try manager.removeWindow(closedWindow)
    try await waitForWrites()
    #expect(try files(with: Self.closedPage).contains("last-closed-window.json"))
    #expect(try !olderCopies(with: Self.closedPage).isEmpty)

    if onlyThePage {
      let page = Self.closedAddress.absoluteString
      try await manager.forget(.page(page), ofProfile: deleted)
    } else {
      try await manager.clearClosedTabs(ofProfile: deleted)
    }

    try expectNoFile(with: Self.closedPage)
    // An ordinary save queued before addFavorite may have written an older copy without it.
    let window = try #require(
      try savedCopies().flatMap(\.windows).first {
        $0.id == closedWindow && $0.session.favoritePage(for: favorite) != nil
      })
    #expect(window.session.page(forTabID: pinned)?.tab.url == Self.ownAddress)
    #expect(window.session.page(forTabID: pinned)?.tab.isPinned == true)
    #expect(window.session.favoritePage(for: favorite)?.tab.url == Self.ownAddress)
    #expect(manager.workspace.catalog.favorites.map(\.id) == [favorite])
    #expect((manager.lastClosedWindow != nil) == onlyThePage)
    #expect(file.loadLastClosedWindow() == manager.lastClosedWindow)
  }

  /// The first tab has the page in the copy, but only the second one was closed with it.
  @Test(arguments: [HistoryDeletion.page(closedAddress.absoluteString), .website(closedPage)])
  func deletingAPageReachesOtherTabsInAnOlderCopy(_ deletion: HistoryDeletion) async throws {
    let store = try store
    let staying = try open(Self.openPage, in: store)
    let wentOn = try open(Self.closedAddress, in: store)
    let closed = try open(Self.closedAddress, in: store)
    let kept = try open(Self.otherPage, in: store)
    manager.capturePreCloseBackup()
    store.session.updateTab(wentOn, url: Self.ownAddress, title: "")
    store.nativeTabClosed(closed)
    store.nativeTabClosed(kept)

    try await manager.forget(deletion, ofProfile: deleted)

    try expectNoFile(with: Self.closedPage)
    let copy = try preCloseCopy(containing: kept)
    #expect(copy.windows[0].tabsOfItsOwn.map(\.id) == [staying, kept])
    #expect(try await archive.tabs().map(\.id) == [kept])
  }

  /// The tab with the page is still open and shows another one. No closed tab is of that time.
  @Test func deletingATimeReachesAPageThatWasLeft() async throws {
    let store = try store
    let kept = try open(Self.otherPage, in: store)
    let wentOn = try open(Self.closedAddress, in: store)
    manager.capturePreCloseBackup()
    store.nativeTabClosed(kept)
    store.session.updateTab(wentOn, url: Self.ownAddress, title: "")
    store.save()
    _ = try await archive.tabs()

    try await manager.clearClosedTabs(ofProfile: deleted, since: Date())

    try expectNoFile(with: Self.closedPage)
    #expect(try await archive.tabs().map(\.id) == [kept])
    let copy = try preCloseCopy(containing: kept)
    #expect(copy.windows[0].tabsOfItsOwn.map(\.id) == [kept])
  }

  @Test func deletingAPageLeavesTheOtherProfile() async throws {
    let store = try store
    _ = try open(Self.closedAddress, in: store)
    store.cycleSpace(by: 1)
    let kept = try open(Self.closedAddress, in: store)
    manager.capturePreCloseBackup()
    store.nativeTabClosed(kept)

    try await manager.forget(.website(Self.closedPage), ofProfile: deleted)

    #expect(try await archive.tabs().map(\.id) == [kept])
    let copy = try preCloseCopy(containing: kept)
    #expect(copy.windows[0].tabsOfItsOwn.contains { $0.id == kept })
  }

  /// An automatic deletion leaves the older copies alone, because none of them stays for long.
  @Test func aTabThatIsTooOldLeavesTheOlderCopiesWithinADay() async throws {
    let store = try store
    _ = try open(Self.openPage, in: store)
    store.nativeTabClosed(try open(Self.closedPage, in: store))
    let closed = try #require(store.session.closedTabs.last)
    archive.record(closed, at: Date(timeIntervalSinceNow: -100 * 86_400))
    manager.capturePreCloseBackup()

    try await manager.forgetTabs(closedBefore: Date(timeIntervalSinceNow: -90 * 86_400))
    #expect(manager.persistSnapshot())
    #expect(manager.persistSnapshot())
    #expect(try files(with: Self.closedPage).allSatisfy { $0.hasPrefix("workspace-backups/") })
    #expect(try !olderCopies(with: Self.closedPage).isEmpty)

    file.saveRollingBackupNow(
      manager.workspace, now: Date(timeIntervalSinceNow: WorkspaceFile.recoveryWindow + 1))
    try expectNoFile(with: Self.closedPage)
  }

  /// No other window has closed since, so nothing else takes its place.
  @Test func aWindowThatWasClosedTooLongAgoDoesNotComeBack() async throws {
    let closedWindow = try manager.newWindow()
    let store = try #require(manager.stores[closedWindow])
    _ = try open(Self.closedPage, in: store)
    let window = try #require(manager.workspace.window(closedWindow))
    manager.recordClosedWindow(window)
    try manager.removeWindow(closedWindow)
    archive.record(window.tabsOfItsOwn, at: Date(timeIntervalSinceNow: -100 * 86_400))

    try await manager.forgetTabs(closedBefore: Date(timeIntervalSinceNow: -90 * 86_400))

    #expect(manager.lastClosedWindow == nil)
    #expect(file.loadLastClosedWindow() == nil)
  }

  /// The names are those of the atomic writes. Such a file stays if the app ends before the rename.
  @Test(arguments: [false, true])
  func noFileOfAnUnfinishedWriteStays(deletingTheProfile: Bool) async throws {
    _ = try open(Self.openPage, in: try store)
    manager.capturePreCloseBackup()
    try await waitForWrites()
    let written = try #require(file.listBackups().first).id
    for name in [
      "workspace.json", "workspace.json.backup", "last-closed-window.json", "session.json",
      "session.json.backup",
    ] {
      try Data(Self.closedPage.utf8).write(to: folder.appending(path: ".\(name).\(UUID()).tmp"))
    }
    try Data(Self.closedPage.utf8).write(
      to: file.backupsDirectoryURL.appending(path: ".\(written).\(UUID()).tmp"))
    try FileManager.default.createDirectory(
      at: file.protectedBackupsDirectoryURL, withIntermediateDirectories: true)
    try Data(Self.closedPage.utf8).write(
      to: file.protectedBackupsDirectoryURL.appending(path: ".\(written).\(UUID()).tmp"))
    #expect(try files(with: Self.closedPage).count == 7)

    if deletingTheProfile {
      try await delete(movingSpaces: false)
    } else {
      try await manager.clearClosedTabs(ofProfile: deleted)
    }

    try expectNoFile(with: Self.closedPage)
  }

  /// The app ended without a goodbye and lost the tab. Deleting an earlier time keeps the offer.
  @Test(arguments: [nil, HistoryDeletion.day(.distantPast..<Date(timeIntervalSince1970: 0))])
  func clearHistoryEndsTheOfferAfterACrash(_ earlier: HistoryDeletion?) async throws {
    let store = try store
    let lost = try open(Self.closedPage, in: store)
    manager.capturePreCloseBackup()
    try await waitForWrites()
    var empty = manager.workspace
    var session = empty.windows[0].session
    session.closeTab(lost)
    session.closedTabs = []
    try empty.updateWindow(empty.windows[0].id, session: session)
    try file.save(empty)
    let launched = try BrowserWorkspaceStore(file: file, closedTabArchive: archive)
    await launched.backupRefresh?.value
    #expect(launched.recoverableSessionBackup != nil)

    if let earlier {
      try await launched.forget(earlier, ofProfile: deleted)
      let offered = try #require(launched.recoverableSessionBackup)
      let saved = try launched.loadSessionBackup(offered)
      #expect(saved.windows[0].tabsOfItsOwn.map(\.id) == [lost])
    } else {
      try await launched.clearClosedTabs(ofProfile: deleted)
      #expect(launched.recoverableSessionBackup == nil)
      #expect(launched.previousSessionBackup == nil)
      try expectNoFile(with: Self.closedPage)
    }
  }

  /// Triggers a sharp drop (>= 5 ordinary tabs) so the pre-drop snapshot is copied into
  /// `workspace-backups-protected` alongside the rolling backups.
  private func createProtectedBackupWithClosedPages(
    includeOtherProfile: Bool = false
  ) async throws -> (staying: UUID, otherTab: UUID?) {
    let store = try store
    let staying = try open(Self.openPage, in: store)
    var closedIDs: [UUID] = []
    for _ in 0..<WorkspaceFile.sharpDropMinTabs {
      closedIDs.append(try open(Self.closedAddress, in: store))
    }
    var otherTab: UUID?
    if includeOtherProfile {
      store.cycleSpace(by: 1)
      otherTab = try open(Self.otherPage, in: store)
      store.cycleSpace(by: 1)
    }
    try await waitForWrites()
    let beforeDrop = manager.workspace
    for id in closedIDs {
      store.nativeTabClosed(id)
    }
    try await waitForWrites()

    // Write adjacent snapshots after the ordinary saves have finished. An intermediate
    // save during a slow close would split the five-tab drop into smaller changes.
    let start = Date().addingTimeInterval(1)
    file.saveRollingBackupNow(beforeDrop, now: start)
    file.saveRollingBackupNow(manager.workspace, now: start.addingTimeInterval(2))
    #expect(!file.listProtectedBackups().isEmpty)
    #expect(
      try files(with: Self.closedPage).contains { $0.hasPrefix("workspace-backups-protected/") })
    return (staying, otherTab)
  }

  @Test(arguments: [
    nil,
    HistoryDeletion.page(closedAddress.absoluteString),
    HistoryDeletion.website(closedPage),
    HistoryDeletion.day(Date(timeIntervalSinceNow: -60)..<Date.distantFuture),
  ])
  func clearHistoryScrubsProtectedBackups(_ deletion: HistoryDeletion?) async throws {
    let (staying, _) = try await createProtectedBackupWithClosedPages()

    if let deletion {
      try await manager.forget(deletion, ofProfile: deleted)
    } else {
      try await manager.clearClosedTabs(ofProfile: deleted)
    }

    try expectNoFile(with: Self.closedPage)
    let protected = file.listProtectedBackups()
    #expect(!protected.isEmpty)
    for backup in protected {
      let saved = try file.loadBackup(at: backup.url)
      #expect(saved.windows[0].tabsOfItsOwn.map(\.id) == [staying])
    }
    #expect(manager.previousSessionBackup == nil)
  }

  @Test func deleteProfileScrubsProtectedBackups() async throws {
    let (_, otherTab) = try await createProtectedBackupWithClosedPages(includeOtherProfile: true)
    let keptOther = try #require(otherTab)

    try await delete(movingSpaces: false)

    try expectNoFile(with: Self.closedPage)
    try expectNoFile(with: deleted.uuidString)
    let protected = file.listProtectedBackups()
    #expect(!protected.isEmpty)
    for backup in protected {
      let saved = try file.loadBackup(at: backup.url)
      #expect(saved.catalog.profiles.map(\.id) == [other])
      #expect(saved.windows[0].tabsOfItsOwn.contains { $0.id == keptOther })
    }
  }

  @Test func clearHistorySaysWhenAProtectedBackupStays() async throws {
    _ = try await createProtectedBackupWithClosedPages()
    let protectedDir = file.protectedBackupsDirectoryURL
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o500], ofItemAtPath: protectedDir.path)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: protectedDir.path)
    }

    await #expect(throws: SavedCopiesError.self) {
      try await manager.clearClosedTabs(ofProfile: deleted)
    }
    let remaining = try files(with: Self.closedPage)
    #expect(!remaining.isEmpty)
    #expect(remaining.allSatisfy { $0.hasPrefix("workspace-backups-protected/") })
  }
}
