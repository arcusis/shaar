// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

struct BookmarkRoomTests {
  @Test func theLastPlacesStayFree() throws {
    let tree = try tree(folders: ["One", "Two", "Three"])
    var room = BookmarkRoom(in: tree)
    let additions = Array(repeating: bookmark(title: "", address: ""), count: 12_000)

    let fitting = room.fitting(additions)

    #expect(tree.items.count + fitting.count <= 10_000 - BookmarkRoom.entriesKeptFree)
    #expect(fitting.count > 9_000)
    #expect(BookmarkRoom.bookmarks(in: fitting) == fitting.count)
  }

  @Test func whatFitsIsNotChanged() {
    var room = BookmarkRoom(in: nil)
    let additions = [folder("Trip"), bookmark(title: "Hotel"), folder("Empty on purpose")]

    #expect(room.fitting(additions).count == 3)
    #expect(BookmarkRoom.bookmarks(in: additions) == 1)
    #expect(room.fitting([]).isEmpty)
  }

  @Test func aFolderWithoutItsContentStaysOut() {
    var room = BookmarkRoom(in: nil)
    let long = String(repeating: "x", count: BookmarkRoom.EngineLimit.bytes)

    let fitting = room.fitting([
      bookmark(title: "First"), folder("Outer"), folder("Inner"), bookmark(title: long),
      bookmark(title: "Last"),
    ])

    #expect(fitting.map { $0["t"] as? String } == ["First"])
  }

  @Test func aProfileThatIsFullTakesNothing() throws {
    var room = BookmarkRoom(in: try tree(folders: Array(repeating: "", count: 9_900)))
    #expect(room.fitting([bookmark(title: "One more")]).isEmpty)
  }

  /// Written as the engine writes it, every collection that has room is below its limit.
  @Test(arguments: ["a", "א", "<", "\"", "\\", "\n", "\u{2028}", "🧳"])
  func theAnswerOfTheEngineStaysBelowItsLimit(_ sign: String) throws {
    let title = String(repeating: sign, count: 60)
    let address =
      "https://page.example/"
      + (String(repeating: sign, count: 60)
        .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "")
    var room = BookmarkRoom(in: nil)

    let fitting = room.fitting(
      Array(repeating: bookmark(title: title, address: address), count: 10_000))

    let entry: [String: Any] = [
      "id": UUID().uuidString, "k": "u", "a": 1_766_600_000_000.5, "t": title, "u": address,
    ]
    let written = try JSONSerialization.data(
      withJSONObject: entry, options: .withoutEscapingSlashes
    ).count
    // The engine writes these two as numbers with six signs.
    let longerInTheEngine = sign == "<" ? 60 * 5 : sign == "\u{2028}" ? 60 * 3 : 0
    let whole = (written + longerInTheEngine + 1) * fitting.count
    #expect(whole <= BookmarkRoom.EngineLimit.bytes - BookmarkRoom.bytesKeptFree)
    #expect(fitting.count > 500)
  }

  private func bookmark(title: String, address: String = "https://a.b/") -> [String: Any] {
    ["op": "add", "k": "u", "t": title, "u": address]
  }

  private func folder(_ title: String) -> [String: Any] { ["op": "add", "k": "f", "t": title] }

  private func tree(folders: [String]) throws -> BookmarkTree {
    func node(_ title: String, _ content: [[String: Any]]) -> [String: Any] {
      ["id": UUID().uuidString, "k": "f", "t": title, "c": content]
    }
    return try BookmarkTree(
      profileID: UUID(),
      payload: ["bar": node("Bar", []), "other": node("Other", folders.map { node($0, []) })])
  }
}
