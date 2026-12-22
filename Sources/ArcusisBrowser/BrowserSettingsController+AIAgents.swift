// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

extension BrowserSettingsState {
  /// No agent may work in a profile while its data is deleted.
  func prepareAIControlForDeletion(of profileID: UUID) {
    #if !SHAAR_APPSTORE
      aiAgents?.turnOffBeforeDeletion(of: profileID)
    #endif
  }

  func forgetAIControl(of profileID: UUID) {
    #if !SHAAR_APPSTORE
      aiAgents?.forgetDeletedProfile(profileID)
    #endif
  }
}

#if !SHAAR_APPSTORE
  extension BrowserSettingsState {
    /// `nil` until the app sets `aiAgents`. Nothing shows this page yet.
    var aiAgentsPane: SettingsAIAgentsPane? {
      aiAgents.map { model in
        SettingsAIAgentsPane(
          profiles: profiles, model: model,
          extensionWarnings: { [weak self] in self?.extensionWarnings(for: $0) ?? [] })
      }
    }

    private func extensionWarnings(for profileID: UUID) -> [String] {
      let extensions = extensionManager(for: profileID)?.extensions ?? []
      let isGlobal = sharedExtensions?.isGlobal ?? { _ in false }
      return Self.extensionWarnings(for: extensions, isGlobal: isGlobal)
    }

    /// Extensions are not agents, and a permission of an agent does not limit them.
    static func extensionWarnings(
      for extensions: [ManagedExtension], isGlobal: (String) -> Bool
    ) -> [String] {
      let enabled = extensions.filter(\.enabled)
      var warnings: [String] = []
      if enabled.contains(where: \.readsAllSites) {
        warnings.append(
          SettingsL10n.string(
            "An extension in this profile has access to all sites. It can read and change pages while an agent uses them."
          ))
      }
      if enabled.contains(where: { isGlobal($0.id) }) {
        warnings.append(
          SettingsL10n.string(
            "A global extension is on in this profile. What it saves is shared with your other profiles."
          ))
      }
      return warnings
    }
  }

  extension ManagedExtension {
    private static let allSites: Set<String> = [
      "<all_urls>", "*://*/*", "http://*/*", "https://*/*",
    ]

    fileprivate var readsAllSites: Bool {
      if let access = ExtensionSiteAccess.recognized(siteAccess) { return access == .onAllSites }
      return hostPermissions.contains { Self.allSites.contains($0.lowercased()) }
    }
  }
#endif
