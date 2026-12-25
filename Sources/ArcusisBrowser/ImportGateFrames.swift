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
    /// The longest times without a new picture, and at which part of the walk they were.
    let gaps: [Gap]
  }

  struct Gap: Equatable {
    let length: Duration
    let place: Double
  }

  private static let named = 3

  private var moments: [(walk: Double, time: ContinuousClock.Instant)] = []

  /// Called whenever the stage is laid out. SwiftUI can ask twice for one picture, so only a new
  /// place on the way counts, between the first and the last step.
  func count(_ walk: Double, at time: ContinuousClock.Instant = .now) {
    if walk > moments.last?.walk ?? 0, walk < 1 { moments.append((walk, time)) }
  }

  var result: Result? {
    guard let first = moments.first, let last = moments.last, last.time > first.time else {
      return nil
    }
    let gaps = zip(moments, moments.dropFirst()).map {
      Gap(length: $0.time.duration(to: $1.time), place: $0.walk)
    }
    return Result(
      frames: moments.count,
      perSecond: Double(gaps.count) / (first.time.duration(to: last.time) / .seconds(1)),
      gaps: Array(gaps.sorted { $0.length > $1.length }.prefix(Self.named)))
  }

  /// Writes the result and starts again.
  func report() {
    defer { moments = [] }
    guard let result else { return }
    let rate = Int(result.perSecond.rounded())
    let gaps = result.gaps.map {
      "\(Int($0.length / .milliseconds(1))) ms at \(Int($0.place * 100)) %"
    }.joined(separator: ", ")
    Logger(subsystem: "com.arcusis.browser", category: "import").info(
      "Walk through the gate: \(result.frames) pictures, \(rate) a second, longest gaps \(gaps, privacy: .public)"
    )
  }
}
