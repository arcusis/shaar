// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserTestSupport
  import Testing

  @testable import ArcusisBrowser

  @MainActor
  @Suite struct AgentTurnsTests {
    @Test func whoGivesUpLeavesTheLineAndNobodyOvertakes() async throws {
      let turns = AgentTurns<Int>()
      var log: [String] = []
      var firstMayEnd = false
      func begin(_ name: String) -> Task<Void, any Error> {
        Task {
          try await turns.run(1) {
            log.append("\(name) begins")
            while !firstMayEnd { try await Task.sleep(for: .milliseconds(5)) }
            log.append("\(name) ends")
          }
        }
      }
      let first = begin("first")
      #expect(await eventually { log == ["first begins"] })
      let second = begin("second")
      let third = begin("third")
      second.cancel()
      let result = await second.result
      #expect(throws: CancellationError.self) { try result.get() }
      #expect(log == ["first begins"])
      firstMayEnd = true
      try await first.value
      try await third.value
      #expect(log == ["first begins", "first ends", "third begins", "third ends"])
    }

    @Test func aTurnThatFailsPassesOn() async throws {
      let turns = AgentTurns<Int>()
      await #expect(throws: CancellationError.self) {
        try await turns.run(1) { throw CancellationError() }
      }
      #expect(try await turns.run(1) { "next" } == "next")
    }
  }
#endif
