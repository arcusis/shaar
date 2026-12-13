// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Foundation
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite("Session recovery banner")
struct SessionRecoveryBannerTests {
  @Test func messageUsesTheLaunchLanguagePluralForm() {
    let expected = BrowserLocalization.plural(
      "Previous session available (%d tabs)", count: 1, table: "Shell",
      language: BrowserLanguage.currentLaunchLanguage)

    #expect(SessionRecoveryBanner.message(tabCount: 1) == expected)
    #expect(
      SessionRecoveryBanner.message(tabCount: 1) != SessionRecoveryBanner.message(tabCount: 3))
  }

  @Test func actionsAreLocalizedThroughTheShellCatalog() {
    for key in ["Restore Session", "Dismiss", "Restore Previous Session"] {
      let hebrew = BrowserLocalization.string(key, table: "Shell", language: .hebrew)
      #expect(hebrew != key)
    }
  }

  @MainActor @Test func bannerLaysOutOffscreenWithBothActions() throws {
    let backup = WorkspaceFile.SessionBackup(
      id: "backup", url: URL(filePath: "/tmp/backup.json"), timestamp: .now, windowCount: 1,
      tabCount: 4)
    var restored = false
    var dismissed = false
    let banner = SessionRecoveryBanner(
      backup: backup, onRestore: { restored = true }, onDismiss: { dismissed = true })
    let host = NSHostingView(rootView: banner)
    host.frame = NSRect(x: 0, y: 0, width: 640, height: 40)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)

    #expect(host.fittingSize.height > 0)
    banner.onRestore()
    banner.onDismiss()
    #expect(restored && dismissed)
  }
}

@MainActor
@Suite("Session marker")
struct SessionMarkerTests {
  private func makeFile() throws -> (URL, WorkspaceFile) {
    let dir = FileManager.default.temporaryDirectory
      .appending(path: "shaar-session-marker-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = WorkspaceFile(
      url: dir.appending(path: "workspace.json"),
      legacySessionURL: dir.appending(path: "session.json"))
    return (dir, file)
  }

  @Test func storeMarksTheSessionActiveWhenItCanSave() throws {
    let (dir, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: dir) }

    _ = try BrowserWorkspaceStore(file: file)

