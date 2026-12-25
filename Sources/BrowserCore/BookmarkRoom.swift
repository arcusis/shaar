// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// How many bookmarks a profile can still take from an import. Past its limits the engine lists no
/// bookmark of the profile at all, also not those from before (#4347).
public struct BookmarkRoom {
  /// What the engine lists in one answer: `kMaxNodes` and `kMaxInputBytes` in shaar_bookmarks.cc.
  enum EngineLimit {
    static let entries = 10_000
    static let bytes = 1_024 * 1_024
  }

  /// Kept free, so that bookmarks which the person adds by hand do not cross the limits.
  static let entriesKeptFree = 200
  static let bytesKeptFree = 64 * 1_024
  /// The identity, the date and the names of the fields, for each entry.
  private static let bytesOfOneEntry = 100

  private var entries = EngineLimit.entries - entriesKeptFree
  private var bytes = EngineLimit.bytes - bytesKeptFree

  /// Without a tree nothing is known to be there.
  public init(in tree: BookmarkTree?) {
    for item in tree?.items ?? [] { _ = take(title: item.title, address: item.address) }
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
    bytes -= Self.bytesOfOneEntry + Self.sizeOfTitle(title) + Self.sizeOfAddress(address ?? "")
    return entries >= 0 && bytes >= 0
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
