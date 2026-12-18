// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

struct ProfileExtensionsSection: View {
  static let extensionRowHeadingTraits: AccessibilityTraits = .isHeader
  let model: ExtensionManagerModel?
  let sharedModel: SharedExtensionSettingsModel?
  let pageOrigin: () -> String?
  let selectedTabID: () -> UUID?
  let onAddExtensions: () -> Void
  let onLoadUnpacked: () -> Void
  let showsScope: Bool
  @State private var detailID: String?

  init(
    model: ExtensionManagerModel?, sharedModel: SharedExtensionSettingsModel? = nil,
    pageOrigin: @escaping () -> String? = { nil }, selectedTabID: @escaping () -> UUID? = { nil },
    onAddExtensions: @escaping () -> Void, onLoadUnpacked: @escaping () -> Void = {},
    showsScope: Bool = false
  ) {
    self.showsScope = showsScope
    self.model = model
    self.sharedModel = sharedModel
    self.pageOrigin = pageOrigin
    self.selectedTabID = selectedTabID
    self.onAddExtensions = onAddExtensions
    self.onLoadUnpacked = onLoadUnpacked
  }

  /// The Mac App Store build has no Add Extensions, Developer mode or Load unpacked controls.
  private var allowsInstalls: Bool {
    model?.allowsInstalls ?? DistributionChannel.current.allowsExtensionInstalls
  }

  static func sortedProfileIDs(
    for row: SharedExtensionSettingsRow, language: BrowserLanguage = .currentLaunchLanguage
  ) -> [UUID] {
    let locale = Locale(identifier: language.localeIdentifier)
    return row.profiles.keys.sorted { lhs, rhs in
      let lhsName = row.profiles[lhs]?.name ?? ""
      let rhsName = row.profiles[rhs]?.name ?? ""
      let order = lhsName.compare(
        rhsName, options: [.caseInsensitive, .diacriticInsensitive, .numeric], locale: locale)
      return order == .orderedSame ? lhs.uuidString < rhs.uuidString : order == .orderedAscending
    }
  }

  static func toggleAccessibilityLabel(
    extensionName: String, profileName: String,
    language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    BrowserLocalization.format(
      "Extension %@ for profile %@", table: "Settings", language: language,
      arguments: [.string(extensionName), .string(profileName)])
  }

  static func installRetryLabel(
    extensionName: String, profileName: String,
    language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    BrowserLocalization.format(
      "Retry installing %@ for %@", table: "Settings", language: language,
      arguments: [.string(extensionName), .string(profileName)])
  }

  var body: some View {
    Group {
      if let model, let item = model.extensions.first(where: { $0.id == detailID }) {
        ExtensionDetails(
          model: model, item: item, pageOrigin: pageOrigin, selectedTabID: selectedTabID
        ) { detailID = nil }
      } else {
        VStack(alignment: .leading, spacing: 0) {
          if let sharedModel {
            SharedExtensionSettingsSection(model: sharedModel)
          } else if let model {
            ExtensionManagerList(
              model: model, canRun: false, run: { _ in }, showDetails: { detailID = $0 },
              showsScope: showsScope
            )
            .frame(maxHeight: 220)
          } else {
            NoProfileExtensionsView(allowsInstalls: allowsInstalls)
              .frame(maxWidth: .infinity)
              .padding(.vertical, 8)
          }
          if allowsInstalls {
            Button(action: onAddExtensions) {
              Label(SettingsL10n.string("Add Extensions…"), systemImage: "plus")
            }
            .buttonStyle(.link)
            .padding(.top, 8)
            .disabled(model == nil && sharedModel == nil)
            if let model {
              ExtensionDeveloperControls(model: model, onLoadUnpacked: onLoadUnpacked)
            }
          } else {
            ExtensionInstallsUnavailableNote()
              .padding(.top, 8)
            if let model {
              ExtensionInstallStatus(model: model)
            }
          }
        }
        .task {
          model?.refresh()
          await sharedModel?.reload()
        }
      }
    }
  }
}

/// The empty profile list. The Mac App Store build cannot add extensions, so it does not
/// promise that added ones appear here.
struct NoProfileExtensionsView: View {
  let allowsInstalls: Bool

