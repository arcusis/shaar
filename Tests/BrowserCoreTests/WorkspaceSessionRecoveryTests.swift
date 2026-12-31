// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

@Suite("Workspace Session Recovery")
struct WorkspaceSessionRecoveryTests {
  private func makeTempWorkspaceFile() throws -> (URL, WorkspaceFile) {
    let dir = FileManager.default.temporaryDirectory
      .appending(path: "shaar-session-recovery-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = WorkspaceFile(
      url: dir.appending(path: "workspace.json"),
      legacySessionURL: dir.appending(path: "session.json"))
    return (dir, file)
  }

  private func makeWorkspace(tabURLs: [String]) throws -> BrowserWorkspace {
    var session = BrowserSession.fresh()
    for url in tabURLs {
      _ = session.open(URL(string: url)!)
    }
    return try BrowserWorkspace(session: session)
  }

  private func writeBackupFile(
    to file: WorkspaceFile, workspace: BrowserWorkspace? = nil, timestamp: Date,
    tabCount: Int, windowCount: Int = 1
  ) throws -> String {
    try FileManager.default.createDirectory(
      at: file.backupsDirectoryURL, withIntermediateDirectories: true)
    let epochMs = Int64((timestamp.timeIntervalSince1970 * 1000.0).rounded())
    let name = "workspace-\(epochMs)-\(windowCount)w-\(tabCount)t.json"
    let data =
      try workspace.map { try JSONEncoder().encode($0) } ?? Data("not valid json".utf8)
    try data.write(to: file.backupsDirectoryURL.appending(path: name))
    return name
  }

  private func openTabs(_ urls: [String], in workspace: inout BrowserWorkspace, windowID: UUID)
    throws
  {
    var session = try #require(workspace.window(windowID)?.session)
    for url in urls {
      _ = session.open(URL(string: url)!)
    }
    try workspace.updateWindow(windowID, session: session)
  }

