// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import ShaarEngineC
import XCTest

private final class DuckingCaptureRuntime: ARCShaarRuntime {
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

@MainActor
final class MediaDuckingBridgeTests: XCTestCase {
  func testBaseRuntimeStubReturnsFalse() {
    let base = ARCChromiumRuntime()
    XCTAssertFalse(base.setMediaDuckingMultiplier(0.1, tabID: "tab-1"))
  }

  func testPrivateControlNeverUsesARegularHandle() {
    let runtime = DuckingCaptureRuntime()
    for gain in [0.1, 1.0, Double.nan] {
      XCTAssertFalse(
        runtime.setPrivateMediaDuckingMultiplier(
          gain, tabID: "tab-1", windowID: "window", contextID: "context"))
    }
    XCTAssertTrue(runtime.submissions.isEmpty)
  }

  func testValidMultipliersSubmitMediaDuckingControl() throws {
    let runtime = DuckingCaptureRuntime()
    for multiplier in [0.0, 0.1, 0.5, 1.0] {
      XCTAssertTrue(runtime.setMediaDuckingMultiplier(multiplier, tabID: "tab-1"))
    }
    XCTAssertEqual(runtime.submissions.count, 4)
    for (submission, expected) in zip(runtime.submissions, [0.0, 0.1, 0.5, 1.0]) {
      XCTAssertEqual(submission.operation, SHAAR_OP_MEDIA_CONTROL.rawValue)
      XCTAssertEqual(submission.profileID, "profile-1")
      XCTAssertEqual(submission.tabID, "tab-1")
      XCTAssertFalse(submission.hasCompletion)
      XCTAssertEqual(submission.payload["schemaVersion"] as? Int, 1)
      XCTAssertEqual(submission.payload["command"] as? UInt32, SHAAR_MEDIA_SET_DUCKING.rawValue)
      XCTAssertEqual(submission.payload["value"] as? Double, expected)
    }
  }

  func testInvalidMultipliersAreRejectedWithoutSubmitting() {
    let runtime = DuckingCaptureRuntime()
    for invalid in [-0.01, -1.0, 1.01, Double.nan, Double.infinity, -Double.infinity] {
      XCTAssertFalse(runtime.setMediaDuckingMultiplier(invalid, tabID: "tab-1"))
    }
    XCTAssertTrue(runtime.submissions.isEmpty)
  }

  func testUnknownTabIDReturnsFalseWithoutSubmitting() {
    let runtime = DuckingCaptureRuntime()
    XCTAssertFalse(runtime.setMediaDuckingMultiplier(0.1, tabID: "unknown-tab"))
    XCTAssertTrue(runtime.submissions.isEmpty)
  }
}
