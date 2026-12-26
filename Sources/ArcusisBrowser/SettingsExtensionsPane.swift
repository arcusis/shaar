// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Settings → Extensions: every extension once, in one column. A row opens in place and shows what
/// the extension does in each profile.
struct SettingsExtensionsPane: View {
  let state: BrowserSettingsState
  @State private var model: InstalledExtensionsModel?
  @State private var query = ""
  @State private var openedID: String?

  private var profiles: [BrowserSettingsProfile] { state.profiles }

  /// Nil for the extensions of all profiles.
  private var onlyProfileID: UUID? {
    guard profiles.count > 1, state.navigation.extensionScope == .oneProfile else { return nil }
    return state.selectedProfileID
  }

  var body: some View {
    SettingsPage(section: .extensions) {
      bar
    } content: {
      if let model { content(model) }
    }
    .task(id: Reload(profiles: profiles.map(\.id), opening: state.navigation.openings)) {
      let model = InstalledExtensionsModel(
        profiles: profiles.map { ($0.id, $0.name) }, manager: state.extensionManager,
        shared: state.sharedExtensions)
      self.model = model
      await model.reload()
    }
  }

  private struct Reload: Equatable {
    let profiles: [UUID]
    let opening: Int
  }

  // MARK: Bar

  private var bar: some View {
    @Bindable var navigation = state.navigation
    return HStack(spacing: 10) {
      if profiles.count > 1 {
        SettingsSegments(
          name: SettingsL10n.string("Show"), choices: [.allProfiles, .oneProfile],
          selection: $navigation.extensionScope,
          title: { SettingsL10n.string($0 == .allProfiles ? "All profiles" : "One profile") }
        )
        .fixedSize()
        .accessibilityIdentifier("settings.extensions.scope")
      }
      SettingsFilterField(prompt: SettingsL10n.string("Search extensions"), text: $query)
        .accessibilityIdentifier("settings.extensions.search")
        .settingsRow(.installedExtensions)
      if let model { addMenu(model) }
    }
  }

  private func addMenu(_ model: InstalledExtensionsModel) -> some View {
    Menu {
      if profiles.count > 1 {
        ForEach(profiles) { profile in
          Menu(profile.name) { addItems(for: profile.id, model) }
        }
        if model.canShare {
          Divider()
          Button(SettingsL10n.string("Sync All Profiles")) {
            Task { await model.syncAllProfiles() }
          }
        }
      } else if let profile = profiles.first {
        addItems(for: profile.id, model)
      }
    } label: {
      Image(systemName: "plus").spoken(as: SettingsL10n.string("Add Extensions…"))
    }
    .menuIndicator(.hidden)
    .fixedSize()
    .help(SettingsL10n.string("Add Extensions…"))
    .accessibilityIdentifier("settings.extensions.add")
  }

  @ViewBuilder
  private func addItems(for profileID: UUID, _ model: InstalledExtensionsModel) -> some View {
    Button(SettingsL10n.string("Add Extensions…")) { state.openExtensions(for: profileID) }
    if let manager = model.manager(for: profileID) {
      Divider()
      Toggle(
        SettingsL10n.string("Developer mode"),
        isOn: Binding(
          get: { manager.developerMode }, set: { manager.setDeveloperMode($0) }))
      if manager.developerMode {
        Button(SettingsL10n.string("Load unpacked…")) {
          state.chooseUnpackedExtension(for: profileID)
        }
      }
    }
  }

  // MARK: List

  @ViewBuilder
  private func content(_ model: InstalledExtensionsModel) -> some View {
    let known = model.extensions.filter { item in
      onlyProfileID.map(item.isInstalled) ?? true
    }
    let found = known.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
    if onlyProfileID != nil {
      Section {
        SettingsScopeHeader(
          profiles: profiles,
          selectedProfileID: Binding(
            get: { state.selectedProfileID }, set: { state.selectProfile($0) }))
      }
    }
    if found.isEmpty {
      Section {
        // A form gives the message of the system only as much width as it needs.
        nothingToShow(model, isSearch: !known.isEmpty).frame(maxWidth: .infinity)
      }
    } else if profiles.count > 1, onlyProfileID == nil {
      group("In all profiles", found.filter(\.isInAllProfiles), of: found, model)
      group("Only in some", found.filter { !$0.isInAllProfiles }, of: found, model)
    } else {
      Section { rows(found, of: found, model) }
    }
    if let problem = model.problem, !found.isEmpty {
      Section {
        LabeledContent {
          Button(SettingsL10n.string("Retry")) { Task { await model.reload() } }
            .accessibilityIdentifier("settings.extensions.reload")
        } label: {
          Text(problem).foregroundStyle(.red)
            .accessibilityIdentifier("settings.extensions.status")
        }
      }
    }
  }

  @ViewBuilder
  private func group(
    _ title: String, _ items: [InstalledExtension], of found: [InstalledExtension],
    _ model: InstalledExtensionsModel
  ) -> some View {
    if !items.isEmpty {
      Section {
        rows(items, of: found, model)
      } header: {
        HStack(spacing: 6) {
          Text(SettingsL10n.string(title))
          Text(items.count, format: .number).fontWeight(.regular).foregroundStyle(.tertiary)
        }
      }
    }
  }

  @ViewBuilder
  private func rows(
    _ items: [InstalledExtension], of found: [InstalledExtension],
    _ model: InstalledExtensionsModel
  ) -> some View {
    ForEach(items) { item in
      // The only one needs no click before its details.
      let isOpen = openedID == item.id || (found.count == 1 && openedID == nil)
      InstalledExtensionRow(
        model: model, item: item, onlyProfileID: onlyProfileID, isOpen: isOpen
      ) {
        openedID = isOpen ? "" : item.id
      }
      if isOpen {
        InstalledExtensionDetails(
          model: model, item: item, profiles: profiles, activeProfileID: state.selectedProfileID,
          pageOrigin: state.pageOrigin, selectedTabID: state.selectedTabID)
      }
    }
  }

  @ViewBuilder
  private func nothingToShow(_ model: InstalledExtensionsModel, isSearch: Bool) -> some View {
    if isSearch {
      ContentUnavailableView.search(text: query)
    } else if let problem = model.problem {
      ContentUnavailableView {
        Label(
          SettingsL10n.string("Extensions unavailable"), systemImage: "exclamationmark.triangle")
      } description: {
        Text(problem)
      } actions: {
        Button(SettingsL10n.string("Retry")) { Task { await model.reload() } }
          .accessibilityIdentifier("settings.extensions.reload")
      }
    } else if !model.isLoaded {
      ProgressView().controlSize(.small)
    } else {
      ContentUnavailableView(
        SettingsL10n.string("No Extensions"), systemImage: "puzzlepiece.extension",
        description: Text(SettingsL10n.string("Add extensions from the Chrome Web Store.")))
    }
  }
}
