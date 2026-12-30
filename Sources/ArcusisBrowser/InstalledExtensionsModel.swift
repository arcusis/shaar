// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Observation

/// The extensions of all profiles together, and what can be done with one of them. Each profile's
/// own model answers for its copy, the shared one for the extensions of all profiles.
@MainActor @Observable
final class InstalledExtensionsModel {
  private let profiles: [(id: UUID, name: String)]
  private let managers: [UUID: ExtensionManagerModel]
  private let shared: SharedExtensionSettingsModel?
  struct Removal: Equatable {
    let sequence: Int
    /// Nil when removed from every profile; otherwise the single profile it was removed from.
    let profileID: UUID?
    let remainsInOtherProfile: Bool
  }

  /// Whether every profile was asked at least once.
  private(set) var isLoaded = false
  /// Updated on each removal so the pane knows whether to restore keyboard focus to the list.
  private(set) var lastRemoval: Removal?

  init(
    profiles: [(id: UUID, name: String)], manager: (UUID) -> ExtensionManagerModel?,
    shared: SharedExtensionSettingsModel?
  ) {
    self.profiles = profiles
    self.shared = shared
    managers = Dictionary(
      uniqueKeysWithValues: profiles.compactMap { profile in
        manager(profile.id).map { (profile.id, $0) }
      })
  }

  var canShare: Bool { shared != nil }

  /// The last thing that went wrong, from any profile.
  var problem: String? {
    shared?.error ?? profiles.lazy.compactMap { self.managers[$0.id]?.status }.first
  }

  var extensions: [InstalledExtension] {
    InstalledExtension.list(
      profiles: profiles, copies: managers.mapValues(\.extensions), shared: shared?.rows ?? [],
      sharedIDs: shared?.globalIDs ?? [])
  }

  /// Opens every profile, because only a loaded profile can list its extensions.
  func reload() async {
    await shared?.reload()
    for manager in managers.values { manager.refresh() }
    isLoaded = true
  }

  func syncAllProfiles() async { await shared?.reconcileAllProfiles() }

  func manager(for profileID: UUID) -> ExtensionManagerModel? { managers[profileID] }

  func icon(of item: InstalledExtension) -> NSImage? {
    item.installedPlaces.lazy.compactMap { self.managers[$0.profileID]?.icons[item.id] }.first
  }

  /// The copy in `preferred`, or in the first profile that has one.
  func copy(
    of item: InstalledExtension, preferring preferred: UUID?
  ) -> (place: ExtensionPlace, item: ManagedExtension, manager: ExtensionManagerModel)? {
    let place =
      item.installedPlaces.first { $0.profileID == preferred } ?? item.installedPlaces.first
    guard let place, let manager = managers[place.profileID],
      let copy = manager.extensions.first(where: { $0.id == item.id })
    else { return nil }
    return (place, copy, manager)
  }

  func setEnabled(_ enabled: Bool, _ item: InstalledExtension, in profileID: UUID) {
    managers[profileID]?.setEnabled(item.id, enabled: enabled)
  }

  func isPinned(_ item: InstalledExtension) -> Bool {
    if item.isInAllProfiles, let shared { return shared.pinnedIDs.contains(item.id) }
    return holders(of: item).contains { $0.pinnedIDs.contains(item.id) }
  }

  func setPinned(_ pinned: Bool, _ item: InstalledExtension) {
    if item.isInAllProfiles, let shared {
      shared.setPinned(item.id, pinned: pinned)
    } else {
      for manager in holders(of: item) { manager.setPinned(item.id, pinned: pinned) }
    }
  }

  @discardableResult
  func useInAllProfiles(_ item: InstalledExtension, from preferred: UUID?) -> Task<Void, Never>? {
    copy(of: item, preferring: preferred)?.manager.setGlobal(item.id, global: true)
  }

  /// Every profile keeps the copy it has. From then on they share nothing.
  @discardableResult
  func useInSomeProfiles(_ item: InstalledExtension, from preferred: UUID?) -> Task<Void, Never>? {
    actingManager(for: item, preferring: preferred)?.setGlobal(item.id, global: false)
  }

  func remove(_ item: InstalledExtension, from profileID: UUID) {
    let remainsElsewhere =
      item.isInAllProfiles || item.installedPlaces.contains { $0.profileID != profileID }
    managers[profileID]?.remove(item.id)
    lastRemoval = Removal(
      sequence: (lastRemoval?.sequence ?? 0) + 1, profileID: profileID,
      remainsInOtherProfile: remainsElsewhere)
  }

  func removeEverywhere(_ item: InstalledExtension, from preferred: UUID?) {
    if item.isInAllProfiles {
      actingManager(for: item, preferring: preferred)?.removeEverywhere(item.id)
    } else {
      for manager in holders(of: item) { manager.remove(item.id) }
    }
    lastRemoval = Removal(
      sequence: (lastRemoval?.sequence ?? 0) + 1, profileID: nil, remainsInOtherProfile: false)
  }

  func addBack(_ item: InstalledExtension, to profileID: UUID) async {
    await shared?.addBack(extensionID: item.id, profileID: profileID)
  }

  func installAgain(in profileID: UUID) async { await shared?.reconcile(profileID: profileID) }

  private func holders(of item: InstalledExtension) -> [ExtensionManagerModel] {
    item.installedPlaces.compactMap { managers[$0.profileID] }
  }

  /// An extension of all profiles can be changed from a profile that has no copy of it.
  private func actingManager(
    for item: InstalledExtension, preferring preferred: UUID?
  ) -> ExtensionManagerModel? {
    copy(of: item, preferring: preferred)?.manager
      ?? profiles.lazy.compactMap { self.managers[$0.id] }.first
  }
}
