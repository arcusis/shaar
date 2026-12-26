// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// The names of the controls for one extension in one profile. The rows show less.
enum InstalledExtensionAccessibility {
  static func switchLabel(
    extensionName: String, profileName: String,
    language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    label("Extension %@ for profile %@", extensionName, profileName, language)
  }

  static func retryLabel(
    extensionName: String, profileName: String,
    language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    label("Retry installing %@ for %@", extensionName, profileName, language)
  }

  static func addBackLabel(
    extensionName: String, profileName: String,
    language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    label("Add %@ back to %@", extensionName, profileName, language)
  }

  private static func label(
    _ key: String, _ extensionName: String, _ profileName: String, _ language: BrowserLanguage
  ) -> String {
    BrowserLocalization.format(
      key, table: "Settings", language: language,
      arguments: [.string(extensionName), .string(profileName)])
  }
}

/// One extension in the list. A click opens or closes its details below it.
struct InstalledExtensionRow: View {
  let model: InstalledExtensionsModel
  let item: InstalledExtension
  /// With one profile chosen its switch is in the row.
  let onlyProfileID: UUID?
  let isOpen: Bool
  let toggle: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      SettingsDisclosureRow(
        name: SettingsL10n.format("Details for %@", .string(item.name)), summary: item.summary(),
        isOpen: Binding(get: { isOpen }, set: { _ in toggle() })
      ) {
        ExtensionIcon(image: model.icon(of: item), size: 28)
          .opacity(item.isOnSomewhere ? 1 : 0.4)
        VStack(alignment: .leading, spacing: 1) {
          Text(item.name).lineLimit(1)
          Text(item.summary()).font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
      }
      .help(item.summary())
      if let place = item.places.first(where: { $0.profileID == onlyProfileID }) {
        ExtensionPlaceControl(model: model, item: item, place: place)
      }
    }
  }
}

/// What can be done with one extension: a switch for every profile, its settings and its removal.
/// Each part is a row of the form, as on the other pages.
struct InstalledExtensionDetails: View {
  let model: InstalledExtensionsModel
  let item: InstalledExtension
  let profiles: [BrowserSettingsProfile]
  let activeProfileID: UUID?
  let pageOrigin: (UUID) -> String?
  let selectedTabID: (UUID) -> UUID?
  @State private var asksAboutSharing = false
  @State private var asksAboutRemoval = false
  @State private var showsPermissions = false

  var body: some View {
    let copy = model.copy(of: item, preferring: activeProfileID)
    Group {
      switches
      if let copy { settings(copy.item, copy.manager, in: copy.place) }
      actions(copy?.item)
    }
    .padding(.leading, 38)
  }

  // MARK: Profiles

  @ViewBuilder
  private var switches: some View {
    if profiles.count == 1, let place = item.places.first {
      LabeledContent(SettingsL10n.string("On")) {
        ExtensionPlaceControl(model: model, item: item, place: place)
      }
    } else {
      if item.isInAllProfiles, !item.installedPlaces.isEmpty {
        Toggle(sources: item.installedPlaces.map(isOn), isOn: \.self) {
          Text(SettingsL10n.string("All profiles")).fontWeight(.semibold)
        }
        .accessibilityIdentifier("settings.extensions.allProfiles")
      }
      ForEach(item.places) { place in
        LabeledContent {
          ExtensionPlaceControl(model: model, item: item, place: place)
        } label: {
          HStack(spacing: 9) {
            if let profile = profiles.first(where: { $0.id == place.profileID }) {
              ProfileBadge(color: profile.color.rgb, symbol: profile.symbol, size: 20)
                .accessibilityHidden(true)
            }
            Text(place.profileName).lineLimit(1)
          }
        }
      }
    }
  }

  private func isOn(_ place: ExtensionPlace) -> Binding<Bool> {
    Binding(
      get: { place.state == .on },
      set: { enabled in
        guard place.mayDisable, enabled != (place.state == .on) else { return }
        model.setEnabled(enabled, item, in: place.profileID)
      })
  }

  // MARK: Settings

  @ViewBuilder
  private func settings(
    _ copy: ManagedExtension, _ manager: ExtensionManagerModel, in place: ExtensionPlace
  ) -> some View {
    Toggle(
      SettingsL10n.string("Show in toolbar"),
      isOn: Binding(get: { model.isPinned(item) }, set: { model.setPinned($0, item) })
    )
    .accessibilityIdentifier("settings.extensions.showInToolbar")
    LabeledContent {
      ExtensionSiteAccessMenu(
        model: manager, item: copy, pageOrigin: { pageOrigin(place.profileID) },
        selectedTabID: { selectedTabID(place.profileID) })
    } label: {
      Text(SettingsL10n.string("Site access"))
      // Site access belongs to one profile, also for an extension of all profiles.
      if item.installedPlaces.count > 1 {
        Text(SettingsL10n.format("In %@", .string(place.profileName)))
      }
    }
    let permissions = copy.permissions + copy.hostPermissions
    if !permissions.isEmpty {
      SettingsDisclosureRow(
        name: SettingsL10n.string("Permissions"), summary: permissions.count.formatted(),
        isOpen: $showsPermissions
      ) {
        Text(SettingsL10n.string("Permissions"))
        Spacer(minLength: 0)
        Text(permissions.count, format: .number).foregroundStyle(.secondary)
      }
      if showsPermissions {
        ForEach(Array(permissions.enumerated()), id: \.offset) { _, permission in
          SettingsTechnicalText(permission)
            .font(.callout.monospaced())
            .foregroundStyle(.secondary)
        }
      }
    }
    LabeledContent(SettingsL10n.string("Version")) {
      Text(
        copy.fromWebStore
          ? SettingsL10n.format("%@ · Chrome Web Store", .string(item.version)) : item.version)
    }
    Text(ExtensionDetails.privateWindowsStatusSummary())
      .font(.callout)
      .foregroundStyle(.secondary)
      .accessibilityIdentifier("settings.extensions.privateWindows")
  }

