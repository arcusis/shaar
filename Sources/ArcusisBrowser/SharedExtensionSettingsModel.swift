// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import Observation
import ShaarEngineABI

struct ShaarRuntimeExtensionsTransport: ShaarExtensionsTransport {
  private final class RuntimeBox: @unchecked Sendable {
    let runtime: ARCChromiumRuntime
    init(_ runtime: ARCChromiumRuntime) { self.runtime = runtime }
  }

  /// `SHAAR_UNSUPPORTED_CAPABILITY`: the loaded engine does not implement the operation.
  private static let unsupportedCapabilityCode = 15

  private let box: RuntimeBox

  init(runtime: ARCChromiumRuntime) {
    self.box = RuntimeBox(runtime)
  }

  func submitExtensions(
    profileID: UUID, operation: ShaarExtensionsOperation, arguments: Data
  ) async throws -> Data {
    try await withCheckedThrowingContinuation { continuation in
      let runtime = box.runtime
      DispatchQueue.main.async {
        runtime.loadProfileID(profileID.uuidString) { loadError in
          if let loadError {
            continuation.resume(throwing: loadError)
            return
          }
          runtime.submitExtensionsOperation(
            operation.rawValue, profileID: profileID.uuidString, argumentsJSON: arguments
          ) { data, code in
            if code == 0, let data {
              continuation.resume(returning: data)
            } else if code == Self.unsupportedCapabilityCode {
              continuation.resume(throwing: ShaarExtensionsAdapterError.unsupportedEngine)
            } else {
              continuation.resume(
                throwing: ShaarExtensionsAdapterError.invalidResponse(
                  "engine extension operation \(operation.rawValue) failed with code \(code)"))
            }
          }
        }
      }
    }
  }
}

struct SharedExtensionProfileState: Equatable {
  let name: String
  let enabled: Bool?
  let pending: Bool
  let failed: Bool
  /// The profile removed this global extension on purpose; reconcile leaves it removed.
  var optedOut = false
}

struct SharedExtensionSettingsRow: Identifiable, Equatable {
  let id: String
  let name: String
  let version: String
  let profiles: [UUID: SharedExtensionProfileState]
}

enum GlobalExtensionError: Error, Equatable {
  case notInstalled
  case notFromWebStore
  /// The extension is no longer global, but some profiles still hold a copy.
  case removalIncomplete
}

/// The global extension catalog as the browser UI sees it: one row per global extension with each
/// profile's native enable state, plus the one browser-wide toolbar pin list. A global extension is
/// an explicit choice (`promote`); installing from the Web Store never adds to it.
@MainActor @Observable
final class SharedExtensionSettingsModel {
  private let home: ShaarExtensionHome
  private let adapter: ShaarExtensionsAdapter
  private let profileNames: @MainActor () -> [UUID: String]
  private var pending: [String: Set<UUID>] = [:]
  private var failed: [String: Set<UUID>] = [:]
  private var reloadID = UUID()
  /// Each profile's installed extensions as of its last list, so refreshing one profile never
  /// has to list the others.
  private var installed: [UUID: [String: ShaarExtensionSummary]] = [:]
  private var listTickets: [UUID: UUID] = [:]
  private var optOuts: [String: Set<UUID>] = [:]
  private var reconcileIDs: [UUID: UUID] = [:]
  /// How many install results the engine reported per extension and profile. An install request
  /// notes the counts before it starts, so its "queued" reply cannot undo a result that arrived
  /// first and put the profile back to "Installing…".
  private var installResultCounts: [String: [UUID: Int]] = [:]
  private var engineKnowsGlobalIDs = false
  @ObservationIgnored private var pinWrite: Task<Void, Never>?
  @ObservationIgnored private var engineScopeChange: Task<Void, Never>?
  @ObservationIgnored private var pinWritesInFlight = 0
  private(set) var rows: [SharedExtensionSettingsRow] = []
  private(set) var error: String?
  private(set) var globalIDs: Set<String> = []
  /// Browser-wide pins in toolbar order. Shown by every profile that has the extension.
  private(set) var pinnedIDs: [String] = []

  init(
    home: ShaarExtensionHome, adapter: ShaarExtensionsAdapter,
    profiles: @escaping @MainActor () -> [UUID: String]
  ) {
    self.home = home
    self.adapter = adapter
    self.profileNames = profiles
  }

