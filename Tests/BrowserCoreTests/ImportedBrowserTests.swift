// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CSQLite
import Foundation
import Testing

@testable import BrowserCore

/// All profiles, pages and visits are invented.
struct ImportedBrowserTests {
  @Test func everyProfileArrivesWithItsSpaceAndItsLibrary() async throws {
    let folder = try ProfileFixture()
    try folder.makeFolders("Default", "Profile 1", "Profile 2", "Profile 3")
    try folder.write(
      Data(
        """
        {"profile":{"info_cache":{"Default":{"name":"Home"},"Profile 1":{},
          "Profile 2":{"name":"Never used"},"Profile 3":{"name":"Damaged"}}}}
        """.utf8), to: "Local State")
    try folder.write(bookmarks(count: 2), to: "Default/Bookmarks")
    try folder.write(session(pinned: 1, open: 3), to: "Default/Sessions/Session_1")
    try folder.write(bookmarks(count: 1), to: "Profile 1/Bookmarks")
    try folder.write(Data("damaged".utf8), to: "Profile 3/Bookmarks")
    try folder.write(session(pinned: 2, open: 0), to: "Profile 3/Sessions/Session_1")

    let browser = try await ImportedBrowser.readOffMain(folder.url, source: .chrome)

    let profiles = browser.sidebar.profiles
    #expect(profiles.map(\.id) == ["Default", "Profile 1", "Profile 3"])
    #expect(profiles.map(\.name) == ["Home", nil, "Damaged"])
    #expect(profiles.map { $0.spaces.map(\.name) } == [["Home"], ["Chrome"], ["Damaged"]])
    #expect(profiles.allSatisfy { $0.spaces[0].source == .chrome })
    #expect(profiles.map { $0.spaces.map(\.id) } == [["Default"], ["Profile 1"], ["Profile 3"]])
    #expect(profiles.map { $0.spaces[0].pinnedTabs.count } == [1, 0, 2])
    #expect(profiles.map { $0.spaces[0].openTabs.count } == [3, 0, 0])
    #expect(profiles.allSatisfy { $0.favorites.isEmpty })
    #expect(browser.libraries.mapValues(\.bookmarks.count) == ["Default": 2, "Profile 1": 1])
    #expect(browser.profilesWithoutTabs == ["Profile 1"])
    #expect(browser.sidebar.notes.leftOut == 0)
    #expect(browser.sidebar.openTabNotes.refusedAddresses == 1)
  }

  @Test func aBrowserThatWasNeverUsedIsRefused() throws {
    let folder = try ProfileFixture()
    try folder.makeFolders("Default")
    #expect(throws: BrowserImport.ImportError.self) {
      try ImportedBrowser.read(folder.url, source: .edge)
    }
  }

  @Test func aRefusalOfMacOSIsNotTakenForAnEmptyProfile() throws {
    let folder = try ProfileFixture()
    try folder.write(bookmarks(count: 1), to: "Default/Bookmarks")
    try FileManager.default.setAttributes(
      [.posixPermissions: 0],
      ofItemAtPath: folder.url.appending(path: "Default/Bookmarks").path)

    #expect {
      try ImportedBrowser.read(folder.url, source: .chrome)
    } throws: { error in
      if case BrowserImport.ImportError.accessDenied = error { return true }
      return false
    }
  }

  @Test func aLongLifeInAnotherBrowserIsReadInASensibleTime() throws {
    let folder = try ProfileFixture()
    try folder.write(bookmarks(count: 20_000), to: "Default/Bookmarks")
    try folder.write(session(pinned: 50, open: 450), to: "Default/Sessions/Session_1")
    try makeHistory(visits: 100_000, at: folder.url.appending(path: "Default/History"))

    let start = ContinuousClock.now
    let browser = try ImportedBrowser.read(folder.url, source: .chrome)
    let duration = start.duration(to: .now)
    print("aLongLifeInAnotherBrowserIsReadInASensibleTime: \(duration)")

    let library = try #require(browser.libraries["Default"])
    #expect(library.bookmarks.count == 20_000)
    #expect(library.history.reduce(0) { $0 + $1.visitTimes.count } == 100_000)
    #expect(browser.sidebar.profiles[0].spaces[0].openTabs.count == 450)
    #expect(duration < .seconds(20))
  }

  private func bookmarks(count: Int) -> Data {
    let nodes = (0..<count).map {
      #"{"type":"url","name":"Page \#($0)","url":"https://page.example/\#($0)"}"#
    }
    return Data(#"{"roots":{"bookmark_bar":{"children":[\#(nodes.joined(separator: ","))]}}}"#.utf8)
  }

  /// One more tab shows a page of the browser itself, which does not come along.
  private func session(pinned: Int32, open: Int32) -> Data {
    var file = ChromiumSessionFile()
    file.window(1)
    for index in 0..<(pinned + open) {
      file.tab(
        index, in: 1, at: index, address: "https://tab.example/\(index)", isPinned: index < pinned)
    }
    if open > 0 { file.tab(9_999, in: 1, at: 9_999, address: "chrome://settings/") }
    return file.data
  }

  private func makeHistory(visits: Int, at url: URL) throws {
    var database: OpaquePointer?
    #expect(sqlite3_open(url.path, &database) == SQLITE_OK)
    defer { sqlite3_close(database) }
    let statements = """
      CREATE TABLE urls(id INTEGER PRIMARY KEY, url TEXT, title TEXT);
      CREATE TABLE visits(id INTEGER PRIMARY KEY, url INTEGER, visit_time INTEGER);
      BEGIN;
      WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < \(visits / 4))
        INSERT INTO urls SELECT i, 'https://visited.example/' || i, 'Page ' || i FROM n;
      WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < \(visits))
        INSERT INTO visits SELECT i, i % \(visits / 4) + 1, 13400000000000000 + i * 1000000 FROM n;
      COMMIT;
      """
    #expect(sqlite3_exec(database, statements, nil, nil, nil) == SQLITE_OK)
  }
}
