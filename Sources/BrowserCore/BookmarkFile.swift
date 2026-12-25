// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The bookmarks of one profile as the HTML file that browsers exchange. `BrowserImport` reads it
/// back.
public struct BookmarkFile: Equatable, Sendable {
  public let html: String
  /// Bookmarks with an address that is not a web address. They are not in the file.
  public let leftOutCount: Int
  /// True when there is neither a bookmark nor a folder of the user.
  public let isEmpty: Bool

  /// `sidebar` follows the bookmarks, see `WorkspaceCatalog.bookmarkFileEntries(for:)`.
  public init(_ tree: BookmarkTree, sidebar: [BookmarkFileEntry] = []) {
    var writer = BookmarkFileWriter()
    let barIsEmpty = !tree.items.contains { $0.parentID == tree.barID }
    // The contents of "Other bookmarks" lie at the top level of the file, as in other browsers.
    var hiddenLevels = 0
    for item in tree.items {
      if item.id == tree.otherID {
        hiddenLevels = 1
      } else if item.id != tree.barID || !barIsEmpty {
        let entry = BookmarkFileEntry(
          title: item.title, address: item.address, level: item.depth - hiddenLevels,
          addedAt: item.addedAt)
        writer.write(entry, isBar: item.id == tree.barID)
      }
    }
    for entry in sidebar { writer.write(entry) }
    html = writer.finish()
    leftOutCount = writer.leftOutCount
    isEmpty = sidebar.isEmpty && tree.items.allSatisfy(\.isPermanent)
  }
}

/// One line of the file: a page, or a folder when there is no address. What follows on a deeper
/// level is inside the folder.
public struct BookmarkFileEntry: Equatable, Sendable {
  let title: String
  let address: String?
  let level: Int
  var addedAt: Date?
}

extension WorkspaceCatalog {
  /// The Favorites and the pinned tabs of a profile: a folder for each kind, and in the second one
  /// a folder for each Space. A pinned tab counts with the address it was pinned with.
  public func bookmarkFileEntries(for profileID: UUID) -> [BookmarkFileEntry] {
    let favorites = favorites.filter { $0.profileID == profileID }.map {
      BookmarkFileEntry(title: $0.title, address: $0.originalURL.absoluteString, level: 1)
    }
    let pinned = spaces.filter { $0.profileID == profileID }.flatMap(\.bookmarkFileEntries)
    return Self.folder("Favorites", favorites) + Self.folder("Pinned tabs", pinned)
  }

  private static func folder(_ name: String, _ entries: [BookmarkFileEntry]) -> [BookmarkFileEntry]
  {
    guard !entries.isEmpty else { return [] }
    let title = BrowserLocalization.string(name)
    return [BookmarkFileEntry(title: title, address: nil, level: 0)] + entries
  }
}

extension BrowserSpace {
  fileprivate var bookmarkFileEntries: [BookmarkFileEntry] {
    let items = pinnedItems(includingCollapsed: true).map { item in
      switch item {
      case .folder(let folder, let depth):
        BookmarkFileEntry(title: folder.name, address: nil, level: depth + 2)
      case .tab(let tab, let depth):
        BookmarkFileEntry(
          title: tab.displayName, address: tab.url.absoluteString, level: depth + 2)
      }
    }
    return items.isEmpty ? [] : [BookmarkFileEntry(title: name, address: nil, level: 1)] + items
  }
}

private struct BookmarkFileWriter {
  private(set) var leftOutCount = 0
  private var openFolders = 0
  private var html = """
    <!DOCTYPE NETSCAPE-Bookmark-file-1>
    <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
    <TITLE>Bookmarks</TITLE>
    <H1>Bookmarks</H1>
    <DL><p>

    """

  mutating func write(_ entry: BookmarkFileEntry, isBar: Bool = false) {
    closeFolders(downTo: entry.level)
    let title = Self.escaped(entry.title)
    let date = entry.addedAt.map { " ADD_DATE=\"\(Int64($0.timeIntervalSince1970))\"" } ?? ""
    guard let address = entry.address else {
      let mark = isBar ? " PERSONAL_TOOLBAR_FOLDER=\"true\"" : ""
      line("<DT><H3\(date)\(mark)>\(title)</H3>")
      line("<DL><p>")
      openFolders += 1
      return
    }
    if LibraryAddress.destination(address) != nil {
      line("<DT><A HREF=\"\(Self.escaped(address))\"\(date)>\(title)</A>")
    } else {
      leftOutCount += 1
    }
  }

  mutating func finish() -> String {
    closeFolders(downTo: 0)
    return html + "</DL><p>\n"
  }

  private mutating func closeFolders(downTo level: Int) {
    while openFolders > level {
      openFolders -= 1
      line("</DL><p>")
    }
  }

  private mutating func line(_ text: String) {
    html += String(repeating: "    ", count: openFolders + 1) + text + "\n"
  }

  /// A name or an address can hold any text, so none of it may end its place in the file.
  private static func escaped(_ text: String) -> String {
    var result = String.UnicodeScalarView()
    for scalar in text.unicodeScalars {
      switch scalar {
      case "&": result.append(contentsOf: "&amp;".unicodeScalars)
      case "<": result.append(contentsOf: "&lt;".unicodeScalars)
      case ">": result.append(contentsOf: "&gt;".unicodeScalars)
      case "\"": result.append(contentsOf: "&quot;".unicodeScalars)
      case "'": result.append(contentsOf: "&#39;".unicodeScalars)
      default: result.append(scalar)
      }
    }
    return String(result)
  }
}
