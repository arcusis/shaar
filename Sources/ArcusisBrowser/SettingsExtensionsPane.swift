// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Settings → Extensions: every extension once, and beside the list what the chosen one does in
/// each profile.
struct SettingsExtensionsPane: View {
  static let listWidth: CGFloat = 224
  let profiles: [BrowserSettingsProfile]
  @Binding var selectedProfileID: UUID?
  let sharedExtensions: SharedExtensionSettingsModel?
  let extensionManager: (UUID) -> ExtensionManagerModel?
  let pageOrigin: (UUID) -> String?
  let selectedTabID: (UUID) -> UUID?
  let onAddExtensions: (UUID) -> Void
  let onLoadUnpacked: (UUID) -> Void
  @State private var model: InstalledExtensionsModel?
  @State private var query = ""
  @State private var chosenID: String?

  var body: some View {
    HStack(spacing: 0) {
      if let model {
        content(model, extensions: model.extensions)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .task(id: profiles.map(\.id)) {
      let model = InstalledExtensionsModel(
        profiles: profiles.map { ($0.id, $0.name) }, manager: extensionManager,
        shared: sharedExtensions)
      self.model = model
      await model.reload()
    }
  }

  @ViewBuilder
  private func content(
    _ model: InstalledExtensionsModel, extensions: [InstalledExtension]
  ) -> some View {
    let found = extensions.filter {
      query.isEmpty || $0.name.localizedStandardContains(query)
    }
    let chosen = found.first { $0.id == chosenID } ?? found.first
    VStack(spacing: 0) {
      HStack(spacing: 6) {
        searchField
        addMenu(model)
      }
      .padding(.horizontal, 10)
      .padding(.top, 10)
      .padding(.bottom, 6)
      InstalledExtensionList(
        extensions: found, showsGroups: profiles.count > 1, icon: model.icon,
        chosenID: Binding(get: { chosen?.id }, set: { chosenID = $0 ?? chosenID }))
    }
    .frame(width: Self.listWidth)
    Divider()
    Group {
      if let chosen {
        InstalledExtensionDetails(
          model: model, item: chosen, profiles: profiles, activeProfileID: selectedProfileID,
          pageOrigin: pageOrigin, selectedTabID: selectedTabID
        )
        .id(chosen.id)
      } else {
        nothingToShow(model, isSearch: !extensions.isEmpty)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var searchField: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      TextField(SettingsL10n.string("Search extensions"), text: $query)
        .textFieldStyle(.plain)
        .accessibilityLabel(SettingsL10n.string("Search extensions"))
        .accessibilityIdentifier("settings.extensions.search")
    }
    .padding(.horizontal, 7)
    .frame(height: 24)
    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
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
      Image(systemName: "plus")
    }
    .menuIndicator(.hidden)
    .fixedSize()
    .help(SettingsL10n.string("Add Extensions…"))
    .accessibilityLabel(SettingsL10n.string("Add Extensions…"))
    .accessibilityIdentifier("settings.extensions.add")
  }

  @ViewBuilder
  private func addItems(for profileID: UUID, _ model: InstalledExtensionsModel) -> some View {
    Button(SettingsL10n.string("Add Extensions…")) { onAddExtensions(profileID) }
    if let manager = model.manager(for: profileID) {
      Divider()
      Toggle(
        SettingsL10n.string("Developer mode"),
        isOn: Binding(
          get: { manager.developerMode }, set: { manager.setDeveloperMode($0) }))
      if manager.developerMode {
        Button(SettingsL10n.string("Load unpacked…")) { onLoadUnpacked(profileID) }
      }
    }
  }

  @ViewBuilder
  private func nothingToShow(_ model: InstalledExtensionsModel, isSearch: Bool) -> some View {
    if isSearch {
      ContentUnavailableView.search(text: query)
    } else if let problem = model.problem {
      VStack(spacing: 8) {
        ContentUnavailableView(
          SettingsL10n.string("Extensions unavailable"), systemImage: "exclamationmark.triangle",
          description: Text(problem)
        )
        .fixedSize(horizontal: false, vertical: true)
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

/// The left side of the page. A system list, so the arrow keys and VoiceOver work as elsewhere.
private struct InstalledExtensionList: View {
  let extensions: [InstalledExtension]
  /// With one profile there is nothing to tell apart.
  let showsGroups: Bool
  let icon: (InstalledExtension) -> NSImage?
  @Binding var chosenID: String?

  var body: some View {
    List(selection: $chosenID) {
      if showsGroups {
        group("In all profiles", extensions.filter(\.isInAllProfiles))
        group("Only in some", extensions.filter { !$0.isInAllProfiles })
      } else {
        ForEach(extensions, content: row)
      }
    }
    .listStyle(.inset)
    .scrollContentBackground(.hidden)
    .accessibilityIdentifier("settings.extensions.list")
  }

  @ViewBuilder
  private func group(_ title: String, _ items: [InstalledExtension]) -> some View {
    if !items.isEmpty {
      Section {
        ForEach(items, content: row)
      } header: {
        HStack(spacing: 6) {
          Text(SettingsL10n.string(title))
          Text(items.count, format: .number).fontWeight(.regular).foregroundStyle(.tertiary)
        }
      }
    }
  }

  private func row(_ item: InstalledExtension) -> some View {
    HStack(spacing: 9) {
      ExtensionIcon(image: icon(item), size: 26)
        .opacity(item.isOnSomewhere ? 1 : 0.4)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 1) {
        Text(item.name).lineLimit(1)
        Text(item.summary()).font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
    }
    .frame(height: 34)
    .listRowSeparator(.hidden)
    .help(item.summary())
    .accessibilityElement(children: .combine)
    .tag(item.id)
  }
}