  // MARK: Actions

  private func actions(_ copy: ManagedExtension?) -> some View {
    HStack(spacing: 8) {
      if profiles.count > 1, model.canShare { sharingButton(copy) }
      Spacer(minLength: 0)
      Button(SettingsL10n.string("Remove…"), role: .destructive) { asksAboutRemoval = true }
        .disabled(!item.isInAllProfiles && copy?.mayDisable != true)
        .accessibilityLabel(SettingsL10n.format("Remove %@", .string(item.name)))
        .accessibilityIdentifier("settings.extensions.remove")
        .confirmationDialog(
          SettingsL10n.format("Remove %@?", .string(item.name)), isPresented: $asksAboutRemoval,
          titleVisibility: .visible
        ) {
          removalButtons
        } message: {
          Text(removalMessage)
        }
    }
  }

  @ViewBuilder
  private func sharingButton(_ copy: ManagedExtension?) -> some View {
    if item.isInAllProfiles {
      Button(SettingsL10n.string("Use in Some Profiles…")) { asksAboutSharing = true }
        .accessibilityIdentifier("settings.extensions.useInSome")
        .confirmationDialog(
          SettingsL10n.format("Use %@ only in some profiles?", .string(item.name)),
          isPresented: $asksAboutSharing, titleVisibility: .visible
        ) {
          Button(SettingsL10n.string("Use in Some Profiles")) {
            model.useInSomeProfiles(item, from: activeProfileID)
          }
        } message: {
          Text(
            SettingsL10n.string(
              "Every profile that has it keeps its own copy and stays signed in. From then on, the profiles no longer share its sign-in and its place in the toolbar, and new profiles do not get it."
            ))
        }
    } else if copy?.fromWebStore == true {
      Button(SettingsL10n.string("Use in All Profiles")) {
        model.useInAllProfiles(item, from: activeProfileID)
      }
      .accessibilityIdentifier("settings.extensions.useInAll")
    }
  }

  /// The profile in front, or the only one that has the extension.
  private var removalPlace: ExtensionPlace? {
    item.installedPlaces.first { $0.profileID == activeProfileID } ?? item.installedPlaces.first
  }

  private var isInOneProfile: Bool { !item.isInAllProfiles && item.installedPlaces.count == 1 }

  @ViewBuilder
  private var removalButtons: some View {
    if isInOneProfile || profiles.count == 1 {
      Button(SettingsL10n.string("Remove"), role: .destructive) {
        model.removeEverywhere(item, from: activeProfileID)
      }
    } else {
      if let place = removalPlace {
        Button(
          SettingsL10n.format("Remove from %@", .string(place.profileName)), role: .destructive
        ) {
          model.remove(item, from: place.profileID)
        }
      }
      Button(SettingsL10n.string("Remove from All Profiles"), role: .destructive) {
        model.removeEverywhere(item, from: activeProfileID)
      }
    }
  }

  /// Only extensions from the store can be in all profiles.
  private var isFromWebStore: Bool {
    item.isInAllProfiles
      || model.copy(of: item, preferring: activeProfileID)?.item.fromWebStore == true
  }

  private var removalMessage: String {
    if isInOneProfile || profiles.count == 1 {
      return SettingsL10n.string(
        isFromWebStore
          ? "Its data is deleted. You can add it again from the Chrome Web Store."
          : "Its data is deleted.")
    }
    return SettingsL10n.string(
      "Removing it from one profile keeps it in the others. Removing it from all profiles deletes its data everywhere."
    )
  }
}

/// The switch of an extension in one profile, or why it has none and what can be done about that.
private struct ExtensionPlaceControl: View {
  let model: InstalledExtensionsModel
  let item: InstalledExtension
  let place: ExtensionPlace

  var body: some View {
    HStack(spacing: 8) {
      switch place.state {
      case .on, .off:
        SettingsCompactSwitch(
          name: InstalledExtensionAccessibility.switchLabel(
            extensionName: item.name, profileName: place.profileName),
          isOn: Binding(
            get: { place.state == .on },
            set: { model.setEnabled($0, item, in: place.profileID) })
        )
        .disabled(!place.mayDisable)
      case .installing: note("Installing…")
      case .notInstalled: note("Not installed")
      case .failed:
        note("Install failed")
        Button(SettingsL10n.string("Retry")) {
          Task { await model.installAgain(in: place.profileID) }
        }
        .buttonStyle(.link)
        .accessibilityLabel(
          InstalledExtensionAccessibility.retryLabel(
            extensionName: item.name, profileName: place.profileName))
      case .removed:
        note("Removed")
        Button(SettingsL10n.string("Add Back")) {
          Task { await model.addBack(item, to: place.profileID) }
        }
        .buttonStyle(.link)
        .accessibilityLabel(
          InstalledExtensionAccessibility.addBackLabel(
            extensionName: item.name, profileName: place.profileName))
      }
    }
  }

  private func note(_ text: String) -> some View {
    Text(SettingsL10n.string(text)).foregroundStyle(.secondary)
  }
}
