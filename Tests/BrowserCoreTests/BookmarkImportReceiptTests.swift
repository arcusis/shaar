// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

struct BookmarkImportReceiptTests {
  private static let bar = UUID()
  private static let other = UUID()
  private static let own = UUID()
  private static let trip = UUID()
  private static let hotels = UUID()
  private static let hotel = UUID()
  private static let train = UUID()
  private static let news = UUID()
  private static let imported: Set = [trip, hotels, hotel, train, news]

  @Test func anUntouchedImportLeavesWithItsTopEntriesOnly() throws {
    let tree = try Self.tree()
    let receipt = BookmarkImportReceipt(added: Self.imported, tree: tree)

    #expect(!receipt.isEmpty)
    #expect(receipt.bookmarks == 3)
    #expect(Self.removed(receipt, in: tree) == [Self.trip, Self.news])
  }

  @Test func aRenamedBookmarkStaysWithItsFolders() throws {
    let receipt = BookmarkImportReceipt(added: Self.imported, tree: try Self.tree())
    let now = try Self.tree(hotelTitle: "Our hotel")

    #expect(Self.removed(receipt, in: now) == [Self.train, Self.news])
  }

  @Test func aNewBookmarkKeepsTheFolderAroundIt() throws {
    let receipt = BookmarkImportReceipt(added: Self.imported, tree: try Self.tree())
    let now = try Self.tree(inTrip: [Self.page(UUID(), "Mine")])

    #expect(Self.removed(receipt, in: now) == [Self.hotels, Self.train, Self.news])
  }

  @Test func whatThePersonMovedOrDeletedIsLeftAlone() throws {
    let receipt = BookmarkImportReceipt(added: Self.imported, tree: try Self.tree())
    let now = try Self.tree(
      inBar: [Self.folder(Self.trip, "Trip", [Self.page(Self.news, "News")])], inOther: [])

    #expect(Self.removed(receipt, in: now) == [])
  }

  @Test func bookmarksFromBeforeAreNeverPartOfIt() throws {
    let tree = try Self.tree()
    let receipt = BookmarkImportReceipt(added: [UUID()], tree: tree)

    #expect(receipt.isEmpty)
    #expect(Self.removed(receipt, in: tree) == [])
  }

  private static func removed(_ receipt: BookmarkImportReceipt, in tree: BookmarkTree) -> Set<UUID>
  {
    let operations = receipt.undoOperations(in: tree)
    #expect(operations.allSatisfy { $0["op"] as? String == "remove" })
    return Set(operations.compactMap { ($0["id"] as? String).flatMap(UUID.init) })
  }

  /// The person had one bookmark in the bar. The import added a folder beside it and a page.
  private static func tree(hotelTitle: String = "Hotel", inTrip: [[String: Any]] = []) throws
    -> BookmarkTree
  {
    let trip = folder(
      trip, "Trip",
      [folder(hotels, "Hotels", [page(hotel, hotelTitle)]), page(train, "Train")] + inTrip)
    return try tree(inBar: [page(own, "Own"), trip], inOther: [page(news, "News")])
  }

  private static func tree(inBar: [[String: Any]], inOther: [[String: Any]]) throws -> BookmarkTree
  {
    try BookmarkTree(
      profileID: UUID(),
      payload: ["bar": folder(bar, "Bar", inBar), "other": folder(other, "Other", inOther)])
  }

  private static func folder(_ id: UUID, _ title: String, _ content: [[String: Any]])
    -> [String: Any]
  {
    ["id": id.uuidString, "k": "f", "t": title, "c": content]
  }

  private static func page(_ id: UUID, _ title: String) -> [String: Any] {
    ["id": id.uuidString, "k": "u", "t": title, "u": "https://page.example/\(id)"]
  }
}
