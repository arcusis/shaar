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

  /// Number of ordinary (non-pinned) tabs across all spaces in all windows.
  public var ordinaryTabCount: Int {
    windows.reduce(0) { total, window in
      total + window.session.spaces.reduce(0) { $0 + $1.tabs.filter { !$0.isPinned }.count }
    }
  }

  /// Identifiers of all ordinary (non-pinned) tabs across all spaces in all windows.
  public var ordinaryTabIDs: Set<UUID> {
    Set(
      windows.flatMap { window in
        window.session.spaces.flatMap { space in
          space.tabs.filter { !$0.isPinned }.map(\.id)
        }
      })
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

  public struct ClosedWindowRecord: Codable, Equatable, Sendable {
    public let window: WorkspaceWindow
    public let wasLastRegularWindow: Bool

    public init(window: WorkspaceWindow, wasLastRegularWindow: Bool) {
      self.window = window
      self.wasLastRegularWindow = wasLastRegularWindow
    }
  }

  public static let maxRollingBackups = 20
  public static let maxProtectedBackups = 10
  public static let maxClosedWindows = 5
  public static let sharpDropMinTabs = 5
  public static let protectedBackupRetention: TimeInterval = 7 * 24 * 3600
  public static let defaultBackupInterval: TimeInterval = 120
  public static let tabChangeBackupCooldown: TimeInterval = 15
  /// Forced backups this close together with the same window and tab counts are one event, such
  /// as each window closing during quit.
  public static let repeatBackupInterval: TimeInterval = 0.5
  /// How long a rolling backup can be offered for recovery; older rolling backups are deleted.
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

  /// Pre-drop backups protected for 7 days outside the 20-entry rolling backup ring.
  public var protectedBackupsDirectoryURL: URL {
    url.deletingLastPathComponent().appending(
      path: "workspace-backups-protected", directoryHint: .isDirectory)
  }

  public var dismissedDropURL: URL {
    url.deletingLastPathComponent().appending(path: "dismissed-session-drop.txt")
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

  /// Persists up to `maxClosedWindows` closed regular window records (newest first). Empty or
  /// pinned-only windows are never saved.
  public func saveLastClosedWindowRecords(_ records: [ClosedWindowRecord]) {
    let fm = FileManager.default
    DurableFileWriter.removeStaleTemporaryFiles(of: lastClosedWindowURL)
    let nonEmpty = Array(
      records.filter { !$0.window.tabsOfItsOwn.isEmpty }.prefix(Self.maxClosedWindows))
    guard !nonEmpty.isEmpty else {
      try? fm.removeItem(at: lastClosedWindowURL)
      return
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? encoder.encode(nonEmpty) else { return }
    let directory = lastClosedWindowURL.deletingLastPathComponent()
    try? fm.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try? DurableFileWriter.writeAtomically(data, to: lastClosedWindowURL)
  }

  /// Loads persisted closed window records (newest first). Accepts the current record-array format,
  /// raw window arrays, and the 0.3.7 single-window object format.
  public func loadLastClosedWindowRecords() -> [ClosedWindowRecord] {
    guard let data = try? Data(contentsOf: lastClosedWindowURL) else { return [] }
    let decoder = JSONDecoder()
    let decoded: [ClosedWindowRecord]
    if let records = try? decoder.decode([ClosedWindowRecord].self, from: data) {
      decoded = records
    } else if let list = try? decoder.decode([WorkspaceWindow].self, from: data) {
      decoded = list.enumerated().map { index, window in
        ClosedWindowRecord(window: window, wasLastRegularWindow: index == 0)
      }
    } else if let single = try? decoder.decode(WorkspaceWindow.self, from: data) {
      decoded = [ClosedWindowRecord(window: single, wasLastRegularWindow: true)]
    } else {
      return []
    }
    return Array(
      decoded.filter { record in
        (try? record.window.session.validate()) != nil && !record.window.tabsOfItsOwn.isEmpty
      }.prefix(Self.maxClosedWindows))
  }

  /// Persists up to `maxClosedWindows` closed regular windows (newest first). Empty/pinned-only
  /// windows are never saved.
  public func saveLastClosedWindows(_ windows: [WorkspaceWindow]) {
    saveLastClosedWindowRecords(
      windows.enumerated().map { index, window in
        ClosedWindowRecord(window: window, wasLastRegularWindow: index == 0)
      })
  }

  /// Loads persisted closed windows (newest first).
  public func loadLastClosedWindows() -> [WorkspaceWindow] {
    loadLastClosedWindowRecords().map(\.window)
  }

  /// Single-window convenience wrapper. An empty/pinned-only window never replaces a saved record.
  public func saveLastClosedWindow(_ window: WorkspaceWindow?) {
    guard let window else {
      saveLastClosedWindows([])
      return
    }
    guard !window.tabsOfItsOwn.isEmpty else { return }
    saveLastClosedWindows([window])
  }

  /// Loads the newest persisted last-closed window if present and valid.
  public func loadLastClosedWindow() -> WorkspaceWindow? {
    loadLastClosedWindows().first
  }

  public func loadDismissedDropID() -> String? {
    guard let text = try? String(contentsOf: dismissedDropURL, encoding: .utf8) else { return nil }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  public func saveDismissedDropID(_ id: String?) {
    let fm = FileManager.default
    DurableFileWriter.removeStaleTemporaryFiles(of: dismissedDropURL)
    guard let id, !id.isEmpty else {
      try? fm.removeItem(at: dismissedDropURL)
      return
    }
    let directory = dismissedDropURL.deletingLastPathComponent()
    try? fm.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try? DurableFileWriter.writeAtomically(Data((id + "\n").utf8), to: dismissedDropURL)
  }

  /// Lists all rolling backups sorted newest-first.
  public func listBackups() -> [SessionBackup] {
    listBackups(in: backupsDirectoryURL)
  }

  /// Lists protected pre-drop backups within the 7-day retention window, sorted newest-first.
  public func listProtectedBackups(now: Date = Date()) -> [SessionBackup] {
    let cutoff = now.addingTimeInterval(-Self.protectedBackupRetention)
    return listBackups(in: protectedBackupsDirectoryURL).filter { $0.timestamp >= cutoff }
  }

  /// Removes a protected pre-drop backup once it has been restored.
  public func removeProtectedBackup(id: String) {
    try? FileManager.default.removeItem(at: protectedBackupsDirectoryURL.appending(path: id))
  }

  /// Decodes and validates a specific backup.
  public func loadBackup(at backupURL: URL) throws -> BrowserWorkspace {
    let data = try Data(contentsOf: backupURL)
    let workspace = try JSONDecoder().decode(BrowserWorkspace.self, from: data)
    try workspace.validate()
    return workspace
  }

  /// Whether a drop from `before` ordinary tabs to `after` ordinary tabs is a sharp drop
  /// (>= 5 ordinary tabs AND >= 20% of `before`).
  public static func isSharpDrop(from before: Int, to after: Int) -> Bool {
    let dropped = before - after
    return before > 0 && dropped >= sharpDropMinTabs && dropped * 5 >= before
  }

  /// Returns the newest recoverable backup that has strictly more open tabs than `current` and at
  /// least one unrestored tab. Checks both rolling backups (within `maxAge`) and 7-day protected
  /// pre-drop backups.
  public func bestRecoverableBackup(
    comparedTo current: BrowserWorkspace, maxAge: TimeInterval = recoveryWindow, now: Date = Date()
  ) -> SessionBackup? {
    let currentTabs = current.totalTabCount
    let candidates = combinedBackups(maxAge: maxAge, now: now)
      .filter { $0.tabCount > currentTabs }
    for backup in candidates {
      guard let workspace = try? loadBackup(at: backup.url) else { continue }
      let unrestored = current.unrestoredTabCount(in: workspace)
      guard unrestored > 0 else { continue }
      return SessionBackup(
        id: backup.id, url: backup.url, timestamp: backup.timestamp,
        windowCount: backup.windowCount, tabCount: backup.tabCount,
        restorableTabCount: unrestored)
    }
    return nil
  }

  /// Finds the last sharp drop (>= 5 ordinary tabs AND >= 20%) between consecutive states, where
  /// the missing tabs were not closed by an intentional Shaar command (recorded in
  /// `closedTabTimestamps`), and returns the state directly before that drop. Uses backup filename
  /// tab counts to skip backups that cannot represent a sharp drop without decoding JSON.
  /// Returns nil if no sharp drop occurred or if that exact drop was already dismissed.
  public func sharpDropRecoverableBackup(
    comparedTo current: BrowserWorkspace,
    closedTabTimestamps: [UUID: Date] = [:],
    dismissedID: String? = nil,
    now: Date = Date()
  ) -> SessionBackup? {
    let backups = combinedBackups(maxAge: Self.recoveryWindow, now: now)
    guard !backups.isEmpty else { return nil }
    let intentionallyClosed = Set(closedTabTimestamps.keys)
    let currentOrdinaryIDs = current.ordinaryTabIDs
    let currentTotalTabs = current.totalTabCount
    let currentPinnedTabs = currentTotalTabs - current.ordinaryTabCount

    var newerTabCount = currentTotalTabs
    var newerBackup: SessionBackup?
    var decodedNewer: BrowserWorkspace? = current

    for backup in backups {
      let filenameDropped = backup.tabCount - newerTabCount
      let estimatedBeforeOrdinary = max(0, backup.tabCount - currentPinnedTabs)
      let couldBeSharpDrop =
        filenameDropped >= Self.sharpDropMinTabs
        && (estimatedBeforeOrdinary == 0
          || filenameDropped * 5 >= estimatedBeforeOrdinary)

      if couldBeSharpDrop, let olderWorkspace = try? loadBackup(at: backup.url) {
        let newerWorkspace: BrowserWorkspace?
        if let decoded = decodedNewer {
          newerWorkspace = decoded
        } else if let pending = newerBackup {
          newerWorkspace = try? loadBackup(at: pending.url)
        } else {
          newerWorkspace = current
        }
        if let newerWorkspace {
          let beforeOrdinary = olderWorkspace.ordinaryTabCount
          let afterOrdinary = newerWorkspace.ordinaryTabCount
          if Self.isSharpDrop(from: beforeOrdinary, to: afterOrdinary) {
            let missingIDs = olderWorkspace.ordinaryTabIDs.subtracting(currentOrdinaryIDs)
            let unexpectedMissing = missingIDs.subtracting(intentionallyClosed)
            if Self.isSharpDrop(
              from: beforeOrdinary, to: beforeOrdinary - unexpectedMissing.count)
            {
              if backup.id == dismissedID { return nil }
              let unrestored = current.unrestoredTabCount(in: olderWorkspace)
              if unrestored > 0 {
                return SessionBackup(
                  id: backup.id, url: backup.url, timestamp: backup.timestamp,
                  windowCount: backup.windowCount, tabCount: backup.tabCount,
                  restorableTabCount: unrestored)
              }
            }
          }
        }
        newerTabCount = backup.tabCount
        newerBackup = backup
        decodedNewer = olderWorkspace
      } else {
        newerTabCount = backup.tabCount
        newerBackup = backup
        decodedNewer = nil
      }
    }
    return nil
  }

  /// Takes something out of every rolling and protected backup, so that no older copy keeps what
  /// the user removed. A backup that cannot be read or changed is deleted. All are tried; the last
  /// failure is thrown at the end.
  public func changeBackups(_ change: (inout BrowserWorkspace) throws -> Void) throws {
    var failure: Error?
    backupIndex.update(loading: listBackups) { backups, lastForcedID in
      lastForcedID = nil
      do { try removeUnfinishedBackups(in: backupsDirectoryURL) } catch { failure = error }
      backups = listBackups().compactMap { backup in
        do {
          return try changed(backup, in: backupsDirectoryURL, by: change)
        } catch {
          failure = error
          return backup
        }
      }
      do { try removeUnfinishedBackups(in: protectedBackupsDirectoryURL) } catch { failure = error }
      for backup in listBackups(in: protectedBackupsDirectoryURL) {
        do {
          _ = try changed(backup, in: protectedBackupsDirectoryURL, by: change)
        } catch {
          failure = error
        }
      }
    }
    if let failure { throw failure }
  }

  /// Deletes what is left of backups whose writer ended before the rename.
  private func removeUnfinishedBackups(in directory: URL) throws {
    let files = FileManager.default
    guard files.fileExists(atPath: directory.path) else { return }
    for name in try files.contentsOfDirectory(atPath: directory.path)
    where name.hasPrefix(".workspace-") && name.hasSuffix(".tmp") {
      try files.removeItem(at: directory.appending(path: name))
    }
  }

  /// The backup after the change, under a name with its new tab count. Nil if it was deleted.
  private func changed(
    _ backup: SessionBackup, in directory: URL, by change: (inout BrowserWorkspace) throws -> Void
  ) throws -> SessionBackup? {
    guard let old = try? loadBackup(at: backup.url), let new = try? old.applying(change),
      new.totalTabCount > 0
    else {
      try FileManager.default.removeItem(at: backup.url)
      return nil
    }
    guard new != old else { return backup }
    let written = try writeBackup(
      new, tabCount: new.totalTabCount, now: backup.timestamp, to: directory)
    if written.id != backup.id { try FileManager.default.removeItem(at: backup.url) }
    return written
  }

  /// Deletes the session file of the first versions. Everything in it was taken over long ago,
  /// but it stays while the workspace file cannot be read.
  public func removeLegacySession() throws {
    guard try snapshot.loadPrimary() != nil else { throw WorkspaceError.invalidState }
    try SessionFile(url: legacySessionURL).remove()
  }

  private func listBackups(in directory: URL) -> [SessionBackup] {
    let fm = FileManager.default
    guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else {
      return []
    }
    return
      names
      .compactMap { parseBackup(name: $0, in: directory) }
      .sorted { $0.timestamp > $1.timestamp }
  }

  private func combinedBackups(maxAge: TimeInterval, now: Date) -> [SessionBackup] {
    let rollingCutoff = now.addingTimeInterval(-maxAge)
    let rolling = Array(
      listBackups().filter { $0.timestamp >= rollingCutoff }.prefix(Self.maxRollingBackups))
    let protected = listProtectedBackups(now: now)
    var seen = Set<String>()
    var merged: [SessionBackup] = []
    for backup in (rolling + protected).sorted(by: { $0.timestamp > $1.timestamp }) {
      if seen.insert(backup.id).inserted { merged.append(backup) }
    }
    return merged
  }

  private func recordRollingBackupIfNeeded(
    _ workspace: BrowserWorkspace, force: Bool, now: Date = Date()
  ) {
    let tabCount = workspace.totalTabCount
    let ordinaryCount = workspace.ordinaryTabCount

    backupIndex.update(loading: listBackups) { backups, lastForcedID in
      let latest = backups.first
      // Before pruning or skipping empty saves, protect the pre-drop backup for 7 days if a sharp
      // drop just occurred.
      if let latest, latest.tabCount > ordinaryCount {
        protectIfSharpDrop(latest: latest, afterOrdinaryCount: ordinaryCount, now: now)
      }
      // Shrink-guard: never record an empty 0-tab workspace into the rolling backup ring.
      guard tabCount > 0 else { return }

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
      guard
        let written = try? writeBackup(
          workspace, tabCount: tabCount, now: now, to: backupsDirectoryURL)
      else { return }
      lastForcedID = force ? written.id : nil
      backups.removeAll { $0.id == written.id }
      backups.append(written)
      backups.sort { $0.timestamp > $1.timestamp }
      backups = pruned(backups, now: now)
    }
  }

  private func protectIfSharpDrop(
    latest: SessionBackup, afterOrdinaryCount: Int, now: Date
  ) {
    guard let previousWorkspace = try? loadBackup(at: latest.url) else { return }
    let beforeOrdinary = previousWorkspace.ordinaryTabCount
    guard Self.isSharpDrop(from: beforeOrdinary, to: afterOrdinaryCount) else { return }
    let fm = FileManager.default
    try? fm.createDirectory(
      at: protectedBackupsDirectoryURL, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let destination = protectedBackupsDirectoryURL.appending(path: latest.id)
    if !fm.fileExists(atPath: destination.path), let data = try? Data(contentsOf: latest.url) {
      try? DurableFileWriter.writeAtomically(data, to: destination)
    }
    pruneProtectedBackups(now: now)
  }

  private func pruneProtectedBackups(now: Date) {
    let cutoff = now.addingTimeInterval(-Self.protectedBackupRetention)
    let all = listBackups(in: protectedBackupsDirectoryURL)
    let recent = all.filter { $0.timestamp >= cutoff }
    let kept = Set(recent.prefix(Self.maxProtectedBackups).map(\.id))
    for backup in all where !kept.contains(backup.id) {
      try? FileManager.default.removeItem(at: backup.url)
    }
    try? removeUnfinishedBackups(in: protectedBackupsDirectoryURL)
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
    _ workspace: BrowserWorkspace, tabCount: Int, now: Date, to directory: URL
  ) throws -> SessionBackup {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    let epochMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
    let name = "workspace-\(epochMs)-\(workspace.windows.count)w-\(tabCount)t.json"
    try DurableFileWriter.writeAtomically(
      encoder.encode(workspace), to: directory.appending(path: name))
    guard let backup = parseBackup(name: name, in: directory) else {
      throw WorkspaceError.invalidState
    }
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
    try? removeUnfinishedBackups(in: backupsDirectoryURL)
    return kept
  }

  /// The backup with the most tabs; the newest wins a tie.
  private static func richest(_ backups: [SessionBackup]) -> SessionBackup? {
    backups.max { lhs, rhs in
      if lhs.tabCount != rhs.tabCount { return lhs.tabCount < rhs.tabCount }
      return lhs.timestamp < rhs.timestamp
    }
  }

  private func parseBackup(name: String, in directory: URL) -> SessionBackup? {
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
      url: directory.appending(path: name),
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
