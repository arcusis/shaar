// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation

public enum BrowserImportSource: String, CaseIterable, Identifiable, Sendable {
  case chrome, edge, brave, arc, safari, firefox

  public var id: String { rawValue }
  public var title: String { rawValue.capitalized }
  /// The engine knows four sources only. It treats what comes from these two like Chrome's.
  public var engineName: String {
    switch self {
    case .edge, .brave: Self.chrome.rawValue
    case .chrome, .arc, .safari, .firefox: rawValue
    }
  }
}

/// Reasons an import completed with less data than the profile holds.
public enum BrowserImportWarning: Hashable, Sendable {
  /// Only the newest visits were imported because the history exceeded the import limit.
  case historyTruncated
  /// The history database could not be read; bookmarks were still imported.
  case historyUnavailable
  /// The bookmarks of the account that is signed in to the other browser could not be read.
  case accountBookmarksUnavailable
}

public struct BrowserImportBatch: Equatable, Sendable {
  public let source: BrowserImportSource
  public let items: [BrowserImportItem]
  public let warnings: [BrowserImportWarning]
  public init(
    source: BrowserImportSource, items: [BrowserImportItem], warnings: [BrowserImportWarning] = []
  ) {
    self.source = source
    self.items = items
    self.warnings = warnings
  }
  public var isPartial: Bool { !warnings.isEmpty }
  public var bookmarks: [BrowserImportItem] { items.filter { $0.kind == .bookmark } }
  public var history: [BrowserImportItem] { items.filter { $0.kind == .history } }
}

public protocol BrowserProfileImporter: Sendable {
  var source: BrowserImportSource { get }
  func read(profileAt url: URL) throws -> BrowserImportBatch
}

enum BrowserProfileImporters {
  static func importer(for source: BrowserImportSource) -> any BrowserProfileImporter {
    switch source {
    case .chrome, .edge, .brave, .arc:
      ChromiumProfileImporter(source: source)
    case .safari:
      SafariProfileImporter()
    case .firefox:
      FirefoxProfileImporter()
    }
  }
}

private struct ChromiumProfileImporter: BrowserProfileImporter {
  let source: BrowserImportSource

  func read(profileAt url: URL) throws -> BrowserImportBatch {
    try rejectPrivateProfile(url)
    let isDirectory =
      url.hasDirectoryPath
      || (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    guard isDirectory else { throw BrowserImport.ImportError.unsupported }
    let bookmarksURL = url.appending(path: "Bookmarks")
    let accountURL = url.appending(path: "AccountBookmarks")
    let historyURL = url.appending(path: "History")
    let hasBookmarks = isRegularProfileFile(bookmarksURL)
    let hasAccount = isRegularProfileFile(accountURL)
    let hasHistory = isRegularProfileFile(historyURL)
    guard hasBookmarks || hasAccount || hasHistory else {
      throw BrowserImport.ImportError.unsupported
    }
    var bookmarks = hasBookmarks ? try BrowserImport.read(bookmarksURL) : []
    var warnings: [BrowserImportWarning] = []
    if hasAccount {
      do {
        bookmarks += try accountBookmarks(accountURL, beside: bookmarks)
      } catch {
        guard hasBookmarks || hasHistory, !isRefusal(error) else { throw error }
        warnings = [.accountBookmarksUnavailable]
      }
    }
    return try batch(
      source: source, bookmarks: bookmarks.map { $0.with(source: source) }, warnings: warnings
    ) {
      hasHistory ? try ChromiumHistoryReader.read(historyURL, source: source) : .empty
    }
  }

  /// A person who signed in to the browser has the bookmarks of the account in a file of its own.
  /// Its shape is known from the public source only. What the other file has in the same place is
  /// left out, so that it does not arrive twice.
  private func accountBookmarks(_ url: URL, beside others: [BrowserImportItem]) throws
    -> [BrowserImportItem]
  {
    func place(_ item: BrowserImportItem) -> [String] {
      [item.isInBar ? "bar" : "other", item.address, item.title] + (item.folderComponents ?? [])
    }
    let known = Set(others.map(place))
    return try BrowserImport.read(url).filter { !known.contains(place($0)) }
  }

  private func isRefusal(_ error: any Error) -> Bool {
    if case BrowserImport.ImportError.accessDenied = error { return true }
    return false
  }
}

private struct SafariProfileImporter: BrowserProfileImporter {
  let source = BrowserImportSource.safari

