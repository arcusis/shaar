// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserTestSupport
import CSQLite
import Darwin
import Foundation
import Testing

@testable import BrowserCore

private func threadCPUSeconds() -> Double {
  var stamp = timespec()
  precondition(clock_gettime(CLOCK_THREAD_CPUTIME_ID, &stamp) == 0)
  return Double(stamp.tv_sec) + Double(stamp.tv_nsec) / 1_000_000_000
}

@Test func firefoxProfileImportSnapshotBenchmark() throws {
  let database = try databaseURLProfile(name: "FirefoxSnapshot", databaseName: "places.sqlite")
  defer { try? FileManager.default.removeItem(at: database.deletingLastPathComponent()) }
  try createDatabase(
    sqlFixture: "FirefoxPlaces.sql", at: database,
    extraSQL: """
      CREATE TABLE snapshot_padding(data BLOB);
      INSERT INTO snapshot_padding VALUES(zeroblob(16000000));
      """
  )

  let start = ContinuousClock.now
  var importedItems = 0
  for _ in 0..<3 {
    importedItems += try BrowserImport.readProfile(at: database, source: .firefox).items.count
  }
  print("firefoxProfileImportSnapshotBenchmark: \(start.duration(to: .now))")
  #expect(importedItems == 12)
}

@Test func chromiumFamilyProfilesImportBookmarksAndHistoryWithSourceAttribution() throws {
  for source in [BrowserImportSource.chrome, .edge, .brave, .arc] {
    let profile = try profileDirectory(name: source.rawValue)
    try copyFixture("ChromiumBookmarks", to: profile.appending(path: "Bookmarks"))
    try createDatabase(
      sqlFixture: "ChromiumHistory.sql", at: profile.appending(path: "History"))
    let originalHistory = try Data(contentsOf: profile.appending(path: "History"))

    let batch = try BrowserImport.readProfile(at: profile, source: source)
    #expect(batch.source == source)
    #expect(batch.bookmarks.count == 1 && batch.bookmarks[0].source == source)
    #expect(batch.bookmarks[0].folder == "Work")
    #expect(batch.history.count == 1 && batch.history[0].source == source)
    #expect(batch.history[0].visitTimes.count == 2)
    #expect(batch.history[0].visitTimes.last == Date(timeIntervalSince1970: 1_700_000_002))
    #expect(try Data(contentsOf: profile.appending(path: "History")) == originalHistory)

    let rows = BrowserImport.historyRows(for: batch.history)
    #expect(rows.count == 1)
    #expect(rows[0]["s"] as? String == source.rawValue)
    #expect((rows[0]["v"] as? [Double])?.count == 2)
    #expect(rows[0]["n"] as? Int == 2)
  }
}

@Test func historyImportRowsSendWholeMilliseconds() {
  // Chrome stores microseconds and Safari fractional seconds; the engine rejects fractions.
  let item = BrowserImportItem(
    kind: .history, source: .chrome, title: "Fractional", address: "https://example.com/",
    visitTimes: [
      Date(timeIntervalSince1970: 1_700_000_000.123_456),
      Date(timeIntervalSince1970: 1_700_000_001.999_9),
    ])
  let row = BrowserImport.historyRows(for: [item])[0]
  #expect(row["v"] as? [Double] == [1_700_000_000_123, 1_700_000_001_999])
  #expect(row["l"] as? Double == 1_700_000_001_999)
}

@Test func historyPartsStayWithinTheSizeOfOneRequest() throws {
  let time = Date(timeIntervalSince1970: 1_700_000_000)
  let long = String(repeating: "/\"\u{1}", count: 1_000)
  let items = (0..<900).map {
    BrowserImportItem(
      kind: .history, source: .firefox, title: long,
      address: "https://example.com/\($0)/" + String(repeating: "/a", count: 1_000),
      visitTimes: Array(repeating: time, count: 100))
  }
  let parts = BrowserImport.historyParts(for: items)
  #expect(parts.count > 1 && parts.joined().count == 900)
  for part in parts {
    let pages = part.map { ["url": $0["u"]!, "title": $0["t"]!, "visits": $0["v"]!] }
    #expect(try JSONSerialization.data(withJSONObject: ["pages": pages]).count < 4 * 1_024 * 1_024)
  }
}

@Test func theNewestHistoryComesFirstAndNoVisitIsLost() throws {
  func page(_ name: String, title: String, visits: [Int]) -> BrowserImportItem {
    BrowserImportItem(
      kind: .history, source: .chrome, title: title, address: "https://\(name).example/",
      visitTimes: visits.map { Date(timeIntervalSince1970: TimeInterval($0)) })
  }
  let start = 1_700_000_000
  // Visited 2,500 times, first of all pages and last of all pages: it needs three rows.
  let often = page("often", title: "Newest title", visits: (0..<2_500).map { start + $0 * 100 })
  let others = (0..<6_000).map { page("page\($0)", title: "Page", visits: [start + 1 + $0]) }
  let parts = BrowserImport.historyParts(for: [often] + others)

  let rows = Array(parts.joined())
  let addresses = rows.compactMap { $0["u"] as? String }
  #expect(parts.count == 2 && rows.count == 6_003)
  #expect(addresses.prefix(3).allSatisfy { $0 == "https://often.example/" })
  #expect(addresses.dropFirst(3).first == "https://page5999.example/")
  #expect(addresses.last == "https://page0.example/")
  let ofOften = rows.filter { $0["u"] as? String == "https://often.example/" }
  #expect(ofOften.allSatisfy { $0["t"] as? String == "Newest title" })
  let visits = ofOften.flatMap { $0["v"] as? [Double] ?? [] }
  #expect(Set(visits).count == 2_500 && visits.count == 2_500)
}

@Test func historyPartsLeaveNothingThatTheEngineRefuses() {
  func item(_ address: String, title: String) -> BrowserImportItem {
    BrowserImportItem(
      kind: .history, source: .safari, title: title, address: address,
      visitTimes: [Date(timeIntervalSince1970: 1_700_000_000)])
  }
  let rows = BrowserImport.historyParts(for: [
    item("https://example.com/", title: String(repeating: "\u{1F600}", count: 5_000)),
    item("https://example.com/" + String(repeating: "a", count: 16_384), title: "Too long"),
  ]).joined()
  #expect(rows.count == 1)
  #expect((rows.first?["t"] as? String)?.utf8.count == 8_192)
  #expect(BrowserImport.historyParts(for: []).isEmpty)
}

