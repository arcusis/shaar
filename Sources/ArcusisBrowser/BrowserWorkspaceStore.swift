// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Observation
import os

/// Something that the user removed is still in a file beside the workspace.
struct SavedCopiesError: Error {}

/// One in-process writer coordinates all normal window models. Native window lifecycle is separate.
@MainActor @Observable
final class BrowserWorkspaceStore {
  private(set) var workspace: BrowserWorkspace
  private(set) var storageNotice: String?
  private(set) var previousExitWasUnclean = false
  private(set) var historyImportWasInterrupted = false
  @ObservationIgnored private var activeHistoryImports = 0
  private(set) var recoverableSessionBackup: WorkspaceFile.SessionBackup?
  @ObservationIgnored private(set) var backupRefresh: Task<Void, Never>?
  @ObservationIgnored private var reviewedBackupGeneration: Int?
  @ObservationIgnored private(set) var stores: [UUID: BrowserStore] = [:]
  @ObservationIgnored private let file: WorkspaceFile?
  @ObservationIgnored private var maySave = true
  @ObservationIgnored private let snapshotScheduler = SnapshotSaveScheduler()
  @ObservationIgnored private var spotlight: ShaarSpotlightIndexer?
  @ObservationIgnored private let faviconCache: FaviconCache?
  @ObservationIgnored let closedTabArchive: ClosedTabArchive?
  /// Up to 5 recently closed regular window records, newest first.
  @ObservationIgnored private(set) var closedWindowRecords: [WorkspaceFile.ClosedWindowRecord] = []
  /// Up to 5 recently closed regular windows, newest first.
  var closedWindows: [WorkspaceWindow] { closedWindowRecords.map(\.window) }
  /// The newest window that Reopen Last Closed Window brings back.
  var lastClosedWindow: WorkspaceWindow? { closedWindowRecords.first?.window }
  /// Only non-nil when the newest saved window was the last regular window when closed.
  var lastClosedRegularWindowForAutoRestore: WorkspaceWindow? {
    guard let newest = closedWindowRecords.first, newest.wasLastRegularWindow else { return nil }
    return newest.window
  }
  /// None for a window from before the start.
  @ObservationIgnored private(set) var lastClosedAt: ContinuousClock.Instant?
  @ObservationIgnored private var dismissedDropID: String?
  @ObservationIgnored var onRestoreSessionBackup: ((WorkspaceFile.SessionBackup) -> Void)?
  @ObservationIgnored private var cachedRecoverableBackup: WorkspaceFile.SessionBackup?
  @ObservationIgnored private var recoverableBackupNeedsRefresh = false
  @ObservationIgnored private var recoverableBackupNeedsBannerUpdate = false
  @ObservationIgnored private var recoverableBackupRefreshGeneration = 0

  init(
    file: WorkspaceFile? = nil, initialSession: BrowserSession = .fresh(),
    faviconCache: FaviconCache? = nil, closedTabArchive: ClosedTabArchive? = nil
  ) throws {
    self.file = file
    self.faviconCache = faviconCache
    self.closedTabArchive = closedTabArchive
    closedWindowRecords = file?.loadLastClosedWindowRecords() ?? []
    dismissedDropID = file?.loadDismissedDropID()
    workspace = try BrowserWorkspace(session: initialSession)
    var isNew = true
    do {
      if let restored = try file?.load() {
        workspace = restored
        isNew = false
      }
    } catch {
      maySave = false
      storageNotice =
        ShellL10n.string(
          "Saved windows could not be restored. The original files are preserved; changes in these temporary windows will not be saved."
        )
    }
    // A store that cannot save leaves the marker alone, so a crash stays visible on the next launch.
    if maySave {
      previousExitWasUnclean = file?.markSessionActive() ?? false
      historyImportWasInterrupted = file?.hasPendingHistoryImport ?? false
    }
    if maySave {
      evaluateLaunchRecoveryBanner()
    } else if file != nil {
      scheduleRecoverableBackupRefresh()
    }
    for window in workspace.windows { attach(window) }
    if isNew && maySave { persistSnapshot() }
  }

  isolated deinit { backupRefresh?.cancel() }

  /// Only the production launch installs a system index. Private windows have no workspace.
  func startSpotlight(_ indexer: ShaarSpotlightIndexer) {
    guard maySave else { return }
    spotlight = indexer
    indexer.schedule(workspace)
  }

  @discardableResult
  func newWindow(from sourceID: UUID? = nil) throws -> UUID {
    let previousTabCount = workspace.totalTabCount
    var updated = workspace
    let id = try updated.addWindow(from: sourceID)
    guard let window = updated.window(id) else { throw WorkspaceError.unknownWindow }
    workspace = updated
    attach(window)
    refreshRecoverableBackupIfTabCountChanged(from: previousTabCount)
    saveAndBroadcast()
    return id
  }

  @discardableResult
  func restoreWindow(
    _ closedWindow: WorkspaceWindow, from sourceID: UUID? = nil, removeFromArchive: Bool = true
  ) throws -> UUID {
    let previousTabCount = workspace.totalTabCount
    var updated = workspace
    let id = try updated.restoreWindow(closedWindow, from: sourceID)
    guard let window = updated.window(id) else { throw WorkspaceError.unknownWindow }
    workspace = updated
    attach(window)
    if removeFromArchive, maySave { closedTabArchive?.remove(window.tabsOfItsOwn.map(\.id)) }
    refreshRecoverableBackupIfTabCountChanged(from: previousTabCount)
    saveAndBroadcast()
    return id
  }

