// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Observation

@MainActor @Observable
final class BrowserPreferencesStore {
  nonisolated private static let maximumFileSize = 4 * 1024 * 1024

  private let fileURL: URL?
  @ObservationIgnored private let scheduler: SnapshotSaveScheduler
  @ObservationIgnored private var hasPendingSave = false
  private var profileSearchEngines: [UUID: BrowserSearchEngine] = [:]
  private var profileDownloadDirectories: [UUID: String] = [:]
  private var profileDownloadBookmarks: [UUID: Data] = [:]
  @ObservationIgnored private var scopedDownloadURLs: [UUID: URL] = [:]
  private var connectedAccounts: [UUID: [ConnectedAccount]] = [:]
  private var pinnedExtensions: [UUID: [String]] = [:]
  private var extensionDeveloperMode: [UUID: Bool] = [:]
  private var unpackedExtensionFolders: [UUID: [String: String]] = [:]
  private var autoPictureInPictureOffSites: [UUID: [String]] = [:]
  private var mediaDeviceChoices: [UUID: [String: MediaDeviceChoice]] = [:]
  private var profileHttpsOnlyMode: [UUID: Bool] = [:]
  private var developerSimulations: [UUID: [String: DeveloperSimulation]] = [:]
  private var environmentGroups: [UUID: [LocalhostEnvironmentGroup]] = [:]
  private var miniLinkRoutes: [String: UUID] = [:]
  private(set) var webKit = WebKitPreferences()
  private(set) var preservesExistingFile = false

  private(set) var sidebarInitiallyVisible = true
  private(set) var historyKeepTime = HistoryKeepTime.oneYear
  private(set) var storageNotice: String?

  init(fileURL: URL? = nil, scheduler: SnapshotSaveScheduler = SnapshotSaveScheduler()) {
    self.fileURL = fileURL
    self.scheduler = scheduler
    load()
  }

  func searchEngine(for profileID: UUID) -> BrowserSearchEngine {
    profileSearchEngines[profileID] ?? .google
  }

  func rememberedMiniLinkRoutes() -> [String: UUID] {
    miniLinkRoutes
  }

  func setMiniLinkSpaceID(_ spaceID: UUID, forHost host: String) {
    let normalized = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !normalized.isEmpty else { return }
    miniLinkRoutes[normalized] = spaceID
    save()
  }

  func removeMiniLinkSpace(forHost host: String) {
    guard miniLinkRoutes.removeValue(forKey: host) != nil else { return }
    save()
  }

  func setSearchEngine(_ value: BrowserSearchEngine, for profileID: UUID) {
    profileSearchEngines[profileID] = value
    save()
  }