@Test func historyImportRowAllocationBenchmark() {
  let items = (0..<2_500).map { itemIndex in
    BrowserImportItem(
      kind: .history, source: .chrome, title: "History \(itemIndex)",
      address: "https://example.com/\(itemIndex)",
      visitTimes: (0..<200).reversed().map {
        Date(timeIntervalSince1970: Double(itemIndex + $0))
      })
  }
  let expected = legacyHistoryRows(items)
  let actual = BrowserImport.historyRows(for: items)
  #expect(actual.count == expected.count && actual.count == 2_500)
  for (actualRow, expectedRow) in zip(actual, expected) {
    #expect(actualRow["v"] as? [Double] == expectedRow["v"] as? [Double])
    #expect(actualRow["l"] as? Double == expectedRow["l"] as? Double)
  }

  var beforeSamples: [Double] = []
  var afterSamples: [Double] = []
  for _ in 0..<5 {
    let beforeStart = threadCPUSeconds()
    for _ in 0..<3 { _ = legacyHistoryRows(items) }
    beforeSamples.append(threadCPUSeconds() - beforeStart)
    let afterStart = threadCPUSeconds()
    for _ in 0..<3 { _ = BrowserImport.historyRows(for: items) }
    afterSamples.append(threadCPUSeconds() - afterStart)
  }
  let before = beforeSamples.sorted()[beforeSamples.count / 2]
  let after = afterSamples.sorted()[afterSamples.count / 2]
  print("historyImportRowAllocationBenchmark: before=\(before), after=\(after)")
  if BrowserTestEnvironment.assertsSpeedupRatios {
    #expect(after < before * 0.9)
  }
}

private func legacyHistoryRows(_ items: [BrowserImportItem]) -> [[String: Any]] {
  items.compactMap { item in
    guard item.kind == .history, !item.visitTimes.isEmpty,
      let latest = item.visitTimes.max()
    else { return nil }
    let visits = item.visitTimes.map { $0.timeIntervalSince1970 * 1_000 }
    return [
      "u": item.address, "t": item.title, "n": visits.count,
      "l": latest.timeIntervalSince1970 * 1_000,
      "v": visits, "s": item.source.rawValue,
    ]
  }
}

@Test func historyImportPreviewUsesHostForMissingTitles() throws {
  let profile = try profileDirectory(name: "ChromeUntitledHistory")
  try copyFixture("ChromiumBookmarks", to: profile.appending(path: "Bookmarks"))
  try createDatabase(
    sqlFixture: "ChromiumHistory.sql", at: profile.appending(path: "History"),
    extraSQL: """
      INSERT INTO urls VALUES(2, 'https://untitled.example.test/path', NULL, 1, 13344473603000000);
      INSERT INTO visits VALUES(4, 2, 13344473603000000, 0);
      INSERT INTO urls VALUES(3, 'https://spaces.example.test/path', '   ', 1, 13344473604000000);
      INSERT INTO visits VALUES(5, 3, 13344473604000000, 0);
      INSERT INTO urls VALUES(4, 'https://history.example.test/', '   ', 1, 13344473605000000);
      INSERT INTO visits VALUES(6, 4, 13344473605000000, 0);
      """)

  let batch = try BrowserImport.readProfile(at: profile, source: .chrome)
  #expect(
    batch.history.map(\.title)
      == ["History page", "untitled.example.test", "spaces.example.test"])
}

@Test func browserImportFolderPathAllocationBenchmark() {
  let path = (0..<10).map { "Folder \($0)" }
  let items = (0..<10_000).map { index in
    BrowserImportItem(
      title: "Page \(index)", address: "https://example.com/\(index)",
      folderComponents: path)
  }
  let rootFolderID = UUID()
  let expected = legacyImportOperations(items, otherFolderID: rootFolderID)
  let actual = BrowserImport.operations(for: items, otherFolderID: rootFolderID)
  #expect(actual.count == expected.count && actual.count == 10_010)
  #expect(importOperationSignatures(actual) == importOperationSignatures(expected))

  var beforeSamples: [Double] = []
  var afterSamples: [Double] = []
  for _ in 0..<5 {
    let beforeStart = threadCPUSeconds()
    for _ in 0..<3 { _ = legacyImportOperations(items, otherFolderID: rootFolderID) }
    beforeSamples.append(threadCPUSeconds() - beforeStart)
    let afterStart = threadCPUSeconds()
    for _ in 0..<3 {
      _ = BrowserImport.operations(for: items, otherFolderID: rootFolderID)
    }
    afterSamples.append(threadCPUSeconds() - afterStart)
  }
  let before = beforeSamples.sorted()[beforeSamples.count / 2]
  let after = afterSamples.sorted()[afterSamples.count / 2]
  print("browserImportFolderPathAllocationBenchmark: before=\(before), after=\(after)")
  if BrowserTestEnvironment.assertsSpeedupRatios {
    #expect(after < before * 0.9)
  }
}

private func legacyImportOperations(
  _ items: [BrowserImportItem], otherFolderID: UUID
) -> [[String: Any]] {
  var operations: [[String: Any]] = []
  var folders: [[String]: UUID] = [:]
  for item in items where item.kind == .bookmark {
    let parent: UUID
    if let components = item.folderComponents {
      var currentParent = otherFolderID
      var path: [String] = []
      for component in components {
        path.append(component)
        if let existing = folders[path] {
          currentParent = existing
        } else {
          let id = UUID()
          folders[path] = id
          operations.append([
            "op": "add", "id": id.uuidString.lowercased(),
            "parent": currentParent.uuidString.lowercased(), "k": "f", "t": component,
          ])
          currentParent = id
        }
      }
      parent = currentParent
    } else {
      parent = otherFolderID
    }
    operations.append([
      "op": "add", "id": item.id.uuidString.lowercased(),
      "parent": parent.uuidString.lowercased(), "k": "u", "t": item.title, "u": item.address,
    ])
  }
  return operations
}

private func importOperationSignatures(_ operations: [[String: Any]]) -> [String] {
  var folderIndices: [String: Int] = [:]
  for (index, operation) in operations.enumerated() {
    guard operation["k"] as? String == "f", let id = operation["id"] as? String else {
      continue
    }
    folderIndices[id] = index
  }
  return operations.map { operation in
    let parent = operation["parent"] as? String ?? ""
    let normalizedParent = folderIndices[parent].map(String.init) ?? "root"
    let bookmarkID = operation["k"] as? String == "u" ? operation["id"] as? String ?? "" : ""
    return [
      operation["op"] as? String ?? "", operation["k"] as? String ?? "",
      operation["t"] as? String ?? "", operation["u"] as? String ?? "",
      normalizedParent, bookmarkID,
    ].joined(separator: "|")
  }
}

@Test func chromiumProfileImportsAvailableDataWithoutTheOtherFile() throws {
  let profile = try profileDirectory(name: "ChromeBookmarksOnly")
  try copyFixture("ChromiumBookmarks", to: profile.appending(path: "Bookmarks"))

  let batch = try BrowserImport.readProfile(at: profile, source: .chrome)
  #expect(batch.bookmarks.map(\.address) == ["https://work.example.test/"])
  #expect(batch.history.isEmpty)

  let historyProfile = try profileDirectory(name: "ChromeHistoryOnly")
  try createDatabase(
    sqlFixture: "ChromiumHistory.sql", at: historyProfile.appending(path: "History"))
  let historyBatch = try BrowserImport.readProfile(at: historyProfile, source: .chrome)
  #expect(historyBatch.bookmarks.isEmpty)
  #expect(historyBatch.history.map(\.address) == ["https://history.example.test/"])
}

