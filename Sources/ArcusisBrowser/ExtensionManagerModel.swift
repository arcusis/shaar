// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Observation
import os

private struct ExtensionManagerKey: Hashable {
  let runtime: ObjectIdentifier
  let profileID: UUID
}

private final class WeakExtensionManager {
  weak var value: ExtensionManagerModel?

  init(_ value: ExtensionManagerModel) {
    self.value = value
  }
}

/// Shared, profile-scoped extension state for Settings and the toolbar panel.
@MainActor @Observable
final class ExtensionManagerModel {
  private static var models: [ExtensionManagerKey: WeakExtensionManager] = [:]
  private static let logger = Logger(subsystem: "com.arcusis.shaar", category: "Extensions")

  let profileID: UUID
  private let runtime: ARCChromiumRuntime?
  private let preferences: BrowserPreferencesStore?
  private(set) var extensions: [ManagedExtension] = []
  private(set) var icons: [String: NSImage] = [:]
  private var profilePinnedIDs: [String] = []
  @ObservationIgnored private(set) var globalExtensions: SharedExtensionSettingsModel?
  private(set) var developerMode = false
  private(set) var unpackedExtensionFolders: [String: URL] = [:]
  private(set) var status: String?
  private(set) var statusDetail: String?
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var iconTask: Task<Void, Never>?
  @ObservationIgnored private var hasLoadedProfile = false
  @ObservationIgnored private var needsDeveloperModeRetry = false
  private var developerModeRequestID = UUID()
  private var extensionAccessRequestID = UUID()
  private var statusRequestID = UUID()
  private var iconVersions: [String: String] = [:]
  private var pendingUnpackedFolders: [String: String] = [:]

  private static func pruneDeadModels() {
    models = models.filter { $0.value.value != nil }
  }

  static var modelEntryCountForTesting: Int {
    pruneDeadModels()
    return models.count
  }

  static func shared(
    runtime: ARCChromiumRuntime, preferences: BrowserPreferencesStore, profileID: UUID,
    globalExtensions: SharedExtensionSettingsModel? = nil
  ) -> ExtensionManagerModel {
    pruneDeadModels()
    let key = ExtensionManagerKey(runtime: ObjectIdentifier(runtime), profileID: profileID)
    if let model = models[key]?.value {
      if let globalExtensions, model.globalExtensions !== globalExtensions {
        model.globalExtensions = globalExtensions
      }
      return model
    }
    let model = ExtensionManagerModel(
      runtime: runtime, preferences: preferences, profileID: profileID,
      globalExtensions: globalExtensions)
    models[key] = WeakExtensionManager(model)
    model.refresh()
    if model.developerMode { model.verifyStoredDeveloperMode() }
    return model
  }

  static func refreshInstalled() {
    pruneDeadModels()
    for model in models.values.compactMap(\.value) { model.refresh() }
  }

  private init(
    runtime: ARCChromiumRuntime, preferences: BrowserPreferencesStore, profileID: UUID,
    globalExtensions: SharedExtensionSettingsModel?
  ) {
    self.runtime = runtime
    self.preferences = preferences
    self.profileID = profileID
    self.globalExtensions = globalExtensions
    developerMode = preferences.extensionDeveloperMode(for: profileID)
    unpackedExtensionFolders = preferences.unpackedExtensionFolders(for: profileID).mapValues(
      URL.init(fileURLWithPath:))
  }

  init(
    profileID: UUID, extensions: [ManagedExtension], pinnedIDs: [String] = [],
    developerMode: Bool = false, globalExtensions: SharedExtensionSettingsModel? = nil,
    preferences: BrowserPreferencesStore? = nil, unpackedFolders: [String: URL] = [:]
  ) {
    self.runtime = nil
    self.preferences = preferences
    self.profileID = profileID
    self.globalExtensions = globalExtensions
    self.extensions = extensions
    self.profilePinnedIDs = pinnedIDs
    self.developerMode = developerMode
    var stored =
      preferences?.unpackedExtensionFolders(for: profileID).mapValues(URL.init(fileURLWithPath:))
      ?? [:]
    for (id, url) in unpackedFolders { stored[id] = url }
    self.unpackedExtensionFolders = stored
  }

