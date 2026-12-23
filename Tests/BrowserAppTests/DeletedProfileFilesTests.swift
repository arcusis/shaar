// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ArcusisBrowser
@testable import BrowserCore

/// Every file beside the workspace, searched for a deleted profile.
@Suite @MainActor
final class DeletedProfileFilesTests {
  private static let closedPage = "closed.example"
  private static let openPage = "open.example"
  private static let otherPage = "other.example"

  private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private let file: WorkspaceFile
  private let archive: ClosedTabArchive
  private let manager: BrowserWorkspaceStore
  private let deleted: UUID
  private let other: UUID

  init() throws {
    file = WorkspaceFile(
      url: folder.appending(path: "workspace.json"),
      legacySessionURL: folder.appending(path: "session.json"))
    archive = ClosedTabArchive(url: folder.appending(path: "closed-tabs.sqlite"))
    manager = try BrowserWorkspaceStore(file: file, closedTabArchive: archive)
    let session = try #require(manager.stores.values.first).session
    let first = session.selectedSpace.profileID
    deleted = first
    other = try #require(session.profiles.first { $0.id != first }).id
  }

  deinit {
    let backups = folder.appending(path: "workspace-backups")
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: backups.path)
    try? FileManager.default.removeItem(at: folder)
  }

  private func open(_ host: String, in store: BrowserStore) throws -> UUID {
    store.perform(.open(URL(string: "https://\(host)/\(UUID())")!))
    return try #require(store.session.selectedSpace.selectedTabID)
  }

  /// Pages of both profiles in the open window, in a closed one and in every older copy.
  private func browse() async throws {
    let first = try #require(manager.stores.values.first)
    let closedWindow = try manager.newWindow()
    for store in [first, try #require(manager.stores[closedWindow])] {
      store.nativeTabClosed(try open(Self.closedPage, in: store))
      _ = try open(Self.openPage, in: store)
      store.cycleSpace(by: 1)
      #expect(store.session.selectedSpace.profileID == other)
      _ = try open(Self.otherPage, in: store)
    }
    manager.recordClosedWindow(try #require(manager.workspace.window(closedWindow)))
    try manager.removeWindow(closedWindow)
    let legacy = SessionFile(url: file.legacySessionURL)
    try legacy.save(first.session)
    try legacy.save(first.session)
    #expect(manager.persistSnapshot())
    #expect(manager.persistSnapshot())
    _ = try await archive.tabs()  // The archive writes in the background.
  }

  private func delete(movingSpaces: Bool) async throws {
    let settings = BrowserSettingsState(
      workspace: manager, preferences: BrowserPreferencesStore(),
      profileBackend: ProfileSettingsStub())
    try await settings.deleteProfile(deleted, movingSpacesTo: movingSpaces ? other : nil)
  }

  /// The names of all files that hold the text, hidden ones too.
  private func files(with text: String) throws -> Set<String> {
    let names = try #require(FileManager.default.enumerator(atPath: folder.path))
    return Set(
      try names.compactMap { $0 as? String }.filter { name in
        let url = folder.appending(path: name)
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
          return false
        }
        return try Data(contentsOf: url).range(of: Data(text.utf8)) != nil
      })
  }

  @Test(arguments: [false, true])
  func noFileHoldsADeletedProfile(movingSpaces: Bool) async throws {
    try await browse()
    let before = try files(with: Self.closedPage)
    #expect(
      before.isSuperset(of: [
        "workspace.json", "workspace.json.backup", "last-closed-window.json", "session.json",
        "session.json.backup", "closed-tabs.sqlite",
      ]))
    #expect(before.contains { $0.hasPrefix("workspace-backups/") })

    try await delete(movingSpaces: movingSpaces)

    #expect(try files(with: Self.closedPage) == [])
    #expect(try files(with: deleted.uuidString) == [])
    let moved: Set<String> = movingSpaces ? ["workspace.json", "workspace.json.backup"] : []
    #expect(try files(with: Self.openPage) == moved)
    #expect(manager.stores.values.allSatisfy { !$0.reopenLastClosedTab() })
    #expect(!FileManager.default.fileExists(atPath: file.legacySessionURL.path))
  }

  @Test func theOtherProfileKeepsItsOlderCopies() async throws {
    try await browse()
    let count = file.listBackups().count
    try await delete(movingSpaces: false)

    let backups = file.listBackups()
    #expect(!backups.isEmpty && backups.count == count)
    for backup in backups {
      let saved = try file.loadBackup(at: backup.url)
      #expect(saved.totalTabCount == backup.tabCount)
      #expect(saved.catalog.profiles.map(\.id) == [other])
    }
    let window = try #require(manager.lastClosedWindow)
    #expect(window.tabsOfItsOwn.map(\.tab.url.host) == [Self.otherPage])
    let again = try manager.restoreWindow(window)
    #expect(manager.workspace.window(again)?.tabsOfItsOwn.count == 1)
  }

  @Test func aSaveInProgressDoesNotBringTheProfileBack() async throws {
    try await browse()
    let store = try #require(manager.stores.values.first)
    async let deletion: Void = delete(movingSpaces: false)
    for _ in 0..<20 {
      store.cycleSpace(by: 1)
      await Task.yield()
    }
    try await deletion
    try manager.flushSaves()
    #expect(try files(with: Self.closedPage) == [])
    #expect(try files(with: deleted.uuidString) == [])
  }

  @Test func aSaveThatFailedBeforeLeavesNoOldCopy() async throws {
    try await browse()
    let old = try Data(contentsOf: file.url)
    try manager.deleteProfile(deleted, movingSpacesTo: nil)
    try manager.flushSaves()
    try old.write(to: file.url)
    try await manager.forgetDeletedProfile(deleted)
    #expect(try files(with: Self.closedPage) == [])
    #expect(try files(with: deleted.uuidString) == [])
  }

  @Test func oneFileThatStaysDoesNotStopTheDeletion() async throws {
    try await browse()
    let backups = file.backupsDirectoryURL
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: backups.path)

    await #expect(throws: SavedCopiesError.self) { try await delete(movingSpaces: false) }

    #expect(!manager.workspace.catalog.profiles.contains { $0.id == deleted })
    let left = try files(with: Self.closedPage)
    #expect(!left.isEmpty && left.allSatisfy { $0.hasPrefix("workspace-backups/") })
  }

  @Test func theOfferedBackupIsTheChangedOne() async throws {
    try await browse()
    let empty = try BrowserWorkspace(session: .fresh())
    try file.save(empty)
    let launched = try BrowserWorkspaceStore(file: file)
    let offered = try #require(launched.recoverableSessionBackup)
    let profile = try #require(try launched.loadSessionBackup(offered).catalog.profiles.first?.id)
    try launched.deleteProfile(empty.catalog.profiles[0].id, movingSpacesTo: nil)
    try await launched.forgetDeletedProfile(profile)
    if let backup = launched.previousSessionBackup {
      let saved = try launched.loadSessionBackup(backup)
      #expect(!saved.catalog.profiles.contains { $0.id == profile })
    }
    #expect(launched.recoverableSessionBackup != offered)
  }

  @Test func clearHistoryReachesTheOlderCopies() async throws {
    try await browse()
    let count = file.listBackups().count
    try await manager.clearClosedTabs(ofProfile: deleted)

    let oldSession: Set<String> = ["session.json", "session.json.backup"]
    #expect(try files(with: Self.closedPage).subtracting(oldSession) == [])
    let open = try files(with: Self.openPage)
    #expect(open.isSuperset(of: ["workspace.json", "workspace.json.backup"]))
    #expect(open.count { $0.hasPrefix("workspace-backups/") } == count)
  }

  @Test func clearHistorySaysWhenAnOlderCopyStays() async throws {
    try await browse()
    let backups = file.backupsDirectoryURL
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: backups.path)
    await #expect(throws: SavedCopiesError.self) {
      try await manager.clearClosedTabs(ofProfile: deleted)
    }
    #expect(manager.stores.values.allSatisfy { $0.session.closedTabs.isEmpty })
    #expect(try files(with: Self.closedPage).contains("workspace.json.backup") == false)
  }

  @Test func aBackupThatCannotBeChangedIsDeleted() async throws {
    try await browse()
    let unreadable = file.backupsDirectoryURL.appending(path: "workspace-1000-1w-3t.json")
    try Data("damaged".utf8).write(to: unreadable)
    try file.changeBackups { _ in }
    #expect(!FileManager.default.fileExists(atPath: unreadable.path))
    #expect(!file.listBackups().isEmpty)
    try file.changeBackups { _ in throw WorkspaceError.invalidState }
    #expect(file.listBackups().isEmpty)
  }

  @Test func theOldSessionStaysWhileTheWorkspaceCannotBeRead() async throws {
    try await browse()
    try Data("damaged".utf8).write(to: file.url)
    #expect(throws: (any Error).self) { try file.removeLegacySession() }
    #expect(FileManager.default.fileExists(atPath: file.legacySessionURL.path))
  }
}
