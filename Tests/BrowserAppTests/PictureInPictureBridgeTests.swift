// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ChromiumBridge
import ShaarEngineC
import XCTest

private final class VideoCaptureRuntime: MediaCaptureRuntime {
  var video: [String: Any]?
  var tracks: [String] = []
  var videoWindow: NSWindow?

  override func mediaSessionState(forTabID tabID: String) -> [String: Any]? {
    var state: [String: Any] = ["actions": tracks]
    state["pictureInPicture"] = video
    return state
  }

  override func pictureInPictureVideoWindow(forTabID tabID: String) -> NSWindow? {
    videoWindow
  }
}

@MainActor
final class PictureInPictureBridgeTests: XCTestCase {
  private func videoRuntime() -> VideoCaptureRuntime {
    let runtime = VideoCaptureRuntime()
    runtime.videoWindow = NSWindow(
      contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
    return runtime
  }

  private func assertControl(
    _ runtime: VideoCaptureRuntime, command: shaar_media_command, value: Double? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    XCTAssertEqual(runtime.submissions.count, 1, file: file, line: line)
    let request = try XCTUnwrap(runtime.submissions.first, file: file, line: line)
    XCTAssertEqual(request.operation, SHAAR_OP_MEDIA_CONTROL.rawValue, file: file, line: line)
    XCTAssertEqual(request.profileID, "profile-1", file: file, line: line)
    XCTAssertEqual(request.tabID, "tab-1", file: file, line: line)
    XCTAssertEqual(request.payload["schemaVersion"] as? Int, 1, file: file, line: line)
    XCTAssertEqual(request.payload["command"] as? UInt32, command.rawValue, file: file, line: line)
    XCTAssertEqual(request.payload["value"] as? Double, value, file: file, line: line)
  }

  func testSeekSendsAbsoluteSecondsIncludingBothEnds() throws {
    for seconds in [0, 12.25, 60] {
      let runtime = videoRuntime()
      runtime.video = ["position": ["duration": 60]]
      XCTAssertTrue(runtime.sendPictureInPictureCommand(.seek, seconds: seconds, tabID: "tab-1"))
      try assertControl(runtime, command: SHAAR_MEDIA_PIP_SEEK_TO, value: seconds)
    }
  }

  func testSeekRejectsInvalidTimesAndMissingOrLiveClocks() {
    let runtime = videoRuntime()
    runtime.video = ["position": ["duration": 60]]
    for seconds in [-1, 60.01, Double.nan, Double.infinity] {
      XCTAssertFalse(runtime.sendPictureInPictureCommand(.seek, seconds: seconds, tabID: "tab-1"))
    }
    let states: [[String: Any]?] = [
      nil, [:], ["position": ["duration": NSNull()]],
      ["live": true, "position": ["duration": 60]],
    ]
    for state in states {
      runtime.video = state
      XCTAssertFalse(runtime.sendPictureInPictureCommand(.seek, seconds: 1, tabID: "tab-1"))
    }
    XCTAssertTrue(runtime.submissions.isEmpty)
  }

  func testCallCommandsRequireMatchingVideoAction() throws {
    let calls: [(ARCPictureInPictureCommand, String, shaar_media_command)] = [
      (.microphone, "togglemicrophone", SHAAR_MEDIA_TOGGLE_MICROPHONE),
      (.camera, "togglecamera", SHAAR_MEDIA_TOGGLE_CAMERA),
      (.hangUp, "hangup", SHAAR_MEDIA_HANG_UP),
    ]
    for (command, action, native) in calls {
      let runtime = videoRuntime()
      runtime.tracks = [action]
      runtime.video = ["actions": calls.map { $0.1 }.filter { $0 != action }]
      XCTAssertFalse(runtime.sendPictureInPictureCommand(command, seconds: 0, tabID: "tab-1"))
      XCTAssertTrue(runtime.submissions.isEmpty)
      runtime.video = ["actions": [action]]
      XCTAssertTrue(runtime.sendPictureInPictureCommand(command, seconds: 0, tabID: "tab-1"))
      try assertControl(runtime, command: native)
    }
  }

  func testTrackCommandsRequireMatchingSessionAction() throws {
    let tracks: [(ARCMediaSessionAction, String, shaar_media_command)] = [
      (.previousTrack, "previoustrack", SHAAR_MEDIA_PREVIOUS_TRACK),
      (.nextTrack, "nexttrack", SHAAR_MEDIA_NEXT_TRACK),
    ]
    for (command, action, native) in tracks {
      let runtime = videoRuntime()
      runtime.video = ["actions": [action]]
      runtime.tracks = tracks.map { $0.1 }.filter { $0 != action }
      XCTAssertFalse(runtime.sendMediaSessionAction(command, seconds: 0, tabID: "tab-1"))
      XCTAssertTrue(runtime.submissions.isEmpty)
      runtime.tracks = [action]
      XCTAssertTrue(runtime.sendMediaSessionAction(command, seconds: 0, tabID: "tab-1"))
      try assertControl(runtime, command: native)
    }
  }

  func testCallCannotTargetClosedWindowOrUnknownTab() {
    let runtime = videoRuntime()
    runtime.video = ["actions": ["hangup"]]
    XCTAssertFalse(runtime.sendPictureInPictureCommand(.hangUp, seconds: 0, tabID: "unknown"))
    runtime.videoWindow = nil
    XCTAssertFalse(runtime.sendPictureInPictureCommand(.hangUp, seconds: 0, tabID: "tab-1"))
    XCTAssertTrue(runtime.submissions.isEmpty)
  }
}