  static func sortedExtensions(
    _ extensions: [ManagedExtension], language: BrowserLanguage = .currentLaunchLanguage
  ) -> [ManagedExtension] {
    let locale = Locale(identifier: language.localeIdentifier)
    return extensions.sorted { lhs, rhs in
      let order = lhs.name.compare(
        rhs.name, options: [.caseInsensitive, .diacriticInsensitive, .numeric], locale: locale)
      return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
    }
  }

  /// Toolbar pins for this profile: the browser-wide pins of global extensions, then this
  /// profile's own pins for its profile-only extensions.
  var pinnedIDs: [String] {
    guard let globalExtensions else { return profilePinnedIDs }
    return globalExtensions.pinnedIDs
      + profilePinnedIDs.filter { !globalExtensions.isGlobal($0) }
  }

  func isGlobal(_ id: String) -> Bool { globalExtensions?.isGlobal(id) == true }

  var hasGlobalCatalog: Bool { globalExtensions != nil && preferences != nil }

  /// Settings offers Make Global only for Web Store extensions and Make Profile-Only for any
  /// global one, and only when this profile has a global catalog.
  func canChangeScope(of item: ManagedExtension) -> Bool {
    guard hasGlobalCatalog else { return false }
    return item.fromWebStore || isGlobal(item.id)
  }

  var pinnedExtensions: [ManagedExtension] {
    pinnedIDs.compactMap { id in extensions.first { $0.id == id && $0.enabled } }
  }

  func help(for item: ManagedExtension, tabID: UUID?) -> String {
    let title = tabID.flatMap {
      runtime?.extensionActionTitle(forID: item.id, tabID: $0.uuidString)
    }
    return item.help(actionTitle: title)
  }

  func refresh() {
    guard let runtime, let preferences,
      ExtensionManagementOperation.isValidProfileID(profileID.uuidString)
    else { return }
    generation &+= 1
    iconTask?.cancel()
    let request = generation
    profilePinnedIDs = preferences.pinnedExtensionIDs(for: profileID)
    runtime.manageExtensions(
      forProfileID: profileID.uuidString, operation: .list, extensionID: nil, enabled: false
    ) { [weak self] json in
      Task { @MainActor [weak self] in
        guard let self, self.generation == request,
          case .value(let data)? = ExtensionManagementResult(json: json),
          let list = try? JSONDecoder().decode([ManagedExtension].self, from: data)
        else { return }
        self.extensions = Self.sortedExtensions(list)
        self.reconcileUnpackedFolders()
        self.hasLoadedProfile = true
        self.loadIcons()
        if self.needsDeveloperModeRetry, self.developerMode {
          self.needsDeveloperModeRetry = false
          self.verifyStoredDeveloperMode(isRetry: true)
        }
      }
    }
  }

  /// A global extension has one pin for the whole browser; a profile-only one pins per profile.
  func setPinned(_ id: String, pinned: Bool) {
    if let globalExtensions, globalExtensions.isGlobal(id) {
      globalExtensions.setPinned(id, pinned: pinned)
      return
    }
    guard let preferences else { return }
    preferences.setExtension(id, pinned: pinned, for: profileID)
    profilePinnedIDs = preferences.pinnedExtensionIDs(for: profileID)
  }

