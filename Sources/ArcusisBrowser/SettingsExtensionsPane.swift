// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Settings → Extensions: every extension once on the left, and beside the list what the chosen one
/// does in each profile.
struct SettingsExtensionsPane: View {
  static let listWidth: CGFloat = 224

  let state: BrowserSettingsState
  @State private var model: InstalledExtensionsModel?
  @State private var query = ""
  @State private var chosenID: String?

  private var profiles: [BrowserSettingsProfile] { state.profiles }

  /// Nil for the extensions of all profiles.
  private var onlyProfileID: UUID? {
    guard profiles.count > 1, state.navigation.extensionScope == .oneProfile else { return nil }
    return state.selectedProfileID
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      HStack(spacing: 0) {
        if let model { content(model) }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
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

  // MARK: Header

  private var header: some View {
    @Bindable var navigation = state.navigation
    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 12) {
        Text(BrowserSettingsSection.extensions.title)
          .font(.title2.weight(.semibold))
          .accessibilityAddTraits(.isHeader)
        Spacer(minLength: 8)
        if profiles.count > 1 {
          SettingsSegments(
            name: SettingsL10n.string("Show"), choices: [.allProfiles, .oneProfile],
            selection: $navigation.extensionScope,
            title: { SettingsL10n.string($0 == .allProfiles ? "All profiles" : "One profile") }
          )
          .fixedSize()
          .accessibilityIdentifier("settings.extensions.scope")
        }
      }
      .padding(.top, 8)
      .frame(minHeight: SettingsPageMetrics.headingHeight)
      if onlyProfileID != nil {
        SettingsScopeHeader(
          profiles: profiles,
          selectedProfileID: Binding(
            get: { state.selectedProfileID }, set: { state.selectProfile($0) })
        )
        .padding(.bottom, 8)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 20)
  }

  // MARK: Split

  @ViewBuilder
  private func content(_ model: InstalledExtensionsModel) -> some View {
    let known = model.extensions.filter { item in
      onlyProfileID.map(item.isInstalled) ?? true
    }
    let found = known.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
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
        extensions: found, showsGroups: profiles.count > 1 && onlyProfileID == nil,
        onlyProfileID: onlyProfileID, icon: model.icon,
        chosenID: Binding(get: { chosen?.id }, set: { chosenID = $0 ?? chosenID }))
    }
    .frame(width: Self.listWidth)
    Divider()
    Group {
      if let chosen {
        InstalledExtensionDetails(
          model: model, item: chosen, profiles: profiles, activeProfileID: state.selectedProfileID,
          onlyProfileID: onlyProfileID, pageOrigin: state.pageOrigin,
          selectedTabID: state.selectedTabID
        )
        .id(chosen.id)
      } else {
        nothingToShow(model, isSearch: !known.isEmpty)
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
      if !query.isEmpty {
        Button {
          query = ""
        } label: {
          Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(SettingsL10n.string("Clear search"))
      }
    }
    .padding(.horizontal, 7)
    .frame(height: 24)
    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    .settingsRow(.installedExtensions)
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

/// The left side of the page. Avoids a second `NSTableView` inside the Settings split view so the
/// sidebar list stays the only system list in the window.
private struct InstalledExtensionList: View {
  let extensions: [InstalledExtension]
  /// With one profile there is nothing to tell apart.
  let showsGroups: Bool
  let onlyProfileID: UUID?
  let icon: (InstalledExtension) -> NSImage?
  @Binding var chosenID: String?

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 2) {
        if showsGroups {
          group("In all profiles", extensions.filter(\.isInAllProfiles))
          group("Only in some", extensions.filter { !$0.isInAllProfiles })
        } else {
          ForEach(extensions, content: row)
        }
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 4)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("settings.extensions.list")
  }

  @ViewBuilder
  private func group(_ title: String, _ items: [InstalledExtension]) -> some View {
    if !items.isEmpty {
      HStack(spacing: 6) {
        Text(SettingsL10n.string(title))
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
        Text(items.count, format: .number)
          .font(.caption)
          .foregroundStyle(.tertiary)
      }
      .padding(.horizontal, 8)
      .padding(.top, 6)
      .padding(.bottom, 2)
      ForEach(items, content: row)
    }
  }

  private func row(_ item: InstalledExtension) -> some View {
    let summary = rowSummary(for: item)
    let isSelected = chosenID == item.id
    return Button {
      chosenID = item.id
    } label: {
      HStack(spacing: 9) {
        ExtensionIcon(image: icon(item), size: 26)
          .opacity(isOn(item) ? 1 : 0.4)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 1) {
          Text(item.name)
            .foregroundStyle(isSelected ? .white : .primary)
            .lineLimit(1)
          Text(summary)
            .font(.caption)
            .foregroundStyle(
              isSelected ? AnyShapeStyle(.white.opacity(0.82)) : AnyShapeStyle(.secondary)
            )
            .lineLimit(1)
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 8)
      .frame(height: 40)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        isSelected ? Color.accentColor : Color.clear,
        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
      )
      .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
    .buttonStyle(.plain)
    .help(summary)
    .accessibilityLabel("\(item.name), \(summary)")
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityIdentifier("settings.extensions.row.\(item.id)")
  }

  private func isOn(_ item: InstalledExtension) -> Bool {
    if let onlyProfileID, let place = item.places.first(where: { $0.profileID == onlyProfileID }) {
      return place.state == .on
    }
    return item.isOnSomewhere
  }

  private func rowSummary(for item: InstalledExtension) -> String {
    if let onlyProfileID,
      let place = item.places.first(where: { $0.profileID == onlyProfileID }),
      place.state.isInstalled
    {
      return SettingsL10n.string(place.state == .on ? "On" : "Off")
    }
    return item.summary()
  }
}
