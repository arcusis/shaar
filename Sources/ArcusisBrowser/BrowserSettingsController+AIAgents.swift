// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation

extension BrowserSettingsState {
  /// What agents did names sites that were visited, so it goes with the history.
  func clearHistory(runtime: ARCChromiumRuntime, profileID: UUID) async throws {
    try await SettingsHistory.clear(runtime: runtime, profileID: profileID)
    try await clearAgentActivity(of: profileID)
  }

  /// No agent may work in a profile while its data is deleted. If the log cannot be cleared, the
  /// profile is not deleted, so that the user can try again.
  func prepareAIControlForDeletion(of profileID: UUID) async throws {
    #if !SHAAR_APPSTORE
      aiAgents?.turnOffBeforeDeletion(of: profileID)
    #endif
    try await clearAgentActivity(of: profileID)
  }

  /// An action that was still running could end while the engine deleted the profile. If this fails,
  /// the page for AI control says so. The profile is gone, so nobody could try the deletion again.
  func clearLateAgentActivity(of profileID: UUID) async {
    try? await clearAgentActivity(of: profileID)
  }

  private func clearAgentActivity(of profileID: UUID) async throws {
    #if !SHAAR_APPSTORE
      try await aiAgentsActivity?.remove(profileID: profileID)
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
          profiles: profiles, model: model, command: shaarCommand, activity: aiAgentsActivity,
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
