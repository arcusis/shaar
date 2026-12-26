// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

/// The pages of Settings, in the order of the sidebar. The sidebar, the window and the search read
/// this one list, so a page that a build leaves out is missing everywhere.
enum BrowserSettingsSection: String, CaseIterable, Identifiable {
  case general
  case appearance
  case profiles
  case extensions
  case privacy
  case shortcuts
  case developer
  #if !SHAAR_APPSTORE
    case aiAgents
  #endif
  case about

  enum Group: CaseIterable, Identifiable {
    case browser, safety, powerTools, system

    var id: Self { self }

    /// The last group needs no name for its only page.
    var title: String? {
      switch self {
      case .browser: SettingsL10n.string("Browser")
      case .safety: SettingsL10n.string("Safety & Controls")
      case .powerTools: SettingsL10n.string("Power Tools")
      case .system: nil
      }
    }

    var sections: [BrowserSettingsSection] {
      BrowserSettingsSection.allCases.filter { $0.group == self }
    }
  }

  var id: Self { self }

  var group: Group {
    switch self {
    case .general, .appearance, .profiles, .extensions: .browser
    case .privacy, .shortcuts: .safety
    case .developer: .powerTools
    #if !SHAAR_APPSTORE
      case .aiAgents: .powerTools
    #endif
    case .about: .system
    }
  }

  var title: String { title(language: .currentLaunchLanguage) }

  func title(language: BrowserLanguage) -> String {
    guard self != .about else {
      return BrowserLocalization.format(
        "About %@", table: "Settings", language: language,
        arguments: [.string(ProductIdentity.name)])
    }
    return BrowserLocalization.string(titleKey, table: "Settings", language: language)
  }

  private var titleKey: String {
    switch self {
    case .general: "General"
    case .appearance: "Appearance & Sidebar"
    case .profiles: "Profiles & Spaces"
    case .extensions: "Extensions"
    case .privacy: "Privacy & Security"
    case .shortcuts: "Shortcuts"
    case .developer: "Developer & Localhost"
    #if !SHAAR_APPSTORE
      case .aiAgents: "AI Agents"
    #endif
    case .about: "About %@"
    }
  }

  var symbol: String {
    switch self {
    case .general: "gearshape.fill"
    case .appearance: "paintbrush.fill"
    case .profiles: "person.2.fill"
    case .extensions: "puzzlepiece.extension.fill"
    case .privacy: "hand.raised.fill"
    case .shortcuts: "command"
    case .developer: "hammer.fill"
    #if !SHAAR_APPSTORE
      case .aiAgents: "sparkles"
    #endif
    case .about: "info.circle.fill"
    }
  }

  /// No two pages share a color.
  var tint: Color {
    switch self {
    case .general: .gray
    case .appearance: .indigo
    case .profiles: .teal
    case .extensions: .purple
    case .privacy: .blue
    case .shortcuts: .orange
    case .developer: .green
    #if !SHAAR_APPSTORE
      case .aiAgents: .mint
    #endif
    case .about: Color(nsColor: .darkGray)
    }
  }
}