  static func make(
    runtime: ARCChromiumRuntime, dataDirectory: URL, workspace: BrowserWorkspaceStore,
    preferences: BrowserPreferencesStore
  ) -> SharedExtensionSettingsModel? {
    guard runtime is ARCShaarRuntime else { return nil }
    let adapter = ShaarExtensionsAdapter(shaar: ShaarRuntimeExtensionsTransport(runtime: runtime))
    let fileURL = dataDirectory.appending(path: "shared-extensions.json")
    guard let home = try? ShaarExtensionHome(fileURL: fileURL, adapter: adapter) else { return nil }
    let model = SharedExtensionSettingsModel(
      home: home, adapter: adapter,
      profiles: { [weak workspace] in
        guard let workspace else { return [:] }
        return Dictionary(
          uniqueKeysWithValues: workspace.workspace.catalog.profiles.map { ($0.id, $0.name) })
      })
    runtime.onSharedExtensionInstallFinished = { [weak model] profileID, extensionID, installed in
      guard let model, let profile = UUID(uuidString: profileID) else { return }
      // Record the result now, so an install reply still on its way sees it.
      model.recordInstallResult(extensionID: extensionID, profileID: profile, installed: installed)
      Task { await model.showInstallResult(profileID: profile) }
    }
    Task { await model.loadCatalog(adoptingProfilePins: preferences.allPinnedExtensionIDs()) }
    return model
  }

  func isGlobal(_ extensionID: String) -> Bool { globalIDs.contains(extensionID) }

  /// Profiles that hold a copy of a global extension, as of the last reload.
  func profileIDsWithExtension(_ extensionID: String) -> [UUID] {
    guard let row = rows.first(where: { $0.id == extensionID }) else { return [] }
    return row.profiles.filter { $0.value.enabled != nil }.map(\.key)
  }

  /// Reads the catalog file so toolbars know which extensions are global and pinned.
  /// `adoptingProfilePins` carries pins saved per profile by earlier versions; a catalog that
  /// predates global pins takes them once.
  func loadCatalog(adoptingProfilePins legacyPins: [String]? = nil) async {
    if let legacyPins { try? await home.adoptLegacyPins(legacyPins) }
    applyCatalog(await home.snapshot)
  }

  private func applyCatalog(_ snapshot: ShaarExtensionCatalogSnapshot) {
    globalIDs = Set(snapshot.ids)
    optOuts = snapshot.optOuts
    // A pin the user just changed is already shown; the file catches up when the write lands.
    if pinWritesInFlight == 0 { pinnedIDs = snapshot.pinned }
  }

  static func sortedRows(
    _ rows: [SharedExtensionSettingsRow], language: BrowserLanguage = .currentLaunchLanguage
  ) -> [SharedExtensionSettingsRow] {
    let locale = Locale(identifier: language.localeIdentifier)
    return rows.sorted { lhs, rhs in
      let order = lhs.name.compare(
        rhs.name, options: [.caseInsensitive, .diacriticInsensitive, .numeric], locale: locale)
      return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
    }
  }