  /// Crash-safe completion for restoring a saved closed window:
  /// (1) flush workspace.json to disk synchronously first; abort if the write fails so no copy is
  ///     lost,
  /// (2) remove the restored entry by window ID from last-closed-window.json,
  /// (3) remove the restored tabs from closedTabArchive last.
  func finishRestoringLastClosedWindow(_ closedWindow: WorkspaceWindow) {
    guard persistSnapshot() else { return }
    removeClosedWindow(id: closedWindow.id)
    if maySave { closedTabArchive?.remove(closedWindow.tabsOfItsOwn.map(\.id)) }
  }

  private func removeClosedWindow(id: UUID) {
    let before = closedWindowRecords.count
    closedWindowRecords.removeAll { $0.window.id == id }
    guard closedWindowRecords.count != before else { return }
    if closedWindowRecords.isEmpty { lastClosedAt = nil }
    if maySave { file?.saveLastClosedWindowRecords(closedWindowRecords) }
  }

  func removeWindow(_ id: UUID) throws {
    capturePreCloseBackup()
    try workspace.removeWindow(id)
    stores[id] = nil
    saveAndBroadcast()
    scheduleRecoverableBackupRefresh()
  }

  /// Capture the pre-close state before the next snapshot can replace it.
  func capturePreCloseBackup(now: Date = Date()) {
    guard maySave, let file else { return }
    let snapshot = workspace
    snapshotScheduler.enqueue { file.saveRollingBackupNow(snapshot, now: now) }
    scheduleRecoverableBackupRefresh()
  }

  func markCleanShutdown() {
    backupRefresh?.cancel()
    backupRefresh = nil
    recoverableBackupNeedsRefresh = false
    recoverableBackupNeedsBannerUpdate = false
    recoverableBackupRefreshGeneration += 1
    reviewedBackupGeneration = nil
    faviconCache?.flush()
    guard maySave else { return }
    file?.markCleanShutdown()
  }

  /// Keeps up to `WorkspaceFile.maxClosedWindows` closed regular windows (newest first) for
  /// Reopen Last Closed Window, and records their tabs in the closed-tab archive. Empty or
  /// pinned-only windows are never recorded and never replace saved windows.
  func recordClosedWindow(
    _ window: WorkspaceWindow,
    wasLastRegularWindow: Bool = true,
    closedAt: ContinuousClock.Instant = .now
  ) {
    guard !window.tabsOfItsOwn.isEmpty else { return }
    if maySave { closedTabArchive?.record(window.tabsOfItsOwn) }
    let record = WorkspaceFile.ClosedWindowRecord(
      window: window, wasLastRegularWindow: wasLastRegularWindow)
    var updated = closedWindowRecords.filter { $0.window.id != window.id }
    if let lastClosedAt, lastClosedAt > closedAt {
      let insertIndex = updated.isEmpty ? 0 : 1
      updated.insert(record, at: insertIndex)
    } else {
      lastClosedAt = closedAt
      updated.insert(record, at: 0)
    }
    saveLastClosedWindowRecords(updated)
  }

  /// Removes and returns the newest closed regular window.
  @discardableResult
  func popLastClosedWindow() -> WorkspaceWindow? {
    guard !closedWindowRecords.isEmpty else { return nil }
    let newest = closedWindowRecords.removeFirst()
    if closedWindowRecords.isEmpty { lastClosedAt = nil }
    if maySave { file?.saveLastClosedWindowRecords(closedWindowRecords) }
    return newest.window
  }

  func saveLastClosedWindowRecords(_ records: [WorkspaceFile.ClosedWindowRecord]) {
    let nonEmpty = Array(
      records.filter { !$0.window.tabsOfItsOwn.isEmpty }.prefix(WorkspaceFile.maxClosedWindows))
    closedWindowRecords = nonEmpty
    if nonEmpty.isEmpty { lastClosedAt = nil }
    guard maySave else { return }
    file?.saveLastClosedWindowRecords(nonEmpty)
  }

  func saveLastClosedWindows(_ windows: [WorkspaceWindow]) {
    saveLastClosedWindowRecords(
      windows.enumerated().map { index, window in
        WorkspaceFile.ClosedWindowRecord(window: window, wasLastRegularWindow: index == 0)
      })
  }

  func saveLastClosedWindow(_ window: WorkspaceWindow?) {
    guard let window else {
      saveLastClosedWindows([])
      return
    }
    guard !window.tabsOfItsOwn.isEmpty else { return }
    saveLastClosedWindows([window])
  }

  /// Re-evaluates whether the visible session recovery banner should be shown after launch
  /// (for example, after auto-restoring the last closed window).
  func reconcileRecoveryBannerAfterLaunch() {
    guard maySave else { return }
    evaluateLaunchRecoveryBanner()
    syncRecoveryBannerToStores()
  }

  private func evaluateLaunchRecoveryBanner() {
    guard let file else {
      recoverableSessionBackup = nil
      return
    }
    let closedTimestamps =
      closedTabArchive?.closedTimestamps(
        since: Date().addingTimeInterval(-WorkspaceFile.protectedBackupRetention)) ?? [:]
    if let sharpDrop = file.sharpDropRecoverableBackup(
      comparedTo: workspace, closedTabTimestamps: closedTimestamps, dismissedID: dismissedDropID)
    {
      recoverableSessionBackup = sharpDrop
      cachedRecoverableBackup = sharpDrop
      return
    }
    if previousExitWasUnclean,
      let crashCandidate = file.bestRecoverableBackup(comparedTo: workspace),
      crashCandidate.id != dismissedDropID
    {
      recoverableSessionBackup = crashCandidate
      cachedRecoverableBackup = crashCandidate
      return
    }
    recoverableSessionBackup = nil
    scheduleRecoverableBackupRefresh()
  }

