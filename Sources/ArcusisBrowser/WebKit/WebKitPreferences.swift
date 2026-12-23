// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

/// What the user and Shaar saved about pages that WebKit shows.
struct WebKitPreferences: Codable, Equatable {
  var opensListedSites = true
  var choices: [UUID: PageEngineChoices] = [:]
  /// The services whose notice each profile has seen.
  var seenNotices: [UUID: Set<String>] = [:]
  /// Deleted profiles whose WebKit data could not be removed yet.
  var storesToRemove: Set<UUID> = []

  init() {}

  /// A document from another version may lack a field, and must not make the whole file unreadable.
  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    opensListedSites = try values.decodeIfPresent(Bool.self, forKey: .opensListedSites) ?? true
    choices =
      try values.decodeIfPresent([UUID: PageEngineChoices].self, forKey: .choices) ?? [:]
    seenNotices =
      try values.decodeIfPresent([UUID: Set<String>].self, forKey: .seenNotices) ?? [:]
    storesToRemove =
      try values.decodeIfPresent(Set<UUID>.self, forKey: .storesToRemove) ?? []
  }

  mutating func removeProfile(_ profileID: UUID) {
    choices[profileID] = nil
    seenNotices[profileID] = nil
  }
}

extension BrowserPreferencesStore {
  /// The list counts for nothing while the saved switch cannot be read: it may be off.
  func pageEngineRules(for profileID: UUID) -> PageEngineRules {
    PageEngineRules(
      choices: pageEngineChoices(for: profileID),
      usesList: webKit.opensListedSites && !preservesExistingFile,
      allowsPlainHTTP: !httpsOnlyModeEnabled(for: profileID))
  }

  func pageEngineChoices(for profileID: UUID) -> PageEngineChoices {
    webKit.choices[profileID] ?? PageEngineChoices()
  }

  func choosePageEngine(_ engine: PageEngine?, forSite site: String, profileID: UUID) {
    updateWebKit { $0.choices[profileID, default: .init()].choose(engine, forSite: site) }
  }

  func choosePageEngine(_ engine: PageEngine?, for address: URL, profileID: UUID) {
    guard let site = ProtectedVideoSites.site(for: address) else { return }
    choosePageEngine(engine, forSite: site, profileID: profileID)
  }

  /// The user sent the page's site to WebKit by hand. The notice with the way back shows again.
  func openSiteInWebKit(_ address: URL, profileID: UUID) {
    guard let site = ProtectedVideoSites.site(for: address) else { return }
    updateWebKit {
      $0.choices[profileID, default: .init()].choose(.webKit, forSite: site)
      $0.seenNotices[profileID]?.remove(site)
    }
  }

  func setOpensListedSitesInWebKit(_ enabled: Bool) {
    updateWebKit { $0.opensListedSites = enabled }
  }

  /// Whether the profile saw the notice about this page's service. An address without a site has none.
  func hasSeenWebKitNotice(for address: URL, profileID: UUID) -> Bool {
    guard let site = ProtectedVideoSites.site(for: address) else { return true }
    return webKit.seenNotices[profileID]?.contains(site) == true
  }

  func noteWebKitNotice(for address: URL, profileID: UUID) {
    guard !hasSeenWebKitNotice(for: address, profileID: profileID),
      let site = ProtectedVideoSites.site(for: address)
    else { return }
    updateWebKit { $0.seenNotices[profileID, default: []].insert(site) }
  }
}