  func read(profileAt url: URL) throws -> BrowserImportBatch {
    try rejectPrivateProfile(url)
    let isDirectory =
      url.hasDirectoryPath
      || (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    let directory: URL
    if isDirectory {
      directory = url
    } else if ["Bookmarks.plist", "History.db"].contains(url.lastPathComponent) {
      directory = url.deletingLastPathComponent()
    } else {
      throw BrowserImport.ImportError.unsupported
    }
    let bookmarksURL = directory.appending(path: "Bookmarks.plist")
    let historyURL = directory.appending(path: "History.db")
    let hasBookmarks = isRegularProfileFile(bookmarksURL)
    let hasHistory = isRegularProfileFile(historyURL)
    guard hasBookmarks || hasHistory else { throw BrowserImport.ImportError.unsupported }
    let bookmarkItems =
      hasBookmarks ? try BrowserImport.read(bookmarksURL).map { $0.with(source: source) } : []
    return try batch(source: source, bookmarks: bookmarkItems) {
      hasHistory ? try SafariHistoryReader.read(historyURL) : .empty
    }
  }
}

private struct FirefoxProfileImporter: BrowserProfileImporter {
  let source = BrowserImportSource.firefox

  func read(profileAt url: URL) throws -> BrowserImportBatch {
    try rejectPrivateProfile(url)
    let databaseURL =
      url.lastPathComponent == "places.sqlite"
      ? url : url.appending(path: "places.sqlite")
    guard isRegularProfileFile(databaseURL) else {
      throw BrowserImport.ImportError.unsupported
    }
    let imported = try FirefoxHistoryReader.read(databaseURL)
    let warnings = imported.history.warnings(historyFailed: imported.historyFailed)
    return BrowserImportBatch(
      source: source,
      items: imported.bookmarks.map { $0.with(source: source) } + imported.history.items,
      warnings: warnings)
  }
}

/// History read from a profile database, limited to the newest visits.
private struct HistoryRead {
  var items: [BrowserImportItem]
  var truncated: Bool

  static let empty = HistoryRead(items: [], truncated: false)

  func warnings(historyFailed: Bool) -> [BrowserImportWarning] {
    if historyFailed { return [.historyUnavailable] }
    return truncated ? [.historyTruncated] : []
  }
}

/// Keeps already-read bookmarks when history cannot be read, and reports the partial import.
private func batch(
  source: BrowserImportSource, bookmarks: [BrowserImportItem],
  warnings: [BrowserImportWarning] = [], history: () throws -> HistoryRead
) throws -> BrowserImportBatch {
  do {
    let read = try history()
    return BrowserImportBatch(
      source: source, items: bookmarks + read.items,
      warnings: warnings + read.warnings(historyFailed: false))
  } catch let error as BrowserImport.ImportError {
    guard !bookmarks.isEmpty else { throw error }
    return BrowserImportBatch(
      source: source, items: bookmarks, warnings: warnings + [.historyUnavailable])
  }
}

private func isRegularProfileFile(_ url: URL) -> Bool {
  var info = stat()
  return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
}

private func rejectPrivateProfile(_ url: URL) throws {
  let resolved = url.resolvingSymlinksInPath().standardizedFileURL
  let names = resolved.pathComponents.map { $0.lowercased() }
  let profileNames = names.suffix(3)
  let markers = ["incognito", "inprivate", "guest profile", "guest", "private browsing"]
  if names.contains(where: { name in
    return markers.contains { marker in
      if marker == "guest" && !profileNames.contains(name) { return false }
      return name.range(of: "\\b\(marker)\\b", options: .regularExpression) != nil
    }
  }) {
    throw BrowserImport.ImportError.privateProfile
  }
}

private enum ChromiumHistoryReader {
  static func read(_ database: URL, source: BrowserImportSource) throws -> HistoryRead {
    let newest = try BrowserImportSQLite.newestRows(
      at: database,
      query: """
        SELECT urls.url AS url, urls.title AS title, visits.visit_time AS visit_time
        FROM visits JOIN urls ON urls.id = visits.url
        ORDER BY visits.visit_time DESC
        """
    )
    let offset = 11_644_473_600_000_000.0
    return groupedNewestHistory(newest, source: source) { value in
      guard let micros = value.number, micros.isFinite else { return nil }
      let milliseconds = (micros - offset) / 1_000
      guard milliseconds >= 0,
        milliseconds <= Date.distantFuture.timeIntervalSince1970 * 1_000
      else { return nil }
      return Date(timeIntervalSince1970: milliseconds / 1_000)
    }
  }
}

private enum SafariHistoryReader {
  static func read(_ database: URL) throws -> HistoryRead {
    let newest = try BrowserImportSQLite.newestRows(
      at: database,
      query: """
        SELECT history_items.url AS url, history_visits.title AS title,
               history_visits.visit_time AS visit_time
        FROM history_visits JOIN history_items ON history_items.id = history_visits.history_item
        ORDER BY history_visits.visit_time DESC
        """
    )
    return groupedNewestHistory(newest, source: .safari) { value in
      guard let seconds = value.number, seconds.isFinite, seconds >= 0,
        seconds + 978_307_200 <= Date.distantFuture.timeIntervalSince1970
      else { return nil }
      return Date(timeIntervalSince1970: seconds + 978_307_200)
    }
  }
}

private enum FirefoxHistoryReader {
  struct Result {
    var bookmarks: [BrowserImportItem] = []
    var history = HistoryRead.empty
    var historyFailed = false
  }

