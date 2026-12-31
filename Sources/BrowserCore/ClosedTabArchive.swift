// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CSQLite
import Foundation

/// A closed tab with the moment it was closed.
public struct ArchivedTab: Equatable, Identifiable, Sendable {
  public let closed: ClosedBrowserTab
  public let closedAt: Date
  public var id: UUID { closed.id }

  public init(closed: ClosedBrowserTab, closedAt: Date) {
    self.closed = closed
    self.closedAt = closedAt
  }
}

/// Thousands of closed tabs of all windows, in a file of their own beside the workspace.
///
/// The workspace is written again as a whole at every change, so it keeps only the few tabs that
/// each Space closed last. Here a close adds one row, in the background. One process owns the file.
public final class ClosedTabArchive: @unchecked Sendable {
  public static let limitPerSpace = 5_000

  private let url: URL
  private let limitPerSpace: Int
  private let queue = DispatchQueue(label: "browser.closed-tabs", qos: .utility)
  /// Used on `queue` only.
  private var database: OpaquePointer?

  public init(url: URL, limitPerSpace: Int = ClosedTabArchive.limitPerSpace) {
    self.url = url
    self.limitPerSpace = limitPerSpace
  }

  deinit { sqlite3_close(database) }

  /// Waits for every queued write to reach the archive.
  public func flush() {
    queue.sync {}
  }

  /// A failed write loses this entry only; the workspace still holds the tabs closed last.
  public func record(_ closed: ClosedBrowserTab, at date: Date = Date()) {
    record([closed], at: date)
  }

  /// The tabs of a whole window go into the file in one write.
  public func record(_ closed: [ClosedBrowserTab], at date: Date = Date()) {
    guard !closed.isEmpty else { return }
    queue.async { [self] in
      try? insert(closed, at: date)
    }
  }

  public func remove(_ id: UUID) { remove([id]) }

  public func remove(_ ids: [UUID]) {
    guard !ids.isEmpty else { return }
    queue.async { [self] in
      do {
        if try delete(ids) { try purgeDeletedPages() }
      } catch {}
    }
  }

  public func remove(spaceID: UUID) {
    queue.async { [self] in
      do {
        if try delete(spaceID: spaceID) { try purgeDeletedPages() }
      } catch {}
    }
  }

  /// Returns only after the rows are gone from the file.
  public func remove(profileID: UUID) async throws {
    try await perform {
      try $0.delete(profileID: profileID)
      try $0.purgeDeletedPages()
    }
  }

  public func ids(closedBefore date: Date) async throws -> Set<UUID> {
    try await perform {
      try $0.ids(where: "closed_at < ?", [.real(date.timeIntervalSince1970)])
    }
  }

  /// Synchronous lookup of closed-tab timestamps recorded at or after `date`.
  public func closedTimestamps(since date: Date) -> [UUID: Date] {
    queue.sync {
      var result: [UUID: Date] = [:]
      try? run(
        "SELECT id, closed_at FROM closed_tabs WHERE closed_at >= ?",
        [.real(date.timeIntervalSince1970)]
      ) { row in
        guard let raw = sqlite3_column_text(row, 0),
          let id = UUID(uuidString: String(cString: raw))
        else { return }
        result[id] = Date(timeIntervalSince1970: sqlite3_column_double(row, 1))
      }
      return result
    }
  }

  /// Returns only after the rows are gone from the file.
  public func removeNow(_ ids: Set<UUID>) async throws {
    try await perform {
      try $0.delete(ids)
      try $0.purgeDeletedPages()
    }
  }

  /// Every closed tab, the last closed first.
  public func tabs() async throws -> [ArchivedTab] {
    try await perform { archive in
      let decoder = JSONDecoder()
      var tabs: [ArchivedTab] = []
      try archive.run("SELECT closed_at, content FROM closed_tabs ORDER BY closed_at DESC") { row in
        guard let bytes = sqlite3_column_blob(row, 1) else { return }
        let content = Data(bytes: bytes, count: Int(sqlite3_column_bytes(row, 1)))
        guard let closed = try? decoder.decode(ClosedBrowserTab.self, from: content) else { return }
        tabs.append(
          ArchivedTab(
            closed: closed, closedAt: Date(timeIntervalSince1970: sqlite3_column_double(row, 0))))
      }
      _ = sqlite3_wal_checkpoint_v2(
        try archive.opened(), nil, SQLITE_CHECKPOINT_PASSIVE, nil, nil)
      return tabs
    }
  }

