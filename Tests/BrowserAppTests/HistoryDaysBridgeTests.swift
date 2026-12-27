// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import Foundation
import ShaarEngineC
import Testing

@testable import ArcusisBrowser

/// What the engine hears from the history page. The answers are those of Notebook/Engine/Engine_Module_history.md.
@Suite @MainActor
struct HistoryDaysBridgeTests {
  private let runtime = AnsweringRuntime(openProfiles: ["home"])

  @Test func theListAndTheCountsAskTheSameQuestion() async throws {
    let time = 1_700_000_000_000
    runtime.answer = [
      "schemaVersion": 1, "oldest": time,
      "visits": [["url": "https://example.com/", "title": "Tea", "time": time]],
    ]
    let days = try HistoryAnswer(
      await runtime.historyDays(forProfileID: "home", question: ["search": "tea"]))
    runtime.answer = ["schemaVersion": 1, "days": [["start": time, "pages": 2]]]
    let counts = try HistoryAnswer.pagesOfDays(
      await runtime.countHistoryDays(forProfileID: "home", question: ["search": "tea"]))

    let date = Date(timeIntervalSince1970: 1_700_000_000)
    #expect(days.visits.map(\.date) == [date])
    #expect(days.oldest == date)
    #expect(counts == [date: 2])
    #expect(runtime.requests.map(\.operation) == [606, 607])
    #expect(runtime.requests.allSatisfy { $0.payload["search"] as? String == "tea" })
  }

  /// The page starts a new search with each letter, and the older ones are no failures.
  @Test func aSearchThatANewerOneStoppedIsNoFailure() async {
    runtime.failures["home"] = engineError(SHAAR_CANCELLED)
    #expect(await search() == .userCancelled)

    runtime.failures["home"] = engineError(SHAAR_NOT_READY)
    #expect(await search() == nil)
  }

  @Test func aDayAndAWebsiteAreDeletedByTheirOwnName() async throws {
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    runtime.answer = ["schemaVersion": 1, "between": true]
    try await runtime.deleteHistory(
      forProfileID: "home", from: start, to: start.addingTimeInterval(86_400))
    runtime.answer = ["schemaVersion": 1, "website": "example.com"]
    try await runtime.deleteHistory(forProfileID: "home", website: "example.com")

    #expect(runtime.requests[0].payload["from"] as? Int == 1_700_000_000_000)
    #expect(runtime.requests[0].payload["to"] as? Int == 1_700_086_400_000)
    #expect(runtime.requests[1].payload["website"] as? String == "example.com")
  }

  @Test func theAnswerHasToNameTheWebsiteThatWasAskedFor() async {
    for answer in [["website": "example.org"], ["website": 2], [:]] as [[String: Any]] {
      runtime.answer = answer
      await #expect(throws: (any Error).self) {
        try await runtime.deleteHistory(forProfileID: "home", website: "example.com")
      }
    }
  }

  @Test func anEngineWithoutDaysSaysSo() {
    #expect(!ARCChromiumRuntime().knowsHistoryByDay)
    #expect(!ARCShaarRuntime().knowsHistoryByDay)
  }

  private func engineError(_ code: shaar_error_code) -> NSError {
    NSError(domain: "org.arcusis.shaar.engine", code: Int(code.rawValue))
  }

  /// How the search failed, if Cocoa has a word for it.
  private func search() async -> CocoaError.Code? {
    do {
      _ = try await runtime.historyDays(forProfileID: "home", question: [:])
      Issue.record("The search did not fail")
      return nil
    } catch {
      return (error as? CocoaError)?.code
    }
  }
}
