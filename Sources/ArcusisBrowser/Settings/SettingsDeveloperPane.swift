// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

/// What developers set once: local pages, the editor for their source code, and what belongs to one
/// profile, such as website simulations and unpacked extensions.
struct SettingsDeveloperPane: View {
  let state: BrowserSettingsState
  @AppStorage(DevelopmentModePreference.key) private var developmentModeEnabled = true
  @AppStorage(InspectorSourceEditor.defaultsKey) private var savedEditor =
    InspectorSourceEditor.vscode.rawValue
  @State private var showsDetectedRules = false

  var body: some View {
    SettingsPage(section: .developer) {
      developmentMode
      sourceEditorAndFolders
      if let profileID = state.selectedProfileID { profileSections(profileID) }
    }
  }

  private var detectedRulesSummary: String {
    let hosts = DevelopmentPage.localHosts.prefix(2).joined(separator: ", ")
    let ports = SettingsL10n.format(
      "%lld ports", .integer(DevelopmentPage.localNetworkPorts.count))
    return "\(hosts) · \(ports)"
  }

  private var developmentMode: some View {
    Section {
      Toggle(
        SettingsL10n.string("Automatically turn on Dev Mode for local pages"),
        isOn: $developmentModeEnabled
      )
      .accessibilityIdentifier("settings.developer.isOn")
      .settingsRow(.developmentMode)
      SettingsDisclosureRow(
        name: SettingsL10n.string("Detected hosts and ports"),
        summary: detectedRulesSummary,
        isOpen: $showsDetectedRules
      ) {
        Text(SettingsL10n.string("Detected hosts and ports"))
        Spacer(minLength: 8)
        Text(detectedRulesSummary)
          .font(.callout)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .environment(\.layoutDirection, .leftToRight)
      }
      .accessibilityIdentifier("settings.developer.detectedHosts")
      if showsDetectedRules {
        rule("Always local", DevelopmentPage.localHosts)
        rule("In your network on these ports", DevelopmentPage.localNetworkPorts.map(String.init))
      }
    } header: {
      DeveloperSectionHeader(
        title: SettingsL10n.string("Local development"),
        subtitle: SettingsL10n.string(
          "Show Dev Mode in the toolbar automatically when you open a local dev server."))
    }
  }

  private func rule(_ title: String, _ values: [String]) -> some View {
    LabeledContent(SettingsL10n.string(title)) {
      Text(verbatim: values.joined(separator: ", "))
        .font(.callout.monospaced())
        .foregroundStyle(developmentModeEnabled ? .secondary : .tertiary)
        .multilineTextAlignment(.trailing)
        .textSelection(.enabled)
        .environment(\.layoutDirection, .leftToRight)
    }
  }

  private var sourceEditorAndFolders: some View {
    Section {
      Picker(
        SettingsL10n.string("Source editor"),
        selection: Binding(
          get: { InspectorSourceEditor(rawValue: savedEditor) ?? .vscode },
          set: { savedEditor = $0.rawValue })
      ) {
        ForEach(InspectorSourceEditor.allCases) { Text($0.label).tag($0) }
      }
      .accessibilityIdentifier("settings.developer.editor")
      .settingsRow(.sourceEditor)
      ProjectFolderRows()
    } header: {
      DeveloperSectionHeader(
        title: SettingsL10n.string("Source editor & project folders"),
        subtitle: SettingsL10n.string(
          "Shaar opens files from these folders in your editor without asking.")
      )
      .settingsRow(.projectFolders)
    }
  }

  @ViewBuilder
  private func profileSections(_ profileID: UUID) -> some View {
    SimulationSettings(preferences: state.preferences, profileID: profileID) {
      SettingsScopeHeader(
        profiles: state.profiles,
        selectedProfileID: Binding(
          get: { state.selectedProfileID }, set: { state.selectProfile($0) })
      )
      .foregroundStyle(.primary)
      .padding(.top, 16)
    }
    if let extensions = state.extensionManager(for: profileID) {
      UnpackedExtensionSettings(
        model: extensions,
        load: { state.chooseUnpackedExtension(for: profileID) },
        reload: { state.reloadUnpackedExtension($0, for: profileID) }
      )
    }
  }
}

