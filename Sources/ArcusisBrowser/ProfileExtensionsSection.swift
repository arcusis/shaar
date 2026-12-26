// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// How many extensions a profile has, on its page. Everything else about them is on their own page.
struct ProfileExtensionsSection: View {
  let model: ExtensionManagerModel?
  let manage: () -> Void

  var body: some View {
    Section(SettingsL10n.string("Extensions")) {
      LabeledContent {
        Button(SettingsL10n.string("Manage Extensions…"), action: manage)
          .accessibilityIdentifier("settings.profileExtensions")
      } label: {
        Text(summary)
      }
      .settingsRow(.profileExtensions)
      .task { model?.refresh() }
    }
  }

  var summary: String {
    let installed = model?.extensions ?? []
    guard !installed.isEmpty else { return SettingsL10n.string("No Extensions") }
    return SettingsL10n.format(
      "%lld installed, %lld on", .integer(installed.count),
      .integer(installed.count(where: \.enabled)))
  }
}

struct ExtensionDetails: View {
  static let detailsHeadingTraits: AccessibilityTraits = .isHeader

  static func privateWindowsStatusSummary(
    language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    BrowserLocalization.string(
      "Extensions are disabled in private windows.", table: "Settings", language: language)
  }
  let model: ExtensionManagerModel
  let item: ManagedExtension
  let pageOrigin: () -> String?
  let selectedTabID: () -> UUID?
  let back: () -> Void
  @State private var confirmsRemoval = false
  @State private var showsTechnicalPermissions = false

  init(
    model: ExtensionManagerModel, item: ManagedExtension,
    pageOrigin: @escaping () -> String? = { nil },
    selectedTabID: @escaping () -> UUID? = { nil }, back: @escaping () -> Void
  ) {
    self.model = model
    self.item = item
    self.pageOrigin = pageOrigin
    self.selectedTabID = selectedTabID
    self.back = back
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        Button(action: back) {
          Label(SettingsL10n.string("Extensions"), systemImage: "chevron.backward")
            .font(.callout.weight(.medium))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)

        VStack(alignment: .leading, spacing: 10) {
          HStack(spacing: 12) {
            ExtensionIcon(image: model.icons[item.id], size: 44)
            VStack(alignment: .leading, spacing: 3) {
              Text(item.name).font(.headline).lineLimit(2)
              Text(SettingsL10n.format("Version %@", .string(item.version)))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
          if !item.description.isEmpty {
            Text(item.description)
              .font(.callout)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.primary.opacity(0.05))
        )

        VStack(alignment: .leading, spacing: 10) {
          HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
              Text(SettingsL10n.string("Site access"))
                .font(.callout.weight(.medium))
                .accessibilityAddTraits(Self.detailsHeadingTraits)
              if let hosts = ExtensionSiteAccessMenu.hostSummary(item.hostPermissions) {
                Text(hosts)
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .lineLimit(2)
              }
            }
            Spacer(minLength: 8)
            ExtensionSiteAccessMenu(
              model: model, item: item, pageOrigin: pageOrigin, selectedTabID: selectedTabID)
          }

          Divider()

          HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
              Text(SettingsL10n.string("Private Windows"))
                .font(.callout.weight(.medium))
                .accessibilityAddTraits(Self.detailsHeadingTraits)
              Text(Self.privateWindowsStatusSummary())
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Text(SettingsL10n.string("Disabled"))
              .font(.caption.weight(.medium))
              .foregroundStyle(.secondary)
          }
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("settings.extensions.privateWindows")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.primary.opacity(0.05))
        )

        if !item.permissions.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            Button {
              showsTechnicalPermissions.toggle()
            } label: {
              HStack {
                Text(SettingsL10n.string("Permissions"))
                  .font(.callout.weight(.medium))
                  .accessibilityAddTraits(Self.detailsHeadingTraits)
                Spacer()
                Text("\(item.permissions.count)")
                  .font(.caption.monospacedDigit())
                  .foregroundStyle(.secondary)
                Image(systemName: showsTechnicalPermissions ? "chevron.up" : "chevron.down")
                  .font(.caption.weight(.semibold))
                  .foregroundStyle(.secondary)
              }
            }
            .buttonStyle(.plain)

            if showsTechnicalPermissions {
              Divider()
              detailSection(SettingsL10n.string("Permissions"), values: item.permissions)
              if !item.hostPermissions.isEmpty {
                detailSection(SettingsL10n.string("Site access"), values: item.hostPermissions)
              }
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(12)
          .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
              .fill(Color.primary.opacity(0.05))
          )
        }

        if let status = model.status {
          Text(status)
            .font(.caption)
            .foregroundStyle(.red)
            .accessibilityIdentifier("settings.extensions.status")
        }

        HStack {
          Button(SettingsL10n.string("Remove Extension…"), role: .destructive) {
            confirmsRemoval = true
          }
          .disabled(!item.mayDisable)
          Spacer()
        }
        .padding(.top, 2)
      }
      .padding(16)
    }
    .confirmationDialog(
      SettingsL10n.format("Remove %@?", .string(item.name)), isPresented: $confirmsRemoval,
      titleVisibility: .visible
    ) {
      removalButtons
    } message: {
      Text(removalMessage)
    }
  }

  @ViewBuilder
  var removalButtons: some View {
    if model.isGlobal(item.id) {
      Button(SettingsL10n.string("Remove from This Profile"), role: .destructive) {
        removeFromThisProfile()
      }
      Button(SettingsL10n.string("Remove from All Profiles"), role: .destructive) {
        removeFromAllProfiles()
      }
    } else {
      Button(SettingsL10n.string("Remove"), role: .destructive) { removeFromThisProfile() }
    }
  }

  func removeFromThisProfile() {
    model.remove(item.id)
    back()
  }

  func removeFromAllProfiles() {
    model.removeEverywhere(item.id)
    back()
  }

  var removalMessage: String {
    if model.isGlobal(item.id) {
      return SettingsL10n.string(
        "Removing it from this profile keeps it in every other profile and it is not added back here. Removing it from all profiles deletes its data everywhere."
      )
    }
    return SettingsL10n.string(
      item.fromWebStore
        ? "Its data in this profile is deleted. You can add it again from the Chrome Web Store."
        : "Its data in this profile is deleted.")
  }

  @ViewBuilder
  private func detailSection(_ title: String, values: [String]) -> some View {
    if !values.isEmpty {
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
          .accessibilityAddTraits(Self.detailsHeadingTraits)
        ForEach(values, id: \.self) { value in
          Text(value)
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
      }
    }
  }
}
