// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridgeVerification
import Foundation
import Testing

@Suite @MainActor
struct PrivateTabActivationDispatchTests {
  @Test func ownedPrivateActivationRequestDeliversPrivateCallbackOnly() throws {
    let payload: [String: Any] = ["schemaVersion": 1, "reason": "pictureInPicture"]
    let result = ARCProbePrivateTabActivationRequestDispatch(
      payload, "PRIVATE-CONTEXT", "private-profile", "PRIVATE-WINDOW", "PRIVATE-TAB", false, false)
    let received = try #require(result["received"] as? [String: String])
    #expect(
      received == [
        "contextID": "PRIVATE-CONTEXT",
        "windowID": "PRIVATE-WINDOW",
        "tabID": "PRIVATE-TAB",
        "reason": "pictureInPicture",
      ])
    #expect(result["regularCount"] as? Int == 0)
  }

  @Test func crossSessionCrossWindowAndRegularTabsAreRejected() throws {
    let payload: [String: Any] = ["schemaVersion": 1, "reason": "pictureInPicture"]
    let cases: [(String, String, String, String, Bool, Bool)] = [
      ("OTHER-CONTEXT", "PRIVATE-PROFILE", "PRIVATE-WINDOW", "PRIVATE-TAB", false, false),
      ("PRIVATE-CONTEXT", "OTHER-PROFILE", "PRIVATE-WINDOW", "PRIVATE-TAB", false, false),
      ("PRIVATE-CONTEXT", "PRIVATE-PROFILE", "SECOND-PRIVATE-WINDOW", "PRIVATE-TAB", false, false),
      ("PRIVATE-CONTEXT", "PRIVATE-PROFILE", "OTHER-WINDOW", "PRIVATE-TAB", false, false),
      ("PRIVATE-CONTEXT", "PRIVATE-PROFILE", "PRIVATE-WINDOW", "REGULAR-TAB", false, false),
      ("PRIVATE-CONTEXT", "PRIVATE-PROFILE", "REGULAR-WINDOW", "REGULAR-TAB", false, false),
      ("PRIVATE-CONTEXT", "PRIVATE-PROFILE", "PRIVATE-WINDOW", "PRIVATE-TAB", true, false),
      ("PRIVATE-CONTEXT", "PRIVATE-PROFILE", "PRIVATE-WINDOW", "PRIVATE-TAB", false, true),
    ]
    for (sessionID, profileID, windowID, tabID, closingTab, closingWindow) in cases {
      let result = ARCProbePrivateTabActivationRequestDispatch(
        payload, sessionID, profileID, windowID, tabID, closingTab, closingWindow)
      let received = try #require(result["received"] as? [String: Any])
      #expect(received.isEmpty)
      #expect(result["regularCount"] as? Int == 0)
    }
  }

  @Test func malformedPrivateActivationPayloadsAreRejected() throws {
    let payloads: [[String: Any]] = [
      ["schemaVersion": 1],
      ["schemaVersion": 1, "reason": ""],
      ["schemaVersion": 1, "reason": 42],
      ["schemaVersion": 2, "reason": "pictureInPicture"],
      ["schemaVersion": "1", "reason": "pictureInPicture"],
      ["schemaVersion": true, "reason": "pictureInPicture"],
      ["reason": "pictureInPicture"],
    ]
    for payload in payloads {
      let result = ARCProbePrivateTabActivationRequestDispatch(
        payload, "PRIVATE-CONTEXT", "PRIVATE-PROFILE", "PRIVATE-WINDOW", "PRIVATE-TAB", false,
        false)
      let received = try #require(result["received"] as? [String: Any])
      #expect(received.isEmpty)
      #expect(result["regularCount"] as? Int == 0)
    }
  }
}