  /// Promote to or demote from the global catalog from this profile. The pin follows the
  /// extension: an extension pinned in any profile becomes globally pinned, and a demoted one
  /// returns its pin to every profile that holds it.
  @discardableResult
  func setGlobal(_ id: String, global: Bool) -> Task<Void, Never>? {
    guard let globalExtensions, let preferences else { return nil }
    let request = beginStatusRequest()
    let profileID = profileID
    let wasPinned = pinnedIDs.contains(id)
    return Task { @MainActor [weak self] in
      do {
        if global {
          let pinned = wasPinned || preferences.allPinnedExtensionIDs().contains(id)
          try await globalExtensions.promote(extensionID: id, from: profileID, pinned: pinned)
          preferences.clearExtensionPin(id)
        } else {
          try await Self.demote(
            id, pinned: wasPinned, profileID: profileID, preferences: preferences,
            globalExtensions: globalExtensions)
        }
        self?.refresh()
      } catch {
        self?.updateStatus(Self.scopeFailure(error, global: global), for: request)
      }
    }
  }

  /// Hands the pin back to every profile that holds the extension first so no toolbar loses it,
  /// and restores their previous profile pins if the catalog refuses the change.
  private static func demote(
    _ id: String, pinned: Bool, profileID: UUID, preferences: BrowserPreferencesStore,
    globalExtensions: SharedExtensionSettingsModel
  ) async throws {
    let holders = Set(globalExtensions.profileIDsWithExtension(id)).union([profileID])
    let profileIDs = holders.sorted { $0.uuidString < $1.uuidString }
    let hadPin = profileIDs.filter { preferences.pinnedExtensionIDs(for: $0).contains(id) }
    preferences.setExtension(id, pinned: pinned, forProfiles: profileIDs)
    do { try await globalExtensions.demote(extensionID: id, from: profileID) } catch {
      let others = profileIDs.filter { !hadPin.contains($0) }
      preferences.setExtension(id, pinned: true, forProfiles: hadPin)
      preferences.setExtension(id, pinned: false, forProfiles: others)
      throw error
    }
    refreshInstalled()
  }

  private static func scopeFailure(_ error: Error, global: Bool) -> String {
    if error as? GlobalExtensionError == .notFromWebStore {
      return SettingsL10n.string(
        "Only extensions from the Chrome Web Store can be used in all profiles.")
    }
    return global
      ? SettingsL10n.string("Could not use the extension in all profiles. Try again.")
      : SettingsL10n.string("Could not limit the extension to some profiles. Try again.")
  }

  func setEnabled(_ id: String, enabled: Bool) {
    mutate(.setEnabled(id: id, enabled: enabled))
  }

  /// Removes the extension from this profile. A global extension stays global for every other
  /// profile, and this profile remembers the choice so it is not installed here again.
  @discardableResult
  func remove(_ id: String) -> Task<Void, Never>? {
    if let globalExtensions, globalExtensions.isGlobal(id) {
      return removeGlobalCopy(id, globalExtensions: globalExtensions)
    }
    setPinned(id, pinned: false)
    forgetUnpackedFolder(for: id)
    mutate(.uninstall(id: id))
    return nil
  }

  private func removeGlobalCopy(
    _ id: String, globalExtensions: SharedExtensionSettingsModel
  ) -> Task<Void, Never> {
    let request = beginStatusRequest()
    let profileID = profileID
    return Task { @MainActor [weak self] in
      do {
        try await globalExtensions.removeFromProfile(extensionID: id, profileID: profileID)
        self?.refresh()
      } catch {
        self?.updateStatus(
          SettingsL10n.string("Could not remove the extension from this profile. Try again."),
          for: request)
      }
    }
  }

  /// Removes a global extension from every profile and deletes its data there.
  @discardableResult
  func removeEverywhere(_ id: String) -> Task<Void, Never>? {
    guard let globalExtensions, globalExtensions.isGlobal(id) else { return nil }
    let request = beginStatusRequest()
    let profileID = profileID
    return Task { @MainActor [weak self] in
      do {
        try await globalExtensions.removeEverywhere(extensionID: id, from: profileID)
        self?.preferences?.clearExtensionPin(id)
        self?.refresh()
      } catch {
        self?.updateStatus(
          SharedExtensionSettingsModel.removeEverywhereFailure(error), for: request)
      }
    }
  }

  func setDeveloperMode(_ enabled: Bool) {
    setDeveloperMode(enabled) { _ in }
  }

