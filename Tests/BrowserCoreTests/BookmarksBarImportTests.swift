// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CSQLite
import Foundation
import Testing

@testable import BrowserCore

/// All bookmarks are invented.
struct BookmarksBarImportTests {
  @Test func chromeSaysWhatIsInItsBarAlsoForTheAccount() throws {
    let profile = try temporaryProfile()
    defer { try? FileManager.default.removeItem(at: profile) }
    try write(bar: "Mail", other: "News", to: profile.appending(path: "Bookmarks"))
    try write(bar: "Plan", other: "Songs", to: profile.appending(path: "AccountBookmarks"))

    let items = try BrowserImport.readProfile(at: profile, source: .chrome).bookmarks

    #expect(items.map(\.title) == ["Mail", "News", "Plan", "Songs"])
    #expect(items.map(\.isInBar) == [true, false, true, false])
    #expect(items.allSatisfy { $0.source == .chrome && $0.folderComponents == ["Folder"] })
  }

  @Test func bookmarksOfTheAccountAloneAreEnough() throws {
    let profile = try temporaryProfile()
    defer { try? FileManager.default.removeItem(at: profile) }
    try write(bar: "Plan", other: "Songs", to: profile.appending(path: "AccountBookmarks"))

    #expect(try BrowserImport.readProfile(at: profile, source: .edge).bookmarks.count == 2)
  }

  @Test(arguments: ["damaged", "[]", #"{"version":2}"#])
  func anAccountFileThatCannotBeReadTakesNothingElseWithIt(_ content: String) throws {
    let profile = try temporaryProfile()
    defer { try? FileManager.default.removeItem(at: profile) }
    let account = profile.appending(path: "AccountBookmarks")
    try Data(content.utf8).write(to: account)

    #expect(throws: (any Error).self) {
      try BrowserImport.readProfile(at: profile, source: .chrome)
    }
    try write(bar: "Mail", other: "News", to: profile.appending(path: "Bookmarks"))
    let batch = try BrowserImport.readProfile(at: profile, source: .chrome)
    #expect(batch.bookmarks.map(\.title) == ["Mail", "News"])
    #expect(batch.warnings == [.accountBookmarksUnavailable])

    try Data("damaged".utf8).write(to: profile.appending(path: "History"))
    #expect(
      try BrowserImport.readProfile(at: profile, source: .chrome).warnings
        == [.accountBookmarksUnavailable, .historyUnavailable])

    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: account.path)
    #expect {
      try BrowserImport.readProfile(at: profile, source: .chrome)
    } throws: { error in
      if case BrowserImport.ImportError.accessDenied = error { return true }
      return false
    }
  }

  @Test func theOrdinaryFileKeepsItsError() throws {
    let profile = try temporaryProfile()
    defer { try? FileManager.default.removeItem(at: profile) }
    try Data("damaged".utf8).write(to: profile.appending(path: "Bookmarks"))
    try write(bar: "Plan", other: "Songs", to: profile.appending(path: "AccountBookmarks"))

    #expect(throws: (any Error).self) {
      try BrowserImport.readProfile(at: profile, source: .chrome)
    }
  }

  @Test func theSameBookmarkInTheSamePlaceArrivesOnce() throws {
    let profile = try temporaryProfile()
    defer { try? FileManager.default.removeItem(at: profile) }
    try write(bar: "Mail", other: "News", to: profile.appending(path: "Bookmarks"))
    try write(bar: "Mail", other: "Mail", to: profile.appending(path: "AccountBookmarks"))

    let batch = try BrowserImport.readProfile(at: profile, source: .chrome)

    #expect(batch.bookmarks.map(\.title) == ["Mail", "News", "Mail"])
    #expect(batch.bookmarks.map(\.isInBar) == [true, false, false])
    #expect(batch.warnings.isEmpty)
  }

  @Test func firefoxSaysWhatIsInItsToolbar() throws {
    let profile = try temporaryProfile()
    defer { try? FileManager.default.removeItem(at: profile) }
    var database: OpaquePointer?
    #expect(sqlite3_open(profile.appending(path: "places.sqlite").path, &database) == SQLITE_OK)
    defer { sqlite3_close(database) }
    let statements = """
      CREATE TABLE moz_places(id INTEGER, url TEXT, title TEXT);
      CREATE TABLE moz_historyvisits(place_id INTEGER, visit_date INTEGER, visit_type INTEGER);
      CREATE TABLE moz_bookmarks(id INTEGER, type INTEGER, fk INTEGER, parent INTEGER,
                                 position INTEGER, title TEXT, guid TEXT);
      INSERT INTO moz_places VALUES(1, 'https://page.example/', 'Page');
      INSERT INTO moz_bookmarks VALUES
        (1, 2, NULL, 0, 0, '', 'root________'), (2, 2, NULL, 1, 0, 'toolbar', 'toolbar_____'),
        (3, 2, NULL, 1, 1, 'menu', 'menu________'), (4, 2, NULL, 2, 0, 'Trip', 'a'),
        (5, 1, 1, 2, 1, 'In the toolbar', 'b'), (6, 1, 1, 4, 0, 'In its folder', 'c'),
        (7, 1, 1, 3, 0, 'In the menu', 'd');
      """
    #expect(sqlite3_exec(database, statements, nil, nil, nil) == SQLITE_OK)

    let items = try BrowserImport.readProfile(at: profile, source: .firefox).bookmarks

    let inBar = Dictionary(uniqueKeysWithValues: items.map { ($0.title, $0.isInBar) })
    #expect(inBar == ["In the toolbar": true, "In its folder": true, "In the menu": false])
    #expect(items.first { $0.title == "In its folder" }?.folderComponents == ["Trip"])
  }

  @Test func theBarIsUsedOnlyWhenItIsGiven() {
    let (bar, other) = (UUID(), UUID())
    let items = [
      BrowserImportItem(title: "Mail", address: "https://mail.example/", isInBar: true),
      BrowserImportItem(title: "News", address: "https://news.example/"),
    ]
    func parents(_ operations: [[String: Any]]) -> [String?] {
      operations.map { $0["parent"] as? String }
    }
    let (barName, otherName) = (bar.uuidString.lowercased(), other.uuidString.lowercased())

    #expect(
      parents(BrowserImport.operations(for: items, otherFolderID: other, barID: bar))
        == [barName, otherName])
    #expect(
      parents(BrowserImport.operations(for: items, otherFolderID: other)) == [otherName, otherName])
  }

  private func write(bar: String, other: String, to file: URL) throws {
    func root(_ title: String) -> String {
      let page = #"{"type":"url","name":"\#(title)","url":"https://page.example/\#(title)"}"#
      return #"{"children":[{"type":"folder","name":"Folder","children":[\#(page)]}]}"#
    }
    let json = #"{"roots":{"bookmark_bar":\#(root(bar)),"other":\#(root(other))}}"#
    try Data(json.utf8).write(to: file)
  }

  private func temporaryProfile() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(
      path: "bar-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }
}
