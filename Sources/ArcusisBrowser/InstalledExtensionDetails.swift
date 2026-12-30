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

/// One extension in a form list. Kept for profile-scoped extension row rendering.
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

/// The right side of Settings → Extensions: one extension, with a switch for every profile.
struct InstalledExtensionDetails: View {
  let model: InstalledExtensionsModel
  let item: InstalledExtension
  let profiles: [BrowserSettingsProfile]
  let activeProfileID: UUID?
  var onlyProfileID: UUID? = nil
  let pageOrigin: (UUID) -> String?
  let selectedTabID: (UUID) -> UUID?
  @State private var asksAboutSharing = false
  @State private var asksAboutRemoval = false
  @State private var showsPermissions = false

  private var preferredProfileID: UUID? { onlyProfileID ?? activeProfileID }

  var body: some View {
    let copy = model.copy(of: item, preferring: preferredProfileID)
    VStack(spacing: 0) {
      heading(copy?.item)
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          ExtensionCard { switches }
          if let copy {
            ExtensionCard { settings(copy.item, copy.manager, in: copy.place) }
          }
          Text(ExtensionDetails.privateWindowsStatusSummary())
            .font(.caption).foregroundStyle(.secondary)
            .accessibilityIdentifier("settings.extensions.privateWindows")
          if let problem = model.problem {
            ExtensionCard {
              ExtensionProblemRow(text: problem) { Task { await model.reload() } }
            }
          }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
      }
      .toggleStyle(.switch)
      .controlSize(.small)
      footer(copy?.item)
    }
    .onChange(of: item.id) { _, _ in
      showsPermissions = false
    }
  }

  private func heading(_ copy: ManagedExtension?) -> some View {
    let version = SettingsL10n.format("Version %@", .string(item.version))
    let subtitle =
      copy?.fromWebStore == true
      ? SettingsL10n.format("%@ · Chrome Web Store", .string(version)) : version
    return HStack(spacing: 11) {
      ExtensionIcon(image: model.icon(of: item), size: 42).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(item.name).font(.title3.weight(.semibold)).lineLimit(2)
          .accessibilityAddTraits(.isHeader)
        Text(subtitle)
          .font(.caption).foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 16)
    .padding(.top, 16)
  }

  // MARK: Profiles

  @ViewBuilder
  private var switches: some View {
    if let onlyProfileID,
      let place = item.places.first(where: { $0.profileID == onlyProfileID })
    {
      ExtensionPlaceRow(
        model: model, item: item, place: place, profile: nil,
        title: SettingsL10n.string("On"))
    } else if profiles.count == 1, let place = item.places.first {
      ExtensionPlaceRow(
        model: model, item: item, place: place, profile: nil,
        title: SettingsL10n.string("On"))
    } else {
      if item.isInAllProfiles, !item.installedPlaces.isEmpty {
        ExtensionCardRow {
          Toggle(
            SettingsL10n.string("All profiles"), sources: item.installedPlaces.map(isOn),
            isOn: \.self
          )
          .labelsHidden()
          .accessibilityIdentifier("settings.extensions.allProfiles")
        } label: {
          Text(SettingsL10n.string("All profiles")).fontWeight(.semibold)
        }
      }
      ForEach(item.places) { place in
        ExtensionPlaceRow(
          model: model, item: item, place: place,
          profile: profiles.first { $0.id == place.profileID }, title: place.profileName)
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
    ExtensionCardRow(SettingsL10n.string("Show in toolbar")) {
      Toggle(
        SettingsL10n.string("Show in toolbar"),
        isOn: Binding(get: { model.isPinned(item) }, set: { model.setPinned($0, item) })
      )
      .labelsHidden()
      .accessibilityIdentifier("settings.extensions.showInToolbar")
    }
    if ExtensionSiteAccessMenu.applies(to: copy) {
      ExtensionCardRow {
        ExtensionSiteAccessMenu(
          model: manager, item: copy, pageOrigin: { pageOrigin(place.profileID) },
          selectedTabID: { selectedTabID(place.profileID) })
      } label: {
        VStack(alignment: .leading, spacing: 1) {
          Text(SettingsL10n.string("Site access"))
          // Site access belongs to one profile, also for an extension of all profiles.
          if item.installedPlaces.count > 1, onlyProfileID == nil {
            Text(SettingsL10n.format("In %@", .string(place.profileName)))
              .font(.caption).foregroundStyle(.secondary).lineLimit(1)
          }
        }
      }
    }
    let permissions = copy.permissions + copy.hostPermissions
    if !permissions.isEmpty {
      VStack(alignment: .leading, spacing: 6) {
        Button {
          showsPermissions.toggle()
        } label: {
          ExtensionCardRow(SettingsL10n.string("Permissions")) {
            HStack(spacing: 4) {
              Text(permissions.count, format: .number)
                .foregroundStyle(.secondary)
              Image(systemName: showsPermissions ? "chevron.down" : "chevron.forward")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
            }
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(
          SettingsL10n.string(showsPermissions ? "Expanded" : "Collapsed"))
        if showsPermissions {
          ForEach(Array(permissions.enumerated()), id: \.offset) { _, permission in
            SettingsTechnicalText(permission)
              .font(.caption.monospaced())
              .foregroundStyle(.secondary)
          }
        }
      }
    }
  }

  // MARK: Actions

  private func footer(_ copy: ManagedExtension?) -> some View {
    HStack(spacing: 8) {
      if profiles.count > 1, model.canShare { sharingButton(copy) }
      Spacer(minLength: 0)
      Button(SettingsL10n.string("Remove…"), role: .destructive) {
        asksAboutRemoval = true
      }
      .foregroundStyle(.red)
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
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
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
            model.useInSomeProfiles(item, from: preferredProfileID)
          }
        } message: {
          Text(
            SettingsL10n.string(
              "Every profile that has it keeps its own copy and stays signed in. From then on, the profiles no longer share its sign-in and its place in the toolbar, and new profiles do not get it."
            ))
        }
    } else if copy?.fromWebStore == true {
      Button(SettingsL10n.string("Use in All Profiles")) {
        model.useInAllProfiles(item, from: preferredProfileID)
      }
      .accessibilityIdentifier("settings.extensions.useInAll")
    }
  }

  /// The profile in front, or the only one that has the extension.
  private var removalPlace: ExtensionPlace? {
    item.installedPlaces.first { $0.profileID == preferredProfileID } ?? item.installedPlaces.first
  }

  private var isInOneProfile: Bool { !item.isInAllProfiles && item.installedPlaces.count == 1 }

  @ViewBuilder
  private var removalButtons: some View {
    if isInOneProfile || profiles.count == 1 {
      Button(SettingsL10n.string("Remove"), role: .destructive) {
        model.removeEverywhere(item, from: preferredProfileID)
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
        model.removeEverywhere(item, from: preferredProfileID)
      }
    }
  }

  /// Only extensions from the store can be in all profiles.
  private var isFromWebStore: Bool {
    item.isInAllProfiles
      || model.copy(of: item, preferring: preferredProfileID)?.item.fromWebStore == true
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

/// Rows in a rounded box, close enough together that six profiles fit in the usual window.
private struct ExtensionCard<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    VStack(spacing: 0) {
      Group(subviews: content) { rows in
        ForEach(rows) { row in
          if row.id != rows.first?.id { Divider() }
          row
            .padding(.horizontal, 11)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 31)
        }
      }
    }
    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
  }
}

