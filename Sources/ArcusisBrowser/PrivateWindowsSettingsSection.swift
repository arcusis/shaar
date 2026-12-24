// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import SwiftUI

/// What private windows protect, and whether websites may save anything in them.
struct PrivateWindowsSettingsSection: View {
  /// An older engine blocks what websites save in every private window, so there is nothing to choose.
  var canKeepSiteData = ARCPrivateSiteDataAvailable()
  @AppStorage(PrivateWindowPreferences.keepsSiteDataKey) private var keepsSiteData = true

  var body: some View {
    Section {
      if canKeepSiteData {
        Picker(SettingsL10n.string("Cookies and site storage"), selection: $keepsSiteData) {
          Text(SettingsL10n.string("Keep until the last private window closes")).tag(true)
          Text(SettingsL10n.string("Block for every site")).tag(false)
        }
        .accessibilityIdentifier("settings.privateSiteData")
      } else {
        engineControlled("Cookies and site storage")
      }
      engineControlled("Trackers")
      engineControlled("HTTPS-only browsing")
      engineControlled("Referrers")
      engineControlled("WebRTC local IP exposure")
      engineControlled("Extensions")
    } header: {
      Text(SettingsL10n.string("Private Windows"))
    } footer: {
      VStack(alignment: .leading, spacing: 6) {
        if canKeepSiteData {
          Text(
            SettingsL10n.string(
              "Some sites do not work when it is blocked. A change applies after the last private window has closed."
            ))
        }
        Text(
          SettingsL10n.string(
            "The private start page shows which protections are active. Use site controls to allow cookies for a specific site."
          ))
      }
    }
  }

  private func engineControlled(_ name: String) -> some View {
    LabeledContent(
      SettingsL10n.string(name), value: SettingsL10n.string("Engine controlled"))
  }
}
