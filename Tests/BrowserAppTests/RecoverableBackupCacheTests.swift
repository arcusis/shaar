// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import BrowserTestSupport
import Foundation
import Testing

@testable import ArcusisBrowser

@MainActor
@Suite("Recoverable backup cache")
struct RecoverableBackupCacheTests {
  private func makeFile() throws -> (URL, WorkspaceFile) {
    let dir = FileManager.default.temporaryDirectory
      .appending(path: "shaar-backup-cache-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = WorkspaceFile(
      url: dir.appending(path: "workspace.json"),
      legacySessionURL: dir.appending(path: "session.json"))
    return (dir, file)
  }

  private func makeWorkspace(tabs: Int) throws -> BrowserWorkspace {
    var session = BrowserSession.fresh()
    for index in 0..<tabs {
      _ = session.open(URL(string: "https://example.com/\(index)")!)
    }
    return try BrowserWorkspace(session: session)
  }

  @Test func cleanLaunchPopulatesPreviousSessionBackupAsynchronously() async throws {
    let (dir, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: dir) }

    file.saveRollingBackupNow(try makeWorkspace(tabs: 4))
    try file.save(try makeWorkspace(tabs: 2))
    file.markCleanShutdown()

    let store = try BrowserWorkspaceStore(file: file)
    defer { store.markCleanShutdown() }

    #expect(!store.previousExitWasUnclean)
    #expect(store.recoverableSessionBackup == nil)
    #expect(await eventually { store.previousSessionBackup?.tabCount == 4 })
    #expect(store.previousSessionBackup?.restorableTabCount == 4)
  }

  @Test func removingAWindowRefreshesPreviousSessionBackupAsynchronously() async throws {
    let (dir, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: dir) }

    var initial = BrowserSession.fresh()
    _ = initial.open(URL(string: "https://example.com/a")!)
    _ = initial.open(URL(string: "https://example.com/b")!)
    let store = try BrowserWorkspaceStore(file: file, initialSession: initial)
    defer { store.markCleanShutdown() }

    let firstWindowID = try #require(store.workspace.windows.first?.id)
    let secondWindowID = try store.newWindow(from: firstWindowID)
    let secondStore = try #require(store.stores[secondWindowID])
    secondStore.perform(.open(URL(string: "https://example.com/c")!))
    secondStore.perform(.open(URL(string: "https://example.com/d")!))
    #expect(store.workspace.totalTabCount == 4)

    try store.removeWindow(secondWindowID)
    #expect(store.workspace.totalTabCount == 2)
    #expect(await eventually { store.previousSessionBackup?.tabCount == 4 })
    #expect(store.previousSessionBackup?.restorableTabCount == 2)
  }

  @Test func openingTabsBeyondCachedBackupInvalidatesStaleCacheImmediately() async throws {
    let (dir, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: dir) }

    file.saveRollingBackupNow(try makeWorkspace(tabs: 3))
    try file.save(try makeWorkspace(tabs: 2))
    file.markCleanShutdown()

    let store = try BrowserWorkspaceStore(file: file)
    defer { store.markCleanShutdown() }

    #expect(await eventually { store.previousSessionBackup?.tabCount == 3 })
    let windowStore = try #require(store.stores.values.first)
    windowStore.perform(.open(URL(string: "https://example.com/extra")!))
    #expect(store.workspace.totalTabCount == 3)
    #expect(store.previousSessionBackup == nil)
  }

  @Test func reentrantRefreshPreservesRecoveryBannerUpdate() async throws {
    let (dir, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: dir) }

    let rich = try makeWorkspace(tabs: 3)
    file.saveRollingBackupNow(rich)

    var live = rich
    let windowID = try #require(live.windows.first?.id)
    var session = try #require(live.window(windowID)?.session)
    for tab in session.selectedSpace.tabs { session.closeTab(tab.id) }
    session.clearClosedTabs(in: session.selectedSpace.id)
    try live.updateWindow(windowID, session: session)
    try file.save(live)
    _ = file.markSessionActive()

    let store = try BrowserWorkspaceStore(file: file)
    defer { store.markCleanShutdown() }

    #expect(store.recoverableSessionBackup?.tabCount == 3)
    let profileID = try #require(store.workspace.catalog.profiles.first?.id)

    let clearTask = Task { try await store.clearClosedTabs(ofProfile: profileID) }
    store.capturePreCloseBackup()
    try await clearTask.value

    #expect(store.recoverableSessionBackup == nil)
    #expect(store.previousSessionBackup == nil)
    #expect(store.stores.values.allSatisfy { $0.sessionRecoveryBackup == nil })
  }

  @Test func markCleanShutdownCancelsPendingRefreshAndClearsMarker() async throws {
    let (dir, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: dir) }

    file.saveRollingBackupNow(try makeWorkspace(tabs: 3))
    try file.save(try makeWorkspace(tabs: 1))
    file.markCleanShutdown()

    let store = try BrowserWorkspaceStore(file: file)
    store.markCleanShutdown()

    #expect(!FileManager.default.fileExists(atPath: file.sessionActiveMarkerURL.path))
    try await Task.sleep(for: .milliseconds(50))
    #expect(store.previousSessionBackup == nil)
    #expect(store.latestRecoverableBackup()?.tabCount == 3)
  }
}