@Test func safariProfileImportsItsBookmarkPlistAndSafariEpochHistory() throws {
  let profile = try profileDirectory(name: "Safari")
  try copyFixture("SafariBookmarks.plist", to: profile.appending(path: "Bookmarks.plist"))
  try createDatabase(sqlFixture: "SafariHistory.sql", at: profile.appending(path: "History.db"))

  let batch = try BrowserImport.readProfile(at: profile, source: .safari)
  #expect(batch.bookmarks.map(\.address) == ["https://safari.example.test/"])
  #expect(batch.bookmarks[0].folder == "Reading")
  #expect(batch.history.map(\.address) == ["https://safari-history.example.test/"])
  #expect(batch.history[0].visitTimes == [Date(timeIntervalSince1970: 1_678_307_200)])
  #expect(batch.items.allSatisfy { $0.source == .safari })
}

@Test func safariProfileImportsAvailableDataWithoutTheOtherFile() throws {
  let bookmarksProfile = try profileDirectory(name: "SafariBookmarksOnly")
  try copyFixture("SafariBookmarks.plist", to: bookmarksProfile.appending(path: "Bookmarks.plist"))
  let bookmarkBatch = try BrowserImport.readProfile(at: bookmarksProfile, source: .safari)
  #expect(bookmarkBatch.bookmarks.map(\.address) == ["https://safari.example.test/"])
  #expect(bookmarkBatch.history.isEmpty)

  let historyProfile = try profileDirectory(name: "SafariHistoryOnly")
  try createDatabase(
    sqlFixture: "SafariHistory.sql", at: historyProfile.appending(path: "History.db"))
  let historyBatch = try BrowserImport.readProfile(at: historyProfile, source: .safari)
  #expect(historyBatch.bookmarks.isEmpty)
  #expect(historyBatch.history.map(\.address) == ["https://safari-history.example.test/"])
}

@Test func firefoxPlacesImportsBookmarkFoldersAndUnixMicrosecondVisits() throws {
  let profile = try databaseURLProfile(name: "Firefox", databaseName: "places.sqlite")
  try createDatabase(sqlFixture: "FirefoxPlaces.sql", at: profile)

  let batch = try BrowserImport.readProfile(at: profile, source: .firefox)
  #expect(batch.bookmarks.count == 3)
  #expect(batch.bookmarks[0].folder == nil)
  #expect(batch.bookmarks[0].address == "https://firefox-bookmark.example.test/")
  #expect(batch.bookmarks[1].folder == "Research")
  #expect(batch.bookmarks[1].address == "https://firefox-bookmark.example.test/")
  #expect(batch.bookmarks[2].title == "Untitled")
  #expect(batch.history.count == 1)
  #expect(batch.history[0].visitTimes.count == 2)
  #expect(batch.history[0].visitTimes.last == Date(timeIntervalSince1970: 1_700_000_000.2))
  #expect(batch.items.allSatisfy { $0.source == .firefox })
}

@Test func firefoxImportHandlesDuplicateBookmarkIDsInMalformedProfiles() throws {
  let database = try databaseURLProfile(name: "FirefoxDuplicateIDs", databaseName: "places.sqlite")
  defer { try? FileManager.default.removeItem(at: database.deletingLastPathComponent()) }
  let sql = """
    CREATE TABLE moz_places(id INTEGER, url TEXT, title TEXT);
    CREATE TABLE moz_historyvisits(place_id INTEGER, visit_date INTEGER, visit_type INTEGER);
    CREATE TABLE moz_bookmarks(id INTEGER, type INTEGER, fk INTEGER, parent INTEGER,
                               position INTEGER, title TEXT, guid TEXT);
    INSERT INTO moz_places VALUES(1, 'https://duplicate.example/one', 'One');
    INSERT INTO moz_places VALUES(2, 'https://duplicate.example/two', 'Two');
    INSERT INTO moz_bookmarks VALUES(7, 1, 1, 99, 0, 'One', NULL);
    INSERT INTO moz_bookmarks VALUES(7, 1, 2, 99, 1, 'Two', NULL);
    """
  var handle: OpaquePointer?
  guard sqlite3_open(database.path, &handle) == SQLITE_OK, let handle else {
    throw BrowserImport.ImportError.databaseUnavailable("fixture setup")
  }
  defer { sqlite3_close(handle) }
  guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
    throw BrowserImport.ImportError.databaseUnavailable("fixture setup")
  }

  let batch = try BrowserImport.readProfile(at: database, source: .firefox)

  #expect(batch.bookmarks.map(\.title) == ["One", "Two"])
  #expect(
    batch.bookmarks.map(\.address) == [
      "https://duplicate.example/one", "https://duplicate.example/two",
    ])
}

@Test func firefoxImportKeepsNestedFoldersNamedLikeRootFolders() throws {
  let database = try databaseURLProfile(name: "Firefox", databaseName: "places.sqlite")
  try createDatabase(
    sqlFixture: "FirefoxPlaces.sql", at: database,
    extraSQL: """
      INSERT INTO moz_bookmarks VALUES(8, 2, NULL, 4, 2, 'toolbar', NULL);
      INSERT INTO moz_bookmarks VALUES(9, 1, 2, 8, 0, 'Nested toolbar bookmark', NULL);
      """
  )

  let batch = try BrowserImport.readProfile(at: database, source: .firefox)
  let bookmark = try #require(batch.bookmarks.first { $0.title == "Nested toolbar bookmark" })
  #expect(bookmark.folderComponents == ["Research", "toolbar"])
}

@Test func firefoxImportOmitsRootFoldersWithLocalizedTitles() throws {
  let database = try databaseURLProfile(name: "Firefox", databaseName: "places.sqlite")
  try createDatabase(
    sqlFixture: "FirefoxPlaces.sql", at: database,
    extraSQL: """
      UPDATE moz_bookmarks SET title = 'Wurzel' WHERE id = 1;
      UPDATE moz_bookmarks SET title = 'Lesezeichenleiste' WHERE id = 2;
      """)

  let batch = try BrowserImport.readProfile(at: database, source: .firefox)
  let bookmark = try #require(batch.bookmarks.first { $0.title == "Firefox bookmark" })
  #expect(bookmark.folderComponents == nil)
}

@Test func privateBrowserProfileDirectoriesAreRejectedBeforeReading() throws {
  for name in ["Incognito", "InPrivate", "Guest Profile", "Guest Profile 2", "Private Browsing"] {
    let profile = try profileDirectory(name: name)
    #expect(throws: BrowserImport.ImportError.self) {
      try BrowserImport.readProfile(at: profile, source: .chrome)
    }
  }
  #expect(BrowserImport.ImportError.privateProfile.errorDescription?.contains("Private") == true)
}

