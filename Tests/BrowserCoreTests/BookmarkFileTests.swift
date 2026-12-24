// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

/// What Shaar exports, Shaar imports again with nothing missing.
@Suite struct BookmarkFileTests {
  @Test func theFileHasTheShapeThatBrowsersExchange() throws {
    let tree = try tree(
      bar: [.page("Mail", "https://mail.example/", added: 1_700_000_000)],
      other: [.folder("Work", [.folder("Empty", [])], added: 1_600_000_000)])

    let file = BookmarkFile(tree)

    #expect(
      file.html == """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
        <TITLE>Bookmarks</TITLE>
        <H1>Bookmarks</H1>
        <DL><p>
            <DT><H3 PERSONAL_TOOLBAR_FOLDER="true">Bookmarks bar</H3>
            <DL><p>
                <DT><A HREF="https://mail.example/" ADD_DATE="1700000000">Mail</A>
            </DL><p>
            <DT><H3 ADD_DATE="1600000000">Work</H3>
            <DL><p>
                <DT><H3>Empty</H3>
                <DL><p>
                </DL><p>
            </DL><p>
        </DL><p>

        """)
    #expect(file.leftOutCount == 0 && !file.isEmpty)
  }

  @Test func everythingComesBackAfterAnImport() throws {
    let saved: [Node] = [
      .page("First & <b>last</b> \"quoted\" 'name'", "https://a.example/?a=1&b=\"2\"&c='3'"),
      .folder(
        "קריאה לשבת",
        [
          .page("👩‍👩‍👧 משפחה", "https://family.example/עמוד", added: 1_700_000_000),
          .folder("Same name", [.page("In the first", "https://one.example/")]),
          .folder("Same name", [.page("In the second", "https://two.example/")]),
          .folder("Empty", [], added: 1_600_000_000),
          .page("After the folders", "https://after.example/"),
        ]),
      .folder("Same name", [.folder("Same name", []), .page("Deep", "https://deep.example/")]),
      .page("&amp; &#39; &lt;/A&gt; stays as typed", "https://typed.example/?q=%3Cscript%3E"),
      .page("  spaces\tand\nlines  ", "https://spaces.example/"),
      .page(String(repeating: "ארוך", count: 512), "https://long.example/"),
      .page("Last", "http://last.example:8080/#end"),
    ]
    let exported = try tree(bar: [], other: saved)

    let imported = try importAgain(BookmarkFile(exported))

    #expect(outline(imported) == outline(exported))
  }

  @Test func theBookmarksBarComesBackAsAFolder() throws {
    let bar: [Node] = [.folder("News", [.page("Daily", "https://daily.example/")])]
    let other: [Node] = [.page("Loose", "https://loose.example/")]

    let imported = try importAgain(BookmarkFile(tree(bar: bar, other: other)))

    let expected = try tree(bar: [], other: [.folder("Bookmarks bar", bar)] + other)
    #expect(outline(imported) == outline(expected))
  }

  @Test func twentyThousandBookmarksComeBackInTime() throws {
    let folders = (0..<200).map { folder in
      Node.folder(
        "Folder \(folder % 50)",
        (0..<100).map {
          .page("Page \($0) & more", "https://site-\(folder).example/\($0)", added: 1_700_000_000)
        })
    }
    let exported = try tree(bar: [], other: folders)
    let started = ContinuousClock.now

    let imported = try importAgain(BookmarkFile(exported))

    print("bookmarkFileRoundTrip: \(started.duration(to: .now))")
    #expect(imported.items.count == 20_202)
    #expect(outline(imported) == outline(exported))
  }

  @Test func onlyWebAddressesAreInTheFile() throws {
    let addresses = ["javascript:alert(1)", "data:text/html,<script>x</script>", "file:///tmp/x"]
    let file = try BookmarkFile(
      tree(
        bar: [],
        other: addresses.map { .page("Left out", $0) } + [.page("Kept", "https://kept.example/")]))

    #expect(file.leftOutCount == 3)
    #expect(!file.html.contains("Left out") && file.html.contains("https://kept.example/"))
    #expect(addresses.allSatisfy { !file.html.contains($0) })
  }

  @Test func aNameCannotLeaveItsPlace() throws {
    let name = "</A><script>alert(1)</script>"
    let file = try BookmarkFile(
      tree(bar: [], other: [.page(name, "https://a.example/"), .folder(name, [])]))

    #expect(!file.html.contains("<script"))
  }

  @Test func favoritesAndPinnedTabsFollowInFoldersOfTheirOwn() throws {
    let (profile, stranger) = (UUID(), UUID())
    func pin(
      _ title: String, _ address: String, in folder: UUID? = nil, named name: String? = nil
    ) -> BrowserTab {
      BrowserTab(
        url: URL(string: address)!, title: title, isPinned: true, folderID: folder, givenName: name)
    }
    let contracts = BrowserFolder(name: "Contracts", isCollapsed: true)
    let clients = BrowserSpace(
      profileID: profile, name: "Clients", symbol: "folder", tint: .lavender,
      tabs: [
        pin("Title of the page", "https://drive.example/", named: "Drive"),
        pin("Signing", "https://sign.example/", in: contracts.id),
        pin("Notes", "file:///tmp/notes.txt"),
        BrowserTab(url: URL(string: "https://open.example/")!, title: "Only open"),
      ], folders: [contracts])
    let empty = BrowserSpace(profileID: profile, name: "No pins", symbol: "folder", tint: .lavender)
    let foreign = BrowserSpace(
      profileID: stranger, name: "Foreign", symbol: "folder", tint: .lavender,
      tabs: [pin("Foreign tab", "https://foreign.example/")])
    let mail = URL(string: "https://mail.example/")!
    let catalog = WorkspaceCatalog(
      profiles: [], spaces: [clients, empty, foreign],
      favorites: [
        BrowserFavorite(profileID: profile, originalURL: mail, title: "Mail"),
        BrowserFavorite(profileID: stranger, originalURL: mail, title: "Foreign mail"),
      ])
    let bookmarks: [Node] = [.page("Saved", "https://saved.example/")]

    let file = try BookmarkFile(
      tree(bar: [], other: bookmarks), sidebar: catalog.bookmarkFileEntries(for: profile))

    let expected = try tree(
      bar: [],
      other: bookmarks + [
        .folder("Favorites", [.page("Mail", "https://mail.example/")]),
        .folder(
          "Pinned tabs",
          [
            .folder(
              "Clients",
              [
                .page("Drive", "https://drive.example/"),
                .folder("Contracts", [.page("Signing", "https://sign.example/")]),
              ])
          ]),
      ])
    #expect(try outline(importAgain(file)) == outline(expected))
    #expect(file.leftOutCount == 1 && !file.isEmpty)
    #expect(catalog.bookmarkFileEntries(for: UUID()).isEmpty)
  }

  @Test func aProfileWithoutBookmarksIsEmpty() throws {
    #expect(try BookmarkFile(tree(bar: [], other: [])).isEmpty)
    #expect(try !BookmarkFile(tree(bar: [.folder("Only a folder", [])], other: [])).isEmpty)
  }

  @Test(arguments: [0, -5, 253_402_300_800, .nan]) func aDateOutsideTheRangeIsDropped(
    seconds: Double
  ) throws {
    let tree = try tree(bar: [], other: [.page("Page", "https://a.example/", added: seconds)])
    #expect(tree.items.last?.addedAt == nil)
  }

  @Test func anUnreadableDateOrSimilarAttributeIsIgnored() throws {
    let items = try read(
      #"""
      <DL><DT><A DATA-HREF="https://wrong.example/" HREF="https://right.example/" ADD_DATE="soon">Page</A>
      <DT><A HREF="https://micro.example/" ADD_DATE="1700000000000000">Micro</A></DL>
      """#)
    #expect(items.map(\.address) == ["https://right.example/", "https://micro.example/"])
    #expect(items.allSatisfy { $0.addedAt == nil })
  }

  /// The engine refuses a name of more than 4,096 bytes and would stop the import there.
  @Test func aNameLongerThanTheEngineTakesIsShortened() {
    let item = BrowserImportItem(
      title: String(repeating: "é", count: 3_000), address: "https://long.example/")
    let title = BrowserImport.operations(for: [item], otherFolderID: UUID())[0]["t"] as? String
    #expect(title == String(repeating: "é", count: 2_048))
  }

  // MARK: Helpers

  private indirect enum Node {
    case page(String, String, added: Double? = nil)
    case folder(String, [Node], added: Double? = nil)

    var payload: [String: Any] {
      var result: [String: Any] = ["id": UUID().uuidString]
      switch self {
      case .page(let title, let address, let added):
        result.merge(["k": "u", "t": title, "u": address]) { $1 }
        result["a"] = added.map { $0 * 1_000 }
      case .folder(let title, let children, let added):
        result.merge(["k": "f", "t": title, "c": children.map(\.payload)]) { $1 }
        result["a"] = added.map { $0 * 1_000 }
      }
      return result
    }
  }

  private func tree(bar: [Node], other: [Node]) throws -> BookmarkTree {
    try BookmarkTree(
      profileID: UUID(),
      payload: [
        "bar": Node.folder("Bookmarks bar", bar).payload,
        "other": Node.folder("Other bookmarks", other).payload,
      ])
  }

  private func read(_ html: String) throws -> [BrowserImportItem] {
    let place = FileManager.default.temporaryDirectory.appending(path: "Export-\(UUID()).html")
    defer { try? FileManager.default.removeItem(at: place) }
    try Data(html.utf8).write(to: place)
    return try BrowserImport.read(place)
  }

  /// Imports the file into an empty profile and applies the additions as the engine does.
  private func importAgain(_ file: BookmarkFile) throws -> BookmarkTree {
    let root = UUID()
    var nodes: [String: [String: Any]] = [:]
    var children: [String: [String]] = [:]
    for addition in try BrowserImport.operations(for: read(file.html), otherFolderID: root) {
      let id = try #require(addition["id"] as? String)
      nodes[id] = addition.filter { ["id", "k", "t", "u", "a"].contains($0.key) }
      children[try #require(addition["parent"] as? String), default: []].append(id)
    }
    func payload(_ id: String) -> [String: Any] {
      var node = nodes[id] ?? ["id": id, "k": "f", "t": "Other bookmarks"]
      if node["k"] as? String == "f" { node["c"] = (children[id] ?? []).map(payload) }
      return node
    }
    return try BookmarkTree(
      profileID: UUID(),
      payload: [
        "bar": Node.folder("Bookmarks bar", []).payload,
        "other": payload(root.uuidString.lowercased()),
      ])
  }

  private struct Line: Equatable {
    let depth: Int
    let title: String
    let address: String?
    let addedAt: Date?
  }

  private func outline(_ tree: BookmarkTree) -> [Line] {
    tree.items.map {
      Line(depth: $0.depth, title: $0.title, address: $0.address, addedAt: $0.addedAt)
    }
  }
}
