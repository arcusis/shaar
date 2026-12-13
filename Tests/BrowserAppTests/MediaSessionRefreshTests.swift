// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import ShaarEngineC
import XCTest

private final class DelayedMediaRuntime: ARCShaarRuntime {
  var snapshots: [([String: Any]?, NSError?) -> Void] = []

  @objc(shaarProfileIDForTabID:)
  func profile(_ tabID: String) -> String { "profile" }

  @objc(shaarSubmit:profileID:tabID:payload:completion:)
  func submit(
    _ operation: UInt32, profileID: String, tabID: String, payload: [AnyHashable: Any],
    completion: @escaping ([String: Any]?, NSError?) -> Void
  ) -> Bool {
    if operation == SHAAR_OP_MEDIA_GET_STATE.rawValue {
      snapshots.append(completion)
    } else {
      XCTAssertEqual(operation, SHAAR_OP_MEDIA_CONTROL.rawValue)
      completion(["schemaVersion": 1], nil)
    }
    return true
  }

  func report(_ state: [String: Any]) {
    perform(
      NSSelectorFromString("receiveShaarMediaEventForTabID:payload:"), with: "tab",
      with: ["schemaVersion": 1, "kind": "state_changed", "state": state])
  }
}

@MainActor
final class MediaSessionRefreshTests: XCTestCase {
  private func playing(_ volume: Double) -> [String: Any] {
    [
      "schemaVersion": 1, "playbackState": "playing", "pageVolume": volume,
      "silent": volume == 0, "pipVideoState": "inPictureInPicture",
    ]
  }

  func testVolumeEventWinsOverEarlierControlSnapshot() throws {
    let runtime = DelayedMediaRuntime()
    var volumes: [Double] = []
    runtime.onMediaSessionChanged = { _, state in
      if let volume = state?["volume"] as? Double { volumes.append(volume) }
    }
    runtime.report(playing(0))
    XCTAssertTrue(runtime.setMediaVolume(0.7, tabID: "tab"))
    let reply = try XCTUnwrap(runtime.snapshots.first)
    runtime.report(playing(0.7))
    reply(playing(0), nil)
    XCTAssertEqual(volumes, [0, 0.7])
    XCTAssertEqual(runtime.mediaSessionState(forTabID: "tab")?["volume"] as? Double, 0.7)
    XCTAssertEqual(runtime.snapshots.count, 1)
  }

  func testNavigationAndForgetPreventStalePictureInPictureReopening() throws {
    let runtime = DelayedMediaRuntime()
    var pip: [Bool] = []
    runtime.onPictureInPictureChanged = { _, active in pip.append(active) }
    runtime.report(playing(1))
    _ = runtime.mediaSessionState(forTabID: "tab")
    let reply = try XCTUnwrap(runtime.snapshots.first)
    runtime.report(["schemaVersion": 1, "playbackState": "none"])
    reply(playing(1), nil)
    XCTAssertEqual(runtime.mediaSessionState(forTabID: "tab")?["playbackState"] as? String, "none")
    XCTAssertTrue(runtime.setMuted(true, tabID: "tab"))
    let afterMute = try XCTUnwrap(runtime.snapshots.last)
    runtime.perform(NSSelectorFromString("forgetShaarMediaForTabID:"), with: "tab")
    afterMute(playing(1), nil)
    XCTAssertNil(runtime.mediaSessionState(forTabID: "tab"))
    XCTAssertEqual(pip, [true, false])
  }

  func testOnlyLatestOverlappingSnapshotCanPublish() throws {
    let runtime = DelayedMediaRuntime()
    _ = runtime.mediaSessionState(forTabID: "tab")
    XCTAssertTrue(runtime.setMediaVolume(0.5, tabID: "tab"))
    XCTAssertEqual(runtime.snapshots.count, 2)
    let earlier = try XCTUnwrap(runtime.snapshots.first)
    let latest = try XCTUnwrap(runtime.snapshots.last)
    latest(playing(0.5), nil)
    earlier(playing(0), nil)
    XCTAssertEqual(runtime.mediaSessionState(forTabID: "tab")?["volume"] as? Double, 0.5)
  }
}