  func latestRecoverableBackup() -> WorkspaceFile.SessionBackup? {
    backupRefresh?.cancel()
    backupRefresh = nil
    recoverableBackupNeedsRefresh = false
    recoverableBackupRefreshGeneration += 1
    reviewedBackupGeneration = nil
    let candidate = file?.bestRecoverableBackup(comparedTo: workspace)
    cachedRecoverableBackup = candidate
    if recoverableBackupNeedsBannerUpdate {
      recoverableBackupNeedsBannerUpdate = false
      if recoverableSessionBackup != nil {
        recoverableSessionBackup = candidate
        syncRecoveryBannerToStores()
      }
    }
    return candidate
  }

  /// The backup Restore Previous Session uses: the one offered at launch, else the cached best
  /// saved one. Refreshes off the main actor when stale so menu validation never blocks the UI.
  var previousSessionBackup: WorkspaceFile.SessionBackup? {
    if let recoverableSessionBackup { return recoverableSessionBackup }
    if recoverableBackupNeedsRefresh { scheduleRecoverableBackupRefresh() }
    guard let cached = cachedRecoverableBackup else { return nil }
    if cached.tabCount <= workspace.totalTabCount
      || Date().timeIntervalSince(cached.timestamp) > WorkspaceFile.recoveryWindow
    {
      cachedRecoverableBackup = nil
      scheduleRecoverableBackupRefresh()
      return nil
    }
    return cached
  }

  func loadSessionBackup(_ backup: WorkspaceFile.SessionBackup) throws -> BrowserWorkspace {
    guard let file else { throw WorkspaceError.invalidState }
    return try file.loadBackup(at: backup.url)
  }

  /// Reopens every saved window that still has tabs no current window holds through `open`, then
  /// ends the recovery offer and saves if any window opened. Tabs that survived the crash stay
  /// where they are. A failure stops the restore after the windows so far.
  func restoreSession(
    from backup: WorkspaceFile.SessionBackup, opening open: (WorkspaceWindow) throws -> Void
  ) throws {
    let windows = try loadSessionBackup(backup).windows.filter { window in
      !workspace.unrestoredTabs(in: window).isEmpty
    }
    guard !windows.isEmpty else {
      if cachedRecoverableBackup?.id == backup.id { cachedRecoverableBackup = nil }
      dismissSessionRecovery()
      scheduleRecoverableBackupRefresh()
      return
    }
    var opened = 0
    defer {
      if opened > 0 {
        if maySave { file?.removeProtectedBackup(id: backup.id) }
        if dismissedDropID == backup.id {
          dismissedDropID = nil
          if maySave { file?.saveDismissedDropID(nil) }
        }
        if cachedRecoverableBackup?.id == backup.id { cachedRecoverableBackup = nil }
        clearSessionRecoveryBanner()
        persistSnapshot()
        scheduleRecoverableBackupRefresh()
      }
    }
    for window in windows {
      try open(window)
      opened += 1
    }
  }

  func dismissSessionRecovery() {
    if let id = recoverableSessionBackup?.id {
      dismissedDropID = id
      if maySave { file?.saveDismissedDropID(id) }
    }
    clearSessionRecoveryBanner()
  }

  private func clearSessionRecoveryBanner() {
    recoverableBackupNeedsBannerUpdate = false
    recoverableSessionBackup = nil
    syncRecoveryBannerToStores()
  }

  func syncRecoveryBannerToStores() {
    let banner = recoverableSessionBackup
    for store in stores.values {
      store.sessionRecoveryBackup = banner
    }
  }

  func focusWindow(_ id: UUID) throws {
    guard workspace.focusedWindowID != id else { return }
    try workspace.focusWindow(id)
    saveAndBroadcast()
  }

  @discardableResult
  func createProfile(name: String) throws -> UUID {
    try createProfile(BrowserProfile(name: name))
  }

  /// Creates the profile with its chosen identity and color, and optionally gives it a Space, as
  /// one saved change unless open pages of the Space have to leave first.
  @discardableResult
  func createProfile(_ profile: BrowserProfile, assigningSpace spaceID: UUID? = nil) throws -> UUID
  {
    var updated = workspace
    let asksFirst = spaceID.map { !openPages(ofSpace: $0).isEmpty } ?? false
    let id = try updated.createProfile(
      name: profile.name, tint: profile.tint, customRGB: profile.customRGB, symbol: profile.symbol,
      id: profile.id)
    if let spaceID, !asksFirst, try !updated.setSpaceProfile(spaceID, to: id) {
      throw WorkspaceError.invalidState
    }
    workspace = updated
    saveAndBroadcast()
    if let spaceID, asksFirst { _ = try setSpaceProfile(spaceID, to: id) }
    return id
  }

  func renameProfile(_ id: UUID, name: String) throws {
    try workspace.renameProfile(id, name: name)
    saveAndBroadcast()
  }

  func setProfileColor(_ id: UUID, tint: SpaceTint?, customRGB: SpaceRGBColor?) throws {
    try workspace.setProfileColor(id, tint: tint, customRGB: customRGB)
    saveAndBroadcast()
  }

  func setProfileSymbol(_ id: UUID, symbol: String) throws {
    try workspace.setProfileSymbol(id, symbol: symbol)
    saveAndBroadcast()
  }

