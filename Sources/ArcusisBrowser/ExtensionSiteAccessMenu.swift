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
          .environment(\.layoutDirection, .leftToRight)
      }
      ForEach(ExtensionSiteAccess.allCases) { access in
        Button(access.title) {
          model.setSiteAccess(
            access, extensionID: item.id, origin: pageOrigin() ?? "", tabID: selectedTabID())
        }
      }
    } label: {
      title.lineLimit(1)
    }
    .frame(maxWidth: 150, alignment: .trailing)
    .accessibilityIdentifier("settings.extensions.siteAccess")
  }

  @ViewBuilder private var title: some View {
    if let access = ExtensionSiteAccess.recognized(item.siteAccess) {
      Text(access.title)
    } else if let summary = Self.hostSummary(item.hostPermissions) {
      summary
    } else {
      Text(SettingsL10n.string("Automatic"))
    }
  }

  /// Whether the extension asks for website access or already reports a site access mode.
  static func applies(to item: ManagedExtension) -> Bool {
    !item.hostPermissions.isEmpty || ExtensionSiteAccess.recognized(item.siteAccess) != nil
  }

  enum HostSummary: View, Equatable {
    case allWebsites
    case patterns(String)

    var body: some View {
      switch self {
      case .allWebsites: Text(SettingsL10n.string("All websites"))
      case .patterns(let hosts): Text(hosts).environment(\.layoutDirection, .leftToRight)
      }
    }
  }

  /// The websites that the extension asks for, in a few words.
  static func hostSummary(_ hosts: [String]) -> HostSummary? {
    guard !hosts.isEmpty else { return nil }
    let lower = Set(hosts.map { $0.lowercased() })
    if lower.contains("<all_urls>") || lower.contains("*://*/*")
      || (lower.contains("http://*/*") && lower.contains("https://*/*"))
    {
      return .allWebsites
    }
    let patterns = hosts.prefix(2).joined(separator: ", ")
    return .patterns(patterns + (hosts.count > 2 ? " +\(hosts.count - 2)" : ""))
  }
}
