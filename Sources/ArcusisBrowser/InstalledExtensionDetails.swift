// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The right side of Settings → Extensions: one extension, with a switch for every profile.
struct InstalledExtensionDetails: View {
  let model: InstalledExtensionsModel
  let item: InstalledExtension
  let profiles: [BrowserSettingsProfile]
  let activeProfileID: UUID?
  let pageOrigin: (UUID) -> String?
  let selectedTabID: (UUID) -> UUID?
  @State private var asksAboutSharing = false
  @State private var asksAboutRemoval = false

  var body: some View {
    let copy = model.copy(of: item, preferring: activeProfileID)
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
  }

  private func heading(_ copy: ManagedExtension?) -> some View {
    HStack(spacing: 11) {
      ExtensionIcon(image: model.icon(of: item), size: 42).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(item.name).font(.title3.weight(.semibold)).lineLimit(2)
          .accessibilityAddTraits(.isHeader)
        Text(
          SettingsL10n.format(
            copy?.fromWebStore == true ? "Version %@ · Chrome Web Store" : "Version %@",
            .string(item.version))
        )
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
    if profiles.count == 1, let place = item.places.first {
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
    ExtensionCardRow {
      ExtensionSiteAccessMenu(
        model: manager, item: copy, pageOrigin: { pageOrigin(place.profileID) },
        selectedTabID: { selectedTabID(place.profileID) })
    } label: {
      VStack(alignment: .leading, spacing: 1) {
        Text(SettingsL10n.string("Site access"))
        // Site access belongs to one profile, also for an extension of all profiles.
        if item.installedPlaces.count > 1 {
          Text(SettingsL10n.format("In %@", .string(place.profileName)))
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
      }
    }
    let permissions = copy.permissions + copy.hostPermissions
    if !permissions.isEmpty {
      DisclosureGroup {
        ForEach(Array(permissions.enumerated()), id: \.offset) { _, permission in
          Text(permission).font(.caption.monospaced()).foregroundStyle(.secondary)
            .lineLimit(1).truncationMode(.middle)
            .environment(\.layoutDirection, .leftToRight)
        }
      } label: {
        ExtensionCardRow(SettingsL10n.string("Permissions")) {
          Text(permissions.count, format: .number)
        }
      }
    }
  }

  // MARK: Actions

  private func footer(_ copy: ManagedExtension?) -> some View {
    HStack(spacing: 8) {
      if profiles.count > 1, model.canShare { sharingButton(copy) }
      Spacer(minLength: 0)
      Button(SettingsL10n.string("Remove…")) { asksAboutRemoval = true }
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
        ProfileExtensionsSection.toggleAccessibilityLabel(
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
        ProfileExtensionsSection.installRetryLabel(
          extensionName: item.name, profileName: place.profileName))
    case .removed:
      note("Removed")
      Button(SettingsL10n.string("Add Back")) {
        Task { await model.addBack(item, to: place.profileID) }
      }
      .buttonStyle(.link)
      .accessibilityLabel(
        SharedExtensionSettingsSection.addBackLabel(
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