  private func insert(_ closed: [ClosedBrowserTab], at date: Date) throws {
    let encoder = JSONEncoder()
    let closedAt = date.timeIntervalSince1970
    try inOneWrite {
      try withPrepared("INSERT OR REPLACE INTO closed_tabs VALUES (?, ?, ?, ?, ?)") { statement in
        for tab in closed {
          try Self.check(sqlite3_reset(statement))
          try Self.check(sqlite3_clear_bindings(statement))
          try Self.execute(
            statement,
            [
              .text(tab.id.uuidString), .text(tab.spaceID.uuidString),
              .text(tab.profileID.uuidString), .real(closedAt),
              .blob(try encoder.encode(tab)),
            ])
        }
      }
    }
  }

  private func inOneWrite(_ work: () throws -> Void) throws {
    try run("BEGIN")
    do {
      try work()
      try run("COMMIT")
    } catch {
      try? run("ROLLBACK")
      throw error
    }
  }

  @discardableResult
  private func delete(_ ids: some Sequence<UUID>) throws -> Bool {
    var iterator = ids.makeIterator()
    guard let first = iterator.next() else { return false }
    let database = try opened()
    var deleted = false
    try inOneWrite {
      try withPrepared("DELETE FROM closed_tabs WHERE id = ?") { statement in
        var current: UUID? = first
        while let id = current {
          try Self.check(sqlite3_reset(statement))
          try Self.check(sqlite3_clear_bindings(statement))
          try Self.execute(statement, [.text(id.uuidString)])
          if sqlite3_changes(database) > 0 { deleted = true }
          current = iterator.next()
        }
      }
    }
    return deleted
  }

  @discardableResult
  private func delete(spaceID: UUID) throws -> Bool {
    let database = try opened()
    try Self.run(
      "DELETE FROM closed_tabs WHERE space = ?", [.text(spaceID.uuidString)], in: database)
    return sqlite3_changes(database) > 0
  }

  private func delete(profileID: UUID) throws {
    try run("DELETE FROM closed_tabs WHERE profile = ?", [.text(profileID.uuidString)])
  }

  /// Writes zeroed pages back to the database file and truncates WAL frames so deleted data is gone
  /// from disk immediately.
  private func purgeDeletedPages() throws {
    try Self.purgeDeletedPages(in: try opened())
  }

  private static func purgeDeletedPages(in database: OpaquePointer) throws {
    try run("PRAGMA incremental_vacuum", in: database)
    var logFrames: Int32 = 0
    var checkpointedFrames: Int32 = 0
    let code = sqlite3_wal_checkpoint_v2(
      database, nil, SQLITE_CHECKPOINT_TRUNCATE, &logFrames, &checkpointedFrames)
    try check(code)
    if logFrames > 0, checkpointedFrames < logFrames {
      throw ClosedTabArchiveError(code: SQLITE_BUSY)
    }
  }

  private func perform<Value: Sendable>(
    _ work: @escaping @Sendable (ClosedTabArchive) throws -> Value
  ) async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
      queue.async { continuation.resume(with: Result { try work(self) }) }
    }
  }
}

// MARK: - SQLite, on the queue

extension ClosedTabArchive {
  private enum Value {
    case text(String)
    case real(Double)
    case blob(Data)
  }

  private static let copied = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

  private func ids(where condition: String, _ values: [Value]) throws -> Set<UUID> {
    var ids = Set<UUID>()
    try run("SELECT id FROM closed_tabs WHERE \(condition)", values) { row in
      guard let text = sqlite3_column_text(row, 0) else { return }
      if let id = UUID(uuidString: String(cString: text)) { ids.insert(id) }
    }
    return ids
  }

  private func withPrepared(_ sql: String, _ work: (OpaquePointer) throws -> Void) throws {
    let database = try opened()
    var prepared: OpaquePointer?
    try Self.check(sqlite3_prepare_v2(database, sql, -1, &prepared, nil))
    guard let statement = prepared else { return }
    defer { sqlite3_finalize(statement) }
    try work(statement)
  }

  private func run(
    _ sql: String, _ values: [Value] = [], row: (OpaquePointer) -> Void = { _ in }
  ) throws {
    try Self.run(sql, values, in: try opened(), row: row)
  }

  private static func run(
    _ sql: String, _ values: [Value] = [], in database: OpaquePointer,
    row: (OpaquePointer) -> Void = { _ in }
  ) throws {
    var prepared: OpaquePointer?
    try check(sqlite3_prepare_v2(database, sql, -1, &prepared, nil))
    guard let statement = prepared else { return }
    defer { sqlite3_finalize(statement) }
    try execute(statement, values, row: row)
  }

