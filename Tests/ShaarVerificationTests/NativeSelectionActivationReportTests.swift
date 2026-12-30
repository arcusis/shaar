// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Testing

@testable import ShaarVerification

@Suite struct NativeSelectionActivationReportTests {
  @Test func reportMustMatchTheCurrentActivationToken() {
    #expect(NativeSelectionActivationReportValidation.isForToken(["token": "current"], "current"))
    #expect(!NativeSelectionActivationReportValidation.isForToken(["token": "stale"], "current"))
    #expect(!NativeSelectionActivationReportValidation.isForToken(["tabID": 42], "current"))
  }

  @MainActor @Test func onlyAnUnansweredFindRequestGetsOneRetry() async throws {
    var calls = 0
    try await NativeSelectionProbe.withFindTimeoutRetry {
      calls += 1
      return calls == 1 ? .timeout : .answered
    }
    #expect(calls == 2)

    calls = 0
    await #expect(throws: (any Error).self) {
      try await NativeSelectionProbe.withFindTimeoutRetry {
        calls += 1
        return .timeout
      }
    }
    #expect(calls == 2)

    struct WrongResult: Error {}
    calls = 0
    await #expect(throws: WrongResult.self) {
      try await NativeSelectionProbe.withFindTimeoutRetry {
        calls += 1
        throw WrongResult()
      }
    }
    #expect(calls == 1)
  }
}