private struct DeveloperSectionHeader: View {
  let title: String
  let subtitle: String

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
      Text(subtitle)
        .font(.subheadline)
        .fontWeight(.regular)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

// MARK: - Project folders

/// The folders whose files the Inspector may hand to an editor. The Inspector adds to them too.
struct ProjectFolderRows: View {
  @State private var trusted: InspectorWorkspaceRoots
  @State private var folders: [String]
  @State private var wasRefused = false
  private let chooseFolder: @MainActor () -> URL?

  init(
    trusted: InspectorWorkspaceRoots = InspectorWorkspaceRoots(),
    chooseFolder: @escaping @MainActor () -> URL? = {
      SettingsFolderPanel.choose(message: SettingsL10n.string("Choose the folder of one project."))
    }
  ) {
    _trusted = State(initialValue: trusted)
    _folders = State(initialValue: trusted.roots)
    self.chooseFolder = chooseFolder
  }

  var body: some View {
    Group {
      if folders.isEmpty {
        Text(SettingsL10n.string("No folders yet")).foregroundStyle(.secondary)
      }
      ForEach(folders, id: \.self) { folder in
        HStack {
          Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
          SettingsTechnicalText((folder as NSString).abbreviatingWithTildeInPath)
          Spacer(minLength: 8)
          SettingsRemoveButton(name: folder) {
            trusted.forget(folder)
            folders = trusted.roots
          }
        }
      }
      Button(SettingsL10n.string("Add Folder…"), action: add)
        .accessibilityIdentifier("settings.developer.addFolder")
      if wasRefused {
        Text(
          SettingsL10n.string(
            "This folder is too broad. Choose the folder of the project itself.")
        )
        .foregroundStyle(.red)
      }
    }
    .looksAgain { folders = trusted.roots }
  }

  private func add() {
    guard let folder = chooseFolder() else { return }
    wasRefused = !trusted.trust(folder)
    folders = trusted.roots
  }
}

// MARK: - Simulations

private struct SimulationSettings<Header: View>: View {
  let preferences: BrowserPreferencesStore
  let profileID: UUID
  @ViewBuilder let header: Header

  var body: some View {
    let saved = preferences.developerSimulations(for: profileID).sorted { $0.key < $1.key }
    Section {
      if saved.isEmpty {
        LabeledContent(
          SettingsL10n.string("Website simulations"),
          value: SettingsL10n.string("No website has any")
        )
      }
      ForEach(saved, id: \.key) { origin, simulation in
        HStack {
          VStack(alignment: .leading, spacing: 2) {
            SettingsTechnicalText(origin)
            Text(simulation.changedParts.joined(separator: " · "))
              .font(.callout)
              .foregroundStyle(.secondary)
          }
          Spacer(minLength: 8)
          Button(SettingsL10n.string("Reset")) {
            preferences.setDeveloperSimulation(DeveloperSimulation(), on: origin, for: profileID)
          }
          .accessibilityLabel(SettingsL10n.format("Reset simulations of %@", .string(origin)))
        }
      }
    } header: {
      VStack(alignment: .leading, spacing: 14) {
        header
        DeveloperSectionHeader(
          title: SettingsL10n.string("Website simulations"),
          subtitle: SettingsL10n.string(
            "Override device, network, place, or language for one website until you reset it.")
        )
        .settingsRow(.simulations)
      }
    }
  }
}

extension DeveloperSimulation {
  /// What differs from the real page, named after what it changes.
  var changedParts: [String] {
    let real = DeveloperSimulation()
    let appearance: String? =
      switch colorScheme {
      case .system: nil
      case .dark: InspectorToolsL10n.string("Dark appearance")
      case .light: InspectorToolsL10n.string("Light appearance")
      }
    return [
      device != real.device ? InspectorToolsL10n.string("Device") : nil,
      network != real.network ? InspectorToolsL10n.string("Network") : nil,
      disableCache ? InspectorToolsL10n.string("Cache disabled") : nil,
      cpu != real.cpu ? "CPU" : nil,
      appearance,
      reducedMotion ? InspectorToolsL10n.string("Reduced motion") : nil,
      location != real.location ? InspectorToolsL10n.string("Place") : nil,
      timezone != real.timezone ? InspectorToolsL10n.string("Timezone") : nil,
      language != real.language ? InspectorToolsL10n.string("Language") : nil,
    ].compactMap(\.self)
  }
}

// MARK: - Unpacked extensions

struct UnpackedExtensionSettings: View {
  let model: ExtensionManagerModel
  let load: () -> Void
  var reload: ((String) -> Void)?
  var revealFolder: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }

  private var unpackedExtensions: [ManagedExtension] {
    model.extensions.filter { !$0.fromWebStore && !model.isGlobal($0.id) }
  }

  var body: some View {
    Section {
      HStack(spacing: 10) {
        Text(SettingsL10n.string("Extension developer mode"))
        Spacer(minLength: 8)
        if model.developerMode {
          Button(SettingsL10n.string("Load unpacked…"), action: load)
            .controlSize(.small)
            .accessibilityIdentifier("settings.extensions.loadUnpacked")
        }
        SettingsCompactSwitch(
          name: SettingsL10n.string("Extension developer mode"),
          isOn: Binding(get: { model.developerMode }, set: { model.setDeveloperMode($0) })
        )
        .accessibilityIdentifier("settings.extensions.developerMode")
      }
      if model.developerMode || !unpackedExtensions.isEmpty {
        if unpackedExtensions.isEmpty {
          Text(SettingsL10n.string("No unpacked extensions loaded"))
            .font(.callout)
            .foregroundStyle(.secondary)
        } else {
          ForEach(unpackedExtensions) { item in
            UnpackedExtensionRow(
              item: item,
              icon: model.icons[item.id],
              folderURL: model.unpackedFolder(for: item.id),
              developerMode: model.developerMode,
              reload: {
                if let reload {
                  reload(item.id)
                } else {
                  _ = model.reloadUnpacked(item.id, tabID: nil)
                }
              },
              openFolder: revealFolder,
              remove: { _ = model.remove(item.id) }
            )
          }
        }
      }
      if let status = model.status {
        VStack(alignment: .leading, spacing: 4) {
          Text(status)
            .foregroundStyle(.red)
            .accessibilityIdentifier("settings.extensions.status")
          if let detail = model.statusDetail, !detail.isEmpty {
            Text(detail)
              .font(.caption)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
              .textSelection(.enabled)
              .accessibilityIdentifier("settings.extensions.statusDetail")
          }
        }
      }
    } header: {
      DeveloperSectionHeader(
        title: SettingsL10n.string("Unpacked extensions"),
        subtitle: SettingsL10n.string(
          "Load, reload, and open folders for local Manifest V3 extensions.")
      )
      .settingsRow(.unpackedExtensions)
    }
  }
}

private struct UnpackedExtensionRow: View {
  let item: ManagedExtension
  let icon: NSImage?
  let folderURL: URL?
  let developerMode: Bool
  let reload: () -> Void
  let openFolder: (URL) -> Void
  let remove: () -> Void
  @State private var confirmsRemoval = false
  @State private var showsErrors = false

  private var pathSummary: String {
    if let folderURL {
      return (folderURL.path as NSString).abbreviatingWithTildeInPath
    }
    return item.id
  }