  /// The open pages of the Space leave first, in every window. If one stays, the Space keeps its
  /// profile, and the pages that ended open again.
  func setSpaceProfile(_ spaceID: UUID, to profileID: UUID) throws -> Bool {
    var updated = workspace
    guard try updated.setSpaceProfile(spaceID, to: profileID) else { return false }
    guard updated == workspace || openPages(ofSpace: spaceID).isEmpty else {
      afterPagesLeave(ofSpace: spaceID) { _ = try? $0.setSpaceProfile(spaceID, to: profileID) }
      return true
    }
    workspace = updated
    saveAndBroadcast()
    return true
  }

  /// Deletes a Space in every window. A page of it that asks whether to leave it can stop that.
  func removeSpace(_ spaceID: UUID) {
    guard openPages(ofSpace: spaceID).isEmpty else {
      return afterPagesLeave(ofSpace: spaceID) { $0.removeSpace(spaceID) }
    }
    _ = stores.values.first?.removeSpace(spaceID)
  }

  /// Makes the change once every open page of the Space has ended, and not at all if one stays.
  private func afterPagesLeave(
    ofSpace spaceID: UUID, _ change: @escaping (BrowserWorkspaceStore) -> Void
  ) {
    let pages = openPages(ofSpace: spaceID)
    Task { [weak self] in
      var (allEnded, open, left) = (true, pages, pages)
      while allEnded, !open.isEmpty {
        for (engine, tabs) in open where allEnded {
          allEnded = await engine.leavePages(tabs) == .ended
        }
        // The user can open another page of the Space while one asks.
        open = self?.openPages(ofSpace: spaceID) ?? []
        left += open
      }
      if allEnded, let self { change(self) }
      for (engine, tabs) in left { engine.pagesHaveLeft(tabs) }
    }
  }

  private func openPages(ofSpace spaceID: UUID) -> [(engine: BrowserEngine, tabs: Set<UUID>)] {
    stores.values.compactMap { store in
      guard let engine = store.engine else { return nil }
      let open = engine.liveTabs.intersection(store.session.pagesThatGo(withSpace: spaceID))
      return open.isEmpty ? nil : (engine, open)
    }
  }

  func deleteProfile(_ id: UUID, movingSpacesTo destinationID: UUID?) throws {
    let previousTabCount = workspace.totalTabCount
    try workspace.deleteProfile(id, movingSpacesTo: destinationID)
    refreshRecoverableBackupIfTabCountChanged(from: previousTabCount)
    saveAndBroadcast()
  }

  /// Deliveries outlive the import sheet and can overlap in different windows. A clean quit can
  /// interrupt them just as a crash can, so only the last delivery clears the marker.
  func beginHistoryImport() {
    activeHistoryImports += 1
    if maySave, activeHistoryImports == 1 { file?.markHistoryImportPending(true) }
  }

  func endHistoryImport() {
    activeHistoryImports -= 1
    if !historyImportWasInterrupted { clearHistoryImportMarkerIfIdle() }
  }

  func acknowledgeInterruptedImport() {
    historyImportWasInterrupted = false
    clearHistoryImportMarkerIfIdle()
  }

  private func clearHistoryImportMarkerIfIdle() {
    if maySave, activeHistoryImports == 0 { file?.markHistoryImportPending(false) }
  }

  /// Adds Spaces and Favorites of another browser to all windows, as one saved change.
  func importSidebar(
    _ parts: [SidebarImportPart], arrivingIn windowID: UUID? = nil
  ) throws -> SidebarImportReceipt {
    let previousTabCount = workspace.totalTabCount
    let receipt = try workspace.importSidebar(parts, arrivingIn: windowID)
    guard !receipt.isEmpty else { return receipt }
    refreshRecoverableBackupIfTabCountChanged(from: previousTabCount)
    saveAndBroadcast()
    return receipt
  }

  /// Takes this import out again, whatever other windows have imported since. Returns the profiles
  /// that it made and that are empty now; their saved data is deleted with them.
  func undoSidebarImport(_ receipt: SidebarImportReceipt) throws -> [UUID] {
    let previousTabCount = workspace.totalTabCount
    try workspace.undoSidebarImport(receipt)
    refreshRecoverableBackupIfTabCountChanged(from: previousTabCount)
    saveAndBroadcast()
    return workspace.emptyProfiles(of: receipt)
  }

  /// Takes a deleted profile out of everything that is kept beside the workspace file.
  func forgetDeletedProfile(_ id: UUID) async throws {
    guard maySave else { return }
    let copies = await updateSavedCopies(
      lastWindowRecords: closedWindowRecords.compactMap { record in
        record.window.withoutProfile(id).map {
          WorkspaceFile.ClosedWindowRecord(
            window: $0, wasLastRegularWindow: record.wasLastRegularWindow)
        }
      },
      archive: { try await $0.remove(profileID: id) },
      copies: { workspace in
        guard workspace.catalog.profiles.contains(where: { $0.id == id }) else { return }
        try workspace.deleteProfile(id, movingSpacesTo: nil)
      })
    guard copies else { throw SavedCopiesError() }
  }

  /// Removes closed tabs from the archive, and applies a change that the workspace already has to
  /// its older copies. The session file of the first versions is deleted.
  /// Each place is tried even if another fails; false says that something is left.
  private func updateSavedCopies(
    lastWindowRecords: [WorkspaceFile.ClosedWindowRecord],
    archive removeFromArchive: @escaping (ClosedTabArchive) async throws -> Void,
    copies change: @escaping @Sendable (inout BrowserWorkspace) throws -> Void
  ) async -> Bool {
    saveLastClosedWindowRecords(lastWindowRecords)
    guard maySave else { return true }
    let expected = Array(
      lastWindowRecords.filter { !$0.window.tabsOfItsOwn.isEmpty }.prefix(
        WorkspaceFile.maxClosedWindows))
    let window = file.map { $0.loadLastClosedWindowRecords() == expected } ?? true
    let archive = await succeeds {
      if let archive = self.closedTabArchive { try await removeFromArchive(archive) }
    }
    let olderCopies = await updateOlderCopies(change)
    let session = await succeeds { try self.file?.removeLegacySession() }
    return window && archive && olderCopies && session
  }