  /// Engine-acknowledged folder for this profile, with a bookmark for scoped access.
  func downloadDirectory(for profileID: UUID) -> URL? {
    if let bookmark = profileDownloadBookmarks[profileID] {
      var isStale = false
      if let url = try? URL(
        resolvingBookmarkData: bookmark, options: [.withSecurityScope], relativeTo: nil,
        bookmarkDataIsStale: &isStale)
      {
        if scopedDownloadURLs[profileID] != url {
          scopedDownloadURLs[profileID]?.stopAccessingSecurityScopedResource()
          guard url.startAccessingSecurityScopedResource() else { return nil }
          scopedDownloadURLs[profileID] = url
        }
        if isStale,
          let refreshed = try? url.bookmarkData(
            options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        {
          profileDownloadBookmarks[profileID] = refreshed
          save()
        }
        return url.standardizedFileURL
      }
    }
    guard let path = profileDownloadDirectories[profileID] else { return nil }
    return URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL
  }

  func setDownloadDirectory(_ url: URL?, for profileID: UUID) {
    guard let url, url.isFileURL else {
      scopedDownloadURLs.removeValue(forKey: profileID)?.stopAccessingSecurityScopedResource()
      profileDownloadDirectories[profileID] = nil
      profileDownloadBookmarks[profileID] = nil
      save()
      return
    }
    let resolved = url.standardizedFileURL
    let newBookmark = try? resolved.bookmarkData(
      options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
    let samePath = profileDownloadDirectories[profileID] == resolved.path
    if !samePath {
      scopedDownloadURLs.removeValue(forKey: profileID)?.stopAccessingSecurityScopedResource()
    } else if newBookmark != nil {
      scopedDownloadURLs.removeValue(forKey: profileID)?.stopAccessingSecurityScopedResource()
    }
    profileDownloadDirectories[profileID] = resolved.path
    if let newBookmark {
      profileDownloadBookmarks[profileID] = newBookmark
    } else if !samePath {
      profileDownloadBookmarks[profileID] = nil
    }
    save()
  }

  /// Extensions pinned to the toolbar, in pin order, for one profile.
  func pinnedExtensionIDs(for profileID: UUID) -> [String] {
    pinnedExtensions[profileID] ?? []
  }

  /// Every extension pinned in any profile, each once, for migrating pins to global extensions.
  func allPinnedExtensionIDs() -> [String] {
    var seen = Set<String>()
    return pinnedExtensions.sorted { $0.key.uuidString < $1.key.uuidString }
      .flatMap(\.value).filter { seen.insert($0).inserted }
  }

  func setExtension(_ id: String, pinned: Bool, for profileID: UUID) {
    applyExtensionPin(id, pinned: pinned, for: profileID)
    save()
  }

  /// Pins or unpins one extension in each listed profile with a single save.
  func setExtension(_ id: String, pinned: Bool, forProfiles profileIDs: [UUID]) {
    for profileID in profileIDs { applyExtensionPin(id, pinned: pinned, for: profileID) }
    save()
  }

  /// Drops one extension's pin from every profile, once it is pinned browser-wide instead.
  func clearExtensionPin(_ id: String) {
    for profileID in Array(pinnedExtensions.keys) {
      applyExtensionPin(id, pinned: false, for: profileID)
    }
    save()
  }

  private func applyExtensionPin(_ id: String, pinned: Bool, for profileID: UUID) {
    var ids = pinnedExtensionIDs(for: profileID).filter { $0 != id }
    if pinned { ids.append(id) }
    pinnedExtensions[profileID] = ids.isEmpty ? nil : ids
  }

  /// Local Developer mode for unpacked extensions. The engine pref is separate and may refuse.
  func extensionDeveloperMode(for profileID: UUID) -> Bool {
    extensionDeveloperMode[profileID] == true
  }

  func setExtensionDeveloperMode(_ enabled: Bool, for profileID: UUID) {
    extensionDeveloperMode[profileID] = enabled ? true : nil
    save()
  }

  /// Remembered local folder path for each unpacked extension in one profile.
  func unpackedExtensionFolders(for profileID: UUID) -> [String: String] {
    unpackedExtensionFolders[profileID] ?? [:]
  }

  func unpackedExtensionFolder(for extensionID: String, profileID: UUID) -> URL? {
    unpackedExtensionFolders[profileID]?[extensionID].map(URL.init(fileURLWithPath:))
  }

  func setUnpackedExtensionFolder(_ path: String?, for extensionID: String, profileID: UUID) {
    var folders = unpackedExtensionFolders[profileID] ?? [:]
    let next = path?.trimmingCharacters(in: .whitespacesAndNewlines)
    if let next, !next.isEmpty {
      folders[extensionID] = next
    } else {
      folders[extensionID] = nil
    }
    unpackedExtensionFolders[profileID] = folders.isEmpty ? nil : folders
    save()
  }

  /// The accounts signed in inside a profile, at most one per provider. The first is the
  /// profile's identity account.
  func accounts(for profileID: UUID) -> [ConnectedAccount] {
    connectedAccounts[profileID] ?? []
  }

  /// Upserts one connected account per provider while preserving accounts on other providers.
  func setAccount(_ account: ConnectedAccount, for profileID: UUID) {
    connectedAccounts[profileID] = upsertedAccounts(account, in: accounts(for: profileID))
    save()
  }

  /// Onboarding must not report success until the connected account is on disk.
  func persistAccount(_ account: ConnectedAccount, for profileID: UUID) throws {
    let previous = connectedAccounts[profileID]
    connectedAccounts[profileID] = upsertedAccounts(account, in: accounts(for: profileID))
    save()
    flush()
    guard storageNotice == nil else {
      connectedAccounts[profileID] = previous
      throw CocoaError(.fileWriteUnknown)
    }
  }

  private func upsertedAccounts(
    _ account: ConnectedAccount, in existing: [ConnectedAccount]
  ) -> [ConnectedAccount] {
    var updated = existing
    if let index = updated.firstIndex(where: { $0.provider == account.provider }) {
      updated[index] = account
    } else {
      updated.append(account)
    }
    return updated
  }

  func removeAccount(_ provider: AccountProvider, for profileID: UUID) {
    let remaining = accounts(for: profileID).filter { $0.provider != provider }
    connectedAccounts[profileID] = remaining.isEmpty ? nil : remaining
    save()
  }

  /// Automatic picture-in-picture is on unless the profile turned it off for the site.
  func allowsAutomaticPictureInPicture(on site: String, for profileID: UUID) -> Bool {
    !(autoPictureInPictureOffSites[profileID] ?? []).contains(site)
  }

  func setAutomaticPictureInPicture(_ allowed: Bool, on site: String, for profileID: UUID) {
    var sites = Set(autoPictureInPictureOffSites[profileID] ?? [])
    if allowed { sites.remove(site) } else { sites.insert(site) }
    autoPictureInPictureOffSites[profileID] = sites.isEmpty ? nil : sites.sorted()
    save()
  }

  /// The camera and microphone a site uses in a profile, keyed by the site's origin.
  func mediaDeviceChoice(on origin: String, for profileID: UUID) -> MediaDeviceChoice {
    mediaDeviceChoices[profileID]?[origin] ?? MediaDeviceChoice()
  }

  func setMediaDeviceChoice(_ choice: MediaDeviceChoice, on origin: String, for profileID: UUID) {
    guard mediaDeviceChoice(on: origin, for: profileID) != choice else { return }
    mediaDeviceChoices[profileID, default: [:]][origin] = choice.isEmpty ? nil : choice
    if mediaDeviceChoices[profileID]?.isEmpty == true { mediaDeviceChoices[profileID] = nil }
    save()
  }

  /// Stored choice for a profile open. Nil when the preferences file could not be read,
  /// so an open must not invent on and overwrite a value already stored for the profile.
  /// A readable file with no entry for this profile is on.
  func httpsOnlyChoice(for profileID: UUID) -> Bool? {
    guard !preservesExistingFile else { return nil }
    return profileHttpsOnlyMode[profileID] ?? true
  }

  /// Switch value. An unreadable store shows on; that display is not a stored choice.
  func httpsOnlyModeEnabled(for profileID: UUID) -> Bool {
    httpsOnlyChoice(for: profileID) ?? true
  }

  func setHttpsOnlyMode(_ enabled: Bool, for profileID: UUID) {
    let stored = profileHttpsOnlyMode[profileID]
    if enabled {
      guard stored != nil else { return }
      profileHttpsOnlyMode[profileID] = nil
    } else {
      guard stored != false else { return }
      profileHttpsOnlyMode[profileID] = false
    }
    save()
  }

  func environmentGroup(for target: SiteControlTarget) -> LocalhostEnvironmentGroup? {
    guard let origin = target.origin else { return nil }
    let groups = environmentGroups[target.profileID] ?? []
    return groups.first { $0.local == origin } ?? groups.first { $0.contains(origin) }
  }

  func saveEnvironmentGroup(_ group: LocalhostEnvironmentGroup, for profileID: UUID) -> Bool {
    var groups = (environmentGroups[profileID] ?? []).filter { $0.local != group.local }
    let origins = LocalhostEnvironmentGroup.Label.allCases.compactMap { group[$0] }
    guard !groups.contains(where: { origins.contains(where: $0.contains) }) else { return false }
    if origins.count > 1 { groups.append(group) }
    environmentGroups[profileID] = groups.isEmpty ? nil : groups
    save()
    flush()
    return storageNotice == nil
  }

  func developerSimulation(on origin: String, for profileID: UUID) -> DeveloperSimulation {
    developerSimulations[profileID]?[origin] ?? DeveloperSimulation()
  }

  /// What the Inspector simulates in one profile, by the origin of the website.
  func developerSimulations(for profileID: UUID) -> [String: DeveloperSimulation] {
    developerSimulations[profileID] ?? [:]
  }

  func setDeveloperSimulation(_ value: DeveloperSimulation, on origin: String, for profileID: UUID)
  {
    developerSimulations[profileID, default: [:]][origin] = value.isActive ? value : nil
    if developerSimulations[profileID]?.isEmpty == true { developerSimulations[profileID] = nil }
    save()
  }

  func updateWebKit(_ change: (inout WebKitPreferences) -> Void) {
    let saved = webKit
    change(&webKit)
    if webKit != saved { save() }
  }

  func setSidebarInitiallyVisible(_ value: Bool) {
    sidebarInitiallyVisible = value
    save()
  }

  /// Nil when the preferences file could not be read. Then nothing may be deleted, because the
  /// person may have chosen to keep everything.
  var historyKeepTimeChoice: HistoryKeepTime? { preservesExistingFile ? nil : historyKeepTime }

  /// Fails if the choice is not on disk. Otherwise the next start would delete by the old one.
  func setHistoryKeepTime(_ time: HistoryKeepTime) throws {
    guard !preservesExistingFile else { throw CocoaError(.fileWriteNoPermission) }
    let previous = historyKeepTime
    historyKeepTime = time
    save()
    flush()
    // Again, so that the backup has it too. See `keepTimeWithoutFile`.
    save()
    flush()
    guard storageNotice == nil else {
      historyKeepTime = previous
      throw CocoaError(.fileWriteUnknown)
    }
  }

  /// Verifies preferences can be persisted before engine deletion becomes irreversible.
  func validateProfileRemoval() throws {
    guard !preservesExistingFile else { throw CocoaError(.fileWriteNoPermission) }
    // Refuse engine deletion when the existing preferences cannot be persisted.
    save()
    flush()
    if storageNotice != nil { throw CocoaError(.fileWriteUnknown) }
  }

  /// Removes every app-owned preference for this identity, retaining other profiles and globals.
  func removeProfile(_ profileID: UUID) throws {
    try validateProfileRemoval()
    profileSearchEngines[profileID] = nil
    profileDownloadDirectories[profileID] = nil
    profileDownloadBookmarks[profileID] = nil
    scopedDownloadURLs.removeValue(forKey: profileID)?.stopAccessingSecurityScopedResource()
    connectedAccounts[profileID] = nil
    pinnedExtensions[profileID] = nil
    extensionDeveloperMode[profileID] = nil
    unpackedExtensionFolders[profileID] = nil
    autoPictureInPictureOffSites[profileID] = nil
    mediaDeviceChoices[profileID] = nil
    profileHttpsOnlyMode[profileID] = nil
    developerSimulations[profileID] = nil
    environmentGroups[profileID] = nil
    webKit.removeProfile(profileID)
    save()
    flush()
    if storageNotice != nil { throw CocoaError(.fileWriteUnknown) }
  }

  /// A lost file must never lead to a shorter time than the person chose: the backup has the choice,
  /// and if it cannot be read, everything stays. Without a backup nothing was ever chosen.
  private static func keepTimeWithoutFile(backup: URL) -> HistoryKeepTime {
    guard FileManager.default.fileExists(atPath: backup.path) else { return .oneYear }
    let document = (try? Data(contentsOf: backup)).flatMap {
      try? JSONDecoder().decode(PreferencesDocument.self, from: $0)
    }
    return document?.historyKeepTime ?? .forever
  }

  private func load() {
    guard let fileURL else { return }
    guard FileManager.default.fileExists(atPath: fileURL.path) else {
      historyKeepTime = Self.keepTimeWithoutFile(backup: backupURL(of: fileURL))
      return
    }

    do {
      let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
      guard values.isRegularFile == true, values.isSymbolicLink != true else {
        preserveWithNotice(
          SettingsL10n.string("Saved preferences are not a regular file; original file preserved."))
        return
      }
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
      let handle = try FileHandle(forReadingFrom: fileURL)
      defer { try? handle.close() }
      let data = try handle.read(upToCount: Self.maximumFileSize + 1) ?? Data()
      guard data.count <= Self.maximumFileSize else {
        preserveWithNotice(
          SettingsL10n.string(
            "Saved preferences exceed the supported size; original file preserved."))
        return
      }
      let document = try JSONDecoder().decode(PreferencesDocument.self, from: data)
      guard document.version == 1 || document.version == 2 else {
        preserveWithNotice(
          SettingsL10n.string(
            "Saved preferences use an unsupported version; original file preserved."))
        return
      }
      sidebarInitiallyVisible = document.sidebarInitiallyVisible
      historyKeepTime = document.historyKeepTime
      profileSearchEngines = document.profileSearchEngines
      profileDownloadDirectories = document.profileDownloadDirectories
      profileDownloadBookmarks = document.profileDownloadBookmarks
      connectedAccounts = document.connectedAccounts
      pinnedExtensions = document.pinnedExtensions
      extensionDeveloperMode = document.extensionDeveloperMode
      unpackedExtensionFolders = document.unpackedExtensionFolders
      autoPictureInPictureOffSites = document.autoPictureInPictureOffSites
      mediaDeviceChoices = document.mediaDeviceChoices
      profileHttpsOnlyMode = document.profileHttpsOnlyMode
      developerSimulations = document.developerSimulations
      environmentGroups = document.environmentGroups
      miniLinkRoutes = document.miniLinkRoutes
      webKit = document.webKit
    } catch {
      preserveWithNotice(
        SettingsL10n.string("Saved preferences are invalid or unreadable; original file preserved.")
      )
    }
  }

  private func backupURL(of file: URL) -> URL { file.appendingPathExtension("backup") }

  private func preserveWithNotice(_ notice: String) {
    preservesExistingFile = true
    storageNotice = notice
  }

  private func save() {
    guard let fileURL else { return }
    guard !preservesExistingFile else { return }

    let document = PreferencesDocument(
      version: 2, sidebarInitiallyVisible: sidebarInitiallyVisible,
      profileSearchEngines: profileSearchEngines,
      profileDownloadDirectories: profileDownloadDirectories,
      profileDownloadBookmarks: profileDownloadBookmarks,
      pinnedExtensions: pinnedExtensions, extensionDeveloperMode: extensionDeveloperMode,
      unpackedExtensionFolders: unpackedExtensionFolders,
      connectedAccounts: connectedAccounts,
      autoPictureInPictureOffSites: autoPictureInPictureOffSites,
      mediaDeviceChoices: mediaDeviceChoices,
      profileHttpsOnlyMode: profileHttpsOnlyMode,
      developerSimulations: developerSimulations,
      environmentGroups: environmentGroups,
      miniLinkRoutes: miniLinkRoutes, webKit: webKit, historyKeepTime: historyKeepTime)
    let backup = backupURL(of: fileURL)
    hasPendingSave = true
    scheduler.schedule(
      deferred: false,
      {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(document) else { throw SaveError.writeFailed }
        guard data.count <= Self.maximumFileSize else { throw SaveError.tooLarge }
        do {
          try DurableFileWriter.replace(fileURL, with: data, backup: backup)
        } catch {
          throw SaveError.writeFailed
        }
      },
      completion: { [weak self] failure in self?.saved(failure) })
  }

  /// Quit and operations that promise durability must observe the result of the latest write.
  func flush() {
    guard hasPendingSave else { return }
    do {
      try scheduler.flush()
      saved(nil)
    } catch {
      saved(error.localizedDescription)
    }
  }

  private enum SaveError: LocalizedError {
    case tooLarge, writeFailed

    var errorDescription: String? {
      switch self {
      case .tooLarge:
        SettingsL10n.string("Preferences changed in memory but exceed the supported storage size.")
      case .writeFailed:
        SettingsL10n.string(
          "Preferences changed in memory but could not be saved. Try again after fixing storage access."
        )
      }
    }
  }

  private func saved(_ failure: String?) {
    hasPendingSave = false
    storageNotice = failure
  }
}

private struct PreferencesDocument: Codable, Sendable {
  let version: Int
  let sidebarInitiallyVisible: Bool
  let profileSearchEngines: [UUID: BrowserSearchEngine]
  let profileDownloadDirectories: [UUID: String]
  let profileDownloadBookmarks: [UUID: Data]
  let connectedAccounts: [UUID: [ConnectedAccount]]
  let pinnedExtensions: [UUID: [String]]
  let extensionDeveloperMode: [UUID: Bool]
  let unpackedExtensionFolders: [UUID: [String: String]]
  let autoPictureInPictureOffSites: [UUID: [String]]
  let mediaDeviceChoices: [UUID: [String: MediaDeviceChoice]]
  let profileHttpsOnlyMode: [UUID: Bool]
  let developerSimulations: [UUID: [String: DeveloperSimulation]]
  let environmentGroups: [UUID: [LocalhostEnvironmentGroup]]
  let miniLinkRoutes: [String: UUID]
  let webKit: WebKitPreferences
  let historyKeepTime: HistoryKeepTime

  private enum CodingKeys: String, CodingKey {
    case version
    case sidebarInitiallyVisible
    case profileSearchEngines
    case profileDownloadDirectories
    case profileDownloadBookmarks
    case connectedAccounts
    case pinnedExtensions
    case extensionDeveloperMode
    case unpackedExtensionFolders
    case autoPictureInPictureOffSites
    case mediaDeviceChoices
    case profileHttpsOnlyMode
    case developerSimulations
    case environmentGroups
    case miniLinkRoutes
    case webKit
    case historyKeepTime
  }

  init(
    version: Int, sidebarInitiallyVisible: Bool,
    profileSearchEngines: [UUID: BrowserSearchEngine],
    profileDownloadDirectories: [UUID: String] = [:],
    profileDownloadBookmarks: [UUID: Data] = [:],
    pinnedExtensions: [UUID: [String]] = [:],
    extensionDeveloperMode: [UUID: Bool] = [:],
    unpackedExtensionFolders: [UUID: [String: String]] = [:],
    connectedAccounts: [UUID: [ConnectedAccount]] = [:],
    autoPictureInPictureOffSites: [UUID: [String]] = [:],
    mediaDeviceChoices: [UUID: [String: MediaDeviceChoice]] = [:],
    profileHttpsOnlyMode: [UUID: Bool] = [:],
    developerSimulations: [UUID: [String: DeveloperSimulation]] = [:],
    environmentGroups: [UUID: [LocalhostEnvironmentGroup]] = [:],
    miniLinkRoutes: [String: UUID] = [:],
    webKit: WebKitPreferences = WebKitPreferences(),
    historyKeepTime: HistoryKeepTime = .oneYear
  ) {
    self.version = version
    self.sidebarInitiallyVisible = sidebarInitiallyVisible
    self.profileSearchEngines = profileSearchEngines
    self.profileDownloadDirectories = profileDownloadDirectories
    self.profileDownloadBookmarks = profileDownloadBookmarks
    self.connectedAccounts = connectedAccounts
    self.pinnedExtensions = pinnedExtensions
    self.extensionDeveloperMode = extensionDeveloperMode
    self.unpackedExtensionFolders = unpackedExtensionFolders
    self.autoPictureInPictureOffSites = autoPictureInPictureOffSites
    self.mediaDeviceChoices = mediaDeviceChoices
    self.profileHttpsOnlyMode = profileHttpsOnlyMode
    self.developerSimulations = developerSimulations
    self.environmentGroups = environmentGroups
    self.miniLinkRoutes = miniLinkRoutes
    self.webKit = webKit
    self.historyKeepTime = historyKeepTime
  }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    version = try values.decode(Int.self, forKey: .version)
    sidebarInitiallyVisible = try values.decode(Bool.self, forKey: .sidebarInitiallyVisible)
    profileSearchEngines = try values.decode(
      [UUID: BrowserSearchEngine].self, forKey: .profileSearchEngines)
    connectedAccounts =
      try values.decodeIfPresent([UUID: [ConnectedAccount]].self, forKey: .connectedAccounts) ?? [:]
    pinnedExtensions =
      try values.decodeIfPresent([UUID: [String]].self, forKey: .pinnedExtensions) ?? [:]
    extensionDeveloperMode =
      try values.decodeIfPresent([UUID: Bool].self, forKey: .extensionDeveloperMode) ?? [:]
    unpackedExtensionFolders =
      try values.decodeIfPresent([UUID: [String: String]].self, forKey: .unpackedExtensionFolders)
      ?? [:]
    developerSimulations =
      try values.decodeIfPresent(
        [UUID: [String: DeveloperSimulation]].self, forKey: .developerSimulations) ?? [:]
    environmentGroups =
      try values.decodeIfPresent(
        [UUID: [LocalhostEnvironmentGroup]].self, forKey: .environmentGroups) ?? [:]
    miniLinkRoutes =
      try values.decodeIfPresent([String: UUID].self, forKey: .miniLinkRoutes) ?? [:]
    webKit =
      try values.decodeIfPresent(WebKitPreferences.self, forKey: .webKit) ?? WebKitPreferences()
    historyKeepTime =
      try values.decodeIfPresent(HistoryKeepTime.self, forKey: .historyKeepTime) ?? .oneYear
    autoPictureInPictureOffSites =
      try values.decodeIfPresent([UUID: [String]].self, forKey: .autoPictureInPictureOffSites)
      ?? [:]
    mediaDeviceChoices =
      try values.decodeIfPresent(
        [UUID: [String: MediaDeviceChoice]].self, forKey: .mediaDeviceChoices) ?? [:]
    profileHttpsOnlyMode =
      try values.decodeIfPresent([UUID: Bool].self, forKey: .profileHttpsOnlyMode) ?? [:]
    profileDownloadDirectories =
      try values.decodeIfPresent([UUID: String].self, forKey: .profileDownloadDirectories) ?? [:]
    profileDownloadBookmarks =
      try values.decodeIfPresent([UUID: Data].self, forKey: .profileDownloadBookmarks) ?? [:]
  }
}