  private var description: Text? {
    allowsInstalls
      ? Text(SettingsL10n.string("Extensions you add appear here for this profile.")) : nil
  }

  var body: some View {
    ContentUnavailableView(
      SettingsL10n.string("No Extensions"), systemImage: "puzzlepiece.extension",
      description: description)
  }
}

struct SharedExtensionSettingsSection: View {
  let model: SharedExtensionSettingsModel
  @State private var removingEverywhere: SharedExtensionSettingsRow?

  static func removeEverywhereLabel(extensionName: String) -> String {
    SettingsL10n.format("Remove %@ from all profiles", .string(extensionName))
  }

  static func addBackLabel(extensionName: String, profileName: String) -> String {
    SettingsL10n.format("Add %@ back to %@", .string(extensionName), .string(profileName))
  }

  var body: some View {
    if model.rows.isEmpty {
      if let error = model.error {
        VStack(spacing: 8) {
          ContentUnavailableView(
            SettingsL10n.string("Extensions unavailable"), systemImage: "exclamationmark.triangle",
            description: Text(error)
          )
          Button(SettingsL10n.string("Retry")) { Task { await model.reload() } }
            .accessibilityIdentifier("settings.extensions.reload")
        }
        .padding(.vertical, 12)
      } else {
        ContentUnavailableView(
          SettingsL10n.string("No Extensions"), systemImage: "puzzlepiece.extension",
          description: Text(
            SettingsL10n.string("Make an extension global to use it in every profile."))
        )
        .padding(.vertical, 12)
      }
    } else {
      VStack(alignment: .leading, spacing: 12) {
        ForEach(model.rows) { row in
          VStack(alignment: .leading, spacing: 6) {
            HStack {
              Text(row.name).font(.headline)
                .accessibilityAddTraits(ProfileExtensionsSection.extensionRowHeadingTraits)
              Spacer()
              Button(SettingsL10n.string("Remove from All Profiles…"), role: .destructive) {
                removingEverywhere = row
              }
              .accessibilityLabel(Self.removeEverywhereLabel(extensionName: row.name))
              .accessibilityIdentifier("settings.globalExtensions.removeEverywhere")
            }
            ForEach(ProfileExtensionsSection.sortedProfileIDs(for: row), id: \.self) { profileID in
              if let state = row.profiles[profileID] {
                if let enabled = state.enabled {
                  Toggle(
                    state.name,
                    isOn: Binding(
                      get: { enabled },
                      set: { value in
                        Task {
                          await model.setEnabled(value, extensionID: row.id, profileID: profileID)
                        }
                      })
                  )
                  .accessibilityLabel(
                    ProfileExtensionsSection.toggleAccessibilityLabel(
                      extensionName: row.name, profileName: state.name))
                } else if state.failed {
                  HStack {
                    Text(state.name)
                    Spacer()
                    Text(SettingsL10n.string("Install failed"))
                      .foregroundStyle(.secondary)
                    Button(SettingsL10n.string("Retry")) {
                      Task { await model.reconcile(profileID: profileID) }
                    }
                    .accessibilityLabel(
                      ProfileExtensionsSection.installRetryLabel(
                        extensionName: row.name, profileName: state.name))
                  }
                } else if state.optedOut {
                  HStack {
                    Text(state.name)
                    Spacer()
                    Text(SettingsL10n.string("Removed from this profile"))
                      .foregroundStyle(.secondary)
                    Button(SettingsL10n.string("Add Back")) {
                      Task { await addBack(row, profileID: profileID) }
                    }
                    .accessibilityLabel(
                      Self.addBackLabel(extensionName: row.name, profileName: state.name))
                  }
                } else {
                  LabeledContent(state.name, value: statusText(state))
                }
              }
            }
          }
        }
        if let error = model.error {
          HStack {
            Text(error).foregroundStyle(.red)
            Button(SettingsL10n.string("Retry")) { Task { await model.reload() } }
              .accessibilityIdentifier("settings.extensions.reload")
          }
        }
      }
      .padding(.vertical, 8)
      .confirmationDialog(
        SettingsL10n.format(
          "Remove %@ from all profiles?", .string(removingEverywhere?.name ?? "")),
        isPresented: Binding(
          get: { removingEverywhere != nil }, set: { if !$0 { removingEverywhere = nil } }),
        titleVisibility: .visible, presenting: removingEverywhere
      ) { row in
        removeEverywhereButton(for: row)
      } message: { _ in
        Text(Self.removeEverywhereMessage)
      }
    }
  }

