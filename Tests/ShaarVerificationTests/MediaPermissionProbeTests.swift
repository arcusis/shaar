// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Testing

@testable import ShaarVerification

@MainActor
@Suite("Media permission result parsing")
struct MediaPermissionProbeTests {
  @Test func allowedResultRequiresBooleanTrue() {
    #expect(MediaPermissionProbe.isAllowedResponse(["allowed": true]))
    #expect(!MediaPermissionProbe.isAllowedResponse(["allowed": false]))
    #expect(!MediaPermissionProbe.isAllowedResponse(["allowed": 1]))
    #expect(!MediaPermissionProbe.isAllowedResponse(["allowed": "true"]))
    #expect(!MediaPermissionProbe.isAllowedResponse([:]))
  }

  @Test func mediaTracksRequireExactIntegerCounts() {
    #expect(MediaPermissionProbe.hasExpectedTrackCounts(["audio": 1, "video": 1]))
    for result: [String: Any] in [
      ["audio": true, "video": 1],
      ["audio": 1, "video": false],
      ["audio": 1.5, "video": 1],
      ["audio": "1", "video": 1],
      ["audio": 1],
    ] {
      #expect(!MediaPermissionProbe.hasExpectedTrackCounts(result))
    }
  }

  @Test func captureTimeoutSaysWhenTheEngineNeverReported() {
    #expect(
      MediaPermissionProbe.captureTimeoutMessage(
        expected: true, reported: nil, tracks: ["audio:live", "video:live"])
        == "Capture indicator did not reach expected state true: the engine sent no capture state "
        + "for this tab; page tracks: audio:live, video:live.")
    #expect(
      MediaPermissionProbe.captureTimeoutMessage(expected: false, reported: true, tracks: [])
        == "Capture indicator did not reach expected state false: the engine last reported "
        + "capturing true; the page has no tracks.")
    #expect(
      MediaPermissionProbe.captureTimeoutMessage(expected: true, reported: false, tracks: nil)
        .hasSuffix("the engine last reported capturing false; page tracks could not be read."))
  }
}
