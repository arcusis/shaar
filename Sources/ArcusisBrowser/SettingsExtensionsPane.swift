// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Settings → Extensions. The shared list and the per-profile list reuse the views
/// that Settings → Profiles shows, so both places stay in step.
struct SettingsExtensionsPane: View {
  let profiles: [BrowserSettingsProfile]
  @Binding var selectedProfileID: UUID?
  let sharedExtensions: SharedExtensionSettingsModel?
  let extensionManager: (UUID) -> ExtensionManagerModel?
  let pageOrigin: (UUID) -> String?
  let selectedTabID: (UUID) -> UUID?
  let onAddExtensions: (UUID) -> Void
  let onLoadUnpacked: (UUID) -> Void

  private var activeProfile: BrowserSettingsProfile? {
    profiles.first(where: { $0.id == selectedProfileID }) ?? profiles.first
  }

  var body: some View {
    Form {
      if let sharedExtensions {
        globalSection(sharedExtensions)
      }
      if let profile = activeProfile {
        profileSection(profile)
      }
    }
    .formStyle(.grouped)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func globalSection(_ model: SharedExtensionSettingsModel) -> some View {
    Section {
      SharedExtensionSettingsSection(model: model)
      Button(SettingsL10n.string("Sync All Profiles")) {
        Task { await model.reconcileAllProfiles() }
      }
      .accessibilityIdentifier("settings.globalExtensions.sync")
    } header: {
      Text(SettingsL10n.string("Global Extensions"))
    } footer: {
      Text(
        SettingsL10n.string(
          "Global extensions install in every profile automatically and share one toolbar pin. Use Make Global in the list below to add one. You can turn any extension on or off per profile."
        ))
    }
    .task { await model.reload() }
  }

  private func profileSection(_ profile: BrowserSettingsProfile) -> some View {
    Section {
      if profiles.count > 1 {
        Picker(SettingsL10n.string("Profile"), selection: profileSelection(for: profile)) {
          ForEach(profiles) { item in
            Text(item.name).tag(item.id)
          }
        }
      }
      ProfileExtensionsSection(
        model: extensionManager(profile.id),
        pageOrigin: { pageOrigin(profile.id) },
        selectedTabID: { selectedTabID(profile.id) },
        onAddExtensions: { onAddExtensions(profile.id) },
        onLoadUnpacked: { onLoadUnpacked(profile.id) },
        showsScope: true)
    } header: {
      Text(SettingsL10n.string("Installed in Profile"))
    }
  }

  private func profileSelection(for profile: BrowserSettingsProfile) -> Binding<UUID> {
    Binding(
      get: { selectedProfileID ?? profile.id },
      set: { selectedProfileID = $0 })
  }
}
