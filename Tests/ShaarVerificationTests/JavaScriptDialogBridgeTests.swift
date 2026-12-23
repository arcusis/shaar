// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridgeVerification
import Foundation
import Testing

@Test func aDialogOfAKnownTabReachesTheApp() {
  let result = ARCProbeJavaScriptDialogDispatch("OWNED-TAB", "OWNED-WINDOW")
  #expect(result["requestCount"] as? Int == 1)
  #expect((result["answers"] as? [Any])?.isEmpty == true)
}

@Test(arguments: [("NEW-TAB", "OWNED-WINDOW"), ("OWNED-TAB", "OTHER-WINDOW")])
func aDialogOfATabThatShaarDoesNotKnowGetsANo(tab: String, window: String) throws {
  let result = ARCProbeJavaScriptDialogDispatch(tab, window)
  #expect(result["requestCount"] as? Int == 0)
  let answers = try #require(result["answers"] as? [[String: Any]])
  #expect(answers.count == 1)
  #expect(answers.first?["id"] as? String == "question")
  #expect(answers.first?["accepted"] as? Bool == false)
}
