// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import Foundation
import OSLog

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

  /// Applies it now and at the start of each day. The engine goes on deleting old visits by
  /// itself, but closed tabs also get too old while Shaar stays open for weeks.
  @MainActor
  static func apply(
    from preferences: BrowserPreferencesStore, runtime: ARCChromiumRuntime,
    workspace: BrowserWorkspaceStore, everyDay days: some AsyncSequence<Void, Never>
  ) async {
    func applyNow() async {
      do {
        try await apply(from: preferences, runtime: runtime, workspace: workspace)
      } catch {
        Logger(subsystem: "com.arcusis.browser", category: "history").error(
          "Old history could not be deleted: \(error.localizedDescription, privacy: .private)")
      }
    }
    await applyNow()
    for await _ in days { await applyNow() }
  }
}