@Test func privateBrowserProfileSymlinkAliasesAreRejectedBeforeReading() throws {
  let root = FileManager.default.temporaryDirectory.appending(path: "BrowserImport-\(UUID())")
  defer { try? FileManager.default.removeItem(at: root) }
  let privateProfile = root.appending(path: "Incognito")
  try FileManager.default.createDirectory(at: privateProfile, withIntermediateDirectories: true)
  try copyFixture("ChromiumBookmarks", to: privateProfile.appending(path: "Bookmarks"))
  let alias = root.appending(path: "Regular Profile")
  try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: privateProfile)

  #expect(throws: BrowserImport.ImportError.self) {
    try BrowserImport.readProfile(at: alias, source: .chrome)
  }
}

@Test func privateBrowserProfileAncestorsAreRejectedBeforeReading() throws {
  let root = FileManager.default.temporaryDirectory.appending(path: "BrowserImport-\(UUID())")
  defer { try? FileManager.default.removeItem(at: root) }
  let profile = root.appending(path: "Incognito/First/Second/Profile")
  try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
  try copyFixture("ChromiumBookmarks", to: profile.appending(path: "Bookmarks"))

  #expect(throws: BrowserImport.ImportError.self) {
    try BrowserImport.readProfile(at: profile, source: .chrome)
  }

  let guestHome = root.appending(path: "Guest/First/Second/Profile")
  try FileManager.default.createDirectory(at: guestHome, withIntermediateDirectories: true)
  try copyFixture("ChromiumBookmarks", to: guestHome.appending(path: "Bookmarks"))
  let imported = try BrowserImport.readProfile(at: guestHome, source: .chrome)
  #expect(imported.bookmarks.count == 1)
}

@Test func ordinaryProfileFolderContainingGuestImportsNormally() throws {
  let profile = try profileDirectory(name: "Guesthouse")
  try copyFixture("ChromiumBookmarks", to: profile.appending(path: "Bookmarks"))
  try createDatabase(sqlFixture: "ChromiumHistory.sql", at: profile.appending(path: "History"))

  let batch = try BrowserImport.readProfile(at: profile, source: .chrome)

  #expect(batch.bookmarks.count == 1)
  #expect(batch.history.count == 1)
}

@Test func browserImportAttributesBookmarkExportsAndReportsImporterErrors() throws {
  #expect(BrowserImportSource.chrome.id == "chrome")
  #expect(BrowserImportSource.firefox.title == "Firefox")
  let export = FileManager.default.temporaryDirectory.appending(path: "Bookmarks-\(UUID()).json")
  try copyFixture("ChromiumBookmarks", to: export)
  let batch = try BrowserImport.read(export, source: .edge)
  #expect(batch.source == .edge)
  #expect(batch.bookmarks.count == 1 && batch.bookmarks[0].source == .edge)

  #expect(BrowserImport.ImportError.databaseUnavailable("fixture").errorDescription != nil)
  #expect(BrowserImport.ImportError.tooManyRows.errorDescription?.contains("at once") == true)
}

@Test func sqliteSnapshotDecodesTypedColumnsAndEnforcesTheRowLimit() throws {
  let profile = try profileDirectory(name: "SQLite")
  let database = profile.appending(path: "History")
  try createDatabase(sqlFixture: "ChromiumHistory.sql", at: database)
  let rows = try BrowserImportSQLite.rows(
    at: database,
    query: "SELECT 7 AS integer_value, 2.5 AS real_value, 'text' AS text_value, NULL AS null_value"
  )
  #expect(rows.count == 1)
  if case .integer(7) = rows[0]["integer_value"] {
  } else {
    Issue.record("Integer column was lost.")
  }
  if case .real(2.5) = rows[0]["real_value"] {} else { Issue.record("Real column was lost.") }
  if case .text("text") = rows[0]["text_value"] {} else { Issue.record("Text column was lost.") }
  if case .null = rows[0]["null_value"] {} else { Issue.record("Null column was lost.") }

  #expect(throws: BrowserImport.ImportError.self) {
    try BrowserImportSQLite.rows(
      at: database, query: "SELECT 1 UNION ALL SELECT 2", limit: 1)
  }
}

@Test func sqliteSnapshotRejectsSymlinksAndOversizedSources() throws {
  let profile = try profileDirectory(name: "SQLiteSourceValidation")
  let database = profile.appending(path: "History")
  try createDatabase(sqlFixture: "ChromiumHistory.sql", at: database)
  let symlink = profile.appending(path: "HistoryLink")
  try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: database)
  #expect(throws: BrowserImport.ImportError.self) {
    try BrowserImportSQLite.rows(at: symlink, query: "SELECT 1")
  }
  #expect(throws: BrowserImport.ImportError.self) {
    try BrowserImportSQLite.rows(at: database, query: "SELECT 1", maximumSourceSize: 1)
  }
  let malformedDatabase = profile.appending(path: "MalformedHistory")
  try Data("not a SQLite database".utf8).write(to: malformedDatabase)
  #expect(throws: BrowserImport.ImportError.self) {
    try BrowserImportSQLite.rows(at: malformedDatabase, query: "SELECT 1")
  }
  #expect(throws: BrowserImport.ImportError.self) {
    try BrowserImportSQLite.read(
      at: database, queries: ["SELECT 1"],
      snapshotDirectory: profile.appending(path: "missing-directory")
    ) { _, _ in }
  }
}

@Test func sqliteSnapshotRejectsSymlinkedWALSidecar() throws {
  let profile = try profileDirectory(name: "SQLiteWALSymlink")
  defer { try? FileManager.default.removeItem(at: profile.deletingLastPathComponent()) }
  let database = profile.appending(path: "History")
  try createDatabase(sqlFixture: "ChromiumHistory.sql", at: database)
  let outside = profile.appending(path: "outside-wal")
  try Data().write(to: outside)
  try FileManager.default.createSymbolicLink(
    at: URL(filePath: database.path + "-wal"), withDestinationURL: outside)
  #expect(throws: BrowserImport.ImportError.self) {
    try BrowserImportSQLite.rows(at: database, query: "SELECT 1")
  }
}

@Test func sqliteSnapshotRejectsOversizedWALSidecar() throws {
  let profile = try profileDirectory(name: "SQLiteWALSize")
  defer { try? FileManager.default.removeItem(at: profile.deletingLastPathComponent()) }
  let database = profile.appending(path: "History")
  try createDatabase(sqlFixture: "ChromiumHistory.sql", at: database)
  let sourceSize = try FileManager.default.attributesOfItem(atPath: database.path)[.size] as! Int
  let sidecar = URL(filePath: database.path + "-wal")
  try Data(repeating: 0, count: sourceSize + 1).write(to: sidecar)
  #expect(throws: BrowserImport.ImportError.self) {
    try BrowserImportSQLite.rows(
      at: database, query: "SELECT 1", maximumSourceSize: Int64(sourceSize))
  }
}