  /// The copy before the last save, and the rolling backups.
  private func updateOlderCopies(
    _ change: @escaping @Sendable (inout BrowserWorkspace) throws -> Void
  ) async -> Bool {
    guard let file else { return true }
    // The first write ends all older ones, the second replaces the copy before the last save.
    let savedTwice = writeSnapshot() && writeSnapshot()
    let changed = await succeeds {
      try await self.snapshotScheduler.perform { try file.changeBackups(change) }
    }
    await refreshRecoverableBackupNow(file: file, updateBanner: recoverableSessionBackup != nil)
    return savedTwice && changed
  }

  private func succeeds(_ work: () async throws -> Void) async -> Bool {
    do {
      try await work()
      return true
    } catch {
      Logger(subsystem: "com.arcusis.browser", category: "workspace").error(
        "A saved copy could not be changed: \(error.localizedDescription, privacy: .private)")
      return false
    }
  }

  /// Forgets the closed tabs of a profile: in the archive, in Recently Closed of each window, in
  /// the window that was closed last, and in the older copies of the workspace. An older copy can
  /// show such a tab open, or an open one at an earlier address.
  func clearClosedTabs(ofProfile profileID: UUID) async throws {
    workspace.clearClosedTabs(ofProfile: profileID)
    saveAndBroadcast()
    let open = workspace.openAddresses
    try await forgetPages(
      archive: { try await $0.remove(profileID: profileID) },
      where: { tab, owner in owner == profileID && open[tab.id] != tab.url })
  }

  /// The same for everything since a moment.
  func clearClosedTabs(ofProfile profileID: UUID, since date: Date) async throws {
    try await forget(.day(date..<Date.distantFuture), ofProfile: profileID)
  }

  /// Forgets a part of the history: closed tabs by their address and time, and in the older copies
  /// also the same pages in other tabs. Nobody knows when a page of an older copy was visited, so
  /// after the deletion of a time only the tabs stay that are open or still among the closed ones.
  func forget(_ deletion: HistoryDeletion, ofProfile profileID: UUID) async throws {
    let archived = try await closedTabArchive?.tabs() ?? []
    let ids = closedTabs(of: deletion, ofProfile: profileID, archived: archived)
    let offered = offeredTabs(after: deletion).subtracting(archived.map(\.id))
    workspace.forgetClosedTabs(ids)
    saveAndBroadcast()
    let open = workspace.openAddresses
    let closed = archived.map(\.closed) + workspace.windows.flatMap(\.session.closedTabs)
    let stillClosed = Dictionary(
      closed.filter { !ids.contains($0.id) }.map { ($0.id, $0.tab.url) },
      uniquingKeysWith: { first, _ in first })
    try await forgetPages(
      keeping: offered, archive: { try await $0.removeNow(ids) },
      where: { tab, owner in
        guard owner == profileID else { return false }
        if ids.contains(tab.id) { return true }
        guard open[tab.id] != tab.url else { return false }
        return deletion.isTime
          ? stillClosed[tab.id] != tab.url : deletion.includes(tab.url.absoluteString)
      })
  }

  /// A closed tab that the archive does not have has no date, so only its address can include it.
  private func closedTabs(
    of deletion: HistoryDeletion, ofProfile profileID: UUID, archived: [ArchivedTab]
  ) -> Set<UUID> {
    let dated = archived.filter { $0.closed.profileID == profileID && deletion.includes($0) }
    let others = workspace.windows.flatMap(\.session.closedTabs).filter {
      $0.profileID == profileID && deletion.includes($0.tab.url.absoluteString)
    }
    return Set(dated.map(\.id)).union(others.map(\.id))
  }

  /// The tabs that Restore Session goes on offering after a crash when a time is deleted: none if
  /// the older copy with them was made in that time.
  private func offeredTabs(after deletion: HistoryDeletion) -> Set<UUID> {
    guard case .day(let times) = deletion, let backup = recoverableSessionBackup,
      !times.contains(backup.timestamp), let saved = try? loadSessionBackup(backup)
    else { return [] }
    return Set(saved.windows.flatMap { workspace.unrestoredTabs(in: $0) }.map(\.id))
  }

  private func forgetPages(
    keeping offered: Set<UUID> = [],
    archive removeFromArchive: @escaping (ClosedTabArchive) async throws -> Void,
    where isForgotten: @escaping @Sendable (BrowserTab, UUID) -> Bool
  ) async throws {
    let removed = await updateSavedCopies(
      lastWindowRecords: closedWindowRecords.compactMap { record in
        record.window.forgettingPages(in: workspace.catalog, where: isForgotten).map {
          WorkspaceFile.ClosedWindowRecord(
            window: $0, wasLastRegularWindow: record.wasLastRegularWindow)
        }
      },
      archive: removeFromArchive,
      copies: { workspace in
        workspace.forgetPages { !offered.contains($0.id) && isForgotten($0, $1) }
      })
    guard removed else { throw SavedCopiesError() }
  }

  var openTabIDs: Set<UUID> {
    Set(workspace.windows.flatMap { $0.session.spaces.flatMap(\.tabs).map(\.id) })
  }

