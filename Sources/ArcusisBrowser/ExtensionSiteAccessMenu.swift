// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Which websites an extension may read and change. The choice counts for one profile.
struct ExtensionSiteAccessMenu: View {
  let model: ExtensionManagerModel
  let item: ManagedExtension
  let pageOrigin: () -> String?
  let selectedTabID: () -> UUID?

  var body: some View {
    Menu {
      if let origin = pageOrigin() {
        Text(origin)
      }
      ForEach(ExtensionSiteAccess.allCases) { access in
        Button(access.title) {
          model.setSiteAccess(
            access, extensionID: item.id, origin: pageOrigin() ?? "", tabID: selectedTabID())
        }
      }
    } label: {
      Text(title).lineLimit(1)
    }
    .frame(maxWidth: 150, alignment: .trailing)
    .accessibilityIdentifier("settings.extensions.siteAccess")
  }

  private var title: String {
    ExtensionSiteAccess.recognized(item.siteAccess)?.title
      ?? Self.hostSummary(item.hostPermissions) ?? SettingsL10n.string("Site access")
  }

  /// The websites that the extension asks for, in a few words.
  static func hostSummary(_ hosts: [String]) -> String? {
    guard !hosts.isEmpty else { return nil }
    let lower = Set(hosts.map { $0.lowercased() })
    if lower.contains("<all_urls>") || lower.contains("*://*/*")
      || (lower.contains("http://*/*") && lower.contains("https://*/*"))
    {
      return SettingsL10n.string("All websites")
    }
    return hosts.prefix(2).joined(separator: ", ")
      + (hosts.count > 2 ? " +\(hosts.count - 2)" : "")
  }
}
