// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CSQLite
import Darwin
import Foundation
import Testing

@testable import BrowserCore

/// A browser that runs keeps its database locked and part of its history in a file beside it.
struct BrowserImportSnapshotTests {
  private static let countPages = "SELECT count(*) AS pages FROM pages"

  @Test func aLockedDatabaseIsReadWithWhatWaitsBesideIt() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appending(path: "places.sqlite")
    let browser = try open(source)
    defer { sqlite3_close(browser) }
    try run(
      """
      PRAGMA locking_mode=EXCLUSIVE; PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;
      CREATE TABLE pages(address TEXT); INSERT INTO pages VALUES('https://one.example/');
      INSERT INTO pages VALUES('https://two.example/');
      """, in: browser)
    let files = try contents(of: folder)
    #expect(files.keys.contains("places.sqlite-wal"))

    #expect(try pages(in: source, copyingTo: folder) == 2)
    #expect(try contents(of: folder) == files)
  }

  @Test func aHalfWrittenChangeIsTakenBackInTheCopy() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appending(path: "History")
    let browser = try open(source)
    defer { sqlite3_close(browser) }
    try run(
      """
      PRAGMA locking_mode=EXCLUSIVE; PRAGMA cache_size=1;
      CREATE TABLE pages(address TEXT); INSERT INTO pages VALUES('https://one.example/');
      BEGIN;
      UPDATE pages SET address = 'https://changed.example/';
      WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 5000)
        INSERT INTO pages SELECT 'https://page.example/' || i FROM n;
      """, in: browser)
    let files = try contents(of: folder)
    #expect(files.keys.contains("History-journal"))

    #expect(try pages(in: source, copyingTo: folder) == 1)
    #expect(try contents(of: folder) == files)
  }

  @Test func filesThatChangeMeanwhileAreCopiedAgain() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appending(path: "History")
    try Data("first".utf8).write(to: source)
    var copies = 0

    let snapshot = try BrowserImportSnapshot(of: source, in: folder, maximumSize: 100) {
      copies += 1
      if copies == 1 { try? Data("second".utf8).write(to: source) }
    }

    #expect(copies == 2)
    #expect(try Data(contentsOf: snapshot.database) == Data("second".utf8))
    snapshot.remove()
    #expect(try Set(contents(of: folder).keys) == ["History"])
  }

  @Test func aFileThatLeavesMeanwhileIsNotInTheCopy() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appending(path: "History")
    let sidecar = folder.appending(path: "History-journal")
    try Data("history".utf8).write(to: source)
    try Data("journal".utf8).write(to: sidecar)

    let snapshot = try BrowserImportSnapshot(of: source, in: folder, maximumSize: 100) {
      try? FileManager.default.removeItem(at: sidecar)
    }
    defer { snapshot.remove() }

    #expect(
      try Set(contents(of: folder).keys) == ["History", snapshot.database.lastPathComponent])
  }

  @Test func filesThatNeverRestAreRefusedAndLeaveNoCopy() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appending(path: "History")
    try Data().write(to: source)
    var copies = 0

    #expect(throws: BrowserImport.ImportError.self) {
      try BrowserImportSnapshot(of: source, in: folder, maximumSize: 100) {
        copies += 1
        try? Data(count: copies).write(to: source)
      }
    }

    #expect(copies == BrowserImportSnapshot.maximumAttempts)
    #expect(try Set(contents(of: folder).keys) == ["History"])
  }

  @Test(arguments: ["", "-wal"])
  func aFileThatMayNotBeReadIsRefusedAndLeavesNoCopy(_ suffix: String) throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appending(path: "History")
    let closed = folder.appending(path: "History\(suffix)")
    try Data("history".utf8).write(to: source)
    try Data("closed".utf8).write(to: closed)
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: closed.path)

    #expect(throws: BrowserImport.ImportError.self) {
      try BrowserImportSnapshot(of: source, in: folder, maximumSize: 100)
    }

    let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    #expect(Set(left) == [source.lastPathComponent, closed.lastPathComponent])
  }

  @Test func aCopyThatCannotBeProtectedIsNotRead() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appending(path: "History")
    try run("CREATE TABLE pages(address TEXT)", inNewDatabaseAt: source)

    #expect(throws: BrowserImport.ImportError.self) {
      try BrowserImportSQLite.openSnapshot(at: source.path, enableDefensive: { _ in SQLITE_ERROR })
    }
  }

  @Test func aLockedFileGivesACopyThatCanBeDeleted() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appending(path: "History")
    try Data("history".utf8).write(to: source)
    #expect(chflags(source.path, UInt32(UF_IMMUTABLE)) == 0)
    defer { chflags(source.path, 0) }

    let snapshot = try BrowserImportSnapshot(of: source, in: folder, maximumSize: 100)
    #expect(try Data(contentsOf: snapshot.database) == Data("history".utf8))
    snapshot.remove()

    #expect(try Set(contents(of: folder).keys) == ["History"])
  }

  @Test func anAccessListOfTheOriginalDoesNotComeAlong() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appending(path: "History")
    try Data("history".utf8).write(to: source)
    let change = try Process.run(
      URL(filePath: "/bin/chmod"),
      arguments: ["+a", "everyone allow read,write,delete", source.path])
    change.waitUntilExit()
    #expect(hasAccessList(source))

    let snapshot = try BrowserImportSnapshot(of: source, in: folder, maximumSize: 100)
    defer { snapshot.remove() }

    #expect(!hasAccessList(snapshot.database))
  }

  @Test func theCopyIsForThisAccountOnly() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appending(path: "History")
    try Data("history".utf8).write(to: source)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: source.path)

    let snapshot = try BrowserImportSnapshot(of: source, in: folder, maximumSize: 100)
    defer { snapshot.remove() }

    var info = stat()
    #expect(lstat(snapshot.database.path, &info) == 0)
    #expect(info.st_mode & 0o777 == 0o600)
  }

  private func hasAccessList(_ url: URL) -> Bool {
    guard let list = acl_get_file(url.path, ACL_TYPE_EXTENDED) else { return false }
    acl_free(UnsafeMutableRawPointer(list))
    return true
  }

  private func pages(in source: URL, copyingTo folder: URL) throws -> Int64? {
    var count: Int64?
    try BrowserImportSQLite.read(
      at: source, queries: [Self.countPages], snapshotDirectory: folder
    ) { _, rows in
      if case .integer(let value) = rows.first?["pages"] { count = value }
    }
    return count
  }

  private func contents(of folder: URL) throws -> [String: Data] {
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    return try Dictionary(
      uniqueKeysWithValues: names.map { ($0, try Data(contentsOf: folder.appending(path: $0))) })
  }

  private func open(_ url: URL) throws -> OpaquePointer {
    var database: OpaquePointer?
    #expect(sqlite3_open(url.path, &database) == SQLITE_OK)
    return try #require(database)
  }

  private func run(_ statements: String, in database: OpaquePointer) throws {
    let result = sqlite3_exec(database, statements, nil, nil, nil)
    try #require(result == SQLITE_OK, "\(String(cString: sqlite3_errmsg(database)))")
  }

  private func run(_ statements: String, inNewDatabaseAt url: URL) throws {
    let database = try open(url)
    defer { sqlite3_close(database) }
    try run(statements, in: database)
  }

  private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }
}