  func setDeveloperMode(
    _ enabled: Bool, completion: @escaping @MainActor (ExtensionManageReply) -> Void
  ) {
    let request = beginStatusRequest()
    developerModeRequestID = request
    needsDeveloperModeRetry = false
    let previousValue = developerMode
    developerMode = enabled
    preferences?.setExtensionDeveloperMode(enabled, for: profileID)
    submitDeveloperMode(enabled) { [weak self] reply in
      guard let self else {
        completion(reply)
        return
      }
      guard self.developerModeRequestID == request else {
        completion(reply)
        return
      }
      switch reply {
      case .updated:
        self.updateStatus(nil, for: request)
      case .unsupported:
        self.restoreDeveloperMode(previousValue)
        self.updateStatus(ExtensionInstallNotice.needsNewerEngine, for: request)
      case .prompted, .failed:
        self.restoreDeveloperMode(previousValue)
        self.updateStatus(ExtensionInstallNotice.developerModeFailed, for: request)
      }
      completion(reply)
    }
  }

  private func verifyStoredDeveloperMode(isRetry: Bool = false) {
    let request = beginStatusRequest()
    developerModeRequestID = request
    let started = ContinuousClock.now
    submitDeveloperMode(true) { [weak self] reply in
      guard let self, self.developerModeRequestID == request else { return }
      let elapsedMs = Int((ContinuousClock.now - started) / .milliseconds(1))
      switch reply {
      case .updated:
        self.needsDeveloperModeRetry = false
        self.updateStatus(nil, for: request)
      case .unsupported:
        self.needsDeveloperModeRetry = false
        Self.logger.notice(
          """
          Stored developer mode unsupported (retry=\(isRetry, privacy: .public), \
          elapsedMs=\(elapsedMs, privacy: .public))
          """
        )
        self.restoreDeveloperMode(false)
        self.updateStatus(ExtensionInstallNotice.needsNewerEngine, for: request)
      case .prompted, .failed:
        let replyName = String(describing: reply)
        Self.logger.error(
          """
          Stored developer mode check failed (reply=\(replyName, privacy: .public), \
          retry=\(isRetry, privacy: .public), elapsedMs=\(elapsedMs, privacy: .public))
          """
        )
        // Never overwrite the stored developerMode setting on a failed startup check.
        if isRetry {
          self.needsDeveloperModeRetry = false
          self.updateStatus(ExtensionInstallNotice.developerModeFailed, for: request)
        } else if self.hasLoadedProfile {
          self.needsDeveloperModeRetry = false
          self.verifyStoredDeveloperMode(isRetry: true)
        } else {
          self.needsDeveloperModeRetry = true
          self.updateStatus(nil, for: request)
        }
      }
    }
  }

  func unpackedFolder(for extensionID: String) -> URL? {
    unpackedExtensionFolders[extensionID]
  }

  @discardableResult
  func reloadUnpacked(_ extensionID: String, tabID: UUID?) -> Task<Void, Never>? {
    guard let folderURL = unpackedFolder(for: extensionID) else { return nil }
    return loadUnpacked(at: folderURL, tabID: tabID)
  }

  @discardableResult
  func loadUnpacked(at url: URL, tabID: UUID?) -> Task<Void, Never>? {
    let request = beginStatusRequest()
    developerModeRequestID = request
    guard developerMode else {
      updateStatus(
        SettingsL10n.string("Turn on Developer mode to load an unpacked extension."), for: request)
      return nil
    }
    return Task { [weak self] in
      let validated = await ExtensionUnpackedFolder.validated(url)
      guard let self, self.developerModeRequestID == request, self.developerMode else { return }
      self.loadValidatedFolder(validated, tabID: tabID, request: request)
    }
  }

