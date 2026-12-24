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
  /// True when the profile holds neither a bookmark nor a folder of its own.
  public let isEmpty: Bool

  public init(_ tree: BookmarkTree) {
    var writer = BookmarkFileWriter()
    let barIsEmpty = !tree.items.contains { $0.parentID == tree.barID }
    // The contents of "Other bookmarks" lie at the top level of the file, as in other browsers.
    var hiddenLevels = 0
    for item in tree.items {
      if item.id == tree.otherID {
        hiddenLevels = 1
      } else if item.id != tree.barID || !barIsEmpty {
        writer.write(item, level: item.depth - hiddenLevels, isBar: item.id == tree.barID)
      }
    }
    html = writer.finish()
    leftOutCount = writer.leftOutCount
    isEmpty = tree.items.allSatisfy(\.isPermanent)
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

  mutating func write(_ item: BrowserBookmark, level: Int, isBar: Bool) {
    closeFolders(downTo: level)
    let title = Self.escaped(item.title)
    let date = item.addedAt.map { " ADD_DATE=\"\(Int64($0.timeIntervalSince1970))\"" } ?? ""
    if item.isFolder {
      let mark = isBar ? " PERSONAL_TOOLBAR_FOLDER=\"true\"" : ""
      line("<DT><H3\(date)\(mark)>\(title)</H3>")
      line("<DL><p>")
      openFolders += 1
    } else if let address = item.address, item.destination != nil {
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