@Test func sqliteSnapshotRejectsDatabaseConfigurationFailure() throws {
  var database: OpaquePointer?
  #expect(sqlite3_open(":memory:", &database) == SQLITE_OK)
  guard let database else {
    Issue.record("Could not create in-memory SQLite database.")
    return
  }
  defer { sqlite3_close(database) }

  #expect(throws: BrowserImport.ImportError.self) {
    try BrowserImportSQLite.configure(database, enableDefensive: { _ in SQLITE_ERROR })
  }
}

@Test func sqliteSnapshotImportsRowsWithTriggersAndViewsInSchema() throws {
  let profile = try profileDirectory(name: "SQLiteSchemaObjects")
  let database = profile.appending(path: "History")
  try createDatabase(
    sqlFixture: "ChromiumHistory.sql", at: database,
    extraSQL: """
      CREATE TABLE trigger_effects(value INTEGER);
      CREATE TRIGGER record_insert AFTER INSERT ON urls BEGIN
        INSERT INTO trigger_effects VALUES(NEW.id);
      END;
      CREATE VIEW url_view AS SELECT id, url FROM urls;
      """
  )

  let rows = try BrowserImportSQLite.rows(at: database, query: "SELECT id FROM urls")
  #expect(rows.count == 1)
  let effects = try BrowserImportSQLite.rows(
    at: database, query: "SELECT value FROM trigger_effects")
  #expect(effects.isEmpty)
  let viewRows = try BrowserImportSQLite.rows(at: database, query: "SELECT id FROM url_view")
  #expect(viewRows.count == 1)
}

@Test func sqliteSnapshotPreservesTextAfterEmbeddedNUL() throws {
  let profile = try profileDirectory(name: "SQLiteNUL")
  let database = profile.appending(path: "History")
  try createDatabase(sqlFixture: "ChromiumHistory.sql", at: database)

  let rows = try BrowserImportSQLite.rows(
    at: database, query: "SELECT CAST(x'4162004364' AS TEXT) AS title")
  guard case .text(let title) = rows.first?["title"] else {
    Issue.record("SQLite TEXT was not decoded.")
    return
  }
  #expect(title == "Ab\0Cd")
}

@Test func repeatedHistoryVisitGroupingFocusedBenchmark() throws {
  let profile = try profileDirectory(name: "HistoryGroupingBenchmark")
  try createDatabase(
    sqlFixture: "ChromiumHistory.sql", at: profile.appending(path: "History"),
    extraSQL: """
      WITH RECURSIVE sequence(value) AS (
        SELECT 4 UNION ALL SELECT value + 1 FROM sequence WHERE value < 30003
      )
      INSERT INTO visits SELECT value, 1, 13344473602000000 + value, 0 FROM sequence;
      """)

  let start = ContinuousClock.now
  let batch = try BrowserImport.readProfile(at: profile, source: .chrome)
  print("repeatedHistoryVisitGroupingFocusedBenchmark: \(start.duration(to: .now))")
  #expect(batch.history.count == 1)
  #expect(batch.history[0].visitTimes.count == 30_002)
}

@Test func sqliteRowMaterializationFocusedBenchmark() throws {
  let profile = try profileDirectory(name: "SQLiteRowsBenchmark")
  defer { try? FileManager.default.removeItem(at: profile) }
  let database = profile.appending(path: "History")
  try createDatabase(
    sqlFixture: "ChromiumHistory.sql", at: database,
    extraSQL: """
      WITH RECURSIVE sequence(value) AS (
        SELECT 10 UNION ALL SELECT value + 1 FROM sequence WHERE value < 30009
      )
      INSERT INTO visits SELECT value, 1, 13344473602000000 + value, 0 FROM sequence;
      """)
  let start = ContinuousClock.now
  var rowCount = 0
  for _ in 0..<4 {
    rowCount += try BrowserImportSQLite.rows(
      at: database,
      query: "SELECT id, url, visit_time, transition FROM visits ORDER BY id"
    ).count
  }
  print("sqliteRowMaterializationFocusedBenchmark: \(start.duration(to: .now))")
  #expect(rowCount == 120_012)
}

@Test func repeatedHistoryAddressValidationBenchmark() {
  let address = "https://example.com/repeated-history-entry"
  var validationCache = BrowserImportAddressCache()
  let rejectsInvalidAddress = validationCache.accepts("not a valid web address")
  let acceptsValidAddress = validationCache.accepts(address)
  let acceptsRepeatedAddress = validationCache.accepts(address)
  #expect(!rejectsInvalidAddress && acceptsValidAddress && acceptsRepeatedAddress)
  var beforeSamples: [Double] = []
  var afterSamples: [Double] = []
  var beforeAccepted = 0
  var afterAccepted = 0
  for _ in 0..<5 {
    let beforeStart = threadCPUSeconds()
    for _ in 0..<30_000 {
      if LibraryAddress.destination(address) != nil { beforeAccepted += 1 }
    }
    beforeSamples.append(threadCPUSeconds() - beforeStart)
    var cache = BrowserImportAddressCache()
    let afterStart = threadCPUSeconds()
    for _ in 0..<30_000 {
      if cache.accepts(address) { afterAccepted += 1 }
    }
    afterSamples.append(threadCPUSeconds() - afterStart)
  }
  #expect(beforeAccepted == afterAccepted && afterAccepted == 150_000)
  let before = beforeSamples.sorted()[beforeSamples.count / 2]
  let after = afterSamples.sorted()[afterSamples.count / 2]
  print("repeatedHistoryAddressValidationBenchmark: before=\(before), after=\(after)")
  if BrowserTestEnvironment.assertsSpeedupRatios {
    #expect(after < before * 0.5)
  }
}

@Test func duplicateHistoryURLsKeepVisitsChronological() throws {
  let profile = try profileDirectory(name: "DuplicateHistoryURLs")
  try createDatabase(
    sqlFixture: "ChromiumHistory.sql", at: profile.appending(path: "History"),
    extraSQL: """
      INSERT INTO urls VALUES(2, 'https://history.example.test/', 'Duplicate history page', 1,
        13344473500000000);
      INSERT INTO visits VALUES(4, 2, 13344473500000000, 0);
      """
  )

  let batch = try BrowserImport.readProfile(at: profile, source: .chrome)
  #expect(batch.history.count == 1)
  #expect(batch.history[0].visitTimes.count == 3)
  #expect(batch.history[0].visitTimes == batch.history[0].visitTimes.sorted())
}

