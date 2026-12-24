// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import Foundation
import ShaarEngineC
import Testing

/// What the engine hears when only a part of the history is deleted, and what counts as done.
@Suite @MainActor
struct HistoryDeletionBridgeTests {
  private let runtime = AnsweringRuntime(openProfiles: ["home"])
  /// With a part of a millisecond, which must not leave the first visit behind.
  private let start = Date(timeIntervalSince1970: 1_700_000_000.0019)

  @Test func theNewestHistoryGoesFromTheMomentOn() async throws {
    runtime.answer = ["between": 3]
    var changed: [String] = []
    runtime.onLibraryChanged = { profile, part in changed.append("\(profile) \(part)") }

    try await runtime.clearHistory(forProfileID: "home", since: start)
    let request = try #require(runtime.requests.first)
    #expect(request.operation == SHAAR_OP_HISTORY_DELETE.rawValue)
    #expect(request.payload["from"] as? Int == 1_700_000_000_001)
    #expect(request.payload["to"] == nil)
    #expect(changed == ["home history"])
  }

  /// An older engine answers without the word that says what it deleted.
  @Test func aDeletionThatTheEngineDoesNotConfirmFailed() async {
    runtime.answer = ["deleted": 3]
    await #expect(throws: (any Error).self) {
      try await runtime.clearHistory(forProfileID: "home", since: start)
    }
  }

  @Test func anEngineThatCannotDeleteAPartSaysSo() {
    #expect(!ARCChromiumRuntime().clearsRecentHistory)
    #expect(!ARCShaarRuntime().clearsRecentHistory)
  }
}