  /// Only the archive knows when a tab was closed, so its rows go last. If the app ends in
  /// between, the next start does it again.
  func forgetTabs(closedBefore date: Date) async throws {
    guard maySave, let closedTabArchive else { return }
    let old = try await closedTabArchive.ids(closedBefore: date)
    guard !old.isEmpty else { return }
    workspace.forgetClosedTabs(old)
    saveAndBroadcast()
    let records = closedWindowRecords.compactMap { record in
      record.window.forgettingPages(in: workspace.catalog) { tab, _ in old.contains(tab.id) }.map {
        WorkspaceFile.ClosedWindowRecord(
          window: $0, wasLastRegularWindow: record.wasLastRegularWindow)
      }
    }
    if records != closedWindowRecords { saveLastClosedWindowRecords(records) }
    try await closedTabArchive.removeNow(old)
  }

  func setGeometry(_ geometry: WorkspaceWindowGeometry, for id: UUID, deferred: Bool = true) throws
  {
    guard workspace.window(id)?.geometry != geometry else { return }
    try workspace.setGeometry(geometry, for: id)
    scheduleSnapshot(deferred: deferred)
  }

  /// Writes synchronously at lifecycle checkpoints: launch, native restoration and quit.
  /// IO failure leaves valid unsaved state live.
  @discardableResult
  func persistSnapshot() -> Bool {
    let saved = writeSnapshot()
    broadcast(excluding: nil)
    return saved
  }

  /// Confirms the current workspace can be written before a destructive profile operation.
  func validateWritableSnapshot() throws {
    try flushSaves()
    guard persistSnapshot() else { throw CocoaError(.fileWriteUnknown) }
  }

  /// Waits until the latest change is on disk. Ordinary changes return before the disk flush.
  func flushSaves() throws {
    defer { closedTabArchive?.flush() }
    do {
      try snapshotScheduler.flush()
      scheduleRecoverableBackupRefresh()
    } catch {
      showSaveResult(failure: error.localizedDescription)
      throw error
    }
  }

  private func attach(_ window: WorkspaceWindow) {
    stores[window.id] = BrowserStore(managedSession: window.session, notice: storageNotice) {
      [weak self] session, deferred in
      guard let self else {
        return ManagedSessionSaveResult(
          session: session, notice: ShellL10n.string("The workspace is unavailable."))
      }
      return self.changed(window.id, session: session, deferred: deferred)
    }
    stores[window.id]?.faviconCache = faviconCache
    if maySave { stores[window.id]?.closedTabArchive = closedTabArchive }
    stores[window.id]?.sessionRecoveryBackup = recoverableSessionBackup
    stores[window.id]?.onRestoreSessionBackup = { [weak self] backup in
      self?.onRestoreSessionBackup?(backup)
    }
    stores[window.id]?.onDismissSessionRecovery = { [weak self] in
      self?.dismissSessionRecovery()
    }
    stores[window.id]?.sharedPinID = { [weak self] tabID in
      self?.workspace.window(window.id)?.pins.first { $0.tabID == tabID }?.pinID
    }
    stores[window.id]?.onSetSpaceProfile = { [weak self] spaceID, profileID in
      guard let self, self.stores[window.id] != nil else { return false }
      return (try? self.setSpaceProfile(spaceID, to: profileID)) ?? false
    }
    stores[window.id]?.onSpaceRemovalImpact = { [weak self] id in
      let spaces =
        self?.workspace.windows.compactMap { $0.session.spaces.first { $0.id == id } } ?? []
      guard let self,
        let definition = self.workspace.catalog.spaces.first(where: { $0.id == id })
      else { return SpaceRemovalImpact(tabs: 0, windows: 0) }
      let isLastProfileSpace =
        self.workspace.catalog.spaces.filter {
          $0.profileID == definition.profileID
        }.count == 1
      let favoritePages =
        isLastProfileSpace
        ? self.workspace.windows.reduce(0) { count, window in
          count
            + window.session.favoritePages.filter {
              window.session.profileID(forTabID: $0.tab.id) == definition.profileID
            }.count
        }
        : 0
      return SpaceRemovalImpact(
        tabs: spaces.reduce(0) { $0 + $1.tabs.count }, windows: spaces.count,
        favoritePages: favoritePages)
    }
    stores[window.id]?.onTransferTabFromAnotherWindow = {
      [weak self]
      sessionID, tabID, sourceSpaceID, destinationSpaceID, beforeTabID, pinned,
      folderID in
      self?.transferTab(
        sessionID, tabID: tabID, from: sourceSpaceID, to: destinationSpaceID, in: window.id,
        before: beforeTabID, pinned: pinned, folderID: folderID) ?? false
    }
  }