  static var removeEverywhereMessage: String {
    SettingsL10n.string(
      "It is removed from every profile, its data is deleted and it stops being global.")
  }

  func removeEverywhereButton(for row: SharedExtensionSettingsRow) -> some View {
    Button(SettingsL10n.string("Remove from All Profiles"), role: .destructive) {
      Task { await removeEverywhere(row) }
    }
  }

  func addBack(_ row: SharedExtensionSettingsRow, profileID: UUID) async {
    await model.addBack(extensionID: row.id, profileID: profileID)
  }

  func removeEverywhere(_ row: SharedExtensionSettingsRow) async {
    await model.removeEverywhereReportingError(
      extensionID: row.id, from: Self.actingProfileID(for: row))
  }

  static func actingProfileID(for row: SharedExtensionSettingsRow) -> UUID {
    let ids = ProfileExtensionsSection.sortedProfileIDs(for: row)
    return ids.first { row.profiles[$0]?.enabled != nil } ?? ids.first ?? UUID()
  }

  private func statusText(_ state: SharedExtensionProfileState) -> String {
    if state.pending { return SettingsL10n.string("Installing…") }
    if state.failed { return SettingsL10n.string("Install failed") }
    return SettingsL10n.string("Not installed")
  }
}

/// Whether an extension is global, and the action that flips it. A nil `toggle` means this
/// extension cannot change scope; its row still reserves the space so controls stay aligned.
struct ExtensionRowScope {
  let isGlobal: Bool
  let toggle: (() -> Void)?
}

/// "Global" marker with the button that makes an extension global or profile-only again.
struct ExtensionScopeControl: View {
  let name: String
  let scope: ExtensionRowScope

  static func buttonTitle(isGlobal: Bool) -> String {
    SettingsL10n.string(isGlobal ? "Make Profile-Only" : "Make Global")
  }

  static func accessibilityLabel(
    extensionName: String, isGlobal: Bool, language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    BrowserLocalization.format(
      isGlobal ? "Make %@ profile-only" : "Make %@ global", table: "Settings", language: language,
      arguments: [.string(extensionName)])
  }

  /// Wide enough for "Global" beside the longest button title, so rows line up.
  private static let width: CGFloat = 176

  var body: some View {
    HStack(spacing: 8) {
      if scope.isGlobal {
        Text(SettingsL10n.string("Global")).font(.caption).foregroundStyle(.secondary)
      }
      if let toggle = scope.toggle {
        Button(Self.buttonTitle(isGlobal: scope.isGlobal), action: toggle)
          .buttonStyle(.link)
          .font(.caption)
          .accessibilityLabel(
            Self.accessibilityLabel(extensionName: name, isGlobal: scope.isGlobal))
      }
    }
    .lineLimit(1)
    .fixedSize()
    .frame(width: Self.width, alignment: .trailing)
  }
}

struct ExtensionManagerList: View {
  let model: ExtensionManagerModel
  let canRun: Bool
  let run: (String) -> Void
  let showDetails: (String) -> Void
  /// Show the Make Global / Make Profile-Only control. Settings turns it on; the toolbar panel does not.
  var showsScope = false

  private func scope(for item: ManagedExtension) -> ExtensionRowScope? {
    guard showsScope, model.hasGlobalCatalog else { return nil }
    let isGlobal = model.isGlobal(item.id)
    guard model.canChangeScope(of: item) else {
      return ExtensionRowScope(isGlobal: isGlobal, toggle: nil)
    }
    return ExtensionRowScope(
      isGlobal: isGlobal, toggle: { model.setGlobal(item.id, global: !isGlobal) })
  }

