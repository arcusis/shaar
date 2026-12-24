// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import Foundation

/// How long visited pages and closed tabs are kept, in every profile.
enum HistoryKeepTime: String, CaseIterable, Codable, Sendable {
  case threeMonths, oneYear, forever

  /// "Forever" is a hundred years, the longest time that the engine takes.
  var days: Int {
    switch self {
    case .threeMonths: 90
    case .oneYear: 365
    case .forever: 36_500
    }
  }

  func oldestKept(at now: Date = Date()) -> Date {
    now.addingTimeInterval(-Double(days) * 24 * 60 * 60)
  }

  /// Makes the time that was chosen true now, for visits and closed tabs. Does nothing with an
  /// engine that has a time of its own, or if nobody can tell what was chosen.
  @MainActor
  static func apply(
    from preferences: BrowserPreferencesStore, runtime: ARCChromiumRuntime,
    workspace: BrowserWorkspaceStore
  ) async throws {
    guard runtime.keepsHistoryForChosenTime, let time = preferences.historyKeepTimeChoice
    else { return }
    try await runtime.keepHistory(forDays: time.days)
    try await workspace.forgetTabs(closedBefore: time.oldestKept())
  }
}
