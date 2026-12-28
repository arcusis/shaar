// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// The switch for protected video, and the sites whose engine the user chose for one profile.
struct ProtectedVideoSettings: View {
  let profileID: UUID
  let preferences: BrowserPreferencesStore
  @State private var newSite = ""

  private static var explanation: String {
    #if SHAAR_APPSTORE
      SettingsL10n.string(
        "Some streaming services do not play protected video in Chromium. Extensions and Picture in Picture do not work in the macOS web engine."
      )
    #else
      SettingsL10n.string(
        "Some streaming services do not play protected video in Chromium. Extensions do not work in the macOS web engine."
      )
    #endif
  }

  private var choices: PageEngineChoices { preferences.pageEngineChoices(for: profileID) }

  var body: some View {
    Section {
      Toggle(
        SettingsL10n.string("Open streaming services in the macOS web engine"),
        isOn: Binding(
          get: { preferences.webKit.opensListedSites },
          set: { preferences.setOpensListedSitesInWebKit($0) })
      )
      .accessibilityIdentifier("settings.protectedVideo")
    } header: {
      Text(SettingsL10n.string("Protected video")).settingsRow(.protectedVideo)
    } footer: {
      Text(Self.explanation)
    }
    Section(SettingsL10n.string("Your sites")) {
      ForEach(choices.sites, id: \.self) { siteRow($0) }
      HStack {
        TextField(
          SettingsL10n.string("Add a website"), text: $newSite,
          prompt: Text(verbatim: "example.com")
        )
        .onSubmit(addSite)
        .accessibilityIdentifier("settings.protectedVideo.newSite")
        Button(SettingsL10n.string("Add"), action: addSite)
          .disabled(address == nil)
      }
    }
  }

  private func siteRow(_ site: String) -> some View {
    HStack {
      Picker(site, selection: engine(of: site)) {
        Text(verbatim: "Chromium").tag(PageEngine.chromium)
        Text(SettingsL10n.string("macOS web engine")).tag(PageEngine.webKit)
      }
      Button(SettingsL10n.string("Remove")) {
        preferences.choosePageEngine(nil, forSite: site, profileID: profileID)
      }
      .accessibilityLabel(SettingsL10n.format("Remove %@", .string(site)))
    }
  }

  private func engine(of site: String) -> Binding<PageEngine> {
    Binding(
      get: { choices.engine(forSite: site) ?? .chromium },
      set: { preferences.choosePageEngine($0, forSite: site, profileID: profileID) })
  }

  private var address: URL? { NavigationInput.address(for: newSite) }

  private func addSite() {
    guard let address else { return }
    preferences.choosePageEngine(.webKit, for: address, profileID: profileID)
    newSite = ""
  }
}