  private func loadValidatedFolder(
    _ validated: ExtensionUnpackedFolder.Validated?, tabID: UUID?, request: UUID
  ) {
    guard let validated else {
      updateStatus(
        SettingsL10n.string("Choose a folder that contains a Manifest V3 extension."), for: request)
      return
    }
    var payload: [String: Any] = [
      "schemaVersion": 1, "action": "loadUnpacked", "path": validated.path,
    ]
    if let tabID { payload["tabId"] = tabID.uuidString }
    submitManage(
      ["schemaVersion": 1, "action": "setDeveloperMode", "enabled": true], tabID: nil
    ) { [weak self] modeReply in
      guard let self, self.developerModeRequestID == request else { return }
      switch modeReply {
      case .updated:
        self.submitUnpackedLoad(payload, validated: validated, tabID: tabID, request: request)
      case .unsupported:
        self.restoreDeveloperMode(false)
        self.updateStatus(ExtensionInstallNotice.needsNewerEngine, for: request)
      case .prompted, .failed:
        self.restoreDeveloperMode(false)
        self.updateStatus(ExtensionInstallNotice.installFailed, for: request)
      }
    }
  }

  private func submitUnpackedLoad(
    _ payload: [String: Any], validated: ExtensionUnpackedFolder.Validated, tabID: UUID?,
    request: UUID
  ) {
    submitManageWithDetail(payload, tabID: tabID) { [weak self] reply, detail in
      guard let self, self.developerModeRequestID == request else { return }
      switch reply {
      case .prompted:
        self.pendingUnpackedFolders[validated.extensionID] = validated.path
        self.updateStatus(nil, for: request)
      case .updated:
        self.rememberUnpackedFolder(validated.path, for: validated.extensionID)
        self.updateStatus(nil, for: request)
        self.refresh()
      case .unsupported:
        self.updateStatus(ExtensionInstallNotice.needsNewerEngine, for: request)
      case .failed:
        self.updateStatus(ExtensionInstallNotice.installFailed, detail: detail, for: request)
      }
    }
  }

  private func rememberUnpackedFolder(_ path: String, for extensionID: String) {
    pendingUnpackedFolders[extensionID] = nil
    unpackedExtensionFolders[extensionID] = URL(fileURLWithPath: path)
    preferences?.setUnpackedExtensionFolder(path, for: extensionID, profileID: profileID)
  }

  private func forgetUnpackedFolder(for extensionID: String) {
    pendingUnpackedFolders[extensionID] = nil
    unpackedExtensionFolders[extensionID] = nil
    preferences?.setUnpackedExtensionFolder(nil, for: extensionID, profileID: profileID)
  }

  private func reconcileUnpackedFolders() {
    let installedIDs = Set(extensions.map(\.id))
    for (id, path) in pendingUnpackedFolders where installedIDs.contains(id) {
      rememberUnpackedFolder(path, for: id)
    }
    if let preferences {
      unpackedExtensionFolders = preferences.unpackedExtensionFolders(for: profileID).mapValues(
        URL.init(fileURLWithPath:))
    }
  }

  private func restoreDeveloperMode(_ enabled: Bool) {
    developerMode = enabled
    preferences?.setExtensionDeveloperMode(enabled, for: profileID)
  }

  func setIncognitoEnabled(_ id: String, enabled: Bool) {
    let request = beginStatusRequest()
    extensionAccessRequestID = request
    guard BrowserExtension.isValidID(id) else {
      updateStatus(ExtensionInstallNotice.privateAccessRefused, for: request)
      return
    }
    submitManage(
      [
        "schemaVersion": 1, "action": "setIncognitoEnabled", "extensionId": id,
        "enabled": enabled,
      ], tabID: nil
    ) { [weak self] reply in
      guard let self, self.extensionAccessRequestID == request,
        self.statusRequestID == request
      else { return }
      switch reply {
      case .updated:
        self.status = nil
        self.refresh()
      case .prompted, .unsupported, .failed:
        self.status = ExtensionInstallNotice.privateAccessRefused
      }
    }
  }

