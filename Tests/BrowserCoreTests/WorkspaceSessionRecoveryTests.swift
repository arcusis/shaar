// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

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
}
