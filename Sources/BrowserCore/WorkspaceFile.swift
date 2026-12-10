// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

extension BrowserWorkspace {
  /// Total number of open tabs across all spaces in all windows.
  public var totalTabCount: Int {
    windows.reduce(0) { total, window in
      total + window.session.spaces.reduce(0) { $0 + $1.tabs.count }
    }
  }
}

/// A single writer owns this file. The legacy session is read only when no workspace exists.
public struct WorkspaceFile: Sendable {
  public struct SessionBackup: Identifiable, Sendable, Equatable {
    public let id: String
    public let url: URL
    public let timestamp: Date
    public let windowCount: Int
    public let tabCount: Int

    public init(id: String, url: URL, timestamp: Date, windowCount: Int, tabCount: Int) {
      self.id = id
      self.url = url
      self.timestamp = timestamp
      self.windowCount = windowCount
      self.tabCount = tabCount
    }
  }

  public static let maxRollingBackups = 20
  public static let defaultBackupInterval: TimeInterval = 120
  public static let tabChangeBackupCooldown: TimeInterval = 15

  public let url: URL
  public let legacySessionURL: URL
  private let snapshot: SnapshotFile<BrowserWorkspace>

  public var backupsDirectoryURL: URL {
    url.deletingLastPathComponent().appending(path: "workspace-backups", directoryHint: .isDirectory)
  }

  public var sessionActiveMarkerURL: URL {
    url.deletingLastPathComponent().appending(path: ".session-active")
  }

  public var lastClosedWindowURL: URL {
    url.deletingLastPathComponent().appending(path: "last-closed-window.json")
  }

  public init(url: URL, legacySessionURL: URL) {
    self.url = url
    self.legacySessionURL = legacySessionURL
    snapshot = SnapshotFile(url: url)
  }

  public func load() throws -> BrowserWorkspace? {
    if let workspace = try snapshot.load() { return workspace }
    guard let legacy = try SessionFile(url: legacySessionURL).load() else { return nil }
    return try BrowserWorkspace(session: legacy)
  }

  public func save(_ workspace: BrowserWorkspace) throws {
    try snapshot.save(workspace)
    recordRollingBackupIfNeeded(workspace, force: false)
  }

  /// Forces a rolling backup snapshot immediately (e.g. before removing a closed window).
  public func saveRollingBackupNow(_ workspace: BrowserWorkspace) {
    recordRollingBackupIfNeeded(workspace, force: true)
  }

  /// Marks this session as running on disk. Returns `true` if a previous launch did not shut down
  /// cleanly (the marker was already present).
  @discardableResult
  public func markSessionActive() -> Bool {
    let fm = FileManager.default
    let wasUnclean = fm.fileExists(atPath: sessionActiveMarkerURL.path)
    let directory = sessionActiveMarkerURL.deletingLastPathComponent()
    try? fm.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let payload = Data("\(ProcessInfo.processInfo.processIdentifier)\n".utf8)
    try? writeAtomicPrivate(payload, to: sessionActiveMarkerURL)
    return wasUnclean
  }

  /// Removes the active-session marker during a clean quit.
  public func markCleanShutdown() {
    try? FileManager.default.removeItem(at: sessionActiveMarkerURL)
  }