  /// Lists every profile. Use `refresh(profileID:)` when only one profile changed.
  func reload() async {
    let request = UUID()
    reloadID = request
    let names = profileNames()
    let catalog = await home.snapshot
    guard reloadID == request, !Task.isCancelled else { return }
    applyCatalog(catalog)
    error = nil
    installed = installed.filter { names[$0.key] != nil }
    for profileID in names.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
      await listInstalled(profileID: profileID)
      guard reloadID == request, !Task.isCancelled else { return }
    }
    rebuildRows(ids: catalog.ids, names: names)
  }

  /// Lists only `profileID` and rebuilds the rows from the other profiles' last results, so a
  /// reconcile does not load every profile.
  func refresh(profileID: UUID) async {
    let names = profileNames()
    let catalog = await home.snapshot
    guard !Task.isCancelled else { return }
    applyCatalog(catalog)
    await listInstalled(profileID: profileID)
    guard !Task.isCancelled else { return }
    rebuildRows(ids: catalog.ids, names: names)
  }

  /// A newer list of the same profile wins, so a slow older answer cannot replace it.
  private func listInstalled(profileID: UUID) async {
    let ticket = UUID()
    listTickets[profileID] = ticket
    do {
      let list = try await adapter.list(profileID: profileID)
      guard listTickets[profileID] == ticket, !Task.isCancelled else { return }
      installed[profileID] = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
    } catch {
      guard listTickets[profileID] == ticket, !Task.isCancelled else { return }
      self.error = SettingsL10n.string("Could not load extensions. Try again.")
    }
  }

  private func rebuildRows(ids: [String], names: [UUID: String]) {
    rows = Self.sortedRows(ids.map { row(for: $0, names: names) })
  }

  private func row(for id: String, names: [UUID: String]) -> SharedExtensionSettingsRow {
    var known: ShaarExtensionSummary?
    var profiles: [UUID: SharedExtensionProfileState] = [:]
    for (profileID, name) in names {
      let item = installed[profileID]?[id]
      known = known ?? item
      profiles[profileID] = profileState(
        id: id, profileID: profileID, name: name, installedItem: item)
    }
    return SharedExtensionSettingsRow(
      id: id, name: known?.name ?? id, version: known?.version ?? "", profiles: profiles)
  }

  private func profileState(
    id: String, profileID: UUID, name: String, installedItem: ShaarExtensionSummary?
  ) -> SharedExtensionProfileState {
    func state(
      enabled: Bool? = nil, pending: Bool = false, failed: Bool = false, optedOut: Bool = false
    ) -> SharedExtensionProfileState {
      SharedExtensionProfileState(
        name: name, enabled: enabled, pending: pending, failed: failed, optedOut: optedOut)
    }
    if let installedItem {
      pending[id]?.remove(profileID)
      failed[id]?.remove(profileID)
      return state(enabled: installedItem.enabled)
    }
    if optOuts[id]?.contains(profileID) == true { return state(optedOut: true) }
    if pending[id]?.contains(profileID) == true { return state(pending: true) }
    if failed[id]?.contains(profileID) == true { return state(failed: true) }
    return state()
  }

  func recordApprovedInstall(id: String, version: String) async throws -> ShaarSharedInstallResult {
    let counts = installResultCounts
    let result = try await home.recordApprovedInstall(
      id, approvedVersion: version, profileIDs: Array(profileNames().keys))
    let finished = profilesWithInstallResult(id, since: counts)
    pending[id] = result.pending.subtracting(finished)
    failed[id] = result.failed.subtracting(finished)
      .union(failed[id, default: []].intersection(finished))
    await reload()
    return result
  }

  /// Profiles whose install of `id` finished after `counts` was taken.
  private func profilesWithInstallResult(
    _ id: String, since counts: [String: [UUID: Int]]
  ) -> Set<UUID> {
    let now = installResultCounts[id] ?? [:]
    let before = counts[id] ?? [:]
    return Set(now.keys.filter { now[$0] != before[$0] })
  }

  /// Make an extension global: share its storage, install it in every regular profile and manage it
  /// from the catalog. `profileID` is the profile the user acted in; its installed copy defines
  /// the approved version and seeds the shared storage. A pinned extension becomes globally pinned.
  func promote(
    extensionID: String, from profileID: UUID, pinned: Bool
  ) async throws {
    try await serializingEngineScopeChange { [self] in
      try await performPromote(extensionID: extensionID, from: profileID, pinned: pinned)
    }
  }

  private func performPromote(
    extensionID: String, from profileID: UUID, pinned: Bool
  ) async throws {
    let installed = try await adapter.list(profileID: profileID)
    guard let item = installed.first(where: { $0.id == extensionID }) else {
      throw GlobalExtensionError.notInstalled
    }
    guard item.fromWebStore else { throw GlobalExtensionError.notFromWebStore }
    let previous = await home.snapshot.ids
    // Storage first: other profiles must find the shared copy before their own install runs.
    try await applyEngineGlobalSet(
      from: profileID, change: .promote(extensionID), ids: previous + [extensionID])
    do {
      _ = try await recordApprovedInstall(id: extensionID, version: item.version)
    } catch {
      await restoreEngineGlobalSet(from: profileID, ids: previous)
      throw error
    }
    if pinned { setPinned(extensionID, pinned: true) }
    await flushPins()
    ExtensionManagerModel.refreshInstalled()
  }

  /// Make an extension profile-only again: the engine copies its shared storage into every loaded
  /// profile that has the extension (so each stays signed in), then the extension leaves the
  /// catalog and loses its shared pin. Every profile keeps the copy it already has, but the browser
  /// stops installing or syncing it, so profiles that never had it do not get it and the user
  /// manages each remaining copy on its own. `profileID` is only the profile the user acted in;
  /// it need not have the extension. A copy that fails leaves the extension global.
  func demote(extensionID: String, from profileID: UUID) async throws {
    try await serializingEngineScopeChange { [self] in
      try await performDemote(extensionID: extensionID, from: profileID)
    }
  }

  private func performDemote(extensionID: String, from profileID: UUID) async throws {
    await flushPins()
    let previous = await home.snapshot.ids
    try await applyEngineGlobalSet(
      from: profileID, change: .demote(extensionID), ids: previous.filter { $0 != extensionID })
    do { try await home.removeApprovedInstall(extensionID) } catch {
      await restoreEngineGlobalSet(from: profileID, ids: previous)
      throw error
    }
    pending[extensionID] = nil
    failed[extensionID] = nil
    await reload()
  }

  /// Tell the engine the global ID set once per session so it routes storage before the first
  /// extension runs. Failures are retried by the next reconcile.
  private func syncEngineGlobalIDs(from profileID: UUID) async {
    try? await serializingEngineScopeChange { [self] in
      await performEngineSync(from: profileID)
    }
  }

  private func performEngineSync(from profileID: UUID) async {
    guard !engineKnowsGlobalIDs else { return }
    let ids = await home.snapshot.ids
    do {
      try await applyEngineGlobalSet(from: profileID, change: .sync, ids: ids)
      engineKnowsGlobalIDs = true
    } catch {
      engineKnowsGlobalIDs = false
    }
  }

  /// Promote, demote and the startup sync each read the catalog and then tell the engine its new
  /// global set. They run one at a time in call order, so every one reads the catalog only after
  /// the previous one finished and the engine's set cannot fall behind the catalog.
  private func serializingEngineScopeChange(
    _ change: @escaping @MainActor () async throws -> Void
  ) async throws {
    let previous = engineScopeChange
    let current = Task { @MainActor in
      await previous?.value
      try await change()
    }
    engineScopeChange = Task { _ = await current.result }
    try await current.value
  }

  /// Engines without shared global storage have nothing to move, so they count as success.
  private func applyEngineGlobalSet(
    from profileID: UUID, change: ShaarGlobalExtensionChange, ids: [String]
  ) async throws {
    do {
      try await adapter.setGlobalExtensions(profileID: profileID, change: change, ids: ids)
    } catch ShaarExtensionsAdapterError.unsupportedEngine {
      return
    }
  }

  /// Puts the engine's set back after a catalog write failed. The next reconcile repairs it if
  /// this also fails, because the catalog is the source of truth.
  private func restoreEngineGlobalSet(from profileID: UUID, ids: [String]) async {
    do {
      try await applyEngineGlobalSet(from: profileID, change: .sync, ids: ids)
    } catch {
      engineKnowsGlobalIDs = false
    }
  }

  /// Pin or unpin a global extension for every profile at once. Applies immediately so all
  /// toolbars update, then saves in call order.
  func setPinned(_ extensionID: String, pinned: Bool) {
    guard isGlobal(extensionID) else { return }
    var ids = pinnedIDs.filter { $0 != extensionID }
    if pinned { ids.append(extensionID) }
    guard ids != pinnedIDs else { return }
    pinnedIDs = ids
    let previousWrite = pinWrite
    pinWritesInFlight += 1
    pinWrite = Task { [home] in
      await previousWrite?.value
      do { try await home.setPinned(ids) } catch { await pinSaveFailed() }
      pinWritesInFlight -= 1
    }
  }

  /// A pin that did not reach the catalog file must not stay on screen. Later writes carry the
  /// full pin list, so only the last failed write restores the saved pins.
  private func pinSaveFailed() async {
    error = SettingsL10n.string("Could not update the extension. Try again.")
    let saved = await home.snapshot
    if pinWritesInFlight <= 1 { pinnedIDs = saved.pinned }
  }

  func flushPins() async {
    await pinWrite?.value
    await loadCatalog()
  }

  func reconcile(profileID: UUID) async {
    guard !Task.isCancelled else { return }
    let request = UUID()
    reconcileIDs[profileID] = request
    await syncEngineGlobalIDs(from: profileID)
    guard reconcileIDs[profileID] == request, !Task.isCancelled else { return }
    let counts = installResultCounts
    let details = await home.reconcileDetails(profileID: profileID)
    guard reconcileIDs[profileID] == request, !Task.isCancelled else { return }
    for (id, result) in details
    where !profilesWithInstallResult(id, since: counts).contains(profileID) {
      pending[id, default: []].subtract([profileID])
      failed[id, default: []].subtract([profileID])
      pending[id, default: []].formUnion(result.pending)
      failed[id, default: []].formUnion(result.failed)
    }
    await refresh(profileID: profileID)
    ExtensionManagerModel.refreshInstalled()
  }

  /// The engine finished installing a missing global extension into a profile. A failure shows
  /// as "Install failed" instead of staying "Installing…"; the next reconcile retries it.
  func installFinished(extensionID: String, profileID: UUID, installed: Bool) async {
    recordInstallResult(extensionID: extensionID, profileID: profileID, installed: installed)
    await showInstallResult(profileID: profileID)
  }

  func recordInstallResult(extensionID: String, profileID: UUID, installed: Bool) {
    installResultCounts[extensionID, default: [:]][profileID, default: 0] += 1
    pending[extensionID]?.remove(profileID)
    if installed {
      failed[extensionID]?.remove(profileID)
    } else {
      failed[extensionID, default: []].insert(profileID)
    }
  }

  func showInstallResult(profileID: UUID) async {
    await refresh(profileID: profileID)
    ExtensionManagerModel.refreshInstalled()
  }

  func reconcileAllProfiles() async {
    let profileIDs = profileNames().keys.sorted(by: { $0.uuidString < $1.uuidString })
    for profileID in profileIDs {
      guard !Task.isCancelled else { return }
      await reconcile(profileID: profileID)
    }
  }

  /// Reconciles only profiles that are already loaded in memory so startup does not
  /// eagerly spin up Chromium profiles (and ~100-200 MB RAM each) for unused Spaces.
  func reconcileLoadedProfiles(_ profileIDs: Set<UUID>) async {
    guard !profileIDs.isEmpty else { return }
    for profileID in profileIDs.sorted(by: { $0.uuidString < $1.uuidString }) {
      guard !Task.isCancelled else { return }
      await reconcile(profileID: profileID)
    }
  }

  /// Remove a global extension from one profile only. The profile remembers the choice, so
  /// reconcile does not install it again there, and every other profile keeps it.
  func removeFromProfile(extensionID: String, profileID: UUID) async throws {
    try await home.optOut(extensionID, profileID: profileID)
    do {
      try await adapter.manage(profileID: profileID, action: .uninstall(extensionID))
    } catch {
      try? await home.clearOptOut(extensionID, profileID: profileID)
      throw error
    }
    pending[extensionID]?.remove(profileID)
    failed[extensionID]?.remove(profileID)
    await refresh(profileID: profileID)
    ExtensionManagerModel.refreshInstalled()
  }

  /// Undo `removeFromProfile`: the next reconcile installs the extension in this profile again.
  func addBack(extensionID: String, profileID: UUID) async {
    do { try await home.clearOptOut(extensionID, profileID: profileID) } catch {
      self.error = SettingsL10n.string("Could not update the extension. Try again.")
      return
    }
    await reconcile(profileID: profileID)
  }

  /// Remove a global extension from every profile. It stops being global first, so reconcile
  /// cannot bring it back while the copies go; a copy that cannot be removed stays as a
  /// profile-only extension and the call throws `removalIncomplete`. `profileID` is only the
  /// profile the user acted in.
  func removeEverywhere(extensionID: String, from profileID: UUID) async throws {
    await reload()
    let holders = profileIDsWithExtension(extensionID).sorted { $0.uuidString < $1.uuidString }
    try await demote(extensionID: extensionID, from: profileID)
    var incomplete = false
    for holder in holders {
      do {
        try await adapter.manage(profileID: holder, action: .uninstall(extensionID))
      } catch {
        incomplete = true
      }
    }
    await reload()
    ExtensionManagerModel.refreshInstalled()
    if incomplete { throw GlobalExtensionError.removalIncomplete }
  }

  /// `removeEverywhere` for the Settings list, which has no per-profile status line.
  func removeEverywhereReportingError(extensionID: String, from profileID: UUID) async {
    do {
      try await removeEverywhere(extensionID: extensionID, from: profileID)
      error = nil
    } catch {
      self.error = Self.removeEverywhereFailure(error)
    }
  }

  static func removeEverywhereFailure(_ error: Error) -> String {
    if error as? GlobalExtensionError == .removalIncomplete {
      return SettingsL10n.string(
        "Could not remove the extension from every profile. Remove the rest in each profile.")
    }
    return SettingsL10n.string("Could not remove the extension from all profiles. Try again.")
  }

  var profileCount: Int { profileNames().count }

  /// Turns the extension off in every profile that has it. It stays installed and shared.
  func turnOffEverywhere(extensionID: String) async {
    await reload()
    // The next profile clears the error, so the first one is kept until the end.
    var problem = error
    for profileID in profileIDsWithExtension(extensionID) {
      await setEnabled(false, extensionID: extensionID, profileID: profileID)
      problem = problem ?? error
    }
    error = problem
    ExtensionManagerModel.refreshInstalled()
  }

  func setEnabled(_ enabled: Bool, extensionID: String, profileID: UUID) async {
    guard rows.first(where: { $0.id == extensionID })?.profiles[profileID]?.enabled != nil else {
      return
    }
    do {
      try await adapter.manage(
        profileID: profileID, action: .setEnabled(extensionID, enabled))
      error = nil
      await refresh(profileID: profileID)
    } catch is CancellationError {
      return
    } catch {
      self.error = SettingsL10n.string("Could not update the extension. Try again.")
    }
  }
}