    #expect(FileManager.default.fileExists(atPath: file.sessionActiveMarkerURL.path))
  }

  @Test func storeThatCannotSaveLeavesTheMarkerAlone() throws {
    let (dir, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    try Data("not json".utf8).write(to: file.url)

    let store = try BrowserWorkspaceStore(file: file)

    #expect(store.storageNotice != nil)
    #expect(!FileManager.default.fileExists(atPath: file.sessionActiveMarkerURL.path))
  }

  private func makeWorkspace(tabs: Int) throws -> BrowserWorkspace {
    var session = BrowserSession.fresh()
    for index in 0..<tabs { _ = session.open(URL(string: "https://example.com/\(index)")!) }
    return try BrowserWorkspace(session: session)
  }

  /// A rich session was backed up, then emptied, and the app never reached a clean quit.
  private func makeCrashedFile() throws -> (URL, WorkspaceFile) {
    let (dir, file) = try makeFile()
    try file.save(makeWorkspace(tabs: 3))
    let empty = try makeWorkspace(tabs: 0)
    try file.save(empty)
    try file.save(empty)
    _ = file.markSessionActive()
    return (dir, file)
  }

  @Test func crashedLaunchOffersTheBackupToEveryWindowUntilDismissed() throws {
    let (dir, file) = try makeCrashedFile()
    defer { try? FileManager.default.removeItem(at: dir) }

    let store = try BrowserWorkspaceStore(file: file)

    #expect(store.previousExitWasUnclean)
    let backup = try #require(store.recoverableSessionBackup)
    #expect(backup.tabCount == 3)
    #expect(store.latestRecoverableBackup()?.tabCount == 3)
    #expect(store.stores.values.allSatisfy { $0.sessionRecoveryBackup == backup })
    #expect(try store.loadSessionBackup(backup).totalTabCount == 3)

    var requested: WorkspaceFile.SessionBackup?
    store.onRestoreSessionBackup = { requested = $0 }
    let window = try #require(store.stores.values.first)
    window.onRestoreSessionBackup?(backup)
    #expect(requested == backup)

    window.onDismissSessionRecovery?()
    #expect(store.recoverableSessionBackup == nil)
    #expect(store.stores.values.allSatisfy { $0.sessionRecoveryBackup == nil })
  }

  @Test func restoringReopensOnlyWindowsWithTabsAndEndsTheOffer() throws {
    let (dir, file) = try makeCrashedFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try BrowserWorkspaceStore(file: file)
    let backup = try #require(store.previousSessionBackup)

    var opened: [WorkspaceWindow] = []
    try store.restoreSession(from: backup) { opened.append($0) }

    #expect(opened.count == 1)
    #expect(opened.allSatisfy { $0.session.spaces.contains { !$0.tabs.isEmpty } })
    #expect(store.recoverableSessionBackup == nil)
    #expect(store.stores.values.allSatisfy { $0.sessionRecoveryBackup == nil })
  }

  @Test func restoringAfterAPartialCrashReopensOnlyWhatWasLost() throws {
    let (dir, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    var backup = try makeWorkspace(tabs: 2)
    let survivorID = try #require(backup.windows.first?.id)
    let lostID = try backup.newWindowWithTab(from: survivorID)
    file.saveRollingBackupNow(backup)
    var live = backup
    try live.removeWindow(lostID)
    try file.save(live)
    _ = file.markSessionActive()

    let store = try BrowserWorkspaceStore(file: file)
    let offer = try #require(store.recoverableSessionBackup)
    var opened: [WorkspaceWindow] = []
    try store.restoreSession(from: offer) {
      opened.append($0)
      _ = try store.restoreWindow($0)
    }

    #expect(opened.map(\.id) == [lostID])
    #expect(store.workspace.totalTabCount == 3)
    #expect(store.recoverableSessionBackup == nil)

    var reopened = 0
    try store.restoreSession(from: offer) { _ in reopened += 1 }
    #expect(reopened == 0)
  }

  @Test func failedRestoreKeepsTheRecoveryOffer() throws {
    struct OpenFailed: Error {}
    let (dir, file) = try makeCrashedFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try BrowserWorkspaceStore(file: file)
    let backup = try #require(store.previousSessionBackup)

    #expect(throws: OpenFailed.self) {
      try store.restoreSession(from: backup) { _ in throw OpenFailed() }
    }
    #expect(store.recoverableSessionBackup == backup)
  }

  @Test func cleanShutdownMeansTheNextLaunchOffersNoRecovery() throws {
    let (dir, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    try file.save(makeWorkspace(tabs: 2))

    let first = try BrowserWorkspaceStore(file: file)
    first.capturePreCloseBackup()
    first.markCleanShutdown()
    #expect(!FileManager.default.fileExists(atPath: file.sessionActiveMarkerURL.path))

    let second = try BrowserWorkspaceStore(file: file)
    #expect(!second.previousExitWasUnclean)
    #expect(second.recoverableSessionBackup == nil)
  }

  @Test func lastClosedWindowRoundTripsThroughTheWorkspaceStore() throws {
    let (dir, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    try file.save(makeWorkspace(tabs: 2))
    let store = try BrowserWorkspaceStore(file: file)
    let window = try #require(store.workspace.windows.first)

    store.saveLastClosedWindow(window)
    #expect(store.loadLastClosedWindow()?.id == window.id)

    store.saveLastClosedWindow(nil)
    #expect(store.loadLastClosedWindow() == nil)
  }

  @Test func storeWithoutAFileHasNothingToRecover() throws {
    let store = try BrowserWorkspaceStore()

    #expect(store.latestRecoverableBackup() == nil)
    #expect(store.loadLastClosedWindow() == nil)
    #expect(throws: (any Error).self) {
      try store.loadSessionBackup(
        WorkspaceFile.SessionBackup(
          id: "none", url: URL(filePath: "/tmp/none.json"), timestamp: .now, windowCount: 1,
          tabCount: 1))
    }
  }
}

extension BrowserWorkspace {
  /// Adds a window holding one ordinary tab, sharing this workspace's catalog.
  fileprivate mutating func newWindowWithTab(from sourceID: UUID) throws -> UUID {
    let id = try addWindow(from: sourceID)
    guard var session = window(id)?.session else { throw WorkspaceError.unknownWindow }
    _ = session.open(URL(string: "https://example.com/lost")!)
    try updateWindow(id, session: session)
    return id
  }
}
