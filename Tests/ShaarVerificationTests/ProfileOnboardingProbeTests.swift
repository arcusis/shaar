// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ShaarVerification

@Suite(.serialized) @MainActor
struct ProfileOnboardingProbeTests {
  @Test func awaitFirstPaintReassertsVisibilityAfterLateNavigationHidesWindow() async throws {
    var rendererVisible = false
    var visibleCalls = 0
    var injectCalls = 0
    var focusCalls = 0
    var reads = 0
    var inputInjected = true

    try await ProfileOnboardingProbe.awaitFirstPaint(
      attempts: 10,
      setVisible: {
        visibleCalls += 1
        rendererVisible = true
      },
      injectInput: {
        injectCalls += 1
        inputInjected = true
      },
      focusPage: {
        focusCalls += 1
      },
      readState: {
        reads += 1
        // Simulate DidFinishNavigation firing RefreshVisibility() right after the first call,
        // hiding the window and replacing the document before the first paint lands.
        if reads == 1 {
          rendererVisible = false
          inputInjected = false
        }
        return [
          "active": inputInjected ? "shaar-typing-test" : "",
          "painted": rendererVisible && inputInjected,
          "visibility": rendererVisible ? "visible" : "hidden",
          "ready": "complete",
        ]
      },
      sleep: {}
    )

    #expect(visibleCalls >= 2)
    #expect(injectCalls == 1)
    #expect(focusCalls == 1)
    #expect(rendererVisible)
  }

  @Test func awaitFirstPaintTimeoutReportsLastState() async throws {
    do {
      try await ProfileOnboardingProbe.awaitFirstPaint(
        attempts: 2,
        setVisible: {},
        injectInput: {},
        focusPage: {},
        readState: {
          [
            "active": "shaar-typing-test",
            "painted": false,
            "visibility": "hidden",
            "ready": "loading",
          ]
        },
        sleep: {}
      )
      Issue.record("Expected timeout error")
    } catch {
      let message = error.localizedDescription
      #expect(message.contains("sign-in page first paint"))
      #expect(message.contains("\"painted\":false"))
      #expect(message.contains("\"visibility\":\"hidden\""))
      #expect(message.contains("\"ready\":\"loading\""))
    }
  }
}
