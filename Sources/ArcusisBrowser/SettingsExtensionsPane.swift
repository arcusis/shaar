// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// Settings → Extensions: every extension once on the left, and beside the list what the chosen one
/// does in each profile.
struct SettingsExtensionsPane: View {
  static let listWidth: CGFloat = 224

  let state: BrowserSettingsState
  @State private var query = ""
  @State private var chosenID: String?
  @State private var lastDisplayedIDs: [String] = []
  @State private var restoreListFocusAfterRemoval = false
  @FocusState private var isListFocused: Bool
  @Environment(\.layoutDirection) private var layoutDirection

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
        if let model = state.installedExtensions { content(model) }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .task(id: Reload(profiles: profiles.map(\.id), opening: state.navigation.openings)) {
      let model = state.reloadInstalledExtensions()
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
          // In RTL the detail column sits on the left behind the window's traffic lights.
          .padding(.trailing, layoutDirection == .rightToLeft ? 72 : 0)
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
    let showsGroups = profiles.count > 1 && onlyProfileID == nil
    let displayed = ExtensionListSelection.ordered(found, showsGroups: showsGroups)
    let displayedIDs = displayed.map(\.id)
    let resolvedID = ExtensionListSelection.resolve(
      current: chosenID, previousIDs: lastDisplayedIDs, displayedIDs: displayedIDs)
    let chosen = displayed.first { $0.id == resolvedID }
    HStack(spacing: 0) {
      VStack(spacing: 0) {
        HStack(spacing: 6) {
          searchField
          addMenu(model)
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 6)
        InstalledExtensionList(
          extensions: found, showsGroups: showsGroups, onlyProfileID: onlyProfileID,
          icon: model.icon,
          chosenID: Binding(get: { resolvedID }, set: { chosenID = $0 ?? chosenID }),
          isListFocused: $isListFocused)
      }
      .frame(width: Self.listWidth)
      Divider()
      Group {
        if let chosen {
          InstalledExtensionDetails(
            model: model, item: chosen, profiles: profiles,
            activeProfileID: state.selectedProfileID, onlyProfileID: onlyProfileID,
            pageOrigin: state.pageOrigin, selectedTabID: state.selectedTabID
          )
          .id(chosen.id)
        } else {
          nothingToShow(model, isSearch: !known.isEmpty)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .onChange(of: displayedIDs, initial: true) { oldIDs, newIDs in
      let previous = oldIDs.isEmpty ? lastDisplayedIDs : oldIDs
      let next = ExtensionListSelection.resolve(
        current: chosenID, previousIDs: previous, displayedIDs: newIDs)
      if chosenID != next { chosenID = next }
      lastDisplayedIDs = newIDs
      if restoreListFocusAfterRemoval {
        restoreListFocusAfterRemoval = false
        if next != nil { isListFocused = true }
      }
    }
    .onChange(of: model.lastRemoval) { _, removal in
      guard let removal else { return }
      focusListAfterRemoval(removal)
    }
    .onChange(of: query) { _, _ in
      restoreListFocusAfterRemoval = false
    }
  }

  private func focusListAfterRemoval(_ removal: InstalledExtensionsModel.Removal) {
    let leavesList =
      (onlyProfileID != nil && onlyProfileID == removal.profileID) || !removal.remainsInOtherProfile
    guard leavesList else {
      restoreListFocusAfterRemoval = false
      return
    }
    let queryAtRemoval = query
    restoreListFocusAfterRemoval = true
    isListFocused = true
    Task { @MainActor in
      await Task.yield()
      if query == queryAtRemoval { isListFocused = true }
    }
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
    let title = SettingsL10n.string("Add Extensions…")
    return PopUpMenuButton(
      style: .push(symbol: "plus"),
      spokenName: title,
      help: title,
      identifier: "settings.extensions.add"
    ) {
      addMenuItems(model)
    }
    .fixedSize()
  }

  private func addMenuItems(_ model: InstalledExtensionsModel) -> [PopUpMenuButton.Item] {
    if profiles.count > 1 {
      var entries = profiles.map { profile in
        PopUpMenuButton.Item.submenu(
          title: profile.name, items: addItems(for: profile.id, model))
      }
      if model.canShare {
        entries.append(.separator)
        entries.append(
          .action(title: SettingsL10n.string("Sync All Profiles")) {
            Task { await model.syncAllProfiles() }
          })
      }
      return entries
    }
    guard let profile = profiles.first else { return [] }
    return addItems(for: profile.id, model)
  }

  private func addItems(
    for profileID: UUID, _ model: InstalledExtensionsModel
  ) -> [PopUpMenuButton.Item] {
    var entries: [PopUpMenuButton.Item] = [
      .action(title: SettingsL10n.string("Add Extensions…")) {
        state.openExtensions(for: profileID)
      }
    ]
    if let manager = model.manager(for: profileID) {
      entries.append(.separator)
      entries.append(
        .action(title: SettingsL10n.string("Developer mode"), isOn: manager.developerMode) {
          manager.setDeveloperMode(!manager.developerMode)
        })
      if manager.developerMode {
        entries.append(
          .action(title: SettingsL10n.string("Load unpacked…")) {
            state.chooseUnpackedExtension(for: profileID)
          })
      }
    }
    return entries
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

/// Picks which extension stays chosen when the list changes (removal, search filter, or scope).
enum ExtensionListSelection {
  /// The extensions in the exact top-to-bottom order shown in the list.
  static func ordered(
    _ extensions: [InstalledExtension], showsGroups: Bool
  ) -> [InstalledExtension] {
    guard showsGroups else { return extensions }
    return extensions.filter(\.isInAllProfiles) + extensions.filter { !$0.isInAllProfiles }
  }

  /// Keeps `current` when still shown; otherwise picks the next surviving item after its former
  /// position, or the previous surviving item if it was last.
  static func resolve(
    current: String?, previousIDs: [String], displayedIDs: [String]
  ) -> String? {
    guard !displayedIDs.isEmpty else { return nil }
    if let current, displayedIDs.contains(current) { return current }
    if let current, let oldIndex = previousIDs.firstIndex(of: current) {
      let visible = Set(displayedIDs)
      if let next = previousIDs[(oldIndex + 1)...].first(where: { visible.contains($0) }) {
        return next
      }
      if let previous = previousIDs[..<oldIndex].reversed().first(where: { visible.contains($0) }) {
        return previous
      }
    }
    return displayedIDs.first
  }
}

/// The left side of the page: a real macOS `List` so the extensions column is a single keyboard
/// stop with arrow keys, Home/End, type-to-select, and automatic scroll-into-view.
private struct InstalledExtensionList: View {
  let extensions: [InstalledExtension]
  /// With one profile there is nothing to tell apart.
  let showsGroups: Bool
  let onlyProfileID: UUID?
  let icon: (InstalledExtension) -> NSImage?
  @Binding var chosenID: String?
  var isListFocused: FocusState<Bool>.Binding

  private var orderedExtensions: [InstalledExtension] {
    ExtensionListSelection.ordered(extensions, showsGroups: showsGroups)
  }

  var body: some View {
    ScrollViewReader { proxy in
      List(
        selection: Binding(
          get: { chosenID },
          set: { if let id = $0 { chosenID = id } })
      ) {
        if showsGroups {
          group("In all profiles", extensions.filter(\.isInAllProfiles))
          group("Only in some", extensions.filter { !$0.isInAllProfiles })
        } else {
          ForEach(extensions, content: row)
        }
      }
      .listStyle(.inset)
      .scrollContentBackground(.hidden)
      .focused(isListFocused)
      .accessibilityIdentifier("settings.extensions.list")
      .onChange(of: chosenID) { _, id in
        guard let id else { return }
        proxy.scrollTo(id)
      }
      .onKeyPress(.home) {
        guard let first = orderedExtensions.first?.id else { return .ignored }
        chosenID = first
        proxy.scrollTo(first)
        return .handled
      }
      .onKeyPress(.end) {
        guard let last = orderedExtensions.last?.id else { return .ignored }
        chosenID = last
        proxy.scrollTo(last)
        return .handled
      }
    }
  }

  @ViewBuilder
  private func group(_ title: String, _ items: [InstalledExtension]) -> some View {
    if !items.isEmpty {
      Section {
        ForEach(items, content: row)
      } header: {
        HStack(spacing: 6) {
          Text(SettingsL10n.string(title))
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
          Text(items.count, format: .number)
            .font(.caption)
            .foregroundStyle(.tertiary)
        }
      }
    }
  }

  private func row(_ item: InstalledExtension) -> some View {
    let summary = rowSummary(for: item)
    return HStack(spacing: 9) {
      ExtensionIcon(image: icon(item), size: 26)
        .opacity(isOn(item) ? 1 : 0.4)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 1) {
        Text(item.name)
          .lineLimit(1)
        Text(summary)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Spacer(minLength: 0)
    }
    .padding(.vertical, 2)
    .frame(minHeight: 36, alignment: .leading)
    .contentShape(Rectangle())
    .help(summary)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(item.name), \(summary)")
    .accessibilityAddTraits(chosenID == item.id ? .isSelected : [])
    .accessibilityIdentifier("settings.extensions.row.\(item.id)")
    .typeSelectEquivalent(Text(item.name))
    .tag(item.id)
    .listRowInsets(EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6))
    .listRowSeparator(.hidden)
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
