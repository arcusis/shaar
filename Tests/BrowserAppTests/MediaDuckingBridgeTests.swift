// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import ShaarEngineC
import XCTest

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
    let runtime = MediaCaptureRuntime()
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
    let runtime = MediaCaptureRuntime()
    for invalid in [-0.01, -1.0, 1.01, Double.nan, Double.infinity, -Double.infinity] {
      XCTAssertFalse(runtime.setMediaDuckingMultiplier(invalid, tabID: "tab-1"))
    }
    XCTAssertTrue(runtime.submissions.isEmpty)
  }

  func testUnknownTabIDReturnsFalseWithoutSubmitting() {
    let runtime = MediaCaptureRuntime()
    XCTAssertFalse(runtime.setMediaDuckingMultiplier(0.1, tabID: "unknown-tab"))
    XCTAssertTrue(runtime.submissions.isEmpty)
  }
}
