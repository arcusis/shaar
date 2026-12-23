// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserTestSupport
import Testing

@testable import ArcusisBrowser

@Suite @MainActor struct ProfileAccountSignInConcurrencyTests {
  @Test func cancellingEvaluationResumesWithoutRuntimeCallback() async throws {
    var runtimeCompletion: (@Sendable (String?) -> Void)?
    let evaluation = Task {
      await AccountSignInEvaluation.evaluate { completion in
        runtimeCompletion = completion
      }
    }
    try #require(await eventually { runtimeCompletion != nil })

    var returned = false
    let observer = Task {
      _ = await evaluation.value
      returned = true
    }
    evaluation.cancel()
    let resumedOnCancellation = await eventually { returned }
    runtimeCompletion?(nil)
    await observer.value
    #expect(resumedOnCancellation)
  }
}