@Test func sqliteSnapshotRejectsMissingSourcesAndInvalidQueries() throws {
  let absent = FileManager.default.temporaryDirectory.appending(path: "missing-\(UUID()).sqlite")
  #expect(throws: BrowserImport.ImportError.self) {
    try BrowserImportSQLite.rows(at: absent, query: "SELECT 1")
  }
  #expect(throws: BrowserImport.ImportError.self) {
    try BrowserImportSQLite.openSnapshot(at: absent.path)
  }

  let profile = try profileDirectory(name: "SQLiteQuery")
  let database = profile.appending(path: "History")
  try createDatabase(sqlFixture: "ChromiumHistory.sql", at: database)
  #expect(throws: BrowserImport.ImportError.self) {
    try BrowserImportSQLite.rows(at: database, query: "SELECT FROM")
  }
}

@Test func sqliteSnapshotReturnsNoRowsForEmptyResult() throws {
  let profile = try profileDirectory(name: "SQLiteEmptyResult")
  let database = profile.appending(path: "History")
  try createDatabase(sqlFixture: "ChromiumHistory.sql", at: database)

  #expect(try BrowserImportSQLite.rows(at: database, query: "SELECT 1 WHERE 0").isEmpty)
}

@Test func profileImportersRejectMissingOrMalformedProfileFiles() throws {
  let regularFile = FileManager.default.temporaryDirectory.appending(path: "Chrome-\(UUID())")
  try Data("not a profile".utf8).write(to: regularFile)
  #expect(throws: BrowserImport.ImportError.self) {
    try BrowserImport.readProfile(at: regularFile, source: .chrome)
  }

  let chromiumProfile = try profileDirectory(name: "ChromeEmpty")
  #expect(throws: BrowserImport.ImportError.self) {
    try BrowserImport.readProfile(at: chromiumProfile, source: .chrome)
  }

  let safariDirectory = try profileDirectory(name: "SafariHistoryFile")
  try copyFixture("SafariBookmarks.plist", to: safariDirectory.appending(path: "Bookmarks.plist"))
  let safariHistory = safariDirectory.appending(path: "History.db")
  try createDatabase(sqlFixture: "SafariHistory.sql", at: safariHistory)
  #expect(try BrowserImport.readProfile(at: safariHistory, source: .safari).history.count == 1)

  let incompleteSafari = try profileDirectory(name: "SafariIncomplete")
  #expect(throws: BrowserImport.ImportError.self) {
    try BrowserImport.readProfile(at: incompleteSafari, source: .safari)
  }

  let incompleteFirefox = try profileDirectory(name: "FirefoxIncomplete")
  #expect(throws: BrowserImport.ImportError.self) {
    try BrowserImport.readProfile(at: incompleteFirefox, source: .firefox)
  }
}

@Test func profileImportersRejectSymlinkedChildFiles() throws {
  let outside = try profileDirectory(name: "Outside")
  defer { try? FileManager.default.removeItem(at: outside.deletingLastPathComponent()) }
  let outsideBookmarks = outside.appending(path: "Bookmarks")
  try copyFixture("ChromiumBookmarks", to: outsideBookmarks)
  try copyFixture("SafariBookmarks.plist", to: outside.appending(path: "Bookmarks.plist"))
  try createDatabase(sqlFixture: "FirefoxPlaces.sql", at: outside.appending(path: "places.sqlite"))
  let chromium = try profileDirectory(name: "ChromeSymlink")
  defer { try? FileManager.default.removeItem(at: chromium.deletingLastPathComponent()) }
  try FileManager.default.createSymbolicLink(
    at: chromium.appending(path: "Bookmarks"), withDestinationURL: outsideBookmarks)
  #expect(throws: BrowserImport.ImportError.self) {
    try BrowserImport.readProfile(at: chromium, source: .chrome)
  }

  let safari = try profileDirectory(name: "SafariSymlink")
  defer { try? FileManager.default.removeItem(at: safari.deletingLastPathComponent()) }
  try FileManager.default.createSymbolicLink(
    at: safari.appending(path: "Bookmarks.plist"),
    withDestinationURL: outside.appending(path: "Bookmarks.plist"))
  #expect(throws: BrowserImport.ImportError.self) {
    try BrowserImport.readProfile(at: safari, source: .safari)
  }

  let firefox = try profileDirectory(name: "FirefoxSymlink")
  defer { try? FileManager.default.removeItem(at: firefox.deletingLastPathComponent()) }
  try FileManager.default.createSymbolicLink(
    at: firefox.appending(path: "places.sqlite"),
    withDestinationURL: outside.appending(path: "places.sqlite"))
  #expect(throws: BrowserImport.ImportError.self) {
    try BrowserImport.readProfile(at: firefox, source: .firefox)
  }
}

@Test func cappedProfileReadRejectsOversizedExport() throws {
  let export = FileManager.default.temporaryDirectory.appending(
    path: "BrowserImport-large-\(UUID()).json")
  defer { try? FileManager.default.removeItem(at: export) }
  try Data(repeating: 0x20, count: 8).write(to: export)
  #expect(throws: BrowserImport.ImportError.self) {
    try BrowserImportFileReader.read(export, maximumSize: 4)
  }
}

@Test func bookmarkFileReaderRejectsSymlinksAndEnforcesTheDefaultLimit() throws {
  let directory = try profileDirectory(name: "FileReaderSecurity")
  defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
  let target = directory.appending(path: "target.json")
  try Data("{}".utf8).write(to: target)
  let link = directory.appending(path: "link.json")
  try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
  #expect(throws: BrowserImport.ImportError.self) { try BrowserImportFileReader.read(link) }

  let large = directory.appending(path: "large.json")
  let descriptor = open(large.path, O_WRONLY | O_CREAT | O_TRUNC, S_IRUSR | S_IWUSR)
  #expect(descriptor >= 0)
  guard descriptor >= 0 else { return }
  defer { close(descriptor) }
  #expect(ftruncate(descriptor, off_t(64 * 1024 * 1024 + 1)) == 0)
  #expect(throws: BrowserImport.ImportError.self) { try BrowserImportFileReader.read(large) }
}

@Test func htmlBookmarkScannerHandlesLargeAdversarialUnclosedInput() throws {
  let url = FileManager.default.temporaryDirectory.appending(path: "Adversarial-\(UUID()).html")
  defer { try? FileManager.default.removeItem(at: url) }
  let payload = String(repeating: "<DL><H3>nested &amp; folder", count: 180_000)
  try payload.write(to: url, atomically: false, encoding: .utf8)
  let start = ContinuousClock.now
  #expect(try BrowserImport.read(url).isEmpty)
  #expect(ContinuousClock.now - start < .seconds(10))
}

@Test func firefoxProfileDoesNotApplyExportCapToPlacesDatabase() throws {
  let database = try databaseURLProfile(name: "FirefoxLarge", databaseName: "places.sqlite")
  defer { try? FileManager.default.removeItem(at: database.deletingLastPathComponent()) }
  let descriptor = open(database.path, O_WRONLY | O_CREAT | O_TRUNC, S_IRUSR | S_IWUSR)
  #expect(descriptor >= 0)
  guard descriptor >= 0 else { return }
  defer { close(descriptor) }
  #expect(ftruncate(descriptor, off_t(65 * 1024 * 1024)) == 0)

  do {
    _ = try BrowserImport.readProfile(at: database, source: .firefox)
    Issue.record("The sparse database should fail SQLite parsing")
  } catch let error as BrowserImport.ImportError {
    if case .unsupported = error {
      Issue.record("The export size cap must not reject SQLite databases")
    }
  }
}