  @ViewBuilder
  private func headerMetadata(singleLine: Bool) -> some View {
    HStack(spacing: 10) {
      ExtensionIcon(image: icon, size: 22)
        .frame(width: 28, height: 28)
        .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(item.name).fontWeight(.medium).lineLimit(1)
          Text(verbatim: item.version)
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: true, vertical: false)
        }
        SettingsTechnicalText(pathSummary)
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      .frame(
        minWidth: singleLine ? 140 : 0,
        idealWidth: singleLine ? 150 : nil,
        maxWidth: .infinity,
        alignment: .leading
      )
    }
  }

  private var actionButtons: some View {
    HStack(spacing: 4) {
      if !item.errors.isEmpty {
        Button {
          showsErrors.toggle()
        } label: {
          Label(
            SettingsL10n.plural("%d Errors", count: item.errors.count),
            systemImage: "exclamationmark.triangle.fill")
        }
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(.red)
        .accessibilityIdentifier("settings.extensions.unpacked.errors.\(item.id)")
        .popover(isPresented: $showsErrors, arrowEdge: .bottom) {
          UnpackedExtensionErrorsPopover(name: item.name, errors: item.errors)
        }
      }
      if let folderURL {
        Button(action: reload) {
          Label(SettingsL10n.string("Reload"), systemImage: "arrow.clockwise")
        }
        .fixedSize(horizontal: true, vertical: false)
        .disabled(!developerMode)
        .help(
          developerMode
            ? SettingsL10n.string("Reload")
            : SettingsL10n.string("Turn on Developer mode to load an unpacked extension.")
        )
        .accessibilityIdentifier("settings.extensions.unpacked.reload.\(item.id)")
        Button {
          openFolder(folderURL)
        } label: {
          Label(SettingsL10n.string("Open"), systemImage: "folder")
        }
        .fixedSize(horizontal: true, vertical: false)
        .help(folderURL.path)
        .accessibilityIdentifier("settings.extensions.unpacked.open.\(item.id)")
      }
      Button(role: .destructive) {
        confirmsRemoval = true
      } label: {
        Label(SettingsL10n.string("Remove"), systemImage: "trash")
      }
      .fixedSize(horizontal: true, vertical: false)
      .disabled(!item.mayDisable)
      .accessibilityIdentifier("settings.extensions.unpacked.remove.\(item.id)")
    }
    .controlSize(.small)
    .buttonStyle(.bordered)
  }

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 10) {
        headerMetadata(singleLine: true)
        Spacer(minLength: 8)
        actionButtons
      }
      VStack(alignment: .leading, spacing: 6) {
        headerMetadata(singleLine: false)
        actionButtons
          .padding(.leading, 38)
      }
    }
    .padding(.vertical, 2)
    .confirmationDialog(
      SettingsL10n.format("Remove %@?", .string(item.name)), isPresented: $confirmsRemoval,
      titleVisibility: .visible
    ) {
      Button(SettingsL10n.string("Remove"), role: .destructive, action: remove)
    } message: {
      Text(SettingsL10n.string("Its data in this profile is deleted."))
    }
  }
}

struct UnpackedExtensionErrorsPopover: View {
  let name: String
  let errors: [ManagedExtensionError]

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Text(name).font(.headline).lineLimit(1)
        Spacer(minLength: 8)
        Text(SettingsL10n.plural("%d Errors", count: errors.count))
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          ForEach(errors) { entry in
            VStack(alignment: .leading, spacing: 4) {
              HStack(spacing: 6) {
                Image(
                  systemName: entry.severity == .error
                    ? "exclamationmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .foregroundStyle(entry.severity == .error ? .red : .orange)
                .accessibilityHidden(true)
                Text(entry.type.label)
                  .font(.caption.weight(.semibold))
                  .foregroundStyle(.secondary)
                if entry.occurrences > 1 {
                  Text(verbatim: "×\(entry.occurrences)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
              }
              Text(entry.message)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
              if !entry.source.isEmpty {
                SettingsTechnicalText(entry.source)
                  .font(.caption.monospaced())
                  .foregroundStyle(.secondary)
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          }
        }
      }
      .scrollIndicators(.automatic)
      .frame(maxHeight: 280)
    }
    .padding(14)
    .frame(width: 380)
  }
}
