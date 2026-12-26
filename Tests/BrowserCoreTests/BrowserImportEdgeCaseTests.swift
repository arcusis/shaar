// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

@Suite
struct BrowserImportEdgeCaseTests {
  @Test func fileReaderRejectsMissingSymlinkDirectoryAndOversizedFiles() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    #expect(throws: BrowserImport.ImportError.self) {
      _ = try BrowserImportFileReader.read(root.appending(path: "missing.json"))
    }
    #expect(throws: BrowserImport.ImportError.self) {
      _ = try BrowserImportFileReader.read(root)
    }

    let regular = root.appending(path: "data.bin")
    try Data(repeating: 0x41, count: 64).write(to: regular)
    #expect(try BrowserImportFileReader.read(regular, maximumSize: 64).count == 64)
    #expect(throws: BrowserImport.ImportError.self) {
      _ = try BrowserImportFileReader.read(regular, maximumSize: 16)
    }

    let link = root.appending(path: "link.bin")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: regular)
    #expect(throws: BrowserImport.ImportError.self) {
      _ = try BrowserImportFileReader.read(link)
    }
  }

  @Test func htmlBookmarkScannerHandlesCommentsQuotesUnquotedAndMalformedTags() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let html = """
      <!DOCTYPE NETSCAPE-Bookmark-file-1>
      <!-- Leading comment with <A HREF="https://ignored.example/">Ignored</A> -->
      <DL><p>
        <DT><H3>Work</H3>
        <DL><p>
          <>
          <DT><A HREF='https://single.example/path?a=1&amp;b=2'>Single &amp; Quoted</A>
          <DT><A DATA-X="1" HREF=https://unquoted.example/doc>Unquoted</A>
          <DT><A TITLE="no-href">Missing Href</A>
          <DT><A HREF="javascript:alert(1)">Bad Scheme</A>
        </DL><p>
      </DL>
      """
    let file = root.appending(path: "bookmarks.html")
    try Data(html.utf8).write(to: file)

    let items = try BrowserImport.read(file).filter { $0.kind == .bookmark }
    #expect(items.count == 2)
    #expect(items[0].address == "https://single.example/path?a=1&b=2")
    #expect(items[0].title == "Single & Quoted")
    #expect(items[0].folder == "Work")
    #expect(items[1].address == "https://unquoted.example/doc")
    #expect(items[1].title == "Unquoted")
  }

  @Test func htmlTextEntitiesAndAttributeEdgeCases() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let html = """
      <!DOCTYPE NETSCAPE-Bookmark-file-1>
      <DL>
        <DT><A ! DISABLED NAME="ignored" -=1 HREF = "https://entities.example/"><b>&quot;A&apos;&lt;&gt;&nbsp;&#65;&#x42;&unknown;&#zzz;</b></A>
        <DT><A HREF=>Empty</A>
      </DL>
      """
    let file = root.appending(path: "entities.html")
    try Data(html.utf8).write(to: file)

    let items = try BrowserImport.read(file)
    #expect(items.count == 1)
    #expect(items[0].address == "https://entities.example/")
    #expect(items[0].title == "\"A'<>\u{00a0}AB&unknown;&#zzz;")
  }

  @Test func readOffMainReturnsItemsWithSource() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let html = """
      <!DOCTYPE NETSCAPE-Bookmark-file-1>
      <DL><DT><A HREF="https://offmain.example/">Off Main</A></DL>
      """
    let file = root.appending(path: "bookmarks.html")
    try Data(html.utf8).write(to: file)

    let batch = try await BrowserImport.readOffMain(file, source: .chrome)
    #expect(batch.source == .chrome)
    #expect(batch.items.map(\.address) == ["https://offmain.example/"])
    #expect(batch.items.first?.source == .chrome)
  }

  @Test func sqliteReaderRejectsMissingSourceSymlinkedSidecarAndMissingSnapshotDir() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    #expect(throws: BrowserImport.ImportError.self) {
      try BrowserImportSQLite.read(
        at: root.appending(path: "missing.sqlite"),
        queries: ["SELECT 1"],
        snapshotDirectory: root,
        consume: { _, _ in })
    }

    let db = root.appending(path: "places.sqlite")
    try Data("not-a-db".utf8).write(to: db)
    let walTarget = root.appending(path: "real-wal")
    try Data("wal".utf8).write(to: walTarget)
    try FileManager.default.createSymbolicLink(
      at: URL(filePath: db.path + "-wal"), withDestinationURL: walTarget)

    #expect(throws: BrowserImport.ImportError.self) {
      try BrowserImportSQLite.read(
        at: db, queries: ["SELECT 1"], snapshotDirectory: root, consume: { _, _ in })
    }

    try FileManager.default.removeItem(at: URL(filePath: db.path + "-wal"))
    #expect(throws: BrowserImport.ImportError.self) {
      try BrowserImportSQLite.read(
        at: db,
        queries: ["SELECT 1"],
        snapshotDirectory: root.appending(path: "no-such-dir"),
        consume: { _, _ in })
    }
  }
}