@Test func safariFallbackOnlyAcceptsKnownSafariFiles() throws {
  let directory = try profileDirectory(name: "SafariWrongFileFallback")
  defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
  try copyFixture("SafariBookmarks.plist", to: directory.appending(path: "Bookmarks.plist"))
  let unrelated = directory.appending(path: "notes.txt")
  try Data("not a Safari profile file".utf8).write(to: unrelated)
  #expect(throws: BrowserImport.ImportError.self) {
    try BrowserImport.readProfile(at: unrelated, source: .safari)
  }
}

private func profileDirectory(name: String) throws -> URL {
  let root = FileManager.default.temporaryDirectory.appending(path: "BrowserImport-\(UUID())")
  let profile = root.appending(path: name)
  try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
  return profile
}

private func databaseURLProfile(name: String, databaseName: String) throws -> URL {
  let root = FileManager.default.temporaryDirectory.appending(path: "BrowserImport-\(UUID())")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  return root.appending(path: databaseName)
}

private func copyFixture(_ name: String, to destination: URL) throws {
  let source = try #require(Bundle.module.resourceURL?.appending(path: "BrowserImport/\(name)"))
  try FileManager.default.copyItem(at: source, to: destination)
}

private func createDatabase(sqlFixture: String, at destination: URL, extraSQL: String = "") throws {
  let source = try #require(
    Bundle.module.resourceURL?.appending(path: "BrowserImport/\(sqlFixture)"))
  let sql = try String(contentsOf: source, encoding: .utf8) + "\n" + extraSQL
  var database: OpaquePointer?
  guard
    sqlite3_open_v2(
      destination.path, &database,
      SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX,
      nil) == SQLITE_OK, let database
  else { throw BrowserImport.ImportError.databaseUnavailable("fixture setup") }
  defer { sqlite3_close(database) }
  guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
    throw BrowserImport.ImportError.databaseUnavailable("fixture setup")
  }
}

@Test func safariRealShapeBookmarksUseURIDictionaryTitlesAndSkipListsAndReadingList() throws {
  let profile = try profileDirectory(name: "SafariRealShape")
  let plist = profile.appending(path: "Bookmarks.plist")
  try copyFixture("SafariBookmarksRealShape.plist", to: plist)

  let items = try BrowserImport.read(plist)

  #expect(items.map(\.title) == ["Bar page", "Project page", "Menu page"])
  #expect(items.map(\.folderComponents) == [nil, ["Projects"], nil])
  #expect(!items.contains { $0.address == "https://reading.example.test/" })
  #expect(!items.contains { $0.title == "Untitled bookmark" })
}

@Test func safariKeepsNestedFoldersNamedLikeTopLevelLists() throws {
  let profile = try profileDirectory(name: "SafariNestedListName")
  let plist = profile.appending(path: "Bookmarks.plist")
  try PropertyListSerialization.data(
    fromPropertyList: [
      "Children": [
        [
          "Title": "BookmarksBar", "WebBookmarkType": "WebBookmarkTypeList",
          "Children": [
            [
              "Title": "BookmarksMenu", "WebBookmarkType": "WebBookmarkTypeList",
              "Children": [["URLString": "https://nested.example.test/"]],
            ]
          ],
        ]
      ]
    ], format: .xml, options: 0
  ).write(to: plist)

  #expect(try BrowserImport.read(plist).map(\.folderComponents) == [["BookmarksMenu"]])
}

@Test func firefoxJSONBackupSkipsTagEntries() throws {
  let url = FileManager.default.temporaryDirectory.appending(path: "FirefoxTags-\(UUID()).json")
  defer { try? FileManager.default.removeItem(at: url) }
  let bookmark: [String: Any] = [
    "type": "text/x-moz-place", "title": "Real", "uri": "https://real.example.test/",
  ]
  try JSONSerialization.data(withJSONObject: [
    "guid": "root________", "type": "text/x-moz-place-container",
    "children": [
      [
        "guid": "toolbar_____", "type": "text/x-moz-place-container", "title": "toolbar",
        "children": [bookmark],
      ],
      [
        "guid": "tags________", "type": "text/x-moz-place-container", "title": "",
        "children": [
          [
            "type": "text/x-moz-place-container", "title": "reading",
            "children": [
              ["type": "text/x-moz-place", "uri": "https://real.example.test/"]
            ],
          ]
        ],
      ],
    ],
  ]).write(to: url)

  let items = try BrowserImport.read(url)

  #expect(items.map(\.title) == ["Real"])
  #expect(items.map(\.folder) == ["toolbar"])
}

@Test func firefoxPlacesSkipsTagEntries() throws {
  let database = try databaseURLProfile(name: "FirefoxTags", databaseName: "places.sqlite")
  defer { try? FileManager.default.removeItem(at: database.deletingLastPathComponent()) }
  try createDatabase(
    sqlFixture: "FirefoxPlaces.sql", at: database,
    extraSQL: """
      INSERT INTO moz_bookmarks VALUES(20, 2, NULL, 1, 9, '', 'tags________');
      INSERT INTO moz_bookmarks VALUES(21, 2, NULL, 20, 0, 'reading', NULL);
      INSERT INTO moz_bookmarks VALUES(22, 1, 2, 21, 0, NULL, NULL);
      """)

  let batch = try BrowserImport.readProfile(at: database, source: .firefox)

  #expect(batch.bookmarks.count == 3)
  #expect(!batch.bookmarks.contains { $0.folderComponents?.contains("reading") == true })
  #expect(!batch.isPartial)
}

@Test func chromiumHistoryFailureKeepsBookmarksAndReportsPartialImport() throws {
  let profile = try profileDirectory(name: "ChromeBrokenHistory")
  try copyFixture("ChromiumBookmarks", to: profile.appending(path: "Bookmarks"))
  try Data("not a SQLite database".utf8).write(to: profile.appending(path: "History"))

  let batch = try BrowserImport.readProfile(at: profile, source: .chrome)

  #expect(batch.bookmarks.count == 1)
  #expect(batch.history.isEmpty)
  #expect(batch.warnings == [.historyUnavailable])
}

@Test func chromiumHistoryFailureWithoutBookmarksStillThrows() throws {
  let profile = try profileDirectory(name: "ChromeBrokenHistoryOnly")
  try Data("not a SQLite database".utf8).write(to: profile.appending(path: "History"))

  #expect(throws: BrowserImport.ImportError.self) {
    try BrowserImport.readProfile(at: profile, source: .chrome)
  }
}

