// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Runs one piece of work at a time on threads of its own, for calls into macOS that can hang.
///
/// Nothing can end such a call. When the limit is over it is left behind on its thread, and the work
/// is done once more in the other way. From then on the other way comes first, so the callers behind
/// it do not wait for the limit again.
final class TimeLimitedWork: @unchecked Sendable {
  enum Way { case usual, other }

  struct NoAnswer: Error, CustomStringConvertible {
    let description: String
  }

  private let name: String
  /// Follows "Trying it" in the output.
  private let otherWay: String
  private let limit: TimeInterval
  private let report: @Sendable (String) -> Void
  /// Each caller waits here for its turn. The limit starts with the turn.
  private let turns: DispatchQueue
  /// Only used on `turns`.
  private var usualWayHangs = false

  init(
    name: String, otherWay: String, limit: TimeInterval,
    report: @escaping @Sendable (String) -> Void = { print($0) }
  ) {
    self.name = name
    self.otherWay = otherWay
    self.limit = limit
    self.report = report
    turns = DispatchQueue(label: name, qos: .userInitiated)
  }

  func run<Output>(_ work: @escaping @Sendable (Way) throws -> Output) async throws -> Output {
    try await withCheckedThrowingContinuation { continuation in
      turns.async { continuation.resume(with: self.takeTurn(work)) }
    }
  }

  private func takeTurn<Output>(_ work: @escaping @Sendable (Way) throws -> Output)
    -> Result<Output, any Error>
  {
    if !usualWayHangs {
      if let result = attempt(.usual, work) { return result }
      usualWayHangs = true
      report("\(name): no answer from macOS in \(Int(limit)) seconds. Trying it \(otherWay).")
    }
    if let result = attempt(.other, work) { return result }
    return .failure(
      NoAnswer(
        description:
          "\(name): macOS gave no answer in \(Int(limit)) seconds, also not \(otherWay). "
          + "The test could not check anything; this says nothing about Shaar."))
  }

  /// Nil if the work is not done when the limit is over.
  private func attempt<Output>(_ way: Way, _ work: @escaping @Sendable (Way) throws -> Output)
    -> Result<Output, any Error>?
  {
    let answer = Answer<Output>()
    let done = DispatchSemaphore(value: 0)
    DispatchQueue(label: "\(name) attempt", qos: .userInitiated).async {
      answer.result = Result { try work(way) }
      done.signal()
    }
    return done.wait(timeout: .now() + limit) == .success ? answer.result : nil
  }

  /// Written before the signal and read after it, never at the same time.
  private final class Answer<Output>: @unchecked Sendable {
    var result: Result<Output, any Error>?
  }
}