  /// A page that is open leaves first, while its tab is still in the old window: the tab moves when
  /// the page has ended, and stays when the page stays.
  private func transferTab(
    _ sourceDragSessionID: UUID, tabID: UUID, from sourceSpaceID: UUID, to destinationSpaceID: UUID,
    in destinationWindowID: UUID, before targetTabID: UUID?, pinned: Bool?, folderID: UUID?
  ) -> Bool {
    guard let destinationStore = stores[destinationWindowID],
      let sourceWindow = workspace.windows.first(where: { window in
        window.id != destinationWindowID
          && window.session.spaces.contains { space in
            space.id == sourceSpaceID && space.tabs.contains { $0.id == tabID }
          }
      }),
      let sourceStore = stores[sourceWindow.id],
      sourceStore.dragSessionID == sourceDragSessionID,
      let sourceSpace = sourceWindow.session.spaces.first(where: { $0.id == sourceSpaceID }),
      let targetSpace = destinationStore.session.spaces.first(where: {
        $0.id == destinationSpaceID
      })
    else { return false }
    guard Self.canTransferTab(sourceStore: sourceStore, destinationStore: destinationStore) else {
      destinationStore.setSidebarNotice(
        ShellL10n.string("Tabs cannot move to or from a private window."))
      return false
    }
    guard let sourceTab = sourceSpace.tabs.first(where: { $0.id == tabID }) else { return false }
    guard !NavigationInput.isTemporaryPageURL(sourceTab.url) else {
      destinationStore.setSidebarNotice(
        ShellL10n.string("Temporary pages cannot move between windows."))
      return false
    }
    guard !sourceTab.isPinned else {
      destinationStore.setSidebarNotice(
        ShellL10n.string("Pinned tabs cannot move between windows."))
      return false
    }
    let destinationFolderIsPinned =
      folderID.flatMap { folderID in
        targetSpace.folders.first(where: { $0.id == folderID })?.isPinned
      } ?? false
    guard pinned != true, !destinationFolderIsPinned else {
      destinationStore.setSidebarNotice(
        ShellL10n.string("Tabs cannot be dropped into the pinned section from another window."))
      return false
    }
    guard sourceSpace.profileID == targetSpace.profileID else {
      destinationStore.setSidebarNotice(
        ShellL10n.string(
          "Tabs can move only between spaces sharing a profile.")
      )
      return false
    }

    var sourceSession = sourceWindow.session
    var destinationSession = destinationStore.session
    guard
      sourceSession.transferTab(
        tabID, from: sourceSpaceID, to: &destinationSession,
        in: destinationSpaceID, before: targetTabID, pinned: pinned, folderID: folderID)
    else { return false }

    var updated = workspace
    do {
      try updated.updateWindow(sourceWindow.id, session: sourceSession)
      try updated.updateWindow(destinationWindowID, session: destinationSession)
      try updated.validate()
    } catch {
      return false
    }

    if let engine = sourceStore.engine, engine.liveTabs.contains(tabID) {
      destinationStore.setSidebarNotice(nil)
      Task { [weak self] in
        let result = await engine.leavePages([tabID], forWindowTransfer: true)
        if result == .ended {
          // The place can be gone by now. The tab goes to the end of the list then.
          let space = destinationStore.session.spaces.first { $0.id == destinationSpaceID }
          let target = space?.tabs.first { $0.id == targetTabID }?.id
          let folder = space?.folders.first { $0.id == folderID }?.id
          _ = self?.transferTab(
            sourceDragSessionID, tabID: tabID, from: sourceSpaceID, to: destinationSpaceID,
            in: destinationWindowID, before: target, pinned: pinned, folderID: folder)
        } else if result == .silent {
          destinationStore.setSidebarNotice(
            ShellL10n.string("This tab could not be moved to this window."))
        }
        engine.pagesHaveLeft([tabID])
      }
      return true
    }

    workspace = updated
    destinationStore.engine?.takeOverUserMute(of: tabID, from: sourceStore.engine)
    // Both session changes can reconcile immediately. Copy the rule before either one runs.
    if sourceStore.engine?.tabEngines[tabID]?.refusesLocalNetwork == true {
      destinationStore.engine?.tabEngines[tabID, default: .init()].refusesLocalNetwork = true
      destinationStore.engine?.tabEngines[tabID]?.localPage =
        sourceStore.engine?.tabEngines[tabID]?.localPage
    }
    sourceStore.applyManagedSession(sourceSession, notice: storageNotice)
    destinationStore.applyManagedSession(destinationSession, notice: storageNotice)
    destinationStore.setSidebarNotice(nil)
    scheduleSnapshot(deferred: false)
    return true
  }

  static func canTransferTab(sourceStore: BrowserStore, destinationStore: BrowserStore)
    -> Bool
  {
    !sourceStore.isPrivate && !destinationStore.isPrivate
  }

  private func changed(_ id: UUID, session: BrowserSession, deferred: Bool)
    -> ManagedSessionSaveResult
  {
    guard stores[id] != nil, let previous = workspace.window(id) else {
      return ManagedSessionSaveResult(
        session: session,
        notice: ShellL10n.string("This window is closed; its changes will not be saved."))
    }
    let previousTabCount = workspace.totalTabCount
    let change: WorkspaceChange
    do {
      change = try workspace.updateWindow(id, session: session)
    } catch {
      // A rejected identity/profile mutation must not reach the native engine.
      return ManagedSessionSaveResult(
        session: previous.session,
        notice: ShellL10n.format(
          "The window change was rejected. %@", arguments: [.string(error.localizedDescription)]))
    }
    if change == .structure {
      refreshRecoverableBackupIfTabCountChanged(
        from: previousTabCount,
        forceRefresh: session.closedTabs.count != previous.session.closedTabs.count)
    }
    scheduleSnapshot(deferred: deferred, change: change)
    if !deferred { broadcast(excluding: id) }
    return ManagedSessionSaveResult(
      session: workspace.window(id)?.session ?? session, notice: storageNotice)
  }

  private func refreshRecoverableBackupIfTabCountChanged(
    from previousTabCount: Int, forceRefresh: Bool = false
  ) {
    let currentTabCount = workspace.totalTabCount
    let hadCached = cachedRecoverableBackup != nil
    if currentTabCount > previousTabCount, let cached = cachedRecoverableBackup,
      cached.tabCount <= currentTabCount
    {
      cachedRecoverableBackup = nil
    }
    if forceRefresh || currentTabCount < previousTabCount
      || (currentTabCount > previousTabCount && hadCached)
    {
      scheduleRecoverableBackupRefresh()
    }
  }