  /// Persists the most recently closed window so Reopen Last Closed Window survives restarts.
  public func saveLastClosedWindow(_ window: WorkspaceWindow?) {
    let fm = FileManager.default
    guard let window else {
      try? fm.removeItem(at: lastClosedWindowURL)
      return
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? encoder.encode(window) else { return }
    let directory = lastClosedWindowURL.deletingLastPathComponent()
    try? fm.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try? writeAtomicPrivate(data, to: lastClosedWindowURL)
  }

  /// Loads the persisted last-closed window if present and valid.
  public func loadLastClosedWindow() -> WorkspaceWindow? {
    guard let data = try? Data(contentsOf: lastClosedWindowURL),
      let window = try? JSONDecoder().decode(WorkspaceWindow.self, from: data),
      (try? window.session.validate()) != nil
    else { return nil }
    return window
  }

  /// Lists all rolling backups sorted newest-first.
  public func listBackups() -> [SessionBackup] {
    let fm = FileManager.default
    guard let names = try? fm.contentsOfDirectory(atPath: backupsDirectoryURL.path) else {
      return []
    }
    return names
      .compactMap { parseBackup(name: $0) }
      .sorted { $0.timestamp > $1.timestamp }
  }

  /// Decodes and validates a specific rolling backup.
  public func loadBackup(at backupURL: URL) throws -> BrowserWorkspace {
    let data = try Data(contentsOf: backupURL)
    let workspace = try JSONDecoder().decode(BrowserWorkspace.self, from: data)
    try workspace.validate()
    return workspace
  }

  /// Returns the richest recent backup that has strictly more open tabs than `current`.
  public func bestRecoverableBackup(
    comparedTo current: BrowserWorkspace, maxAge: TimeInterval = 24 * 3600, now: Date = Date()
  ) -> SessionBackup? {
    let currentTabs = current.totalTabCount
    let cutoff = now.addingTimeInterval(-maxAge)
    return listBackups()
      .filter { $0.timestamp >= cutoff && $0.tabCount > currentTabs }
      .max { lhs, rhs in
        if lhs.tabCount != rhs.tabCount { return lhs.tabCount < rhs.tabCount }
        return lhs.timestamp < rhs.timestamp
      }
  }

  private func recordRollingBackupIfNeeded(
    _ workspace: BrowserWorkspace, force: Bool, now: Date = Date()
  ) {
    let tabCount = workspace.totalTabCount
    // Shrink-guard: never record an empty 0-tab workspace into the rolling backup ring.
    guard tabCount > 0 else { return }

    let existing = listBackups()
    if !force, let latest = existing.first {
      let age = now.timeIntervalSince(latest.timestamp)
      let tabCountChanged = latest.tabCount != tabCount
      let grew = tabCount > latest.tabCount
      let shouldWrite =
        age >= Self.defaultBackupInterval
        || (grew && age >= 2)
        || (tabCountChanged && age >= Self.tabChangeBackupCooldown)
      guard shouldWrite else { return }
    }

    let fm = FileManager.default
    do {
      try fm.createDirectory(
        at: backupsDirectoryURL, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      let data = try encoder.encode(workspace)
      let epochMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
      let filename = "workspace-\(epochMs)-\(workspace.windows.count)w-\(tabCount)t.json"
      let destination = backupsDirectoryURL.appending(path: filename)
      try writeAtomicPrivate(data, to: destination)
      pruneBackups(now: now)
    } catch {
      // Rolling backups are best-effort; never fail a primary workspace.json save.
    }
  }

  /// Keeps the newest `maxRollingBackups` backups while preserving the richest backup from the
  /// last 24 hours so rapid saves after an unexpected shrink cannot evict the pre-crash session.
  private func pruneBackups(now: Date) {
    let backups = listBackups()
    guard backups.count > Self.maxRollingBackups else { return }

    let cutoff = now.addingTimeInterval(-24 * 3600)
    let richestRecentID =
      backups
      .filter { $0.timestamp >= cutoff }
      .max { lhs, rhs in
        if lhs.tabCount != rhs.tabCount { return lhs.tabCount < rhs.tabCount }
        return lhs.timestamp < rhs.timestamp
      }?
      .id

    var kept = Set(backups.prefix(Self.maxRollingBackups).map(\.id))
    if let richestRecentID, !kept.contains(richestRecentID) {
      if let oldestKept = backups.prefix(Self.maxRollingBackups).last?.id {
        kept.remove(oldestKept)
      }
      kept.insert(richestRecentID)
    }

    let fm = FileManager.default
    for backup in backups where !kept.contains(backup.id) {
      try? fm.removeItem(at: backup.url)
    }
  }

  private func parseBackup(name: String) -> SessionBackup? {
    guard name.hasPrefix("workspace-"), name.hasSuffix(".json") else { return nil }
    let core = name.dropFirst("workspace-".count).dropLast(".json".count)
    let parts = core.split(separator: "-")
    guard parts.count == 3,
      let epochMs = Int64(parts[0]),
      parts[1].hasSuffix("w"), let windowCount = Int(parts[1].dropLast()),
      parts[2].hasSuffix("t"), let tabCount = Int(parts[2].dropLast())
    else { return nil }
    return SessionBackup(
      id: name,
      url: backupsDirectoryURL.appending(path: name),
      timestamp: Date(timeIntervalSince1970: Double(epochMs) / 1000.0),
      windowCount: windowCount,
      tabCount: tabCount)
  }

  private func writeAtomicPrivate(_ data: Data, to destination: URL) throws {
    let dir = destination.deletingLastPathComponent()
    let temp = dir.appending(path: ".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
    let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    var closed = false
    defer { if !closed { close(fd) } }
    do {
      try data.withUnsafeBytes { buffer in
        var offset = 0
        while offset < buffer.count {
          let written = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
          if written < 0 && errno == EINTR { continue }
          guard written > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
          offset += written
        }
      }
      close(fd)
      closed = true
      guard Darwin.rename(temp.path, destination.path) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
    } catch {
      unlink(temp.path)
      throw error
    }
  }
}