  static func read(_ database: URL) throws -> Result {
    var result = Result()
    var historyRows: [[String: BrowserImportSQLite.Value]] = []
    var historyTruncated = false
    do {
      try BrowserImportSQLite.read(
        at: database,
        queries: queries,
        truncatedQueries: [1], didTruncate: { _ in historyTruncated = true },
        consume: { index, rows in
          if index == 0 {
            result.bookmarks = bookmarks(rows)
          } else if index == 1 {
            historyRows = rows
          }
        })
    } catch let error as BrowserImport.ImportError {
      // Bookmarks are consumed before the history query runs, so they survive a history failure.
      guard !result.bookmarks.isEmpty else { throw error }
      result.historyFailed = true
      return result
    }
    result.history = HistoryRead(
      items: history(Array(historyRows.reversed())), truncated: historyTruncated)
    return result
  }

  private static let queries = [
    """
    SELECT moz_bookmarks.id AS id, moz_bookmarks.type AS type,
           moz_bookmarks.parent AS parent, moz_bookmarks.position AS position,
           moz_bookmarks.title AS title, moz_bookmarks.guid AS guid, moz_places.url AS url
    FROM moz_bookmarks LEFT JOIN moz_places ON moz_places.id = moz_bookmarks.fk
    WHERE moz_bookmarks.type IN (1, 2)
    ORDER BY moz_bookmarks.parent, moz_bookmarks.position
    """,
    """
    SELECT moz_places.url AS url, moz_places.title AS title,
           moz_historyvisits.visit_date AS visit_time
    FROM moz_historyvisits JOIN moz_places ON moz_places.id = moz_historyvisits.place_id
    WHERE moz_historyvisits.visit_type != 5
    ORDER BY moz_historyvisits.visit_date DESC
    """,
  ]

  private static func history(
    _ rows: [[String: BrowserImportSQLite.Value]]
  ) -> [BrowserImportItem] {
    groupedHistory(rows, source: .firefox) { value in
      guard let micros = value.number, micros.isFinite, micros >= 0,
        micros / 1_000_000 <= Date.distantFuture.timeIntervalSince1970
      else { return nil }
      return Date(timeIntervalSince1970: micros / 1_000_000)
    }
  }

