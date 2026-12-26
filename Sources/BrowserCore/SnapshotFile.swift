// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A saved model that must pass its own invariants before it is written or restored.
public protocol ValidatedSnapshot: Codable, Sendable {
  func validate() throws
}

extension BrowserSession: ValidatedSnapshot {}
extension BrowserWorkspace: ValidatedSnapshot {}

/// A JSON snapshot that survives a crash, SIGKILL or power loss.
///
/// Each save is flushed to permanent storage before an atomic rename, and the replaced file is
/// kept as a last-known-good backup. A primary that fails to decode or validate is moved aside
/// and the backup is restored, so a damaged file never becomes an empty session.
public struct SnapshotFile<Value: ValidatedSnapshot>: Sendable {
  public let url: URL

  public init(url: URL) { self.url = url }

  public var backupURL: URL { url.appendingPathExtension("backup") }
  public var damagedURL: URL { url.appendingPathExtension("damaged") }

  /// Returns nil when neither the primary nor the backup exists. Throws the primary's error when
  /// no valid backup can replace it; both files are then left untouched.
  public func load() throws -> Value? {
    try SnapshotFileLocks.withLocks(for: [url, backupURL, damagedURL]) {
      do {
        if let value = try Self.read(url) { return value }
      } catch {
        guard let backup = try? Self.read(backupURL) else { throw error }
        // The damaged primary must not rotate into the backup on the next save.
        try DurableFileWriter.move(url, to: damagedURL)
        return backup
      }
      return try Self.read(backupURL)
    }
  }

  /// Reads only the primary file, without falling back or moving anything. For verification.
  public func loadPrimary() throws -> Value? {
    try SnapshotFileLocks.withLocks(for: [url]) { try Self.read(url) }
  }

  public func save(_ value: Value) throws {
    try save(value, syncDirectory: DurableFileWriter.flushDirectory)
  }

  /// Inject only the final durability boundary; validation and atomic replacement stay real.
  func save(_ value: Value, syncDirectory: (URL) throws -> Void) throws {
    try SnapshotFileLocks.withLocks(for: [url, backupURL]) {
      try value.validate()
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.withoutEscapingSlashes]
      try DurableFileWriter.replace(
        url, with: encoder.encode(value), backup: backupURL, syncDirectory: syncDirectory)
    }
  }

  private static func read(_ url: URL) throws -> Value? {
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    let value = try JSONDecoder().decode(Value.self, from: Data(contentsOf: url))
    try value.validate()
    return value
  }
}

/// Separate Sendable SnapshotFile values may address the same files, so serialize their reads and
/// replacements by canonical path within this process.
private enum SnapshotFileLocks {
  private static let registry = SnapshotFileLockRegistry()

  static func withLocks<T>(for urls: [URL], _ operation: () throws -> T) rethrows -> T {
    let keys = Set(urls.map(registryKey)).sorted()
    let locks = keys.map { registry.lock(for: $0) }
    for lock in locks { lock.lock() }
    defer {
      for lock in locks.reversed() { lock.unlock() }
    }
    return try operation()
  }

  private static func registryKey(for url: URL) -> String {
    let directory = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
    return directory.appending(path: url.lastPathComponent).standardizedFileURL.path
  }
}

private final class SnapshotFileLockRegistry: @unchecked Sendable {
  private let registryLock = NSLock()
  private var locks: [String: NSLock] = [:]

  func lock(for path: String) -> NSLock {
    registryLock.lock()
    defer { registryLock.unlock() }
    if let lock = locks[path] { return lock }
    let lock = NSLock()
    locks[path] = lock
    return lock
  }
}

/// POSIX file replacement with full device flushes. Owner-only permissions are set at creation.
public enum DurableFileWriter {
  public static func replace(
    _ url: URL, with data: Data, backup: URL,
    syncDirectory: (URL) throws -> Void = flushDirectory
  ) throws {
    let directory = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    removeStaleTemporaryFiles(of: url)
    let temporary = directory.appending(path: ".\(url.lastPathComponent).\(UUID().uuidString).tmp")
    do {
      try writeFlushed(data, to: temporary)
      try rotate(url, into: backup)
      try rename(temporary, to: url)
    } catch {
      unlink(temporary.path)
      throw error
    }
    try syncDirectory(directory)
  }

  /// Writes a flushed owner-only temporary file beside `url`, then renames it into place. The
  /// directory must exist. For files that need no backup rotation.
  package static func writeAtomically(_ data: Data, to url: URL) throws {
    let directory = url.deletingLastPathComponent()
    let temporary = directory.appending(path: ".\(url.lastPathComponent).\(UUID().uuidString).tmp")
    do {
      try writeFlushed(data, to: temporary)
      try rename(temporary, to: url)
    } catch {
      unlink(temporary.path)
      throw error
    }
  }

  static func move(_ source: URL, to destination: URL) throws {
    try restrictToOwner(source, flushing: true)
    try rename(source, to: destination)
    try flushDirectory(source.deletingLastPathComponent())
  }

  private static func restrictToOwner(_ url: URL, flushing: Bool) throws {
    let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
    guard descriptor >= 0 else { throw posixError() }
    defer { close(descriptor) }
    guard fchmod(descriptor, mode_t(0o600)) == 0 else { throw posixError() }
    if flushing { try flush(descriptor) }
  }

  /// One process owns the file and writes serially, so leftovers belong to a killed writer.
  /// An unreadable directory is skipped without a branch of its own: it only happens when the
  /// directory vanishes mid-write, so such a branch would make line coverage timing-dependent.
  static func removeStaleTemporaryFiles(of url: URL) {
    let directory = url.deletingLastPathComponent()
    let prefix = ".\(url.lastPathComponent)."
    if let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
      for name in names where name.hasPrefix(prefix) && name.hasSuffix(".tmp") {
        unlink(directory.appending(path: name).path)
      }
    }
  }

  private static func writeFlushed(_ data: Data, to url: URL) throws {
    let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw posixError() }
    defer { close(descriptor) }
    try data.withUnsafeBytes { buffer in
      var offset = 0
      while offset < buffer.count {
        let written = write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
        if written < 0 && errno == EINTR { continue }
        guard written > 0 else { throw posixError() }
        offset += written
      }
    }
    try flush(descriptor)
  }

  /// The previous primary becomes the backup through a hard link, so a primary always exists.
  private static func rotate(_ url: URL, into backup: URL) throws {
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    let staged = backup.deletingLastPathComponent().appending(
      path: ".\(backup.lastPathComponent).\(UUID().uuidString).tmp")
    guard link(url.path, staged.path) == 0 else { throw posixError() }
    do {
      try restrictToOwner(staged, flushing: false)
      try rename(staged, to: backup)
    } catch {
      unlink(staged.path)
      throw error
    }
  }

  private static func rename(_ source: URL, to destination: URL) throws {
    guard Darwin.rename(source.path, destination.path) == 0 else { throw posixError() }
  }

  public static func flushDirectory(_ directory: URL) throws {
    let descriptor = open(directory.path, O_RDONLY | O_CLOEXEC)
    guard descriptor >= 0 else { throw posixError() }
    defer { close(descriptor) }
    try flush(descriptor)
  }

  /// F_FULLFSYNC reaches the storage device; fsync covers file systems that do not support it.
  private static func flush(_ descriptor: Int32) throws {
    guard fcntl(descriptor, F_FULLFSYNC) != 0 else { return }
    guard fsync(descriptor) == 0 else { throw posixError() }
  }

  private static func posixError() -> Error {
    POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }
}
