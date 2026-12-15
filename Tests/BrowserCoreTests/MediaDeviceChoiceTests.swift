// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

private let longID = String(repeating: "d", count: MediaDeviceChoice.maximumDeviceIDBytes + 1)

private func device(_ id: String, _ name: String = "Device") -> MediaCaptureDevice {
  MediaCaptureDevice(id: id, name: name)!
}

@Test func captureKindsMapOnlyCameraAndMicrophonePermissions() throws {
  #expect(MediaCaptureKind(.camera) == .camera)
  #expect(MediaCaptureKind(.microphone) == .microphone)
  #expect(MediaCaptureKind(.location) == nil)
  let request = try #require(
    WebsitePermissionRequest(
      id: "p1", profileID: UUID(), tabID: UUID(),
      pageURL: URL(string: "https://meet.example/call")!,
      requestingOrigin: URL(string: "https://meet.example")!, kinds: [.microphone, .camera]))
  #expect(request.mediaCaptureKinds == [.camera, .microphone])
}

@Test func devicesNeedAUsableIDAndFallBackToTheIDForAName() {
  #expect(MediaCaptureDevice(id: "", name: "Camera") == nil)
  #expect(MediaCaptureDevice(id: longID, name: "Camera") == nil)
  #expect(MediaCaptureDevice(id: "cam-1", name: "")?.name == "cam-1")
  #expect(MediaCaptureDevice(id: "cam-1", name: "Desk Camera")?.name == "Desk Camera")
}

@Test func choiceDropsInvalidIDsAndReadsByKind() {
  var choice = MediaDeviceChoice(cameraID: "cam-1", microphoneID: "")
  #expect(choice[.camera] == "cam-1")
  #expect(choice[.microphone] == nil)
  #expect(!choice.isEmpty)
  choice[.microphone] = "mic-1"
  choice[.camera] = longID
  #expect(choice == MediaDeviceChoice(microphoneID: "mic-1"))
  choice[.microphone] = nil
  #expect(choice.isEmpty)
}

@Test func replacingUpdatesOnlyTheListedKinds() {
  let saved = MediaDeviceChoice(cameraID: "cam-1", microphoneID: "mic-1")
  let picked = MediaDeviceChoice(cameraID: "cam-2")
  let replaced = MediaDeviceChoice(cameraID: "cam-2", microphoneID: "mic-1")
  #expect(saved.replacing([.camera], from: picked) == replaced)
  #expect(saved.replacing([.microphone], from: picked) == MediaDeviceChoice(cameraID: "cam-1"))
  #expect(saved.replacing([], from: picked) == saved)
}

@Test func applyingKeepsRequestedKindsWithAConnectedDevice() {
  let saved = MediaDeviceChoice(cameraID: "cam-2", microphoneID: "mic-2")
  let connected: (MediaCaptureKind) -> [MediaCaptureDevice] = { kind in
    kind == .camera ? [device("cam-1"), device("cam-2")] : [device("mic-1")]
  }
  // The microphone was unplugged, so it falls back to the system default.
  let granted = saved.applying(to: MediaCaptureKind.allCases, connected: connected)
  #expect(granted == MediaDeviceChoice(cameraID: "cam-2"))
  #expect(saved.applying(to: [.microphone], connected: connected).isEmpty)
  #expect(saved.applying(to: [], connected: connected).isEmpty)
}

@Test func savedChoicesRoundTripAndDecodeInvalidIDsAsTheDefault() throws {
  let choice = MediaDeviceChoice(cameraID: "cam-1", microphoneID: "mic-1")
  let data = try JSONEncoder().encode(choice)
  #expect(try JSONDecoder().decode(MediaDeviceChoice.self, from: data) == choice)
  let stored = Data(#"{"cameraID":"","microphoneID":"mic-1"}"#.utf8)
  #expect(
    try JSONDecoder().decode(MediaDeviceChoice.self, from: stored)
      == MediaDeviceChoice(microphoneID: "mic-1"))
  #expect(try JSONDecoder().decode(MediaDeviceChoice.self, from: Data("{}".utf8)).isEmpty)
}
