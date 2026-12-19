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
}
