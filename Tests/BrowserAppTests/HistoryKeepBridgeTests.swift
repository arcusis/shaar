// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import Foundation
import Testing

/// What the engine hears about the time that history is kept.
@Suite @MainActor
struct HistoryKeepBridgeTests {
  @Test func everyOpenProfileHearsTheTime() async throws {
    let runtime = AnsweringRuntime(openProfiles: ["home", "work"])
    try await runtime.keepHistory(forDays: 90)
    #expect(Set(runtime.requests.map(\.profile)) == ["home", "work"])
    #expect(runtime.requests.allSatisfy { $0.operation == 605 && $0.days == 90 })
  }

  @Test func theFailureOfOneProfileIsReportedAfterAllWereAsked() async {
    let runtime = AnsweringRuntime(openProfiles: ["home", "work"])
    runtime.failures["work"] = CocoaError(.fileWriteUnknown) as NSError
    await #expect(throws: CocoaError.self) { try await runtime.keepHistory(forDays: 90) }
    #expect(Set(runtime.requests.map(\.profile)) == ["home", "work"])
  }

  /// Without a time the engine would have to guess one, and it deletes what is older.
  @Test func aProfileThatOpensHearsOnlyATimeThatWasChosen() async throws {
    let runtime = AnsweringRuntime(openProfiles: [])
    let profileOpens = NSSelectorFromString("keepHistoryOfProfileID:completion:")
    runtime.perform(profileOpens, with: "early", with: nil)
    #expect(runtime.requests.isEmpty)

    try await runtime.keepHistory(forDays: 365)
    runtime.perform(profileOpens, with: "late", with: nil)
    #expect(runtime.requests.map(\.profile) == ["late"])
    #expect(runtime.requests.map(\.days) == [365])
  }

  @Test(arguments: [0, -1])
  func aTimeThatWouldDeleteEverythingIsRefused(days: Int) async {
    let runtime = AnsweringRuntime(openProfiles: ["home"])
    await #expect(throws: (any Error).self) { try await runtime.keepHistory(forDays: days) }
    #expect(runtime.requests.isEmpty)
  }

  @Test func anEngineThatCannotKeepHistoryForATimeSaysSo() async {
    for runtime in [ARCChromiumRuntime(), ARCShaarRuntime()] {
      #expect(!runtime.keepsHistoryForChosenTime)
      await #expect(throws: (any Error).self) { try await runtime.keepHistory(forDays: 90) }
    }
  }
}

extension AnsweringRuntime.Request {
  fileprivate var days: Int? { payload["days"] as? Int }
}
