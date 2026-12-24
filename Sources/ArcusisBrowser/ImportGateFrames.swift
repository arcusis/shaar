// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import os

/// Counts the pictures of the walk, so that a slow Mac shows in the log.
@MainActor
final class ImportGateFrames {
  struct Result: Equatable {
    let frames: Int
    let perSecond: Double
    /// The longest time without a new picture.
    let longestGap: Duration
  }

  private var moments: [ContinuousClock.Instant] = []

  /// Called for every picture. Only those between the first and the last step count.
  func count(_ walk: Double, at moment: ContinuousClock.Instant = .now) {
    if walk > 0, walk < 1 { moments.append(moment) }
  }

  var result: Result? {
    guard let first = moments.first, let last = moments.last, last > first else { return nil }
    let gaps = zip(moments, moments.dropFirst()).map { $0.duration(to: $1) }
    return Result(
      frames: moments.count,
      perSecond: Double(gaps.count) / (first.duration(to: last) / .seconds(1)),
      longestGap: gaps.max() ?? .zero)
  }

  /// Writes the result and starts again.
  func report() {
    defer { moments = [] }
    guard let result else { return }
    let gap = Int(result.longestGap / .milliseconds(1))
    let rate = Int(result.perSecond.rounded())
    Logger(subsystem: "com.arcusis.browser", category: "import").info(
      "Walk through the gate: \(result.frames) pictures, \(rate) a second, longest gap \(gap) ms")
  }
}
