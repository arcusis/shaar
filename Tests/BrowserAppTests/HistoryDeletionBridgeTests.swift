// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import Foundation
import ShaarEngineC
import Testing

/// What the engine hears when history is deleted, and what counts as done. The answers are those of
/// Notebook/Engine/Engine_Module_history.md.
@Suite @MainActor
struct HistoryDeletionBridgeTests {
  private let runtime = AnsweringRuntime(openProfiles: ["home"])
  /// With a part of a millisecond, which must not leave the first visit behind.
  private let start = Date(timeIntervalSince1970: 1_700_000_000.0019)

  @Test func theNewestHistoryGoesFromTheMomentOn() async throws {
    runtime.answer = ["schemaVersion": 1, "between": true]
    var changed: [String] = []
    runtime.onLibraryChanged = { profile, part in changed.append("\(profile) \(part)") }

    try await runtime.clearHistory(forProfileID: "home", since: start)
    let request = try #require(runtime.requests.first)
    #expect(request.operation == SHAAR_OP_HISTORY_DELETE.rawValue)
    #expect(request.payload["from"] as? Int == 1_700_000_000_001)
    #expect(request.payload["to"] == nil)
    #expect(changed == ["home history"])
  }

  @Test func allPagesAndOnePageAreConfirmedInTheirOwnWay() async throws {
    runtime.answer = ["schemaVersion": 1, "all": true]
    try await runtime.clearHistory(forProfileID: "home")
    runtime.answer = ["schemaVersion": 1, "deleted": 1]
    try await runtime.deleteHistoryURL("https://example.com/", profileID: "home")

    #expect(runtime.requests[0].payload["all"] as? Bool == true)
    #expect(runtime.requests[1].payload["urls"] as? [String] == ["https://example.com/"])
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