  var body: some View {
    if model.extensions.isEmpty {
      NoProfileExtensionsView(allowsInstalls: model.allowsInstalls)
        .padding(.vertical, 12)
    } else {
      ScrollView {
        VStack(spacing: 2) {
          ForEach(model.extensions) { item in
            ExtensionRow(
              item: item, icon: model.icons[item.id],
              pinned: model.pinnedIDs.contains(item.id), canRun: canRun,
              actions: ExtensionRowActions(
                run: { run(item.id) },
                setPinned: { model.setPinned(item.id, pinned: $0) },
                setEnabled: { enabled in
                  MainActor.assumeIsolated { model.setEnabled(item.id, enabled: enabled) }
                },
                showDetails: { showDetails(item.id) }),
              scope: scope(for: item))
          }
        }
        .padding(8)
      }
      .frame(maxHeight: 360)
      .fixedSize(horizontal: false, vertical: true)
    }
  }
}

private struct ExtensionDeveloperControls: View {
  let model: ExtensionManagerModel
  let onLoadUnpacked: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Toggle(
        SettingsL10n.string("Developer mode"),
        isOn: Binding(
          get: { model.developerMode },
          set: { model.setDeveloperMode($0) })
      )
      .toggleStyle(.checkbox)
      .accessibilityIdentifier("settings.extensions.developerMode")
      if model.developerMode {
        Button(SettingsL10n.string("Load unpacked…"), action: onLoadUnpacked)
          .accessibilityIdentifier("settings.extensions.loadUnpacked")
        Text(
          SettingsL10n.string(
            "Load an unpacked Manifest V3 extension from a folder on this Mac.")
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
      ExtensionInstallStatus(model: model)
    }
    .padding(.top, 8)
    .accessibilityIdentifier("settings.extensions")
  }
}

private struct ExtensionInstallStatus: View {
  let model: ExtensionManagerModel

  var body: some View {
    if let status = model.status {
      Text(status)
        .font(.caption)
        .foregroundStyle(.red)
        .accessibilityIdentifier("settings.extensions.status")
    }
  }
}

struct ExtensionDetails: View {
  static let detailsHeadingTraits: AccessibilityTraits = .isHeader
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
              if !item.hostPermissions.isEmpty {
                Text(Self.readableHostSummary(item.hostPermissions))
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .lineLimit(2)
              }
            }
            Spacer(minLength: 8)
            Menu {
              if let origin = pageOrigin() {
                Text(origin)
              }
              ForEach(ExtensionSiteAccess.allCases) { access in
                Button(access.title) {
                  guard let origin = pageOrigin() else {
                    model.setSiteAccess(
                      access, extensionID: item.id, origin: "", tabID: selectedTabID())
                    return
                  }
                  model.setSiteAccess(
                    access, extensionID: item.id, origin: origin, tabID: selectedTabID())
                }
              }
            } label: {
              Text(
                ExtensionSiteAccess.recognized(item.siteAccess)?.title
                  ?? SettingsL10n.string("Site access"))
            }
            .accessibilityIdentifier("settings.extensions.siteAccess")
          }

          Divider()

          Toggle(
            SettingsL10n.string("Allow in private windows"),
            isOn: Binding(
              get: { item.incognitoEnabled == true },
              set: { model.setIncognitoEnabled(item.id, enabled: $0) })
          )
          .toggleStyle(.checkbox)
          .disabled(!item.mayDisable)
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

        ExtensionInstallStatus(model: model)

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
        "Removing it from this profile keeps it in every other profile and it is not added back here. Removing it from all profiles deletes its data everywhere and it stops being global."
      )
    }
    guard model.allowsInstalls else {
      return SettingsL10n.string("Its data in this profile is deleted.")
    }
    return SettingsL10n.string(
      "Its data in this profile is deleted. You can add it again from the Chrome Web Store.")
  }

  private static func readableHostSummary(_ hosts: [String]) -> String {
    let lower = Set(hosts.map { $0.lowercased() })
    if lower.contains("<all_urls>") || lower.contains("*://*/*")
      || (lower.contains("http://*/*") && lower.contains("https://*/*"))
    {
      return SettingsL10n.string("All websites")
    }
    return hosts.prefix(2).joined(separator: ", ")
      + (hosts.count > 2 ? " +\(hosts.count - 2)" : "")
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
