// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore

extension BrowserImportSource {
  /// Every browser that Shaar can read, in the order in which it offers them.
  static let offered: [BrowserImportSource] = [.arc, .chrome, .safari, .firefox, .edge, .brave]

  private var bundleIdentifier: String {
    switch self {
    case .arc: "company.thebrowser.Browser"
    case .chrome: "com.google.Chrome"
    case .edge: "com.microsoft.edgemac"
    case .firefox: "org.mozilla.firefox"
    case .brave: "com.brave.Browser"
    case .safari: "com.apple.Safari"
    }
  }

  /// Only whether the app is there. Its data is not looked at before the person chose it.
  var application: URL? {
    NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
  }

  /// The icon of the installed app, or nil on a Mac without it.
  var icon: NSImage? { application.map { NSWorkspace.shared.icon(forFile: $0.path) } }

  /// Where the file panel starts.
  var panelFolder: URL? {
    switch self {
    case .arc: ArcSidebar.usualFolder
    case .safari: BrowserProfileList.safariFolder
    case .chrome, .edge, .brave, .firefox: BrowserProfileList.usualFolder(of: self)
    }
  }
}
