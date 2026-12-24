// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Observation

/// What the history section of Settings asks, does and answers.
@MainActor @Observable
final class HistorySettingsModel {
  /// Waits for a yes, because it deletes history.
  private(set) var shorterTime: HistoryKeepTime?
  private(set) var isChangingTime = false
  private(set) var keepTimeError: String?
  private(set) var isClearing = false
  private(set) var clearMessage: String?

  func choose(
    _ time: HistoryKeepTime, insteadOf current: HistoryKeepTime,
    apply: @escaping (HistoryKeepTime) async throws -> Void
  ) {
    guard time != current else { return }
    guard time.days >= current.days else {
      shorterTime = time
      return
    }
    Task { await change(to: time, apply: apply) }
  }

  func cancelShorterTime() {
    shorterTime = nil
  }

  func change(
    to time: HistoryKeepTime, apply: (HistoryKeepTime) async throws -> Void
  ) async {
    isChangingTime = true
    keepTimeError = nil
    do {
      try await apply(time)
    } catch {
      keepTimeError = SettingsL10n.string(
        "Could not apply this to all saved history. Restart Shaar to try again.")
    }
    isChangingTime = false
  }

  func clear(
    _ range: HistoryRange, of profileID: UUID?,
    with clearHistory: ((UUID, HistoryRange) async throws -> Void)?
  ) async {
    guard let profileID, let clearHistory else { return }
    isClearing = true
    do {
      try await clearHistory(profileID, range)
      clearMessage = SettingsL10n.string("History cleared.")
    } catch {
      clearMessage = SettingsL10n.string("Could not clear history. Try again.")
    }
    isClearing = false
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
  var deletionQuestion: String? {
    switch self {
    case .threeMonths: SettingsL10n.string("Delete all history older than 3 months?")
    case .oneYear: SettingsL10n.string("Delete all history older than 1 year?")
    case .forever: nil
    }
  }
}
