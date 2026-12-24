// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// How long history is kept, for every profile, and deleting the history of one profile.
struct HistorySettingsSection: View {
  let profiles: [BrowserSettingsProfile]
  @Binding var selectedProfileID: UUID?
  let clearHistory: ((UUID, HistoryRange) async throws -> Void)?
  /// Only everything, if the engine cannot delete a part.
  let ranges: [HistoryRange]
  /// Belongs to the page, because the menu command Clear History opens it with this question.
  @Binding var confirmsClear: Bool
  let keepTime: HistoryKeepTime
  /// Nil with an engine that has a time of its own.
  let setKeepTime: ((HistoryKeepTime) async throws -> Void)?

  @State private var isClearing = false
  @State private var clearMessage: String?
  @State private var shorterTime: HistoryKeepTime?
  @State private var isChangingTime = false
  @State private var keepTimeError: String?

  var body: some View {
    if setKeepTime != nil { keepTimeSection }
    clearSection
  }

  private var keepTimeSection: some View {
    Section {
      Picker(
        SettingsL10n.string("Keep history for"),
        selection: Binding(get: { shorterTime ?? keepTime }, set: { choose($0) })
      ) {
        ForEach(HistoryKeepTime.allCases, id: \.self) { Text($0.title).tag($0) }
      }
      .disabled(isChangingTime)
      .accessibilityIdentifier("settings.historyKeepTime")
      .confirmationDialog(
        shorterTime?.deletionQuestion ?? "",
        isPresented: Binding(get: { shorterTime != nil }, set: { if !$0 { shorterTime = nil } }),
        presenting: shorterTime
      ) { time in
        Button(SettingsL10n.string("Delete Older History"), role: .destructive) { change(to: time) }
      } message: { _ in
        Text(
          SettingsL10n.string(
            "This deletes older visited pages and closed tabs in every profile. You cannot undo this."
          ))
      }
      if let keepTimeError { Text(keepTimeError).foregroundStyle(.secondary) }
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
      LabeledContent(SettingsL10n.string(choosesRange ? "Clear History" : "Clear all history")) {
        Button(SettingsL10n.string(isClearing ? "Clearing…" : "Clear History…")) {
          confirmsClear = true
        }
        .disabled(clearHistory == nil || selectedProfileID == nil || isClearing)
      }
      .confirmationDialog(
        SettingsL10n.string(
          choosesRange
            ? "How much history of this profile do you want to clear?"
            : "Clear all history for this profile?"), isPresented: $confirmsClear
      ) {
        ForEach(ranges, id: \.self) { range in
          Button(
            choosesRange ? range.title : SettingsL10n.string("Clear History"), role: .destructive
          ) { clear(range) }
        }
      } message: {
        Text(
          SettingsL10n.string(
            "This deletes the visited pages and the closed tabs of this profile. Open tabs stay open."
          ))
      }
      if let clearMessage { Text(clearMessage).foregroundStyle(.secondary) }
    } header: {
      if setKeepTime == nil { Text(SettingsL10n.string("Browsing History")) }
    } footer: {
      Text(
        SettingsL10n.string(
          "Removes history for the selected profile. Cookies and cached files are not removed."))
    }
  }

  private func choose(_ time: HistoryKeepTime) {
    guard time != keepTime else { return }
    if time.days < keepTime.days { shorterTime = time } else { change(to: time) }
  }

  private func change(to time: HistoryKeepTime) {
    guard let setKeepTime else { return }
    isChangingTime = true
    keepTimeError = nil
    Task {
      do {
        try await setKeepTime(time)
      } catch {
        keepTimeError = SettingsL10n.string(
          "Could not apply this to all saved history. Restart Shaar to try again.")
      }
      isChangingTime = false
    }
  }

  private var choosesRange: Bool { ranges.count > 1 }

  private func clear(_ range: HistoryRange) {
    guard let selectedProfileID, let clearHistory else { return }
    isClearing = true
    Task {
      do {
        try await clearHistory(selectedProfileID, range)
        clearMessage = SettingsL10n.string("History cleared.")
      } catch {
        clearMessage = SettingsL10n.string("Could not clear history. Try again.")
      }
      isClearing = false
    }
  }
}

extension HistoryKeepTime {
  var title: String {
    switch self {
    case .threeMonths: SettingsL10n.string("3 months")
    case .oneYear: SettingsL10n.string("1 year")
    case .forever: SettingsL10n.string("Forever")
    }
  }

  /// Nobody is asked before "Forever", because it deletes nothing.
  fileprivate var deletionQuestion: String? {
    switch self {
    case .threeMonths: SettingsL10n.string("Delete all history older than 3 months?")
    case .oneYear: SettingsL10n.string("Delete all history older than 1 year?")
    case .forever: nil
    }
  }
}
