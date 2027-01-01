// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import Foundation

class MediaCaptureRuntime: ARCShaarRuntime {
  struct Submission {
    let operation: UInt32
    let profileID: String
    let tabID: String
    let payload: [AnyHashable: Any]
    let hasCompletion: Bool
  }

  var knownTabs: Set<String> = ["tab-1"]
  var submissions: [Submission] = []

  @objc(shaarProfileIDForTabID:)
  func profile(_ tabID: String) -> String? {
    knownTabs.contains(tabID) ? "profile-1" : nil
  }

  @objc(shaarSubmit:profileID:tabID:payload:completion:)
  func submit(
    _ operation: UInt32, profileID: String, tabID: String, payload: [AnyHashable: Any],
    completion: (([String: Any]?, NSError?) -> Void)?
  ) -> Bool {
    submissions.append(
      Submission(
        operation: operation,
        profileID: profileID,
        tabID: tabID,
        payload: payload,
        hasCompletion: completion != nil
      )
    )
    return true
  }
}