  private static func execute(
    _ statement: OpaquePointer, _ values: [Value] = [],
    row: (OpaquePointer) -> Void = { _ in }
  ) throws {
    for (index, value) in values.enumerated() {
      try check(bind(value, to: statement, at: Int32(index + 1)))
    }
    while true {
      switch sqlite3_step(statement) {
      case SQLITE_ROW: row(statement)
      case SQLITE_DONE: return
      case let code: throw ClosedTabArchiveError(code: code)
      }
    }
  }

  private static func bind(_ value: Value, to statement: OpaquePointer, at index: Int32) -> Int32 {
    switch value {
    case .text(let text): sqlite3_bind_text(statement, index, text, -1, copied)
    case .real(let number): sqlite3_bind_double(statement, index, number)
    case .blob(let data):
      data.withUnsafeBytes {
        sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), copied)
      }
    }
  }

  private static func check(_ code: Int32) throws {
    guard code == SQLITE_OK else { throw ClosedTabArchiveError(code: code) }
  }

  private func opened() throws -> OpaquePointer {
    if let database { return database }
    let opened: OpaquePointer
    do {
      opened = try open()
    } catch let error as ClosedTabArchiveError where error.isDamagedFile {
      // Nobody can read it any more, and it would stop every later close from being kept.
      try FileManager.default.removeItem(at: url)
      for suffix in ["-wal", "-shm", "-journal"] {
        _ = Darwin.unlink(url.path + suffix)
      }
      opened = try open()
    }
    database = opened
    return opened
  }

  private func open() throws -> OpaquePointer {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    // Created here, so that only the owner can ever read it, and never through a link. SQLite's
    // own flag against links would also refuse a folder that is reached through one.
    let descriptor = Darwin.open(url.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard descriptor >= 0 else { throw ClosedTabArchiveError(code: SQLITE_CANTOPEN) }
    close(descriptor)
    var handle: OpaquePointer?
    let code = sqlite3_open_v2(
      url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil)
    guard code == SQLITE_OK, let handle else {
      sqlite3_close(handle)
      throw ClosedTabArchiveError(code: code)
    }
    do {
      try Self.check(sqlite3_busy_timeout(handle, 5_000))
      try prepare(handle)
    } catch {
      sqlite3_close(handle)
      throw error
    }
    return handle
  }

  private func prepare(_ database: OpaquePointer) throws {
    // Deleted addresses are overwritten, not only marked as free.
    try Self.run("PRAGMA secure_delete = ON", in: database)
    try Self.run("PRAGMA auto_vacuum = INCREMENTAL", in: database)
    var autoVacuum: Int32 = -1
    try Self.run("PRAGMA auto_vacuum", in: database) { row in
      autoVacuum = sqlite3_column_int(row, 0)
    }
    if autoVacuum == 0 {
      try Self.run("VACUUM", in: database)
    }
    try Self.run("PRAGMA journal_mode = WAL", in: database)
    try Self.run("PRAGMA synchronous = NORMAL", in: database)
    try Self.run(
      """
      CREATE TABLE IF NOT EXISTS closed_tabs (
        id TEXT PRIMARY KEY, space TEXT NOT NULL, profile TEXT NOT NULL,
        closed_at REAL NOT NULL, content BLOB NOT NULL)
      """, in: database)
    try Self.run(
      "CREATE INDEX IF NOT EXISTS closed_tabs_by_space ON closed_tabs (space, closed_at)",
      in: database)
    try Self.run(
      "CREATE INDEX IF NOT EXISTS closed_tabs_by_closed_at ON closed_tabs (closed_at DESC)",
      in: database)
    try Self.run(
      "CREATE INDEX IF NOT EXISTS closed_tabs_by_profile ON closed_tabs (profile, closed_at DESC)",
      in: database)
    try Self.run(
      """
      DELETE FROM closed_tabs WHERE id IN (
        SELECT id FROM (
          SELECT id, ROW_NUMBER() OVER (PARTITION BY space ORDER BY closed_at DESC) AS place
          FROM closed_tabs)
        WHERE place > ?)
      """, [.real(Double(limitPerSpace))], in: database)
    if sqlite3_changes(database) > 0 {
      try Self.purgeDeletedPages(in: database)
    }
  }
}

struct ClosedTabArchiveError: Error {
  let code: Int32
  var isDamagedFile: Bool { [SQLITE_NOTADB, SQLITE_CORRUPT].contains(code & 0xFF) }
}
