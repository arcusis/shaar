// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The part of the history that Clear History deletes.
enum HistoryRange: CaseIterable, Sendable {
  case lastHour, today, lastSevenDays, everything

  /// Nil for everything.
  func start(at now: Date = Date(), calendar: Calendar = .current) -> Date? {
    switch self {
    case .lastHour: now.addingTimeInterval(-60 * 60)
    case .today: calendar.startOfDay(for: now)
    case .lastSevenDays: now.addingTimeInterval(-7 * 24 * 60 * 60)
    case .everything: nil
    }
  }

  var title: String {
    switch self {
    case .lastHour: SettingsL10n.string("Last hour")
    case .today: SettingsL10n.string("Today")
    case .lastSevenDays: SettingsL10n.string("Last 7 days")
    case .everything: SettingsL10n.string("Everything")
    }
  }
}
