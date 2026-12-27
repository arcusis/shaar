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
    public let restorableTabCount: Int

    public init(
      id: String, url: URL, timestamp: Date, windowCount: Int, tabCount: Int,
      restorableTabCount: Int? = nil
    ) {
      self.id = id
      self.url = url
      self.timestamp = timestamp
      self.windowCount = windowCount
      self.tabCount = tabCount
      self.restorableTabCount = restorableTabCount ?? tabCount
    }
  }

  public static let maxRollingBackups = 20
  public static let defaultBackupInterval: TimeInterval = 120
  public static let tabChangeBackupCooldown: TimeInterval = 15
  /// Forced backups this close together with the same window and tab counts are one event, such
  /// as each window closing during quit.
  public static let repeatBackupInterval: TimeInterval = 0.5
  /// How long a backup can be offered for recovery; older backups are deleted.
  public static let recoveryWindow: TimeInterval = 24 * 3600

  public let url: URL
  public let legacySessionURL: URL
  private let snapshot: SnapshotFile<BrowserWorkspace>
  private let backupIndex = BackupIndex()

  /// Read on the snapshot queue to skip rescanning after page-only saves within the cooldown.
  package var rollingBackupGeneration: Int { backupIndex.generation }

  public var backupsDirectoryURL: URL {
    url.deletingLastPathComponent().appending(
      path: "workspace-backups", directoryHint: .isDirectory)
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
    let saved = workspace.withoutTemporaryTabs()
    try snapshot.save(saved)
    recordRollingBackupIfNeeded(saved, force: false)
  }

  /// Forces a rolling backup snapshot immediately (e.g. before removing a closed window).
  public func saveRollingBackupNow(_ workspace: BrowserWorkspace, now: Date = Date()) {
    recordRollingBackupIfNeeded(workspace.withoutTemporaryTabs(), force: true, now: now)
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
    try? DurableFileWriter.writeAtomically(payload, to: sessionActiveMarkerURL)
    return wasUnclean
  }

  /// Only the presence of this file matters. No visits, paths or profile names are saved.
  private var historyImportMarker: URL {
    url.deletingLastPathComponent().appending(path: ".history-import")
  }

  public var hasPendingHistoryImport: Bool {
    FileManager.default.fileExists(atPath: historyImportMarker.path)
  }

  public func markHistoryImportPending(_ pending: Bool) {
    if pending {
      try? DurableFileWriter.writeAtomically(Data(), to: historyImportMarker)
    } else {
      _ = unlink(historyImportMarker.path)
    }
  }

  /// Removes the active-session marker during a clean quit.
  public func markCleanShutdown() {
    try? FileManager.default.removeItem(at: sessionActiveMarkerURL)
  }

  /// Persists the most recently closed window so Reopen Last Closed Window survives restarts.
  public func saveLastClosedWindow(_ window: WorkspaceWindow?) {
    let fm = FileManager.default
    DurableFileWriter.removeStaleTemporaryFiles(of: lastClosedWindowURL)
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
    try? DurableFileWriter.writeAtomically(data, to: lastClosedWindowURL)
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
    return
      names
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

  /// Returns the recent backup with the most unrestored tabs that also had strictly more open
  /// tabs than `current`; the newest wins a tie.
  public func bestRecoverableBackup(
    comparedTo current: BrowserWorkspace, maxAge: TimeInterval = recoveryWindow, now: Date = Date()
  ) -> SessionBackup? {
    let currentTabs = current.totalTabCount
    let cutoff = now.addingTimeInterval(-maxAge)
    let candidates =
      listBackups()
      .filter { $0.timestamp >= cutoff && $0.tabCount > currentTabs }
      .sorted { lhs, rhs in
        if lhs.tabCount != rhs.tabCount { return lhs.tabCount > rhs.tabCount }
        return lhs.timestamp > rhs.timestamp
      }
      .prefix(Self.maxRollingBackups)
    var best: (backup: SessionBackup, unrestored: Int)?
    for backup in candidates {
      // Because tabCount >= restorableTabCount, no remaining candidate can beat best.
      if let currentBest = best {
        if backup.tabCount < currentBest.unrestored
          || (backup.tabCount == currentBest.unrestored
            && backup.timestamp <= currentBest.backup.timestamp)
        {
          break
        }
      }
      guard let workspace = try? loadBackup(at: backup.url) else { continue }
      let unrestored = current.unrestoredTabCount(in: workspace)
      guard unrestored > 0 else { continue }
      if let currentBest = best {
        if unrestored > currentBest.unrestored
          || (unrestored == currentBest.unrestored
            && backup.timestamp > currentBest.backup.timestamp)
        {
          best = (backup, unrestored)
        }
      } else {
        best = (backup, unrestored)
      }
    }
    guard let best else { return nil }
    return SessionBackup(
      id: best.backup.id, url: best.backup.url, timestamp: best.backup.timestamp,
      windowCount: best.backup.windowCount, tabCount: best.backup.tabCount,
      restorableTabCount: best.unrestored)
  }

  /// The backup with the most tabs; the newest wins a tie.
  private static func richest(_ backups: [SessionBackup]) -> SessionBackup? {
    backups.max { lhs, rhs in
      if lhs.tabCount != rhs.tabCount { return lhs.tabCount < rhs.tabCount }
      return lhs.timestamp < rhs.timestamp
    }
  }

  /// Takes something out of every rolling backup, so that no older copy keeps what the user
  /// removed. A backup that cannot be read or changed is deleted. All are tried; the last failure
  /// is thrown at the end.
  public func changeBackups(_ change: (inout BrowserWorkspace) throws -> Void) throws {
    var failure: Error?
    backupIndex.update(loading: listBackups) { backups, lastForcedID in
      lastForcedID = nil
      do { try removeUnfinishedBackups() } catch { failure = error }
      backups = listBackups().compactMap { backup in
        do {
          return try changed(backup, by: change)
        } catch {
          failure = error
          return backup
        }
      }
    }
    if let failure { throw failure }
  }

  /// Deletes what is left of backups whose writer ended before the rename. Call it only while no
  /// backup can be written.
  private func removeUnfinishedBackups() throws {
    let files = FileManager.default
    guard files.fileExists(atPath: backupsDirectoryURL.path) else { return }
    for name in try files.contentsOfDirectory(atPath: backupsDirectoryURL.path)
    where name.hasPrefix(".workspace-") && name.hasSuffix(".tmp") {
      try files.removeItem(at: backupsDirectoryURL.appending(path: name))
    }
  }

  /// The backup after the change, under a name with its new tab count. Nil if it was deleted.
  private func changed(
    _ backup: SessionBackup, by change: (inout BrowserWorkspace) throws -> Void
  ) throws -> SessionBackup? {
    guard let old = try? loadBackup(at: backup.url), let new = try? old.applying(change),
      new.totalTabCount > 0
    else {
      try FileManager.default.removeItem(at: backup.url)
      return nil
    }
    guard new != old else { return backup }
    let written = try writeBackup(new, tabCount: new.totalTabCount, now: backup.timestamp)
    if written.id != backup.id { try FileManager.default.removeItem(at: backup.url) }
    return written
  }

  /// Deletes the session file of the first versions. Everything in it was taken over long ago,
  /// but it stays while the workspace file cannot be read.
  public func removeLegacySession() throws {
    guard try snapshot.loadPrimary() != nil else { throw WorkspaceError.invalidState }
    try SessionFile(url: legacySessionURL).remove()
  }

  private func recordRollingBackupIfNeeded(
    _ workspace: BrowserWorkspace, force: Bool, now: Date = Date()
  ) {
    let tabCount = workspace.totalTabCount
    // Shrink-guard: never record an empty 0-tab workspace into the rolling backup ring.
    guard tabCount > 0 else { return }

    backupIndex.update(loading: listBackups) { backups, lastForcedID in
      let latest = backups.first
      let windowCount = workspace.windows.count
      if force {
        // A queued ordinary save can have the same counts but different tabs or history.
        // Only deduplicate consecutive forced captures.
        if latest?.id == lastForcedID,
          Self.isRepeat(of: latest, windowCount: windowCount, tabCount: tabCount, now: now)
        {
          return
        }
      } else {
        guard Self.isBackupDue(after: latest, tabCount: tabCount, now: now) else { return }
      }
      // Rolling backups are best-effort; never fail a primary workspace.json save.
      guard let written = try? writeBackup(workspace, tabCount: tabCount, now: now) else { return }
      lastForcedID = force ? written.id : nil
      backups.removeAll { $0.id == written.id }
      backups.append(written)
      backups.sort { $0.timestamp > $1.timestamp }
      backups = pruned(backups, now: now)
    }
  }

  private static func isRepeat(
    of latest: SessionBackup?, windowCount: Int, tabCount: Int, now: Date
  ) -> Bool {
    guard let latest else { return false }
    return latest.windowCount == windowCount && latest.tabCount == tabCount
      && now.timeIntervalSince(latest.timestamp) < repeatBackupInterval
  }

  private static func isBackupDue(after latest: SessionBackup?, tabCount: Int, now: Date) -> Bool {
    guard let latest else { return true }
    let age = now.timeIntervalSince(latest.timestamp)
    let tabCountChanged = latest.tabCount != tabCount
    let grew = tabCount > latest.tabCount
    return age >= defaultBackupInterval
      || (grew && age >= 2)
      || (tabCountChanged && age >= tabChangeBackupCooldown)
  }

  private func writeBackup(
    _ workspace: BrowserWorkspace, tabCount: Int, now: Date
  ) throws -> SessionBackup {
    try FileManager.default.createDirectory(
      at: backupsDirectoryURL, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    let epochMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
    let name = "workspace-\(epochMs)-\(workspace.windows.count)w-\(tabCount)t.json"
    try DurableFileWriter.writeAtomically(
      encoder.encode(workspace), to: backupsDirectoryURL.appending(path: name))
    guard let backup = parseBackup(name: name) else { throw WorkspaceError.invalidState }
    return backup
  }

  /// Deletes backups too old to be offered, then keeps the newest `maxRollingBackups` while
  /// preserving the richest one so rapid saves after an unexpected shrink cannot evict the
  /// pre-crash session. Takes and returns backups newest-first.
  private func pruned(_ backups: [SessionBackup], now: Date) -> [SessionBackup] {
    let cutoff = now.addingTimeInterval(-Self.recoveryWindow)
    let recent = backups.filter { $0.timestamp >= cutoff }
    var kept = Array(recent.prefix(Self.maxRollingBackups))
    if let richest = Self.richest(recent), !kept.contains(richest) {
      kept.removeLast()
      kept.append(richest)
    }

    for backup in backups where !kept.contains(backup) {
      try? FileManager.default.removeItem(at: backup.url)
    }
    try? removeUnfinishedBackups()
    return kept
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
}

extension BrowserWorkspace {
  fileprivate func applying(_ change: (inout BrowserWorkspace) throws -> Void) throws
    -> BrowserWorkspace
  {
    var changed = self
    try change(&changed)
    return changed
  }
}

/// Remembers the rolling backup names so a save never lists the backup directory. The directory is
/// read once, on first use; this single writer keeps the list current afterwards.
private final class BackupIndex: @unchecked Sendable {
  private let lock = NSLock()
  private var backups: [WorkspaceFile.SessionBackup]?
  private var lastForcedID: String?
  private var revision = 0

  var generation: Int { lock.withLock { revision } }

  /// Runs `body` on the newest-first backups under the lock and keeps the list it leaves behind.
  func update(
    loading load: () -> [WorkspaceFile.SessionBackup],
    _ body: (inout [WorkspaceFile.SessionBackup], inout String?) -> Void
  ) {
    lock.lock()
    defer { lock.unlock() }
    var current = backups ?? load()
    body(&current, &lastForcedID)
    if current != backups { revision &+= 1 }
    backups = current
  }
}
