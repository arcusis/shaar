// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The bookmarks and folders that an import added, as they arrived, so that it can be undone.
public struct BookmarkImportReceipt: Equatable, Sendable {
  private struct Entry: Equatable, Sendable {
    let parentID: UUID?
    let title: String
    let address: String?

    init(_ bookmark: BrowserBookmark) {
      parentID = bookmark.parentID
      title = bookmark.title
      address = bookmark.address
    }
  }

  public static let nothing = BookmarkImportReceipt(entries: [:])

  private let entries: [UUID: Entry]

  public var isEmpty: Bool { entries.isEmpty }
  /// How many there are, without folders.
  public var bookmarks: Int { entries.values.count { $0.address != nil } }

  private init(entries: [UUID: Entry]) { self.entries = entries }

  /// `added` are the identities that the import gave, `tree` the bookmarks right after it.
  public init(added: Set<UUID>, tree: BookmarkTree) {
    entries = Dictionary(
      uniqueKeysWithValues: tree.items.filter { added.contains($0.id) }.map { ($0.id, Entry($0)) })
  }

  /// Removes what is still as it arrived. What the person changed or moved since stays, and so does
  /// a folder that holds something else now.
  public func undoOperations(in tree: BookmarkTree) -> [[String: Any]] {
    var removable: Set<UUID> = []
    var foldersToKeep: Set<UUID> = []
    // The tree lists a folder before its content, so backwards the content comes first.
    for item in tree.items.reversed() {
      if entries[item.id] == Entry(item), !foldersToKeep.contains(item.id) {
        removable.insert(item.id)
      } else if let parent = item.parentID {
        foldersToKeep.insert(parent)
      }
    }
    // The engine removes a folder with everything in it.
    return tree.items.filter { item in
      removable.contains(item.id) && !(item.parentID.map(removable.contains) ?? false)
    }.map { ["op": "remove", "id": $0.id.uuidString.lowercased()] }
  }
}
