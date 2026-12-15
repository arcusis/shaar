// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CSQLite
import Darwin
import Foundation

enum BrowserImportSQLite {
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
    let sourceDescriptor = open(source.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard sourceDescriptor >= 0 else {
      throw BrowserImport.ImportError.databaseUnavailable("invalid source file")
    }
    defer { _ = close(sourceDescriptor) }
    var sourceInfo = stat()
    guard fstat(sourceDescriptor, &sourceInfo) == 0,
      (sourceInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
      sourceInfo.st_size >= 0, sourceInfo.st_size <= maximumSourceSize
    else { throw BrowserImport.ImportError.databaseUnavailable("invalid source file") }
    for suffix in ["-wal", "-shm"] {
      var sidecar = stat()
      let sidecarPath = source.path + suffix
      if lstat(sidecarPath, &sidecar) == 0 {
        guard (sidecar.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), sidecar.st_size >= 0,
          sidecar.st_size <= maximumSourceSize
        else { throw BrowserImport.ImportError.databaseUnavailable("invalid source sidecar") }
      } else if errno != ENOENT {
        throw BrowserImport.ImportError.databaseUnavailable("invalid source sidecar")
      }
    }
    let sourceParent = source.deletingLastPathComponent().path.withCString {
      shaar_realpath_or_original($0)
    }
    let parentPath =
      sourceParent.map { String(cString: $0) } ?? source.deletingLastPathComponent().path
    let sourcePath = URL(fileURLWithPath: parentPath, isDirectory: true)
      .appending(path: source.lastPathComponent).path
    free(sourceParent)
    let resolvedSnapshotDirectory = snapshotDirectory.path.withCString { realpath($0, nil) }
    guard let resolvedSnapshotDirectory else {
      throw BrowserImport.ImportError.databaseUnavailable("create snapshot")
    }
    let temporary = URL(
      fileURLWithPath: String(cString: resolvedSnapshotDirectory), isDirectory: true
    )
    .appending(path: "shaar-import-\(UUID().uuidString).sqlite")
    free(resolvedSnapshotDirectory)
    defer {
      try? FileManager.default.removeItem(at: temporary)
      try? FileManager.default.removeItem(at: URL(filePath: temporary.path + "-wal"))
      try? FileManager.default.removeItem(at: URL(filePath: temporary.path + "-shm"))
    }

    let original = try openSource(at: sourcePath)
    defer { sqlite3_close(original) }
    try configure(original)
    sqlite3_busy_timeout(original, 2_000)

    let temporaryDescriptor = open(temporary.path, O_CREAT | O_EXCL | O_RDWR, mode_t(0o600))
    guard temporaryDescriptor >= 0 else {
      throw BrowserImport.ImportError.databaseUnavailable("create snapshot")
    }
    _ = close(temporaryDescriptor)

    var copy: OpaquePointer?
    guard
      sqlite3_open_v2(
        temporary.path, &copy,
        SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW,
        nil) == SQLITE_OK, let destinationDatabase = copy
    else { throw BrowserImport.ImportError.databaseUnavailable("create snapshot") }
    try verifySnapshotFile(temporary)
    defer {
      if let copy { sqlite3_close(copy) }
    }
    try configure(destinationDatabase)

    let backup = sqlite3_backup_init(destinationDatabase, "main", original, "main")
    let backupResult = backup.map { sqlite3_backup_step($0, -1) } ?? SQLITE_ERROR
    let backupFinished = backup.map(sqlite3_backup_finish) ?? SQLITE_ERROR
    guard backupResult == SQLITE_DONE, backupFinished == SQLITE_OK else {
      throw BrowserImport.ImportError.databaseUnavailable("copy snapshot")
    }
    guard sqlite3_close(destinationDatabase) == SQLITE_OK else {
      throw BrowserImport.ImportError.databaseUnavailable("close snapshot")
    }
    copy = nil

    var snapshot: OpaquePointer?
    guard
      sqlite3_open_v2(
        temporary.path, &snapshot,
        SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW, nil)
        == SQLITE_OK,
      let snapshot
    else { throw BrowserImport.ImportError.databaseUnavailable("open copied snapshot") }
    defer { sqlite3_close(snapshot) }
    try verifySnapshotFile(temporary)
    try configure(snapshot)

    for (queryIndex, query) in queries.enumerated() {
      var statement: OpaquePointer?
      guard sqlite3_prepare_v2(snapshot, query, -1, &statement, nil) == SQLITE_OK,
        let statement
      else { throw BrowserImport.ImportError.databaseUnavailable("prepare query") }
      defer { sqlite3_finalize(statement) }

      let columnCount = Int(sqlite3_column_count(statement))
      let columnNames = (0..<columnCount).map { index -> String? in
        guard let name = sqlite3_column_name(statement, Int32(index)) else { return nil }
        return String(cString: name)
      }
      var result: [[String: Value]] = []
      var stepResult = sqlite3_step(statement)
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
          switch sqlite3_column_type(statement, Int32(index)) {
          case SQLITE_INTEGER:
            row[String(cString: name)] = .integer(sqlite3_column_int64(statement, Int32(index)))
          case SQLITE_FLOAT:
            row[String(cString: name)] = .real(sqlite3_column_double(statement, Int32(index)))
          case SQLITE_TEXT:
            if let value = sqlite3_column_text(statement, Int32(index)) {
              let bytes = Int(sqlite3_column_bytes(statement, Int32(index)))
              row[String(cString: name)] = .text(
                String(decoding: UnsafeBufferPointer(start: value, count: bytes), as: UTF8.self))
            } else {
              row[String(cString: name)] = .null
            }
          default:
            row[String(cString: name)] = .null
          }
        }
        result.append(row)
        stepResult = sqlite3_step(statement)
      }
      guard isTruncated || stepResult == SQLITE_DONE else {
        throw BrowserImport.ImportError.databaseUnavailable("read query")
      }
      if isTruncated { didTruncate(queryIndex) }
      try consume(queryIndex, result)
    }
  }

  private static func verifySnapshotFile(_ url: URL) throws {
    let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else {
      throw BrowserImport.ImportError.databaseUnavailable("invalid snapshot file")
    }
    defer { _ = close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
      info.st_uid == geteuid()
    else { throw BrowserImport.ImportError.databaseUnavailable("invalid snapshot file") }
  }

  static func configure(
    _ database: OpaquePointer,
    enableDefensive: (OpaquePointer) -> Int32 = shaar_sqlite_enable_defensive
  ) throws {
    guard enableDefensive(database) == SQLITE_OK,
      sqlite3_exec(database, "PRAGMA trusted_schema=OFF", nil, nil, nil) == SQLITE_OK
    else { throw BrowserImport.ImportError.databaseUnavailable("configure database") }
    sqlite3_limit(database, SQLITE_LIMIT_LENGTH, 512 * 1024 * 1024)
  }

  static func openSource(at path: String) throws -> OpaquePointer {
    var database: OpaquePointer?
    let result = sqlite3_open_v2(
      path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW, nil)
    guard result == SQLITE_OK, let database else {
      if let database { sqlite3_close(database) }
      throw BrowserImport.ImportError.databaseUnavailable("open source")
    }
    return database
  }
}