/// A name at the start of the row and its control at the end.
private struct ExtensionCardRow<Label: View, Control: View>: View {
  @ViewBuilder let control: Control
  @ViewBuilder let label: Label

  var body: some View {
    HStack(spacing: 8) {
      label
      Spacer(minLength: 0)
      control
    }
  }
}

extension ExtensionCardRow where Label == Text {
  fileprivate init(_ title: String, @ViewBuilder control: () -> Control) {
    self.init(control: control, label: { Text(title) })
  }
}

/// One profile: its switch, or why it has none and what can be done about that.
private struct ExtensionPlaceRow: View {
  let model: InstalledExtensionsModel
  let item: InstalledExtension
  let place: ExtensionPlace
  let profile: BrowserSettingsProfile?
  let title: String

  var body: some View {
    ExtensionCardRow {
      control
    } label: {
      HStack(spacing: 9) {
        if let profile {
          ProfileBadge(color: profile.color.rgb, symbol: profile.symbol, size: 18)
            .accessibilityHidden(true)
        }
        Text(title).lineLimit(1)
      }
    }
  }

  @ViewBuilder
  private var control: some View {
    switch place.state {
    case .on, .off:
      Toggle(
        InstalledExtensionAccessibility.switchLabel(
          extensionName: item.name, profileName: place.profileName),
        isOn: Binding(
          get: { place.state == .on },
          set: { model.setEnabled($0, item, in: place.profileID) })
      )
      .labelsHidden()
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

  private func note(_ text: String) -> some View {
    Text(SettingsL10n.string(text)).font(.callout).foregroundStyle(.secondary)
  }
}

private struct ExtensionProblemRow: View {
  let text: String
  let retry: () -> Void

  var body: some View {
    HStack {
      Text(text).foregroundStyle(.red).accessibilityIdentifier("settings.extensions.status")
      Spacer()
      Button(SettingsL10n.string("Retry"), action: retry)
        .accessibilityIdentifier("settings.extensions.reload")
    }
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