  @Test func rollingBackupSurvivesEmptyOverwriteAndOffersRecovery() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }

    let rich = try makeWorkspace(tabURLs: [
      "https://example.com/1",
      "https://example.com/2",
      "https://example.com/3",
    ])
    try file.save(rich)
    #expect(file.listBackups().count == 1)
    #expect(file.listBackups().first?.tabCount == 3)

    // Simulate an empty/shrunken session overwriting workspace.json twice
    // (which wipes workspace.json.backup in the single-slot backup).
    let empty = try makeWorkspace(tabURLs: [])
    try file.save(empty)
    try file.save(empty)

    // Shrink-guard: empty saves must not erase the rich rolling backup.
    let best = file.bestRecoverableBackup(comparedTo: empty)
    #expect(best != nil)
    #expect(best?.tabCount == 3)

    let restored = try file.loadBackup(at: best!.url)
    #expect(restored.totalTabCount == 3)
  }

  @Test func uncleanShutdownMarkerDetectsCrashAndClearsOnCleanQuit() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }

    // First launch: clean.
    #expect(file.markSessionActive() == false)
    // Second launch without markCleanShutdown(): unclean crash detected.
    #expect(file.markSessionActive() == true)
    // Clean shutdown clears the marker.
    file.markCleanShutdown()
    // Next launch: clean again.
    #expect(file.markSessionActive() == false)
  }

  @Test func lastClosedWindowPersistsAcrossRestartsAndClears() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }

    let workspace = try makeWorkspace(tabURLs: [
      "https://example.com/work",
      "https://example.com/docs",
    ])
    let window = try #require(workspace.windows.first)

    file.saveLastClosedWindow(window)
    let loaded = try #require(file.loadLastClosedWindow())
    #expect(loaded.id == window.id)
    #expect(loaded.session.spaces.first?.tabs.count == 2)

    file.saveLastClosedWindow(nil)
    #expect(file.loadLastClosedWindow() == nil)
  }

  @Test func backupRingKeepsOnlyTheNewestBackups() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    let workspace = try makeWorkspace(tabURLs: ["https://example.com/1"])
    let start = Date()

    let extra = 5
    let times = (0..<(WorkspaceFile.maxRollingBackups + extra)).map {
      start.addingTimeInterval(Double($0))
    }
    for time in times { file.saveRollingBackupNow(workspace, now: time) }

    let backups = file.listBackups()
    #expect(backups.count == WorkspaceFile.maxRollingBackups)
    #expect(
      backups.map(\.timestamp.timeIntervalSince1970).map { Int($0) }
        == times.suffix(WorkspaceFile.maxRollingBackups).reversed().map {
          Int($0.timeIntervalSince1970)
        })
  }

  @Test func backupRingKeepsTheRichestRecentBackupPastTheLimit() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    let rich = try makeWorkspace(tabURLs: (1...4).map { "https://example.com/\($0)" })
    let single = try makeWorkspace(tabURLs: ["https://example.com/only"])
    let start = Date()

    file.saveRollingBackupNow(rich, now: start)
    for offset in 1...(WorkspaceFile.maxRollingBackups + 2) {
      file.saveRollingBackupNow(single, now: start.addingTimeInterval(Double(offset)))
    }

    let backups = file.listBackups()
    #expect(backups.count == WorkspaceFile.maxRollingBackups)
    #expect(backups.contains { $0.tabCount == 4 })
    #expect(backups.first?.tabCount == 1)
  }

  @Test func aQueuedOrdinarySaveCannotSuppressAPreCloseCaptureWithDifferentTabs() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    try file.save(makeWorkspace(tabURLs: ["https://example.com/first"]))
    let snapshot = try makeWorkspace(tabURLs: ["https://example.com/second"])
    let first = try #require(file.listBackups().first)
    file.saveRollingBackupNow(snapshot, now: first.timestamp.addingTimeInterval(0.1))
    let latest = try #require(file.listBackups().first)
    #expect(try file.loadBackup(at: latest.url) == snapshot)
  }

  @Test func forcedBackupsOfAnUnchangedWorkspaceDuringQuitAreWrittenOnce() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    let workspace = try makeWorkspace(tabURLs: ["https://example.com/1", "https://example.com/2"])
    let start = Date()

    for step in 0..<6 { file.saveRollingBackupNow(workspace, now: start + Double(step) * 0.05) }

    #expect(file.listBackups().count == 1)
  }

  @Test func backupsTooOldToOfferAreDeleted() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    let old = try makeWorkspace(tabURLs: (1...5).map { "https://example.com/\($0)" })
    let current = try makeWorkspace(tabURLs: ["https://example.com/now"])
    let now = Date()

    file.saveRollingBackupNow(old, now: now - WorkspaceFile.recoveryWindow - 60)
    file.saveRollingBackupNow(current, now: now)

    #expect(file.listBackups().map(\.tabCount) == [1])
  }

  @Test func restoringABackupWindowSkipsTabsThatAreStillOpen() throws {
    var backup = try makeWorkspace(tabURLs: ["https://example.com/a", "https://example.com/b"])
    let survivorID = try #require(backup.windows.first?.id)
    let lostID = try backup.addWindow(from: survivorID)
    var lostSession = try #require(backup.window(lostID)).session
    _ = lostSession.open(URL(string: "https://example.com/lost")!)
    try backup.updateWindow(lostID, session: lostSession)
    let survivor = try #require(backup.window(survivorID))
    let lost = try #require(backup.window(lostID))
    var live = backup
    try live.removeWindow(lostID)

    #expect(live.unrestoredTabs(in: survivor).isEmpty)
    #expect(live.unrestoredTabs(in: lost).map(\.url.absoluteString) == ["https://example.com/lost"])

    try live.restoreWindow(survivor)
    try live.restoreWindow(lost)

    #expect(live.totalTabCount == 3)
    #expect(live.unrestoredTabs(in: lost).isEmpty)
  }

  @Test func savesWithinTheCooldownDoNotWriteOrPruneBackups() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    let workspace = try makeWorkspace(tabURLs: ["https://example.com/1"])

    try file.save(workspace)
    let first = file.listBackups()
    #expect(first.count == 1)

    for _ in 0..<5 { try file.save(workspace) }
    #expect(file.listBackups() == first)
  }

  @Test func backupFilesAreOwnerOnlyAndLeaveNoTemporaryFiles() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    let workspace = try makeWorkspace(tabURLs: ["https://example.com/1"])

    file.saveRollingBackupNow(workspace)

    let backup = try #require(file.listBackups().first)
    let permissions =
      try FileManager.default.attributesOfItem(atPath: backup.url.path)[
        .posixPermissions] as? Int
    #expect(permissions == 0o600)
    let names = try FileManager.default.contentsOfDirectory(atPath: file.backupsDirectoryURL.path)
    #expect(names == [backup.id])
  }

  @Test func recoveryBannerMessagePluralizesInEnglishAndHebrew() {
    func message(_ count: Int, _ language: BrowserLanguage) -> String {
      BrowserLocalization.plural(
        "Previous session available (%d tabs)", count: count, table: "Shell", language: language)
    }

    #expect(message(1, .english) == "Previous session available (1 tab)")
    #expect(message(7, .english) == "Previous session available (7 tabs)")
    #expect(message(1, .hebrew) == "הפעלה קודמת זמינה (לשונית אחת)")
    #expect(message(2, .hebrew) == "הפעלה קודמת זמינה (שתי לשוניות)")
    #expect(message(12, .hebrew) == "הפעלה קודמת זמינה (12 לשוניות)")
  }

  @Test func bestRecoverableBackupIgnoresClosedTabsAndCountsOnlyUnrestoredTabs() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }

    let full = try makeWorkspace(tabURLs: (1...5).map { "https://example.com/\($0)" })
    let windowID = try #require(full.windows.first?.id)
    file.saveRollingBackupNow(full)

    // Close two tabs intentionally: 3 open + 2 in closedTabs leaves 0 unrestored tabs.
    var afterClose = full
    var session = try #require(afterClose.window(windowID)?.session)
    let firstTab = try #require(session.selectedSpace.tabs.first?.id)
    let secondTab = try #require(session.selectedSpace.tabs.dropFirst().first?.id)
    session.closeTab(firstTab)
    session.closeTab(secondTab)
    try afterClose.updateWindow(windowID, session: session)

    #expect(file.bestRecoverableBackup(comparedTo: afterClose) == nil)

    // Control: removing the entire window makes all 5 ordinary tabs restorable.
    var closedWindow = full
    try closedWindow.removeWindow(windowID)
    let offer = try #require(file.bestRecoverableBackup(comparedTo: closedWindow))
    #expect(offer.tabCount == 5)
    #expect(offer.restorableTabCount == 5)
  }

  @Test func bestRecoverableBackupSkipsCorruptRicherBackupAndFallsBack() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    let now = Date()

    let valid = try makeWorkspace(tabURLs: (1...3).map { "https://example.com/v\($0)" })
    file.saveRollingBackupNow(valid, now: now.addingTimeInterval(-60))
    let corrupt = try makeWorkspace(tabURLs: (1...5).map { "https://example.com/c\($0)" })
    file.saveRollingBackupNow(corrupt, now: now)
    let newest = try #require(file.listBackups().first)
    #expect(newest.tabCount == 5)
    try Data("not valid json".utf8).write(to: newest.url)

    let empty = try makeWorkspace(tabURLs: [])
    let offer = try #require(file.bestRecoverableBackup(comparedTo: empty, now: now))
    #expect(offer.tabCount == 3)
    #expect(offer.restorableTabCount == 3)
  }

  @Test func sessionBackupRestorableTabCountDefaultsToTabCount() {
    let url = FileManager.default.temporaryDirectory.appending(path: "workspace-1-1w-5t.json")
    let now = Date()

    let defaulted = WorkspaceFile.SessionBackup(
      id: "defaulted", url: url, timestamp: now, windowCount: 1, tabCount: 5)
    #expect(defaulted.restorableTabCount == 5)

    let explicitNil = WorkspaceFile.SessionBackup(
      id: "explicit-nil", url: url, timestamp: now, windowCount: 1, tabCount: 5,
      restorableTabCount: nil)
    #expect(explicitNil.restorableTabCount == 5)

    let explicit = WorkspaceFile.SessionBackup(
      id: "explicit", url: url, timestamp: now, windowCount: 1, tabCount: 5,
      restorableTabCount: 2)
    #expect(explicit.restorableTabCount == 2)
  }

  @Test func unrestoredTabCountExcludesPinnedOpenClosedAndFavoritePagesAcrossWindows() throws {
    let base = try makeWorkspace(tabURLs: [
      "https://example.com/open",
      "https://example.com/closed",
      "https://example.com/favorite",
    ])
    let window1ID = try #require(base.windows.first?.id)
    let spaceID = try #require(base.window(window1ID)?.session.selectedSpaceID)
    let baseTabs = try #require(base.window(window1ID)?.session.spaces.first?.tabs)
    let closedID = baseTabs[1].id
    let favoriteTabID = baseTabs[2].id

    // Backup contains pinned, open, closed, favorite, and one unrestored tab in window 1,
    // plus two unrestored tabs in window 2.
    var backup = base
    var backupW1 = try #require(backup.window(window1ID)?.session)
    let pinnedTab = backupW1.open(URL(string: "https://example.com/pinned")!)
    let pinnedID = try #require(pinnedTab)
    backupW1.togglePin(pinnedID)
    _ = backupW1.open(URL(string: "https://example.com/unrestored-1")!)
    try backup.updateWindow(window1ID, session: backupW1)

    let window2ID = try backup.addWindow(from: window1ID)
    try openTabs(
      ["https://example.com/unrestored-2", "https://example.com/unrestored-3"],
      in: &backup, windowID: window2ID)

    // Current holds open in space tabs, closed in closedTabs, and favorite in favoritePages.
    var current = base
    var currentW1 = try #require(current.window(window1ID)?.session)
    currentW1.closeTab(closedID)
    let promoted = currentW1.promoteTabToFavorite(favoriteTabID, in: spaceID)
    #expect(promoted != nil)
    try current.updateWindow(window1ID, session: currentW1)

    #expect(current.unrestoredTabCount(in: backup) == 3)

    // Empty workspace does not claim the pinned tab, verifying pinned tabs are excluded directly.
    let empty = try makeWorkspace(tabURLs: [])
    #expect(empty.unrestoredTabCount(in: backup) == 6)
  }

  @Test func bestRecoverableBackupReplacesBestWithMoreUnrestoredTabsAndSkipsWeakerLowerCount()
    throws
  {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    let now = Date()

    let seed = try makeWorkspace(tabURLs: [
      "https://example.com/open-1",
      "https://example.com/open-2",
      "https://example.com/closed-1",
      "https://example.com/closed-2",
      "https://example.com/closed-3",
    ])
    let windowID = try #require(seed.windows.first?.id)
    let seedTabs = try #require(seed.window(windowID)?.session.spaces.first?.tabs)

    var current = seed
    var currentSession = try #require(current.window(windowID)?.session)
    for tab in seedTabs.dropFirst(2) {
      currentSession.closeTab(tab.id)
    }
    try current.updateWindow(windowID, session: currentSession)
    #expect(current.totalTabCount == 2)

    // 6 tabs, 1 unrestored: becomes initial best.
    var first = seed
    try openTabs(["https://example.com/u1"], in: &first, windowID: windowID)
    _ = try writeBackupFile(
      to: file, workspace: first, timestamp: now.addingTimeInterval(-60), tabCount: 6)

    // 5 tabs, 1 unrestored, older: ties on unrestored count with older timestamp so keeps first.
    var tieOlder = seed
    var tieSession = try #require(tieOlder.window(windowID)?.session)
    tieSession.closeTab(seedTabs[4].id)
    _ = tieSession.open(URL(string: "https://example.com/u2")!)
    try tieOlder.updateWindow(windowID, session: tieSession)
    _ = try writeBackupFile(
      to: file, workspace: tieOlder, timestamp: now.addingTimeInterval(-120), tabCount: 5)

    // 4 tabs, 3 unrestored: beats first despite lower tabCount.
    var better = current
    var betterSession = try #require(better.window(windowID)?.session)
    betterSession.closeTab(seedTabs[1].id)
    for url in ["https://example.com/u3", "https://example.com/u4", "https://example.com/u5"] {
      _ = betterSession.open(URL(string: url)!)
    }
    try better.updateWindow(windowID, session: betterSession)
    let betterName = try writeBackupFile(
      to: file, workspace: better, timestamp: now.addingTimeInterval(-180), tabCount: 4)

    // 3 tabs, 1 unrestored, newer than better: passes early-break check but does not replace best.
    var smaller = current
    try openTabs(["https://example.com/u6"], in: &smaller, windowID: windowID)
    _ = try writeBackupFile(
      to: file, workspace: smaller, timestamp: now.addingTimeInterval(-10), tabCount: 3)

    let offer = try #require(file.bestRecoverableBackup(comparedTo: current, now: now))
    // Newest valid backup wins over older larger backups (#4638).
    #expect(offer.tabCount == 3)
    #expect(offer.restorableTabCount == 1)
    _ = betterName
  }

  @Test func bestRecoverableBackupReplacesBestOnNewerEqualUnrestoredAndBreaksOnEqualOrOlder()
    throws
  {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    let now = Date()

    let seed = try makeWorkspace(tabURLs: [
      "https://example.com/open",
      "https://example.com/closed",
    ])
    let windowID = try #require(seed.windows.first?.id)
    let closedID = try #require(
      seed.window(windowID)?.session.spaces.first?.tabs.dropFirst().first?.id)

    var current = seed
    var currentSession = try #require(current.window(windowID)?.session)
    currentSession.closeTab(closedID)
    try current.updateWindow(windowID, session: currentSession)

    // 5 tabs, 3 unrestored, older: becomes initial best.
    var olderRicher = seed
    try openTabs(
      ["https://example.com/u1", "https://example.com/u2", "https://example.com/u3"],
      in: &olderRicher, windowID: windowID)
    _ = try writeBackupFile(
      to: file, workspace: olderRicher, timestamp: now.addingTimeInterval(-120), tabCount: 5)

    // 3 tabs, 3 unrestored, newer: matches tabCount == best.unrestored with newer timestamp,
    // so it is loaded and replaces best.
    let newerEqual = try makeWorkspace(tabURLs: [
      "https://example.com/u4",
      "https://example.com/u5",
      "https://example.com/u6",
    ])
    let newerEqualName = try writeBackupFile(
      to: file, workspace: newerEqual, timestamp: now.addingTimeInterval(-60), tabCount: 3)

    // 3 tabs, 3 unrestored, older than newerEqual: sorted after newerEqual by timestamp tie-break,
    // then hits the early-break condition (tabCount == best.unrestored && timestamp <= best).
    let olderSameCount = try makeWorkspace(tabURLs: [
      "https://example.com/u7",
      "https://example.com/u8",
      "https://example.com/u9",
    ])
    _ = try writeBackupFile(
      to: file, workspace: olderSameCount, timestamp: now.addingTimeInterval(-90), tabCount: 3)

    let offer = try #require(file.bestRecoverableBackup(comparedTo: current, now: now))
    #expect(offer.id == newerEqualName)
    #expect(offer.tabCount == 3)
    #expect(offer.restorableTabCount == 3)
  }

  @Test func bestRecoverableBackupBreaksWhenRemainingTabCountIsBelowBestUnrestored() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    let now = Date()

    let rich = try makeWorkspace(tabURLs: (1...5).map { "https://example.com/r\($0)" })
    let richName = try writeBackupFile(
      to: file, workspace: rich, timestamp: now.addingTimeInterval(-60), tabCount: 5)

    // tabCount (3) < best.unrestored (5): hits the early-break branch before loading this file.
    let smaller = try makeWorkspace(tabURLs: (1...3).map { "https://example.com/s\($0)" })
    _ = try writeBackupFile(
      to: file, workspace: smaller, timestamp: now.addingTimeInterval(-10), tabCount: 3)

    let empty = try makeWorkspace(tabURLs: [])
    let offer = try #require(file.bestRecoverableBackup(comparedTo: empty, now: now))
    // Newest recoverable backup is selected instead of an older larger backup (#4638).
    #expect(offer.id != richName)
    #expect(offer.tabCount == 3)
    #expect(offer.restorableTabCount == 3)
  }

  @Test func bestRecoverableBackupStopsAtMaxRollingBackupsCandidates() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    let now = Date()

    for offset in 1...WorkspaceFile.maxRollingBackups {
      _ = try writeBackupFile(
        to: file, timestamp: now.addingTimeInterval(-Double(offset)), tabCount: 3)
    }

    let valid = try makeWorkspace(tabURLs: [
      "https://example.com/v1",
      "https://example.com/v2",
    ])
    _ = try writeBackupFile(
      to: file, workspace: valid,
      timestamp: now.addingTimeInterval(-Double(WorkspaceFile.maxRollingBackups + 10)),
      tabCount: 2)

    #expect(file.listBackups().count == WorkspaceFile.maxRollingBackups + 1)
    let current = try makeWorkspace(tabURLs: ["https://example.com/open"])
    #expect(file.bestRecoverableBackup(comparedTo: current, now: now) == nil)
  }

  @Test func closedWindowsKeepUpToFiveNewestAndIgnoreEmptyOrPinnedOnlyWindows() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }

    let windows = try (1...6).map { index -> WorkspaceWindow in
      let ws = try makeWorkspace(tabURLs: ["https://example.com/w\(index)"])
      return try #require(ws.windows.first)
    }
    file.saveLastClosedWindows(windows)
    let loaded = file.loadLastClosedWindows()
    #expect(loaded.count == WorkspaceFile.maxClosedWindows)
    #expect(loaded.map(\.id) == Array(windows.prefix(5).map(\.id)))

    // A pinned-only window (0 ordinary tabs) must never overwrite saved windows.
    var pinnedOnlySession = BrowserSession.fresh()
    let openedPin = pinnedOnlySession.open(URL(string: "https://example.com/pin")!)
    let pinID = try #require(openedPin)
    pinnedOnlySession.togglePin(pinID)
    let pinnedOnlyWS = try BrowserWorkspace(session: pinnedOnlySession)
    let pinnedOnlyWindow = try #require(pinnedOnlyWS.windows.first)
    #expect(pinnedOnlyWindow.tabsOfItsOwn.isEmpty)
    file.saveLastClosedWindow(pinnedOnlyWindow)
    #expect(file.loadLastClosedWindows().map(\.id) == Array(windows.prefix(5).map(\.id)))
  }

  @Test func loadLastClosedWindowsReadsLegacy037SingleWindowFormat() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }

    let ws = try makeWorkspace(tabURLs: [
      "https://example.com/legacy-a",
      "https://example.com/legacy-b",
    ])
    let legacyWindow = try #require(ws.windows.first)
    let data = try JSONEncoder().encode(legacyWindow)
    try data.write(to: file.lastClosedWindowURL)

    let loaded = file.loadLastClosedWindows()
    #expect(loaded.count == 1)
    #expect(loaded.first?.id == legacyWindow.id)
    #expect(loaded.first?.tabsOfItsOwn.count == 2)
  }

  @Test func fortyNineTabsAcrossSixSpacesAndFiveProfilesRestoreInExactOrder() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }

    var session = BrowserSession.fresh()
    var profileIDs = session.profiles.map(\.id)
    while profileIDs.count < 5 {
      let created = session.createProfile(name: "Profile \(profileIDs.count + 1)")
      profileIDs.append(try #require(created))
    }
    var spaceIDs = session.spaces.map(\.id)
    while spaceIDs.count < 6 {
      let profileID = profileIDs[spaceIDs.count % profileIDs.count]
      let created = session.addSpace(name: "Space \(spaceIDs.count + 1)", sharingProfile: profileID)
      spaceIDs.append(try #require(created))
    }
    // Add favorites, pins, folders, split tabs, and 49 ordinary tabs across the 6 spaces.
    for pIndex in 0..<profileIDs.count {
      _ = session.addFavorite(
        profileID: profileIDs[pIndex],
        originalURL: URL(string: "https://fav\(pIndex).example.com")!,
        title: "Fav \(pIndex)")
    }
    var expectedURLsBySpace: [UUID: [String]] = [:]
    var tabCounter = 0
    for (sIndex, spaceID) in spaceIDs.enumerated() {
      session.selectSpace(spaceID)
      let countForSpace = sIndex == 0 ? 9 : 8  // 9 + 8*5 = 49 ordinary tabs
      var urls: [String] = []
      // Add 1 pinned tab per space
      let pinURL = "https://pin.example.com/s\(sIndex)"
      let openedPin = session.open(URL(string: pinURL)!)
      let pinID = try #require(openedPin)
      session.togglePin(pinID)
      urls.append(pinURL)
      var ordinaryIDs: [UUID] = []
      for _ in 0..<countForSpace {
        tabCounter += 1
        let url = "https://example.com/s\(sIndex)/t\(tabCounter)"
        let openedTab = session.open(URL(string: url)!)
        let id = try #require(openedTab)
        ordinaryIDs.append(id)
        urls.append(url)
      }
      // Put first two ordinary tabs in a split and add a folder on Space 1
      if sIndex == 0, ordinaryIDs.count >= 2 {
        let didSplit = session.splitTabs(ordinaryIDs[0], ordinaryIDs[1], in: spaceID)
        #expect(didSplit)
        _ = session.addFolder(name: "Folder \(sIndex)", in: spaceID)
      }
      expectedURLsBySpace[spaceID] = urls
    }
    // Select Space 4 before closing.
    let selectedSpace = spaceIDs[3]
    session.selectSpace(selectedSpace)
    #expect(tabCounter == 49)

    var workspace = try BrowserWorkspace(session: session)
    let window = try #require(workspace.windows.first)
    file.saveLastClosedWindows([window])
    try workspace.removeWindow(window.id)
    #expect(workspace.windows.isEmpty)

    let loaded = try #require(file.loadLastClosedWindow())
    let restoredID = try workspace.restoreWindow(loaded)
    let restored = try #require(workspace.window(restoredID))

    #expect(restored.session.selectedSpaceID == selectedSpace)
    #expect(restored.session.profiles.count == 5)
    #expect(restored.session.spaces.count == 6)
    #expect(restored.session.favorites.count == 5)
    #expect(restored.tabsOfItsOwn.count == 49)
    #expect(restored.session.spaces[0].splits.count == 1)
    #expect(restored.session.spaces[0].folders.count == 1)
    for space in restored.session.spaces {
      #expect(space.tabs.map(\.url.absoluteString) == expectedURLsBySpace[space.id])
    }
  }

  @Test func sharpDropProtectsPreDropBackupForSevenDaysPastTwentyFiveLaterBackupsAndCleansOnForget()
    throws
  {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    let start = Date()

    // 10 ordinary tabs before the sharp drop.
    let rich = try makeWorkspace(tabURLs: (1...10).map { "https://keep.example.com/\($0)" })
    file.saveRollingBackupNow(rich, now: start)

    // Sharp drop to 2 ordinary tabs (8 lost >= 5 and 80% >= 20%), followed by 25 later backups.
    let small = try makeWorkspace(tabURLs: [
      "https://keep.example.com/1",
      "https://keep.example.com/2",
    ])
    for step in 1...25 {
      file.saveRollingBackupNow(small, now: start.addingTimeInterval(Double(step) * 30))
    }

    // The 20-entry rolling ring has 20 backups, and the pre-drop backup is protected outside it.
    #expect(file.listProtectedBackups(now: start.addingTimeInterval(3600)).count == 1)
    let later = start.addingTimeInterval(3 * 24 * 3600)  // 3 days later (past 24h ring, within 7d)
    let drop = try #require(file.sharpDropRecoverableBackup(comparedTo: small, now: later))
    #expect(drop.tabCount == 10)
    #expect(drop.restorableTabCount == 10)

    // Dismissed banner never returns for the same drop.
    #expect(
      file.sharpDropRecoverableBackup(comparedTo: small, dismissedID: drop.id, now: later) == nil)

    // Clear browsing data / forget site cleans protected backups too.
    try file.changeBackups { workspace in
      workspace.forgetPages { tab, _ in tab.url.host == "keep.example.com" }
    }
    #expect(file.listProtectedBackups(now: later).isEmpty)
  }

  @Test func sharpDropIgnoresSmallDropsAndOneByOneTabCloses() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    let now = Date()

    // 10 ordinary tabs -> drop 4 tabs (below 5-tab threshold): NO sharp drop.
    let ten = try makeWorkspace(tabURLs: (1...10).map { "https://example.com/\($0)" })
    let wID = try #require(ten.windows.first?.id)
    file.saveRollingBackupNow(ten, now: now.addingTimeInterval(-60))
    var six = ten
    var s = try #require(six.window(wID)?.session)
    let tabs = s.spaces[0].tabs
    for tab in tabs.prefix(4) { s.closeTab(tab.id) }
    try six.updateWindow(wID, session: s)
    #expect(file.sharpDropRecoverableBackup(comparedTo: six, now: now) == nil)

    // Drop 6 tabs one by one (spaced 2s apart in closedTabTimestamps): NO sharp drop.
    var four = ten
    var s2 = try #require(four.window(wID)?.session)
    var individualTimestamps: [UUID: Date] = [:]
    for (i, tab) in tabs.prefix(6).enumerated() {
      s2.closeTab(tab.id)
      individualTimestamps[tab.id] = now.addingTimeInterval(-30 + Double(i) * 2)
    }
    try four.updateWindow(wID, session: s2)
    #expect(
      file.sharpDropRecoverableBackup(
        comparedTo: four, closedTabTimestamps: individualTimestamps, now: now) == nil)

    // Drop 6 tabs without individual closes (unexpected loss): SHARP DROP detected!
    let empty = try makeWorkspace(tabURLs: [])
    let offer = try #require(file.sharpDropRecoverableBackup(comparedTo: empty, now: now))
    #expect(offer.tabCount == 10)
    #expect(offer.restorableTabCount == 10)
  }

  @Test func intentionalBulkCloseInClosedTabArchiveDoesNotTriggerSharpDrop() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    let now = Date()

    let rich = try makeWorkspace(tabURLs: (1...10).map { "https://example.com/bulk\($0)" })
    let allTabIDs = rich.ordinaryTabIDs
    file.saveRollingBackupNow(rich, now: now.addingTimeInterval(-60))

    // Simulate an intentional bulk close (e.g. closing 1 of 2 windows, deleting a Space, or
    // Close Other Tabs): all 10 tabs share the exact same closedAt timestamp in closedTabArchive.
    let closedAt = now.addingTimeInterval(-10)
    let bulkTimestamps = Dictionary(uniqueKeysWithValues: allTabIDs.map { ($0, closedAt) })
    let empty = try makeWorkspace(tabURLs: [])

    #expect(
      file.sharpDropRecoverableBackup(
        comparedTo: empty, closedTabTimestamps: bulkTimestamps, now: now) == nil)
  }

  @Test func protectedBackupsAreCappedAtTenFiles() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    let start = Date()
    let rich = try makeWorkspace(tabURLs: (1...10).map { "https://example.com/p\($0)" })
    let small = try makeWorkspace(tabURLs: ["https://example.com/one"])

    for step in 0..<14 {
      let t = start.addingTimeInterval(Double(step) * 60)
      file.saveRollingBackupNow(rich, now: t)
      file.saveRollingBackupNow(small, now: t.addingTimeInterval(10))
    }

    let protected = file.listProtectedBackups(now: start.addingTimeInterval(3600))
    #expect(protected.count == WorkspaceFile.maxProtectedBackups)
  }

  @Test func startupSharpDropScanWithTwentyFiveHundredTabBackupsSkipsJsonDecode() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    let now = Date()

    let fiveHundred = try makeWorkspace(tabURLs: (1...500).map { "https://example.com/t\($0)" })
    let encoded = try JSONEncoder().encode(fiveHundred)
    try FileManager.default.createDirectory(
      at: file.backupsDirectoryURL, withIntermediateDirectories: true)
    for step in 1...WorkspaceFile.maxRollingBackups {
      let ts = now.addingTimeInterval(-Double(step) * 60)
      let epochMs = Int64((ts.timeIntervalSince1970 * 1000.0).rounded())
      let name = "workspace-\(epochMs)-1w-500t.json"
      try encoded.write(to: file.backupsDirectoryURL.appending(path: name))
    }

    let clock = ContinuousClock()
    let elapsed = clock.measure {
      let offer = file.sharpDropRecoverableBackup(comparedTo: fiveHundred, now: now)
      #expect(offer == nil)
    }
    print("BENCHMARK_20x500_SHARP_DROP_SCAN: \(elapsed)")
    #expect(elapsed < .milliseconds(50))
  }

  @Test func loadLastClosedWindowRecordsHandlesRawWindowArrayAndCorruptData() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }

    let ws1 = try makeWorkspace(tabURLs: ["https://example.com/arr-1"])
    let ws2 = try makeWorkspace(tabURLs: ["https://example.com/arr-2"])
    let w1 = try #require(ws1.windows.first)
    let w2 = try #require(ws2.windows.first)
    try JSONEncoder().encode([w1, w2]).write(to: file.lastClosedWindowURL)

    let records = file.loadLastClosedWindowRecords()
    #expect(records.count == 2)
    #expect(records[0].window.id == w1.id && records[0].wasLastRegularWindow)
    #expect(records[1].window.id == w2.id && !records[1].wasLastRegularWindow)

    try Data("not valid json".utf8).write(to: file.lastClosedWindowURL)
    #expect(file.loadLastClosedWindowRecords().isEmpty)
  }

  @Test func dismissedDropIDRoundTripsAndClearsAndProtectedBackupRemovesByID() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }

    #expect(file.loadDismissedDropID() == nil)
    file.saveDismissedDropID("workspace-123-1w-10t.json")
    #expect(file.loadDismissedDropID() == "workspace-123-1w-10t.json")
    file.saveDismissedDropID(nil)
    #expect(file.loadDismissedDropID() == nil)
    try Data("   \n".utf8).write(to: file.dismissedDropURL)
    #expect(file.loadDismissedDropID() == nil)

    // Protect a pre-drop backup, add an unfinished .tmp file, clean via changeBackups, then remove.
    let now = Date()
    let rich = try makeWorkspace(tabURLs: (1...8).map { "https://example.com/r\($0)" })
    let small = try makeWorkspace(tabURLs: ["https://example.com/s1"])
    file.saveRollingBackupNow(rich, now: now.addingTimeInterval(-60))
    file.saveRollingBackupNow(small, now: now)
    let protected = try #require(file.listProtectedBackups(now: now).first)
    let tmp = file.protectedBackupsDirectoryURL.appending(path: ".workspace-unfinished.tmp")
    try Data("partial".utf8).write(to: tmp)
    try file.changeBackups { _ in }
    #expect(!FileManager.default.fileExists(atPath: tmp.path))
    file.removeProtectedBackup(id: protected.id)
    #expect(file.listProtectedBackups(now: now).isEmpty)
  }

  @Test func sharpDropDetectsDropBetweenTwoConsecutiveBackupsAfterSkippedNewerBackup() throws {
    let (dir, file) = try makeTempWorkspaceFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    let now = Date()

    let rich = try makeWorkspace(tabURLs: (1...10).map { "https://example.com/pre\($0)" })
    let small = try makeWorkspace(tabURLs: [
      "https://example.com/after1", "https://example.com/after2",
    ])
    _ = try writeBackupFile(
      to: file, workspace: rich, timestamp: now.addingTimeInterval(-120), tabCount: 10)
    _ = try writeBackupFile(
      to: file, workspace: small, timestamp: now.addingTimeInterval(-30), tabCount: 2)

    // Current has the same 2 tabs as the newest backup, so the newest backup is skipped on the
    // first iteration and decoded via `pending.url` when the older 10-tab backup triggers.
    let offer = try #require(file.sharpDropRecoverableBackup(comparedTo: small, now: now))
    #expect(offer.tabCount == 10)
    #expect(offer.restorableTabCount == 10)
  }

  @Test func closedTabArchiveClosedTimestampsFiltersByDate() throws {
    let dir = FileManager.default.temporaryDirectory
      .appending(path: "shaar-archive-ts-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let archive = ClosedTabArchive(url: dir.appending(path: "closed-tabs.sqlite"))
    let oldTab = ClosedBrowserTab(
      tab: BrowserTab(url: URL(string: "https://example.com/old")!, title: "Old"),
      spaceID: UUID(), profileID: UUID(), index: 0)
    let newTab = ClosedBrowserTab(
      tab: BrowserTab(url: URL(string: "https://example.com/new")!, title: "New"),
      spaceID: UUID(), profileID: UUID(), index: 1)
    let now = Date()
    archive.record(oldTab, at: now.addingTimeInterval(-3600))
    archive.record(newTab, at: now.addingTimeInterval(-10))
    archive.flush()

    let recent = archive.closedTimestamps(since: now.addingTimeInterval(-60))
    #expect(recent.count == 1)
    #expect(recent[newTab.id] != nil)
    #expect(recent[oldTab.id] == nil)
  }
}
