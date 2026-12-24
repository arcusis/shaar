// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// How long history is kept, for every profile, and deleting the history of one profile.
struct HistorySettingsSection: View {
  let profiles: [BrowserSettingsProfile]
  @Binding var selectedProfileID: UUID?
  let clearHistory: ((UUID) async throws -> Void)?
  /// Belongs to the page, because the menu command Clear History opens it with this question.
  @Binding var confirmsClear: Bool
  let keepTime: HistoryKeepTime
  /// Nil with an engine that has a time of its own.
  let setKeepTime: ((HistoryKeepTime) async throws -> Void)?

  @State private var model = HistorySettingsModel()

  var body: some View {
    if let setKeepTime { keepTimeSection(setKeepTime) }
    clearSection
  }

  private func keepTimeSection(
    _ apply: @escaping (HistoryKeepTime) async throws -> Void
  ) -> some View {
    Section {
      Picker(
        SettingsL10n.string("Keep history for"),
        selection: Binding(
          get: { model.shorterTime ?? keepTime },
          set: { model.choose($0, insteadOf: keepTime, apply: apply) })
      ) {
        ForEach(HistoryKeepTime.allCases, id: \.self) { Text($0.title).tag($0) }
      }
      .disabled(model.isChangingTime)
      .accessibilityIdentifier("settings.historyKeepTime")
      .confirmationDialog(
        model.shorterTime?.deletionQuestion ?? "",
        isPresented: Binding(
          get: { model.shorterTime != nil }, set: { if !$0 { model.cancelShorterTime() } }),
        presenting: model.shorterTime
      ) { time in
        Button(SettingsL10n.string("Delete Older History"), role: .destructive) {
          Task { await model.change(to: time, apply: apply) }
        }
      } message: { _ in
        Text(
          SettingsL10n.string(
            "This deletes older visited pages and closed tabs in every profile. You cannot undo this."
          ))
      }
      if let error = model.keepTimeError { Text(error).foregroundStyle(.secondary) }
    } header: {
      Text(SettingsL10n.string("Browsing History"))
    } footer: {
      Text(
        SettingsL10n.string("Applies to every profile. Older visits and closed tabs are deleted."))
    }
  }

  private var clearSection: some View {
    Section {
      Picker(SettingsL10n.string("Profile"), selection: $selectedProfileID) {
        ForEach(profiles) { Text($0.name).tag(Optional($0.id)) }
      }
      LabeledContent(SettingsL10n.string("Clear all history")) {
        Button(SettingsL10n.string(model.isClearing ? "Clearing…" : "Clear History…")) {
          confirmsClear = true
        }
        .disabled(clearHistory == nil || selectedProfileID == nil || model.isClearing)
      }
      .confirmationDialog(
        SettingsL10n.string("Clear all history for this profile?"), isPresented: $confirmsClear
      ) {
        Button(SettingsL10n.string("Clear History"), role: .destructive) {
          Task { await model.clear(selectedProfileID, with: clearHistory) }
        }
      } message: {
        Text(
          SettingsL10n.string(
            "This deletes the visited pages and the closed tabs of this profile. Open tabs stay open."
          ))
      }
      if let message = model.clearMessage { Text(message).foregroundStyle(.secondary) }
    } header: {
      if setKeepTime == nil { Text(SettingsL10n.string("Browsing History")) }
    } footer: {
      Text(
        SettingsL10n.string(
          "Removes history for the selected profile. Cookies and cached files are not removed."))
    }
  }
}
