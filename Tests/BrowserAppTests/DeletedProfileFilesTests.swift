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
  nonisolated static let closedPage = "closed.example"
  static let openPage = "open.example"
  static let otherPage = "other.example"

  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let file: WorkspaceFile
  let archive: ClosedTabArchive
  let manager: BrowserWorkspaceStore
  let deleted: UUID
  let other: UUID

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

  func open(_ host: String, in store: BrowserStore) throws -> UUID {
    store.perform(.open(URL(string: "https://\(host)/\(UUID())")!))
    return try #require(store.session.selectedSpace.selectedTabID)
  }

  /// Pages of both profiles in the open window, in a closed one and in every older copy.
  func browse() async throws {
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

  func delete(movingSpaces: Bool) async throws {
    let settings = BrowserSettingsState(
      workspace: manager, preferences: BrowserPreferencesStore(),
      profileBackend: ProfileSettingsStub())
    try await settings.deleteProfile(deleted, movingSpacesTo: movingSpaces ? other : nil)
  }

  /// The names of all files that hold the text, hidden ones too.
  func files(with text: String) throws -> Set<String> {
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

  func expectNoFile(
    with text: String, sourceLocation: SourceLocation = #_sourceLocation
  ) throws {
    let names = try files(with: text).sorted()
    #expect(names.isEmpty, "\(text) is still in \(names)", sourceLocation: sourceLocation)
  }

  /// When the older copies with the text were made. A changed copy keeps its time. On a busy Mac a
  /// test takes so long that a save adds a copy, so the tests do not count them.
  func olderCopies(with text: String) throws -> Set<Date> {
    let names = try files(with: text)
    return Set(
      file.listBackups().filter { names.contains("workspace-backups/\($0.id)") }.map(\.timestamp))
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
    let copies = try olderCopies(with: Self.openPage)
    #expect(!copies.isEmpty)

    try await delete(movingSpaces: movingSpaces)

    try expectNoFile(with: Self.closedPage)
    try expectNoFile(with: deleted.uuidString)
    let moved: Set<String> = movingSpaces ? ["workspace.json", "workspace.json.backup"] : []
    let left = try files(with: Self.openPage).filter { !$0.hasPrefix("workspace-backups/") }
    #expect(left == moved)
    // The pages belong to the other profile after the move, so a later copy may hold them.
    let holding = try olderCopies(with: Self.openPage)
    #expect(movingSpaces ? holding.isDisjoint(with: copies) : holding.isEmpty)
    #expect(manager.stores.values.allSatisfy { !$0.reopenLastClosedTab() })
    #expect(!FileManager.default.fileExists(atPath: file.legacySessionURL.path))
  }

  @Test func theOtherProfileKeepsItsOlderCopies() async throws {
    try await browse()
    let copies = try olderCopies(with: Self.otherPage)
    try await delete(movingSpaces: false)

    #expect(!copies.isEmpty)
    #expect(try olderCopies(with: Self.otherPage).isSuperset(of: copies))
    for backup in file.listBackups() {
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
    try expectNoFile(with: Self.closedPage)
    try expectNoFile(with: deleted.uuidString)
  }

  @Test func aSaveThatFailedBeforeLeavesNoOldCopy() async throws {
    try await browse()
    let old = try Data(contentsOf: file.url)
    try manager.deleteProfile(deleted, movingSpacesTo: nil)
    try manager.flushSaves()
    try old.write(to: file.url)
    try await manager.forgetDeletedProfile(deleted)
    try expectNoFile(with: Self.closedPage)
    try expectNoFile(with: deleted.uuidString)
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
    await launched.backupRefresh?.value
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
    let copies = try olderCopies(with: Self.openPage)
    try await manager.clearClosedTabs(ofProfile: deleted)

    try expectNoFile(with: Self.closedPage)
    #expect(!FileManager.default.fileExists(atPath: file.legacySessionURL.path))
    let open = try files(with: Self.openPage)
    #expect(open.isSuperset(of: ["workspace.json", "workspace.json.backup"]))
    #expect(!copies.isEmpty)
    #expect(try olderCopies(with: Self.openPage).isSuperset(of: copies))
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
