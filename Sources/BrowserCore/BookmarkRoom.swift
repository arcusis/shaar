// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// How many bookmarks a profile can still take. Past its limits the engine lists no bookmark of the
/// profile at all, also not those from before (#4347).
public struct BookmarkRoom: Equatable, Sendable {
  /// Older engines advertise no limits. Preserve their original read budget.
  enum EngineLimit {
    static let entries = 10_000
    static let bytes = 1_024 * 1_024
  }

  /// An import keeps this free, so that the person can still add bookmarks by hand.
  static let entriesKeptFree = 200
  static let bytesKeptFree = 64 * 1_024
  /// The identity, the date and the names of the fields, for each entry.
  private static let bytesOfOneEntry = 90

  private var entries = EngineLimit.entries
  private var bytes = EngineLimit.bytes

  /// The room for an import. Without a tree nothing is known to be there.
  public init(in tree: BookmarkTree?) {
    self = tree?.room ?? BookmarkRoom(payload: [:])
    entries -= Self.entriesKeptFree
    bytes -= Self.bytesKeptFree
  }

  init(payload: [String: Any]) {
    if let nodes = payload["maxTreeNodes"] as? Int, nodes > 0,
      let limit = payload["maxTreeBytes"] as? Int, limit > 0
    {
      entries = min(nodes, 100_000)
      bytes = min(limit, 32 << 20)
    }
  }

  mutating func count(title: String, address: String?, key: String?) {
    _ = take(title: title, address: address)
    if let key { bytes -= 9 + Self.sizeOfTitle(key) }
  }

  /// An edit that makes a bookmark smaller always fits.
  public static func takes(_ change: [String: Any], in tree: BookmarkTree) -> Bool {
    guard let title = change["t"] as? String else { return true }
    let address = change["u"] as? String
    var room = tree.room
    if let id = (change["id"] as? String).flatMap(UUID.init),
      let old = tree.items.first(where: { $0.id == id })
    {
      let growth = size(title, address ?? old.address) - size(old.title, old.address)
      return growth <= 0 || room.bytes >= growth
    }
    return room.take(title: title, address: address)
  }

  /// The additions from the front that have room. A folder comes before its content, so nothing
  /// loses its folder, and a folder whose content has no room stays out with it.
  public mutating func fitting(_ additions: [[String: Any]]) -> [[String: Any]] {
    var fitting = additions.prefix {
      take(title: $0["t"] as? String ?? "", address: $0["u"] as? String)
    }
    guard fitting.count < additions.count else { return additions }
    while let last = fitting.last, last["u"] == nil { fitting.removeLast() }
    return Array(fitting)
  }

  /// How many of the additions are bookmarks and not folders.
  public static func bookmarks(in additions: [[String: Any]]) -> Int {
    additions.count { $0["u"] != nil }
  }

  private mutating func take(title: String, address: String?) -> Bool {
    entries -= 1
    bytes -= Self.size(title, address)
    return entries >= 0 && bytes >= 0
  }

  private static func size(_ title: String, _ address: String?) -> Int {
    bytesOfOneEntry + sizeOfTitle(title) + sizeOfAddress(address ?? "")
  }

  /// The most bytes that the engine writes for a name. Some signs become a number with six.
  private static func sizeOfTitle(_ title: String) -> Int {
    title.utf8.reduce(0) { size, byte in
      switch byte {
      case ..<0x20, 0x3C, 0x7F: size + 6
      case 0x22, 0x5C: size + 2
      case 0xE2: size + 4  // Two signs that end a line begin with this byte.
      default: size + 1
      }
    }
  }

  /// The same for an address, where other alphabets, spaces and quotes take three bytes each.
  private static func sizeOfAddress(_ address: String) -> Int {
    address.utf8.reduce(0) { size, byte in
      switch byte {
      case ...0x22, 0x3C, 0x3E, 0x5C, 0x7F...: size + 3
      default: size + 1
      }
    }
  }
}
