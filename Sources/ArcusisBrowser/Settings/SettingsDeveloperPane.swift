// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

/// What developers set once: local pages, the editor for their source code, and what belongs to one
/// profile, such as unpacked extensions.
struct SettingsDeveloperPane: View {
  let state: BrowserSettingsState
  @AppStorage(DevelopmentModePreference.key) private var developmentModeEnabled = true
  @AppStorage(InspectorSourceEditor.defaultsKey) private var savedEditor =
    InspectorSourceEditor.vscode.rawValue

  var body: some View {
    SettingsPage(section: .developer) {
      developmentMode
      sourceEditor
      ProjectFolderSettings()
      if let profileID = state.selectedProfileID { profileSections(profileID) }
    }
  }

  private var developmentMode: some View {
    Section {
      Toggle(
        SettingsL10n.string("Automatically turn on Dev Mode for local development pages"),
        isOn: $developmentModeEnabled
      )
      .accessibilityIdentifier("settings.developer.isOn")
      .settingsRow(.developmentMode)
      rule("Always local", DevelopmentPage.localHosts)
      rule("In your network on these ports", DevelopmentPage.localNetworkPorts.map(String.init))
    } header: {
      Text(SettingsL10n.string("Local development"))
    } footer: {
      Text(
        SettingsL10n.string(
          "Local pages get a button in the toolbar with their framework, their port and the developer tools."
        ))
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

  private var sourceEditor: some View {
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
    } footer: {
      Text(
        SettingsL10n.string(
          "The Inspector opens the source of an element there, if the page names its file."))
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
      .padding(.top, 20)
    }
    if let extensions = state.extensionManager(for: profileID) {
      UnpackedExtensionSettings(model: extensions) {
        state.chooseUnpackedExtension(for: profileID)
      }
    }
  }
}

// MARK: - Project folders

/// The folders whose files the Inspector may hand to an editor. The Inspector adds to them too.
struct ProjectFolderSettings: View {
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
    Section {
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
    } header: {
      Text(SettingsL10n.string("Trusted project folders"))
        .settingsRow(.projectFolders)
        .looksAgain { folders = trusted.roots }
    } footer: {
      Text(
        SettingsL10n.string(
          "Shaar opens files from these folders in your editor without asking. A page can name any file, so for all others Shaar asks for the folder first."
        ))
    }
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
          SettingsL10n.string("Simulations"), value: SettingsL10n.string("No website has any"))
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
        Text(SettingsL10n.string("Simulations")).settingsRow(.simulations)
      }
    } footer: {
      Text(
        SettingsL10n.string(
          "The Inspector simulates devices, networks and places for one website. An open page keeps them until you leave the website or close the tab."
        ))
    }
  }
}

extension DeveloperSimulation {
  /// What differs from the real page, in the words of the Inspector.
  var changedParts: [String] {
    let real = DeveloperSimulation()
    return [
      device != real.device ? InspectorToolsL10n.string("Viewport") : nil,
      network != real.network ? InspectorToolsL10n.string("Network") : nil,
      cpu != real.cpu ? "CPU" : nil,
      darkMode ? InspectorToolsL10n.string("Dark appearance") : nil,
      reducedMotion ? InspectorToolsL10n.string("Reduced motion") : nil,
      location != real.location ? InspectorToolsL10n.string("Location") : nil,
      timezone != real.timezone ? InspectorToolsL10n.string("Timezone") : nil,
      language != real.language ? InspectorToolsL10n.string("Language") : nil,
    ].compactMap(\.self)
  }
}

// MARK: - Unpacked extensions

struct UnpackedExtensionSettings: View {
  let model: ExtensionManagerModel
  let load: () -> Void

  var body: some View {
    Section {
      Toggle(
        SettingsL10n.string("Developer mode"),
        isOn: Binding(get: { model.developerMode }, set: { model.setDeveloperMode($0) })
      )
      .accessibilityIdentifier("settings.extensions.developerMode")
      if model.developerMode {
        Button(SettingsL10n.string("Load unpacked…"), action: load)
          .accessibilityIdentifier("settings.extensions.loadUnpacked")
      }
      if let status = model.status {
        Text(status)
          .foregroundStyle(.red)
          .accessibilityIdentifier("settings.extensions.status")
      }
    } header: {
      Text(SettingsL10n.string("Unpacked extensions")).settingsRow(.unpackedExtensions)
    } footer: {
      Text(
        SettingsL10n.string("Load an unpacked Manifest V3 extension from a folder on this Mac."))
    }
  }
}
