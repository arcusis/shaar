// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

/// What an extension does in one profile.
struct ExtensionPlace: Identifiable, Equatable {
  enum State: Equatable {
    case on, off, installing, failed
    /// Somebody removed it from this profile; the other profiles keep it.
    case removed
    case notInstalled

    var isInstalled: Bool { self == .on || self == .off }
  }

  let profileID: UUID
  let profileName: String
  let state: State
  let mayDisable: Bool
  var id: UUID { profileID }
}

/// An extension as Settings lists it: once, with every profile.
struct InstalledExtension: Identifiable, Equatable {
  let id: String
  let name: String
  let version: String
  let isInAllProfiles: Bool
  /// In the order of the profiles.
  let places: [ExtensionPlace]

  var installedPlaces: [ExtensionPlace] { places.filter(\.state.isInstalled) }
  var isOnSomewhere: Bool { places.contains { $0.state == .on } }

  func isInstalled(in profileID: UUID) -> Bool {
    installedPlaces.contains { $0.profileID == profileID }
  }

  /// `copies` are the installed extensions of each profile. `shared` are the extensions that belong
  /// to all profiles; they explain why a profile has no copy. `sharedIDs` are known before the
  /// profiles are loaded.
  static func list(
    profiles: [(id: UUID, name: String)], copies: [UUID: [ManagedExtension]],
    shared: [SharedExtensionSettingsRow], sharedIDs: Set<String> = [],
    language: BrowserLanguage = .currentLaunchLanguage
  ) -> [InstalledExtension] {
    let byProfile = copies.mapValues { items in
      Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
    let sharedByID = Dictionary(uniqueKeysWithValues: shared.map { ($0.id, $0) })
    let ids = Set(byProfile.values.flatMap(\.keys)).union(sharedByID.keys)
    let list = ids.map { id in
      let row = sharedByID[id]
      let known = profiles.lazy.compactMap { byProfile[$0.id]?[id] }.first
      return InstalledExtension(
        id: id, name: known?.name ?? row?.name ?? id, version: known?.version ?? row?.version ?? "",
        isInAllProfiles: row != nil || sharedIDs.contains(id),
        places: profiles.map { profile in
          let item = byProfile[profile.id]?[id]
          return ExtensionPlace(
            profileID: profile.id, profileName: profile.name,
            state: state(of: item, shared: row?.profiles[profile.id]),
            mayDisable: item?.mayDisable ?? false)
        })
    }
    return sorted(list, language: language)
  }

  private static func state(
    of item: ManagedExtension?, shared: SharedExtensionProfileState?
  ) -> ExtensionPlace.State {
    if let item { return item.enabled ? .on : .off }
    guard let shared else { return .notInstalled }
    // The shared list can know a copy before the profile itself has answered.
    if let enabled = shared.enabled { return enabled ? .on : .off }
    if shared.optedOut { return .removed }
    if shared.pending { return .installing }
    return shared.failed ? .failed : .notInstalled
  }

  private static func sorted(
    _ list: [InstalledExtension], language: BrowserLanguage
  ) -> [InstalledExtension] {
    let locale = Locale(identifier: language.localeIdentifier)
    return list.sorted { lhs, rhs in
      let order = lhs.name.compare(
        rhs.name, options: [.caseInsensitive, .diacriticInsensitive, .numeric], locale: locale)
      return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
    }
  }

  /// Where the extension is on, in one line.
  func summary(language: BrowserLanguage = .currentLaunchLanguage) -> String {
    func text(_ key: String) -> String {
      BrowserLocalization.string(key, table: "Settings", language: language)
    }
    func names(_ key: String, _ state: ExtensionPlace.State) -> String? {
      let names = places.filter { $0.state == state }.map(\.profileName)
      guard !names.isEmpty else { return nil }
      return BrowserLocalization.format(
        key, table: "Settings", language: language,
        arguments: [.string(names.joined(separator: ", "))])
    }
    if places.count == 1, let state = places.first?.state, state.isInstalled {
      return text(state == .on ? "On" : "Off")
    }
    var parts = [names("Off in %@", .off)]
    if isInAllProfiles {
      parts += [
        names("Removed from %@", .removed), names("Installing in %@", .installing),
        names("Install failed in %@", .failed), names("Not installed in %@", .notInstalled),
      ]
    } else {
      parts.insert(names("Only in %@", .on), at: 0)
    }
    let known = parts.compactMap { $0 }
    return known.isEmpty ? text("On in all profiles") : known.joined(separator: " · ")
  }
}
