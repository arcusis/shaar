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
  @Test @MainActor func messageUsesTheLaunchLanguagePluralForm() {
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
      tabCount: 4, restorableTabCount: 1)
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

  @MainActor @Test func bannerDisplaysRestorableTabCountRatherThanBackupTotal() throws {
    func render(_ backup: WorkspaceFile.SessionBackup) throws -> Data {
      let banner = SessionRecoveryBanner(backup: backup, onRestore: {}, onDismiss: {})
      let host = NSHostingView(rootView: banner)
      let size = NSSize(width: 640, height: 48)
      host.frame = NSRect(origin: .zero, size: size)
      host.layoutSubtreeIfNeeded()
      let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      return try #require(bitmap.tiffRepresentation)
    }

    let partial = WorkspaceFile.SessionBackup(
      id: "backup-partial", url: URL(filePath: "/tmp/backup-partial.json"), timestamp: .now,
      windowCount: 2, tabCount: 5, restorableTabCount: 1)
    let oneTab = WorkspaceFile.SessionBackup(
      id: "backup-one", url: URL(filePath: "/tmp/backup-one.json"), timestamp: .now,
      windowCount: 2, tabCount: 1, restorableTabCount: 1)
    let fiveTabs = WorkspaceFile.SessionBackup(
      id: "backup-five", url: URL(filePath: "/tmp/backup-five.json"), timestamp: .now,
      windowCount: 2, tabCount: 5, restorableTabCount: 5)

    #expect(try render(partial) == render(oneTab))
    #expect(try render(partial) != render(fiveTabs))
  }

  @Test @MainActor func messageWithTimestampLocalizesEnglishAndHebrew() {
    let date = Date(timeIntervalSince1970: 1_798_660_000)
    let en = SessionRecoveryBanner.message(
      tabCount: 5, timestamp: date, now: date, language: .english)
    let he = SessionRecoveryBanner.message(
      tabCount: 5, timestamp: date, now: date, language: .hebrew)
    #expect(en.contains("5 tabs"))
    #expect(en.contains("from "))
    #expect(he.contains("5 לשוניות"))
    #expect(he.contains("מ־"))
  }

  @MainActor @Test func bannerRendersLightAndDarkAppearancesWithCountAndTimestamp() throws {
    let date = Date(timeIntervalSince1970: 1_798_660_000)
    let backup = WorkspaceFile.SessionBackup(
      id: "backup-ts", url: URL(filePath: "/tmp/backup-ts.json"), timestamp: date, windowCount: 1,
      tabCount: 12, restorableTabCount: 8)
    func render(appearanceName: NSAppearance.Name) throws -> Data {
      let banner = SessionRecoveryBanner(backup: backup, onRestore: {}, onDismiss: {})
      let host = NSHostingView(rootView: banner)
      host.appearance = NSAppearance(named: appearanceName)
      host.frame = NSRect(x: 0, y: 0, width: 720, height: 48)
      host.layoutSubtreeIfNeeded()
      let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    let light = try render(appearanceName: .aqua)
    let dark = try render(appearanceName: .darkAqua)
    #expect(!light.isEmpty)
    #expect(!dark.isEmpty)
    #expect(light != dark)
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

  @Test func crashedLaunchOffersTheBackupToEveryWindowUntilDismissed() async throws {
    let (dir, file) = try makeCrashedFile()
    defer { try? FileManager.default.removeItem(at: dir) }

    let store = try BrowserWorkspaceStore(file: file)
    await store.backupRefresh?.value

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

  @Test func crashedLaunchDoesNotOfferRecoveryWhenOnlyClosedTabsAreMissing() async throws {
    let (dir, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    let full = try makeWorkspace(tabs: 5)
    let windowID = try #require(full.windows.first?.id)
    file.saveRollingBackupNow(full)

    var live = full
    var session = try #require(live.window(windowID)?.session)
    let firstTab = try #require(session.selectedSpace.tabs.first?.id)
    let secondTab = try #require(session.selectedSpace.tabs.dropFirst().first?.id)
    session.closeTab(firstTab)
    session.closeTab(secondTab)
    try live.updateWindow(windowID, session: session)
    try file.save(live)
    _ = file.markSessionActive()

    let store = try BrowserWorkspaceStore(file: file)
    await store.backupRefresh?.value
    #expect(store.previousExitWasUnclean)
    #expect(store.recoverableSessionBackup == nil)
    #expect(store.previousSessionBackup == nil)
    #expect(store.stores.values.allSatisfy { $0.sessionRecoveryBackup == nil })
  }

  @Test func crashedLaunchOffersOnlyGenuinelyLostTabsWhenSomeAreRecentlyClosed() async throws {
    let (dir, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    var full = try makeWorkspace(tabs: 0)
    let survivorID = try #require(full.windows.first?.id)
    var survivorSession = try #require(full.window(survivorID)?.session)
    let maybeClosedID = survivorSession.open(URL(string: "https://example.com/closed")!)
    let closedID = try #require(maybeClosedID)
    _ = survivorSession.open(URL(string: "https://example.com/kept-1")!)
    _ = survivorSession.open(URL(string: "https://example.com/kept-2")!)
    try full.updateWindow(survivorID, session: survivorSession)
    let lostID = try full.newWindowWithTab(from: survivorID)
    file.saveRollingBackupNow(full)

    // Close one tab in the surviving window and lose the other window in the crash.
    var live = full
    try live.removeWindow(lostID)
    survivorSession.closeTab(closedID)
    try live.updateWindow(survivorID, session: survivorSession)
    try file.save(live)
    _ = file.markSessionActive()

    let store = try BrowserWorkspaceStore(file: file)
    await store.backupRefresh?.value
    let offer = try #require(store.recoverableSessionBackup)
    #expect(offer.tabCount == 4)
    #expect(offer.restorableTabCount == 1)
  }

  @Test func restoringReopensOnlyWindowsWithTabsAndEndsTheOffer() async throws {
    let (dir, file) = try makeCrashedFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try BrowserWorkspaceStore(file: file)
    await store.backupRefresh?.value
    let backup = try #require(store.previousSessionBackup)

    var opened: [WorkspaceWindow] = []
    try store.restoreSession(from: backup) { opened.append($0) }

    #expect(opened.count == 1)
    #expect(opened.allSatisfy { $0.session.spaces.contains { !$0.tabs.isEmpty } })
    #expect(store.recoverableSessionBackup == nil)
    #expect(store.stores.values.allSatisfy { $0.sessionRecoveryBackup == nil })
  }

  @Test func restoringAfterAPartialCrashReopensOnlyWhatWasLost() async throws {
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
    await store.backupRefresh?.value
    let offer = try #require(store.recoverableSessionBackup)
    #expect(offer.tabCount == 3)
    #expect(offer.restorableTabCount == 1)
    var opened: [WorkspaceWindow] = []
    try store.restoreSession(from: offer) {
      opened.append($0)
      _ = try store.restoreWindow($0)
    }

    #expect(opened.map(\.id) == [lostID])
    #expect(store.workspace.totalTabCount == 3)
    await store.backupRefresh?.value
    #expect(store.previousSessionBackup == nil)
    #expect(store.recoverableSessionBackup == nil)

    var reopened = 0
    try store.restoreSession(from: offer) { _ in reopened += 1 }
    #expect(reopened == 0)
  }

  @Test func failedRestoreKeepsTheRecoveryOffer() async throws {
    struct OpenFailed: Error {}
    let (dir, file) = try makeCrashedFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try BrowserWorkspaceStore(file: file)
    await store.backupRefresh?.value
    let backup = try #require(store.previousSessionBackup)

    #expect(throws: OpenFailed.self) {
      try store.restoreSession(from: backup) { _ in throw OpenFailed() }
    }
    #expect(store.recoverableSessionBackup == backup)
  }

  @Test func cleanShutdownMeansTheNextLaunchOffersNoRecovery() async throws {
    let (dir, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    try file.save(makeWorkspace(tabs: 2))

    let first = try BrowserWorkspaceStore(file: file)
    first.capturePreCloseBackup()
    try first.flushSaves()
    first.markCleanShutdown()
    #expect(!FileManager.default.fileExists(atPath: file.sessionActiveMarkerURL.path))

    let second = try BrowserWorkspaceStore(file: file)
    await second.backupRefresh?.value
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
    #expect(try BrowserWorkspaceStore(file: file).lastClosedWindow?.id == window.id)

    store.saveLastClosedWindow(nil)
    #expect(try BrowserWorkspaceStore(file: file).lastClosedWindow == nil)
  }

  @Test func storeWithoutAFileHasNothingToRecover() throws {
    let store = try BrowserWorkspaceStore()

    #expect(store.latestRecoverableBackup() == nil)
    #expect(store.lastClosedWindow == nil)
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
