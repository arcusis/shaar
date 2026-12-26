// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// The whole Settings window: the pages in the sidebar, with the search above them, and the chosen
/// page beside it.
struct SettingsWindowShell: View {
  nonisolated static let size = CGSize(width: 860, height: 640)
  nonisolated static let minimumSize = CGSize(width: 780, height: 560)
  static let sidebarWidth: CGFloat = 220
  static let minimumPageWidth: CGFloat = 540

  let state: BrowserSettingsState
  @FocusState private var searchHasKeyboard: Bool

  private var navigation: SettingsNavigationModel { state.navigation }

  var body: some View {
    @Bindable var navigation = state.navigation
    let search = SettingsSearchRegistry(without: state.missingRows)
    NavigationSplitView(columnVisibility: .constant(.all)) {
      SettingsSidebar(navigation: navigation, results: search.results(for: navigation.query))
        .searchable(
          text: $navigation.query, placement: .sidebar,
          prompt: Text(SettingsL10n.string("Search Settings"))
        )
        .searchFocused($searchHasKeyboard)
        .onSubmit(of: .search) {
          if let best = search.results(for: navigation.query).first { navigation.show(best.row) }
        }
        .toolbar(removing: .sidebarToggle)
        .navigationSplitViewColumnWidth(Self.sidebarWidth)
    } detail: {
      page
        // The name of the page stands beside the window's buttons, not below them.
        .ignoresSafeArea(.container, edges: .top)
        .navigationSplitViewColumnWidth(min: Self.minimumPageWidth, ideal: 640)
    }
    .background { findCommand }
    .environment(navigation)
  }

  @ViewBuilder
  private var page: some View {
    switch navigation.section {
    case .general: SettingsGeneralPane(state: state)
    case .appearance: SettingsAppearancePane(state: state)
    case .profiles: SettingsProfilesPane(state: state)
    case .extensions: SettingsExtensionsPane(state: state)
    case .privacy: SettingsPrivacyPane(state: state)
    case .shortcuts: SettingsShortcutsPane()
    case .developer: SettingsDeveloperPane(state: state)
    #if !SHAAR_APPSTORE
      case .aiAgents: SettingsAIAgentsPane(state: state)
    #endif
    case .about: SettingsAboutPane(state: state)
    }
  }

  /// Find in the menu belongs to web pages and is off while Settings has the keyboard.
  private var findCommand: some View {
    Button(SettingsL10n.string("Search Settings")) { searchHasKeyboard = true }
      .keyboardShortcut("f")
      .hidden()
      .accessibilityHidden(true)
  }
}