@Test func safariHistoryFailureKeepsBookmarksAndReportsPartialImport() throws {
  let profile = try profileDirectory(name: "SafariBrokenHistory")
  try copyFixture("SafariBookmarks.plist", to: profile.appending(path: "Bookmarks.plist"))
  try Data("not a SQLite database".utf8).write(to: profile.appending(path: "History.db"))

  let batch = try BrowserImport.readProfile(at: profile, source: .safari)

  #expect(batch.bookmarks.count == 1)
  #expect(batch.warnings == [.historyUnavailable])
}

@Test func firefoxHistoryFailureKeepsBookmarksAndReportsPartialImport() throws {
  let database = try databaseURLProfile(name: "FirefoxNoHistory", databaseName: "places.sqlite")
  defer { try? FileManager.default.removeItem(at: database.deletingLastPathComponent()) }
  try createDatabase(
    sqlFixture: "FirefoxPlaces.sql", at: database, extraSQL: "DROP TABLE moz_historyvisits;")

  let batch = try BrowserImport.readProfile(at: database, source: .firefox)

  #expect(batch.bookmarks.count == 3)
  #expect(batch.history.isEmpty)
  #expect(batch.warnings == [.historyUnavailable])
}

@Test func chromiumHistoryOverTheRowLimitImportsTheNewestVisitsAndKeepsBookmarks() throws {
  let profile = try profileDirectory(name: "ChromeHugeHistory")
  try copyFixture("ChromiumBookmarks", to: profile.appending(path: "Bookmarks"))
  // Fixture visits carry small times; these 100_005 later visits are all newer.
  try createDatabase(
    sqlFixture: "ChromiumHistory.sql", at: profile.appending(path: "History"),
    extraSQL: """
      INSERT INTO urls(id, url, title) VALUES(900, 'https://newest.example.test/', 'Newest');
      WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 100005)
      INSERT INTO visits(url, visit_time)
        SELECT 900, 13400000000000000 + i FROM n;
      """)

  let batch = try BrowserImport.readProfile(at: profile, source: .chrome)

  #expect(batch.bookmarks.count == 1)
  #expect(batch.warnings == [.historyTruncated])
  #expect(batch.history.map(\.address) == ["https://newest.example.test/"])
  #expect(batch.history[0].visitTimes.count == 100_000)
  #expect(batch.history[0].visitTimes == batch.history[0].visitTimes.sorted())
}

@Test func newestRowsStopAtTheLimitAndReportTruncation() throws {
  let profile = try profileDirectory(name: "NewestRows")
  let database = profile.appending(path: "History")
  try createDatabase(sqlFixture: "ChromiumHistory.sql", at: database)

  let limited = try BrowserImportSQLite.newestRows(
    at: database, query: "SELECT 3 AS n UNION ALL SELECT 2 UNION ALL SELECT 1", limit: 2)
  #expect(limited.truncated)
  #expect(limited.rows.count == 2)

  let complete = try BrowserImportSQLite.newestRows(
    at: database, query: "SELECT 3 AS n UNION ALL SELECT 2", limit: 2)
  #expect(!complete.truncated)
  #expect(complete.rows.count == 2)
}

@Test func sqliteReadReportsQueriesThatFailWhileStepping() throws {
  let profile = try profileDirectory(name: "SQLiteStepFailure")
  let database = profile.appending(path: "History")
  try createDatabase(sqlFixture: "ChromiumHistory.sql", at: database)

  // abs() of the smallest integer overflows only once the row is evaluated, not at prepare time.
  do {
    _ = try BrowserImportSQLite.rows(
      at: database, query: "SELECT abs(-9223372036854775807 - 1) AS n")
    Issue.record("A failing query must not return rows.")
  } catch BrowserImport.ImportError.databaseUnavailable(let reason) {
    #expect(reason == "read query")
  }
}

@Test func sqliteReadStopsTruncatedQueriesWithoutACallbackAndKeepsOthersStrict() throws {
  let profile = try profileDirectory(name: "SQLiteTruncatedQueries")
  let database = profile.appending(path: "History")
  try createDatabase(sqlFixture: "ChromiumHistory.sql", at: database)
  let threeRows = "SELECT 3 AS n UNION ALL SELECT 2 UNION ALL SELECT 1"

  var counts: [Int: Int] = [:]
  try BrowserImportSQLite.read(
    at: database, queries: [threeRows, "SELECT 1 AS n"], limit: 2, truncatedQueries: [0]
  ) { index, rows in counts[index] = rows.count }
  #expect(counts == [0: 2, 1: 1])

  var truncatedQueries: [Int] = []
  try BrowserImportSQLite.read(
    at: database, queries: [threeRows], limit: 2, truncatedQueries: [0],
    didTruncate: { truncatedQueries.append($0) }, consume: { _, _ in })
  #expect(truncatedQueries == [0])

  do {
    try BrowserImportSQLite.read(
      at: database, queries: [threeRows], limit: 2, truncatedQueries: [1]
    ) { _, _ in }
    Issue.record("A query outside truncatedQueries must still fail at the row limit.")
  } catch BrowserImport.ImportError.tooManyRows {
  }
}

@Test func sqliteSnapshotRejectsASourceWhoseSidecarPathCannotBeInspected() throws {
  let profile = try profileDirectory(name: "SQLiteLongName")
  defer { try? FileManager.default.removeItem(at: profile.deletingLastPathComponent()) }
  // The longest legal file name leaves no room for the "-wal" suffix, so the sidecar lookup fails
  // with an error other than "does not exist".
  let database = profile.appending(path: String(repeating: "h", count: 255))
  try Data("not a SQLite database".utf8).write(to: database)

  do {
    _ = try BrowserImportSQLite.rows(at: database, query: "SELECT 1")
    Issue.record("An uninspectable sidecar path must reject the source.")
  } catch BrowserImport.ImportError.databaseUnavailable(let reason) {
    #expect(reason == "invalid source sidecar")
  }
}

@Test func sqliteSnapshotRejectsAnUnwritableSnapshotDirectory() throws {
  let profile = try profileDirectory(name: "SQLiteReadOnlySnapshots")
  defer { try? FileManager.default.removeItem(at: profile.deletingLastPathComponent()) }
  let database = profile.appending(path: "History")
  try createDatabase(sqlFixture: "ChromiumHistory.sql", at: database)
  let snapshots = profile.appending(path: "ReadOnlySnapshots")
  try FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: false)
  try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: snapshots.path)
  defer {
    try? FileManager.default.setAttributes(
      [.posixPermissions: 0o700], ofItemAtPath: snapshots.path)
  }

  do {
    try BrowserImportSQLite.read(
      at: database, queries: ["SELECT 1"], snapshotDirectory: snapshots, consume: { _, _ in })
    Issue.record("A snapshot directory that cannot be written must fail the read.")
  } catch BrowserImport.ImportError.databaseUnavailable(let reason) {
    #expect(reason == "create snapshot")
  }
}
