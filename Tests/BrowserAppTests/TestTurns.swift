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
    try await Turns.mouseUp.run(function)
  }
}

extension Trait where Self == MouseUpTurn {
  static var mouseUpTurn: Self { MouseUpTurn() }
}

/// All windows of a process share one text editor, and a panel in the window in use takes it back
/// each time it is lost. macOS has one window in use. Two tests that each pretend to have one take
/// it from each other without end, so their suites take turns.
struct KeyboardTurn: SuiteTrait, TestScoping {
  /// Once for the whole suite: the wait must not count towards the time limit of a test.
  let isRecursive = false

  func provideScope(
    for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
  ) async throws {
    try await Turns.keyboard.run(function)
  }
}

extension Trait where Self == KeyboardTurn {
  static var keyboardTurn: Self { KeyboardTurn() }
}

private actor Turns {
  static let mouseUp = Turns()
  static let keyboard = Turns()
  private var isTaken = false
  private var waiting: [CheckedContinuation<Void, Never>] = []

  nonisolated func run(_ function: @Sendable () async throws -> Void) async throws {
    await take()
    do {
      try await function()
    } catch {
      await pass()
      throw error
    }
    await pass()
  }

  private func take() async {
    guard isTaken else {
      isTaken = true
      return
    }
    await withCheckedContinuation { waiting.append($0) }
  }

  private func pass() {
    guard !waiting.isEmpty else {
      isTaken = false
      return
    }
    waiting.removeFirst().resume()
  }
}
