// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CSQLite
import Foundation

enum BrowserImportSQLite {
  private static let busyTimeoutMilliseconds: Int32 = 5_000

  enum Value {
    case integer(Int64)
    case real(Double)
    case text(String)
    case null
  }

  static func rows(
    at source: URL, query: String, limit: Int = 100_000,
    maximumSourceSize: Int64 = 512 * 1024 * 1024
  ) throws -> [[String: Value]] {
    var rows: [[String: Value]] = []
    try read(at: source, queries: [query], limit: limit, maximumSourceSize: maximumSourceSize) {
      _, result in rows = result
    }
    return rows
  }

  /// Reads rows from a query ordered newest first. Reading stops at `limit` instead of failing,
  /// and `truncated` reports whether older rows were left behind.
  static func newestRows(
    at source: URL, query: String, limit: Int = 100_000,
    maximumSourceSize: Int64 = 512 * 1024 * 1024
  ) throws -> (rows: [[String: Value]], truncated: Bool) {
    var rows: [[String: Value]] = []
    var truncated = false
    try read(
      at: source, queries: [query], limit: limit, maximumSourceSize: maximumSourceSize,
      truncatedQueries: [0], didTruncate: { _ in truncated = true },
      consume: { _, result in rows = result })
    return (rows, truncated)
  }

  /// Queries listed in `truncatedQueries` stop at `limit` rows and call `didTruncate`; any other
  /// query that exceeds `limit` throws `tooManyRows`.
  static func read(
    at source: URL, queries: [String], limit: Int = 100_000,
    maximumSourceSize: Int64 = 512 * 1024 * 1024,
    snapshotDirectory: URL = FileManager.default.temporaryDirectory,
    truncatedQueries: Set<Int> = [], didTruncate: (Int) -> Void = { _ in },
    consume: (Int, [[String: Value]]) throws -> Void
  ) throws {
    guard !queries.isEmpty else { return }
    let copy = try BrowserImportSnapshot(
      of: source, in: snapshotDirectory, maximumSize: maximumSourceSize)
    defer { copy.remove() }
    let snapshot = try openSnapshot(at: copy.database.path)
    defer { sqlite3_close_v2(snapshot) }

    for (queryIndex, query) in queries.enumerated() {
      var statement: OpaquePointer?
      defer {
        if let statement { sqlite3_finalize(statement) }
      }
      guard sqlite3_prepare_v2(snapshot, query, -1, &statement, nil) == SQLITE_OK,
        let prepared = statement
      else { throw BrowserImport.ImportError.databaseUnavailable("prepare query") }

      let columnCount = Int(sqlite3_column_count(prepared))
      let columnNames = (0..<columnCount).map { index -> String? in
        guard let name = sqlite3_column_name(prepared, Int32(index)) else { return nil }
        return String(cString: name)
      }
      var result: [[String: Value]] = []
      var stepResult = sqlite3_step(prepared)
      var isTruncated = false
      while stepResult == SQLITE_ROW {
        if result.count >= limit {
          guard truncatedQueries.contains(queryIndex) else {
            throw BrowserImport.ImportError.tooManyRows
          }
          isTruncated = true
          break
        }
        var row: [String: Value] = [:]
        row.reserveCapacity(columnCount)
        for index in 0..<columnCount {
          guard let name = columnNames[index] else { continue }
          let column = Int32(index)
          switch sqlite3_column_type(prepared, column) {
          case SQLITE_INTEGER:
            row[name] = .integer(sqlite3_column_int64(prepared, column))
          case SQLITE_FLOAT:
            row[name] = .real(sqlite3_column_double(prepared, column))
          case SQLITE_TEXT:
            if let value = sqlite3_column_text(prepared, column) {
              let bytes = Int(sqlite3_column_bytes(prepared, column))
              row[name] =
                bytes > 0
                ? .text(
                  String(decoding: UnsafeBufferPointer(start: value, count: bytes), as: UTF8.self))
                : .text("")
            } else {
              row[name] = .null
            }
          default:
            row[name] = .null
          }
        }
        result.append(row)
        stepResult = sqlite3_step(prepared)
      }
      guard isTruncated || stepResult == SQLITE_DONE else {
        throw BrowserImport.ImportError.databaseUnavailable("read query")
      }
      sqlite3_finalize(prepared)
      statement = nil
      if isTruncated { didTruncate(queryIndex) }
      try consume(queryIndex, result)
    }
  }

  static func configure(
    _ database: OpaquePointer,
    enableDefensive: (OpaquePointer) -> Int32 = shaar_sqlite_enable_defensive
  ) throws {
    guard enableDefensive(database) == SQLITE_OK,
      sqlite3_busy_timeout(database, busyTimeoutMilliseconds) == SQLITE_OK,
      sqlite3_exec(
        database,
        "PRAGMA trusted_schema=OFF; PRAGMA locking_mode=EXCLUSIVE; PRAGMA wal_autocheckpoint=0; PRAGMA query_only=ON",
        nil, nil, nil) == SQLITE_OK
    else { throw BrowserImport.ImportError.databaseUnavailable("configure database") }
    sqlite3_limit(database, SQLITE_LIMIT_LENGTH, 512 * 1024 * 1024)
  }

  /// The copy may be written, because SQLite first takes in what waits in the files beside it.
  static func openSnapshot(
    at path: String, enableDefensive: (OpaquePointer) -> Int32 = shaar_sqlite_enable_defensive
  ) throws -> OpaquePointer {
    var database: OpaquePointer?
    let result = sqlite3_open_v2(
      path, &database, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW, nil)
    guard result == SQLITE_OK, let database else {
      if let database { sqlite3_close_v2(database) }
      throw BrowserImport.ImportError.databaseUnavailable("open snapshot")
    }
    do {
      try configure(database, enableDefensive: enableDefensive)
      return database
    } catch {
      sqlite3_close_v2(database)
      throw error
    }
  }
}
