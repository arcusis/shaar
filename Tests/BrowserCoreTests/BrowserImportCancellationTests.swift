// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

@Suite
struct BrowserImportCancellationTests {
  // Awaits the start signal instead of blocking a second pool thread on a semaphore: in a
  // parallel run the blocked waiter could time out before the worker got a thread. The caller
  // finishes the stream when it ends, so a worker that never starts fails the test, not hangs it.
  @Test func callerCancellationReachesTheOffMainWorker() async throws {
    let (started, workerStarted) = AsyncStream<Void>.makeStream()
    let caller = Task {
      defer { workerStarted.finish() }
      return try await BrowserImport.performOffMain {
        workerStarted.yield()
        while !Task<Never, Never>.isCancelled {
          Thread.sleep(forTimeInterval: 0.001)
        }
        try Task<Never, Never>.checkCancellation()
        return 1
      }
    }
    var startSignals = started.makeAsyncIterator()
    #expect(await startSignals.next() != nil)

    caller.cancel()
    await #expect(throws: CancellationError.self) { try await caller.value }
  }
}
