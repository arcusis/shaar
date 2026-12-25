// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

extension BrowserImport {
  /// What the engine takes in one request. It refuses a request with more pages or bytes, and a
  /// page with more visits, a longer address or a longer title.
  private enum HistoryRequest {
    static let pages = 5_000
    static let bytes = 4 * 1_024 * 1_024 - 1_024
    static let visitsOfOnePage = 1_000
    static let addressBytes = 16 * 1_024
    /// A character has at most four bytes, and the engine takes 8,192.
    static let titleCharacters = 2_048
  }

  /// The history in parts that the engine takes one after the other. It adds up the visits of a page
  /// that comes more than once. The pages of the last visits come first, because a long history needs
  /// minutes and can be cut off.
  public static func historyParts(for items: [BrowserImportItem]) -> [[[String: Any]]] {
    var parts: [[[String: Any]]] = []
    var part: [[String: Any]] = []
    var bytes = 0
    for row in newestFirst(historyRows(for: items)).flatMap(rowsTheEngineTakes) {
      let size = largestSize(of: row)
      if part.count == HistoryRequest.pages || bytes + size > HistoryRequest.bytes {
        parts.append(part)
        (part, bytes) = ([], 0)
      }
      part.append(row)
      bytes += size
    }
    return part.isEmpty ? parts : parts + [part]
  }

  private static func newestFirst(_ rows: [[String: Any]]) -> [[String: Any]] {
    rows.map { (lastVisit: $0["l"] as? Double ?? 0, row: $0) }
      .sorted { $0.lastVisit > $1.lastVisit }.map(\.row)
  }

  private static func rowsTheEngineTakes(_ row: [String: Any]) -> [[String: Any]] {
    guard let visits = row["v"] as? [Double], let address = row["u"] as? String,
      let title = row["t"] as? String, address.utf8.count <= HistoryRequest.addressBytes
    else { return [] }
    var row = row
    row["t"] = String(title.unicodeScalars.prefix(HistoryRequest.titleCharacters))
    return stride(from: 0, to: visits.count, by: HistoryRequest.visitsOfOnePage).map { start in
      let end = min(start + HistoryRequest.visitsOfOnePage, visits.count)
      return row.merging(["v": Array(visits[start..<end])]) { $1 }
    }
  }

  /// The bytes of a row as JSON: every sign can need a backslash, a control character six bytes, and
  /// a time has 13 digits.
  private static func largestSize(of row: [String: Any]) -> Int {
    let texts = [row["u"], row["t"]].compactMap { $0 as? String }
    let textBytes = texts.reduce(0) { $0 + $1.utf8.reduce(0) { $0 + ($1 < 0x20 ? 6 : 2) } }
    return textBytes + (row["v"] as? [Double] ?? []).count * 16 + 64
  }
}
