// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// How long history is kept, for every profile. Only with an engine that has no time of its own.
struct HistoryKeepTimeSection: View {
  let keepTime: HistoryKeepTime
  let apply: (HistoryKeepTime) async throws -> Void
  @State private var model = HistorySettingsModel()

  var body: some View {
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
      .settingsRow(.historyKeepTime)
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
}