  private static func bookmarks(
    _ rows: [[String: BrowserImportSQLite.Value]]
  ) -> [BrowserImportItem] {
    let nodes = rows.compactMap { row -> FirefoxBookmarkNode? in
      guard let id = row["id"]?.integer, let type = row["type"]?.integer,
        let parent = row["parent"]?.integer
      else { return nil }
      return FirefoxBookmarkNode(
        id: id, type: type, parent: parent, title: row["title"]?.string ?? "Untitled",
        guid: row["guid"]?.string, address: row["url"]?.string)
    }
    let byID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var result: [BrowserImportItem] = []
    for node in nodes where node.type == 1 {
      guard let address = node.address, LibraryAddress.destination(address) != nil else { continue }
      var folders: [String] = []
      var parent = node.parent
      var seen: Set<Int64> = []
      var isTagEntry = false
      var isInBar = false
      while let folder = byID[parent], folder.type == 2, seen.insert(parent).inserted {
        if folder.guid == firefoxTagsRootGUID { isTagEntry = true }
        if folder.guid == firefoxToolbarRootGUID { isInBar = true }
        if !isFirefoxRootFolder(folder, in: byID) { folders.append(folder.title) }
        parent = folder.parent
      }
      // Tag entries duplicate real bookmarks and would import as one folder per tag.
      guard !isTagEntry else { continue }
      let folderComponents = Array(folders.reversed())
      result.append(
        BrowserImportItem(
          kind: .bookmark, source: .firefox, title: node.title, address: address,
          folder: folderComponents.isEmpty ? nil : folderComponents.joined(separator: " / "),
          folderComponents: folderComponents.isEmpty ? nil : folderComponents, isInBar: isInBar))
    }
    return result
  }
}

private struct FirefoxBookmarkNode {
  let id: Int64
  let type: Int64
  let parent: Int64
  let title: String
  let guid: String?
  let address: String?
}

private func isFirefoxRootFolder(
  _ folder: FirefoxBookmarkNode, in nodes: [Int64: FirefoxBookmarkNode]
) -> Bool {
  if folder.parent == 0 { return true }
  return nodes[folder.parent]?.parent == 0
}

struct BrowserImportAddressCache {
  private var lastAddress: String?
  private var lastAddressIsValid = false

  mutating func accepts(_ address: String) -> Bool {
    guard lastAddress != address else { return lastAddressIsValid }
    lastAddress = address
    lastAddressIsValid = LibraryAddress.destination(address) != nil
    return lastAddressIsValid
  }
}

/// Groups rows read newest first, restoring oldest-first order so the newest title wins.
private func groupedNewestHistory(
  _ newest: (rows: [[String: BrowserImportSQLite.Value]], truncated: Bool),
  source: BrowserImportSource, date: (BrowserImportSQLite.Value) -> Date?
) -> HistoryRead {
  HistoryRead(
    items: groupedHistory(Array(newest.rows.reversed()), source: source, date: date),
    truncated: newest.truncated)
}

private func groupedHistory(
  _ rows: [[String: BrowserImportSQLite.Value]], source: BrowserImportSource,
  date: (BrowserImportSQLite.Value) -> Date?
) -> [BrowserImportItem] {
  var groupIndexes: [String: Int] = [:]
  var groups:
    [(
      address: String, title: String, visits: [Date], needsSort: Bool, lastVisit: Date?
    )] = []
  var addressCache = BrowserImportAddressCache()
  for row in rows {
    guard let address = row["url"]?.string else { continue }
    let existingIndex = groupIndexes[address]
    guard existingIndex != nil || addressCache.accepts(address),
      let rawVisit = row["visit_time"], let visit = date(rawVisit)
    else { continue }
    let index: Int
    if let existingIndex {
      index = existingIndex
    } else {
      index = groups.count
      groupIndexes[address] = index
      groups.append(
        (
          address: address, title: row["title"]?.string ?? "", visits: [], needsSort: false,
          lastVisit: nil
        ))
    }
    let title = row["title"]?.string ?? ""
    if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      groups[index].title = title
    }
    if let lastVisit = groups[index].lastVisit, visit < lastVisit {
      groups[index].needsSort = true
    }
    groups[index].lastVisit = visit
    groups[index].visits.append(visit)
  }
  return groups.compactMap { group in
    guard !group.visits.isEmpty else { return nil }
    let displayTitle: String
    if group.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      displayTitle = URL(string: group.address)?.host() ?? group.address
    } else {
      displayTitle = group.title
    }
    return BrowserImportItem(
      kind: .history, source: source, title: displayTitle, address: group.address,
      visitTimes: group.needsSort ? group.visits.sorted() : group.visits)
  }
}

extension BrowserImportSQLite.Value {
  fileprivate var integer: Int64? {
    if case .integer(let value) = self { return value }
    return nil
  }

  fileprivate var number: Double? {
    switch self {
    case .integer(let value): Double(value)
    case .real(let value): value
    case .text, .null: nil
    }
  }

  var string: String? {
    if case .text(let value) = self { return value }
    return nil
  }
}