  func setSiteAccess(
    _ access: ExtensionSiteAccess, extensionID: String, origin: String, tabID: UUID?
  ) {
    let request = beginStatusRequest()
    extensionAccessRequestID = request
    guard BrowserExtension.isValidID(extensionID), ExtensionPageOrigin.accepts(origin) else {
      updateStatus(ExtensionInstallNotice.siteAccessRefused, for: request)
      return
    }
    submitManage(
      [
        "schemaVersion": 1, "action": "setSiteAccess", "extensionId": extensionID,
        "access": access.rawValue, "origin": origin,
      ], tabID: tabID
    ) { [weak self] reply in
      guard let self, self.extensionAccessRequestID == request,
        self.statusRequestID == request
      else { return }
      switch reply {
      case .updated:
        self.status = nil
        self.refresh()
      case .prompted, .unsupported:
        self.status = ExtensionInstallNotice.siteAccessRefused
      case .failed:
        self.status = ExtensionInstallNotice.siteAccessRefused
      }
    }
  }

  fileprivate func submitDeveloperMode(
    _ enabled: Bool, completion: @escaping @MainActor (ExtensionManageReply) -> Void
  ) {
    submitManage(
      ["schemaVersion": 1, "action": "setDeveloperMode", "enabled": enabled], tabID: nil,
      completion: completion)
  }

  private func beginStatusRequest() -> UUID {
    let request = UUID()
    statusRequestID = request
    status = nil
    return request
  }

  private func updateStatus(_ value: String?, detail: String? = nil, for request: UUID) {
    guard statusRequestID == request else { return }
    status = value
    statusDetail = value == nil ? nil : detail
  }

  private func mutate(_ operation: ExtensionManagementOperation) {
    guard let runtime, ExtensionManagementOperation.isValidProfileID(profileID.uuidString) else {
      return
    }
    runtime.manageExtensions(operation, profileID: profileID) { [weak self] _ in self?.refresh() }
  }

  private func submitManage(
    _ payload: [String: Any], tabID: UUID?,
    completion: @escaping @MainActor (ExtensionManageReply) -> Void
  ) {
    guard let runtime else {
      completion(.unsupported)
      return
    }
    runtime.submitExtensionManage(
      profileID: profileID, tabID: tabID, payload: payload, completion: completion)
  }

  private func submitManageWithDetail(
    _ payload: [String: Any], tabID: UUID?,
    completion: @escaping @MainActor (ExtensionManageReply, String?) -> Void
  ) {
    guard let runtime else {
      completion(.unsupported, nil)
      return
    }
    runtime.submitExtensionManageWithDetail(
      profileID: profileID, tabID: tabID, payload: payload, completion: completion)
  }

  private func loadIcons() {
    guard let runtime else { return }
    guard let directory = runtime.extensionsDirectory(forProfileID: profileID.uuidString) else {
      return
    }
    let request = generation
    iconTask = Task { [weak self, extensions, icons, iconVersions] in
      let updated = await Self.updatedIconCache(
        extensions: extensions, icons: icons, versions: iconVersions, directory: directory)
      guard let self, self.generation == request, !Task.isCancelled else { return }
      self.icons = updated.icons
      self.iconVersions = updated.versions
    }
  }

  static func updatedIconCache(
    extensions: [ManagedExtension], icons: [String: NSImage], versions: [String: String],
    directory: URL
  ) async -> (icons: [String: NSImage], versions: [String: String]) {
    let currentIDs = Set(extensions.map(\.id))
    var icons = icons.filter { currentIDs.contains($0.key) }
    var versions = versions.filter { currentIDs.contains($0.key) }
    let missing = extensions.filter { versions[$0.id] != $0.version || icons[$0.id] == nil }
    let data = await ExtensionIconLoader.readIcons(missing, in: directory)
    guard !Task.isCancelled else { return (icons, versions) }
    for item in missing {
      icons[item.id] = data[item.id].flatMap(NSImage.init(data:))
      versions[item.id] = item.version
    }
    return (icons, versions)
  }
}
