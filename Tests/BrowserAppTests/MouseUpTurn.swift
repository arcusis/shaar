// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Testing

/// A mouse-up that a test sends through the app reaches everything that waits for one, also in the
/// tests that run beside it. The suites that send one or wait for one take turns.
struct MouseUpTurn: SuiteTrait, TestTrait, TestScoping {
  let isRecursive = true

  func provideScope(
    for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
  ) async throws {
    await MouseUpTurns.shared.take()
    do {
      try await function()
    } catch {
      await MouseUpTurns.shared.pass()
      throw error
    }
    await MouseUpTurns.shared.pass()
  }
}

extension Trait where Self == MouseUpTurn {
  static var mouseUpTurn: Self { MouseUpTurn() }
}

private actor MouseUpTurns {
  static let shared = MouseUpTurns()
  private var isTaken = false
  private var waiting: [CheckedContinuation<Void, Never>] = []

  func take() async {
    guard isTaken else {
      isTaken = true
      return
    }
    await withCheckedContinuation { waiting.append($0) }
  }

  func pass() {
    guard !waiting.isEmpty else {
      isTaken = false
      return
    }
    waiting.removeFirst().resume()
  }
}
