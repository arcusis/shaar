// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// How the History page uses its width.
struct HistoryPageLayout: Equatable {
  /// Wider than this the lines get too long to read.
  static let widest: CGFloat = 1500
  static let daysOfAYear = 365

  let width: CGFloat

  init(width: CGFloat) { self.width = min(width, Self.widest) }

  /// The day and the calendar stand beside the list. Otherwise the day is a line above it.
  var isWide: Bool { width >= 860 }
  /// The search has a row of its own.
  var isNarrowest: Bool { width < 600 }
  var inset: CGFloat { isWide ? 64 : 24 }
  var listInset: CGFloat { inset - 12 }

  /// From the start of one bar to the next. A year fits, or as many days as there is room for.
  var barPitch: CGFloat { max(3, barWidth / CGFloat(Self.daysOfAYear)) }
  var barDays: Int { max(1, min(Self.daysOfAYear, Int((barWidth / barPitch).rounded(.down)))) }
  private var barWidth: CGFloat { max(0, width - 2 * inset) }
}
