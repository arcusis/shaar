// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation

/// A private copy of the database of another browser. A browser can lock its database for as long
/// as it runs, so the files are copied and only the copy is opened. Nothing is written beside the
/// original.
struct BrowserImportSnapshot {
  /// What was written but is not in the database file yet. SQLite takes it in from the copies.
  static let sidecars = ["-wal", "-journal"]
  static let maximumAttempts = 10
  private static let pauseInMicroseconds: UInt32 = 100_000

  let database: URL

  /// The state of a file, or nil when it does not exist.
  private struct Stamp: Equatable {
    let inode: UInt64
    let size: Int64
    let seconds: Int
    let nanoseconds: Int
  }

  /// Copies until the files did not change meanwhile, so that they belong together.
  init(
    of source: URL, in directory: URL, maximumSize: Int64, didCopy: () -> Void = {}
  ) throws {
    guard let resolved = realpath(directory.path, nil) else {
      throw Self.failure("create snapshot")
    }
    defer { free(resolved) }
    database = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
      .appending(path: "shaar-import-\(UUID().uuidString).sqlite")
    do {
      for attempt in 1...Self.maximumAttempts {
        let before = try Self.stamps(of: source, maximumSize: maximumSize)
        try copyFiles(of: source)
        didCopy()
        if try Self.stamps(of: source, maximumSize: maximumSize) == before { return }
        remove()
        if attempt < Self.maximumAttempts { usleep(Self.pauseInMicroseconds) }
      }
      throw Self.failure("source keeps changing")
    } catch {
      remove()
      throw error
    }
  }

  func remove() {
    for suffix in ["", "-shm"] + Self.sidecars { unlink(database.path + suffix) }
  }

  private func copyFiles(of source: URL) throws {
    try Self.copy(source.path, to: database.path, failure: "invalid source file")
    for suffix in Self.sidecars {
      try Self.copy(
        source.path + suffix, to: database.path + suffix, failure: "invalid source sidecar")
    }
  }

  private static func stamps(of source: URL, maximumSize: Int64) throws -> [Stamp?] {
    guard
      let main = try stamp(source.path, maximumSize: maximumSize, failure: "invalid source file")
    else { throw failure("invalid source file") }
    return try [main]
      + sidecars.map {
        try stamp(source.path + $0, maximumSize: maximumSize, failure: "invalid source sidecar")
      }
  }

  private static func stamp(_ path: String, maximumSize: Int64, failure reason: String) throws
    -> Stamp?
  {
    var info = stat()
    guard lstat(path, &info) == 0 else {
      if errno == ENOENT { return nil }
      throw failure(reason)
    }
    guard isRegular(info), info.st_size <= maximumSize else { throw failure(reason) }
    return Stamp(
      inode: info.st_ino, size: info.st_size, seconds: info.st_mtimespec.tv_sec,
      nanoseconds: info.st_mtimespec.tv_nsec)
  }

  /// A clone is made at once. Where the disk cannot clone, the content is copied. A file that is not
  /// there needs no copy: if it left only now, the comparison of the stamps notices.
  private static func copy(_ source: String, to copy: String, failure reason: String) throws {
    let original = open(source, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard original >= 0 else {
      if errno == ENOENT { return }
      throw failure(reason)
    }
    defer { _ = close(original) }
    var info = stat()
    guard fstat(original, &info) == 0, isRegular(info) else { throw failure(reason) }
    if fclonefileat(original, AT_FDCWD, copy, UInt32(CLONE_NOOWNERCOPY)) == 0 {
      guard chmod(copy, 0o600) == 0 else { throw failure("create snapshot") }
      return
    }
    let target = open(copy, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, mode_t(0o600))
    guard target >= 0 else { throw failure("create snapshot") }
    defer { _ = close(target) }
    guard fcopyfile(original, target, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else {
      throw failure("copy snapshot")
    }
  }

  private static func isRegular(_ info: stat) -> Bool {
    info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG)
  }

  private static func failure(_ reason: String) -> BrowserImport.ImportError {
    .databaseUnavailable(reason)
  }
}
