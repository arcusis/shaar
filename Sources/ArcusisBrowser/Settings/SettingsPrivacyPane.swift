// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

/// First what counts for the whole browser, then what belongs to one profile. The header with the
/// profile stays in sight while its settings are.
struct SettingsPrivacyPane: View {
  let state: BrowserSettingsState
  @State private var scopeIsPinned = false

  private nonisolated static let page = "privacy"

  private var selectedProfileID: Binding<UUID?> {
    Binding(get: { state.selectedProfileID }, set: { state.selectProfile($0) })
  }

  var body: some View {
    let missing = state.missingRows
    SettingsPage(section: .privacy) {
      if !missing.contains(.historyKeepTime), let runtime = state.runtime {
        HistoryKeepTimeSection(keepTime: state.preferences.historyKeepTime) {
          try await state.setHistoryKeepTime(runtime: runtime, $0)
        }
      }
      AutofillSettings()
      PrivateWindowsSettingsSection()
      MacPermissionsSection()
      if let profileID = state.selectedProfileID { profileSections(profileID) }
    }
    .overlay(alignment: .top) { if scopeIsPinned { pinnedScopeHeader } }
    .coordinateSpace(.named(Self.page))
  }

  /// Lies over the form instead of pushing it down, or the two would chase each other.
  private var pinnedScopeHeader: some View {
    scopeHeader
      .padding(.horizontal, 30)
      .padding(.vertical, 8)
      .background(.bar)
      .overlay(alignment: .bottom) { Divider() }
      .padding(.top, SettingsPageMetrics.headingHeight)
  }

  @ViewBuilder
  private func profileSections(_ profileID: UUID) -> some View {
    Section {
      ClearHistoryRow(state: state, profileID: profileID).id(profileID)
    } header: {
      scopeHeader
        .padding(.top, 20)
        .padding(.bottom, 4)
        .onGeometryChange(for: Bool.self) {
          $0.frame(in: .named(Self.page)).minY < SettingsPageMetrics.headingHeight - 20
        } action: {
          scopeIsPinned = $0
        }
        .opacity(scopeIsPinned ? 0 : 1)
        .accessibilityHidden(scopeIsPinned)
    } footer: {
      Text(
        SettingsL10n.string(
          "Removes history for the selected profile. Cookies and cached files are not removed."))
    }
    SecureConnectionSettings(state: state, profileID: profileID).id(profileID)
    if let backend = state.profileBackend {
      ProfilePrivacySections(profileID: profileID, backend: backend).id(profileID)
    }
    ProtectedVideoSettings(profileID: profileID, preferences: state.preferences)
  }

  private var scopeHeader: some View {
    SettingsScopeHeader(profiles: state.profiles, selectedProfileID: selectedProfileID)
      .foregroundStyle(.primary)
      .textCase(nil)
  }
}

private struct ClearHistoryRow: View {
  let state: BrowserSettingsState
  let profileID: UUID
  @State private var model = HistorySettingsModel()

  private var ranges: [HistoryRange] {
    state.runtime?.clearsRecentHistory == true ? HistoryRange.allCases : [.everything]
  }

  var body: some View {
    @Bindable var navigation = state.navigation
    LabeledContent(
      SettingsL10n.string(ranges.count > 1 ? "Clear History" : "Clear all history")
    ) {
      Button(SettingsL10n.string(model.isClearing ? "Clearing…" : "Clear History…")) {
        navigation.asksToClearHistory = true
      }
      .disabled(state.runtime == nil || model.isClearing)
    }
    .settingsRow(.clearHistory)
    .sheet(isPresented: $navigation.asksToClearHistory) {
      ClearHistoryQuestion(ranges: ranges) { range in
        Task { await clear(range) }
      } onDismiss: {
        navigation.asksToClearHistory = false
      }
      .settingsLocalization()
    }
    if let message = model.clearMessage { Text(message).foregroundStyle(.secondary) }
  }

  private func clear(_ range: HistoryRange) async {
    guard let runtime = state.runtime else { return }
    await model.clear(range, of: profileID) { profileID, range in
      try await state.clearHistory(runtime: runtime, profileID: profileID, range: range)
    }
  }
}

private struct SecureConnectionSettings: View {
  let state: BrowserSettingsState
  let profileID: UUID
  @State private var appliesNextOpen = false

  var body: some View {
    Section {
      Toggle(
        SettingsL10n.string("Always use secure connections"),
        isOn: Binding(
          get: { state.httpsOnlyModeEnabled(for: profileID) },
          set: { appliesNextOpen = !state.setHttpsOnlyMode($0, for: profileID) })
      )
      .accessibilityIdentifier("settings.httpsOnlyMode")
      .settingsRow(.secureConnections)
    } footer: {
      Text(
        SettingsL10n.string(
          appliesNextOpen
            ? "Public pages use HTTPS. A site that does not support HTTPS shows a warning instead of loading. This profile applies the change the next time it opens."
            : "Public pages use HTTPS. A site that does not support HTTPS shows a warning instead of loading."
        ))
    }
  }
}

private struct AutofillSettings: View {
  @AppStorage(SavePromptPreferences.cardsAndAddressesKey)
  private var offersToSaveCardsAndAddresses = true

  var body: some View {
    Section {
      Toggle(
        SettingsL10n.string("Offer to save cards and addresses"),
        isOn: $offersToSaveCardsAndAddresses
      )
      .accessibilityIdentifier("settings.offerToSaveCardsAndAddresses")
      .settingsRow(.autofill)
    } header: {
      Text(SettingsL10n.string("Autofill"))
    } footer: {
      Text(
        SettingsL10n.string(
          "Asks to save a card or address after you submit a form. Applies to every profile. Passwords are left to your password manager, such as Bitwarden."
        ))
    }
  }
}

/// Shows what macOS allows Shaar to use.
struct MacPermissionsSection: View {
  var readStatus: @MainActor (MacPermission) async -> MacPermissionStatus = {
    await MacPermissionStatusReader.status(of: $0)
  }
  @State private var statuses: [MacPermission: MacPermissionStatus] = [:]

  var body: some View {
    Section {
      ForEach(MacPermission.allCases, content: row)
    } header: {
      Text(SettingsL10n.string("macOS Permissions"))
        .settingsRow(.macPermissions)
        .looksAgain {
          for permission in MacPermission.allCases {
            statuses[permission] = await readStatus(permission)
          }
        }
    } footer: {
      Text(
        SettingsL10n.string(
          "Websites can only use what macOS allows. If a site's request is blocked here, change it in System Settings."
        ))
    }
  }

  /// The names and states of `MacPermission` are in the language of the app already.
  private func row(_ permission: MacPermission) -> some View {
    LabeledContent {
      HStack(spacing: 10) {
        if let status = statuses[permission] {
          SettingsStatusPill(text: status.label, kind: status.pill)
        } else {
          Text(SettingsL10n.string("Checking…")).foregroundStyle(.secondary)
        }
        if let url = permission.settingsURL {
          Button(SettingsL10n.string("Open Settings")) { NSWorkspace.shared.open(url) }
            .accessibilityLabel(
              BrowserSettingsAccessibility.openPermissionSettingsLabel(name: permission.title))
        }
      }
    } label: {
      Label(permission.title, systemImage: permission.symbol).labelStyle(SettingsLabelStyle())
    }
  }
}

extension MacPermissionStatus {
  fileprivate var pill: SettingsStatusPill.Kind {
    switch self {
    case .allowed: .active
    case .denied: .attention
    case .notDetermined: .inactive
    }
  }
}
