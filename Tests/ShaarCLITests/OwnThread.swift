// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Does something that waits on a thread of its own.
///
/// Swift runs all tasks, also those of the code under test, on about as many threads as there are
/// processor cores. A few tests that wait on them at the same time leave nobody to do what they
/// wait for.
func onOwnThread<Result: Sendable>(
  _ body: @escaping @Sendable () throws -> Result
) async throws -> Result {
  try await withCheckedThrowingContinuation { continuation in
    Thread { continuation.resume(with: Swift.Result(catching: body)) }.start()
  }
}

extension DispatchSemaphore {
  /// The limit only keeps a broken test from waiting forever.
  func arrives() async throws -> Bool {
    try await onOwnThread { self.wait(timeout: .now() + 60) == .success }
  }
}