  private func scheduleRecoverableBackupRefresh(afterSave: Bool = false) {
    guard let file else {
      cachedRecoverableBackup = nil
      recoverableBackupNeedsRefresh = false
      recoverableBackupNeedsBannerUpdate = false
      return
    }
    if !afterSave { reviewedBackupGeneration = nil }
    recoverableBackupNeedsRefresh = true
    guard backupRefresh == nil else { return }
    backupRefresh = makeRecoverableBackupRefreshTask(file: file, afterSave: afterSave)
  }

  private func refreshRecoverableBackupNow(file: WorkspaceFile, updateBanner: Bool) async {
    if updateBanner { recoverableBackupNeedsBannerUpdate = true }
    reviewedBackupGeneration = nil
    backupRefresh?.cancel()
    backupRefresh = nil
    backupRefresh = makeRecoverableBackupRefreshTask(file: file, afterSave: false)
    while let task = backupRefresh {
      await task.value
    }
  }

  /// Menu validation must never enumerate or decode the rolling backup ring.
  private func makeRecoverableBackupRefreshTask(file: WorkspaceFile, afterSave: Bool) -> Task<
    Void, Never
  > {
    recoverableBackupNeedsRefresh = false
    recoverableBackupRefreshGeneration += 1
    let generation = recoverableBackupRefreshGeneration
    let previous = afterSave ? reviewedBackupGeneration : nil
    let snapshot = workspace
    return Task { @MainActor [weak self, snapshotScheduler] in
      let result = try? await snapshotScheduler.perform {
        let backupGeneration = file.rollingBackupGeneration
        let candidate =
          backupGeneration == previous
          ? nil : file.bestRecoverableBackup(comparedTo: snapshot)
        return (backupGeneration, candidate)
      }
      guard let self, !Task.isCancelled, self.recoverableBackupRefreshGeneration == generation
      else {
        return
      }
      self.backupRefresh = nil
      if let (backupGeneration, candidate) = result, backupGeneration != previous {
        self.reviewedBackupGeneration = backupGeneration
        self.cachedRecoverableBackup = candidate
        if self.recoverableBackupNeedsBannerUpdate {
          if !self.recoverableBackupNeedsRefresh {
            self.recoverableBackupNeedsBannerUpdate = false
          }
          if self.recoverableSessionBackup != nil {
            self.recoverableSessionBackup = candidate
            self.syncRecoveryBannerToStores()
          }
        }
      }
      if self.recoverableBackupNeedsRefresh {
        self.backupRefresh = self.makeRecoverableBackupRefreshTask(file: file, afterSave: false)
      }
    }
  }

  private func saveAndBroadcast() {
    scheduleSnapshot(deferred: false)
    broadcast(excluding: nil)
  }

  @discardableResult
  private func writeSnapshot() -> Bool {
    guard maySave else { return false }
    faviconCache?.retain(workspace.faviconItemIDs)
    let snapshot = workspace
    do {
      try snapshotScheduler.writeNow { try file?.save(snapshot) }
      storageNotice = nil
      if file != nil, snapshot.totalTabCount > 0 { recoverableBackupNeedsRefresh = true }
      return true
    } catch {
      storageNotice = Self.saveNotice(failure: error.localizedDescription)
      return false
    }
  }

  /// Every change is flushed to disk off the main thread; deferred changes also coalesce. A page
  /// change removes no tab, so it leaves every saved icon in use.
  private func scheduleSnapshot(deferred: Bool, change: WorkspaceChange = .structure) {
    guard maySave else { return }
    spotlight?.schedule(workspace, change: change)
    if change == .structure {
      // A later page-only save can replace this snapshot before it is written.
      backupRefresh?.cancel()
      backupRefresh = nil
      reviewedBackupGeneration = nil
      faviconCache?.retain(workspace.faviconItemIDs)
    }
    guard let file else { return }
    let snapshot = workspace
    let savedTabCount = snapshot.totalTabCount
    snapshotScheduler.schedule(
      deferred: deferred, { try file.save(snapshot) },
      completion: { [weak self] failure in
        guard let self else { return }
        self.showSaveResult(failure: failure)
        if failure == nil,
          self.workspace.totalTabCount < savedTabCount || self.recoverableBackupNeedsRefresh
        {
          self.scheduleRecoverableBackupRefresh(afterSave: true)
        }
      })
  }

  private func showSaveResult(failure: String?) {
    let notice = Self.saveNotice(failure: failure)
    guard storageNotice != notice else { return }
    storageNotice = notice
    broadcast(excluding: nil)
  }

  private static func saveNotice(failure: String?) -> String? {
    failure.map { _ in ShellL10n.string("Window changes could not be saved. Try again.") }
  }

  private func broadcast(excluding sourceID: UUID?) {
    // A native metadata callback can occur during reconciliation. Read each latest
    // record immediately before delivery so an outer broadcast cannot overwrite it.
    for id in Array(stores.keys) where id != sourceID {
      guard let current = workspace.window(id) else { continue }
      stores[id]?.applyManagedSession(current.session, notice: storageNotice)
    }
  }
}

extension BrowserWorkspace {
  /// Saved page IDs by profile: every placeholder can show its last icon at restart.
  fileprivate var faviconItemIDs: [UUID: Set<UUID>] {
    var itemIDs = Dictionary(grouping: catalog.favorites, by: \.profileID)
      .mapValues { Set($0.map(\.id)) }
    for space in catalog.spaces {
      itemIDs[space.profileID, default: []].formUnion(space.tabs.map(\.id))
    }
    for window in windows {
      for space in window.session.spaces {
        itemIDs[space.profileID, default: []].formUnion(space.tabs.map(\.id))
      }
    }
    return itemIDs
  }
}
