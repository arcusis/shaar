// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation

@testable import ArcusisBrowser

/// Camera and microphone choice through the engine, with Chromium's fake capture devices only:
/// two fake cameras (`device-count=2`) and Chromium's two fake microphones. Runs after
/// `MediaPermissionProbe`, which allowed profile A's fixture site for this session, so each
/// request is answered without a prompt and carries the site's saved choice. Needs an engine
/// with ABI minor 21; older engines skip it.
@MainActor
final class MediaDeviceChoiceProbe {
  static let cameras = [
    MediaCaptureDevice(id: "/dev/video0", name: "fake_device_0")!,
    MediaCaptureDevice(id: "/dev/video1", name: "fake_device_1")!,
  ]
  static let microphones = [
    MediaCaptureDevice(id: "fake_audio_input_1", name: "Fake Audio Input 1")!,
    MediaCaptureDevice(id: "fake_audio_input_2", name: "Fake Audio Input 2")!,
  ]

  let runtime: ARCChromiumRuntime
  let store: BrowserStore
  private var checks: [String] = []

  init(runtime: ARCChromiumRuntime, store: BrowserStore) {
    self.runtime = runtime
    self.store = store
  }

  func run() async throws -> [String] {
    guard runtime.websiteMediaDeviceChoiceSupported else { return [] }
    let original = store.mediaDevices
    store.mediaDevices = MediaDeviceCatalog(cameras: Self.cameras, microphones: Self.microphones)
    defer { store.mediaDevices = original }
    let space = store.session.spaces[0]
    store.perform(.space(space.id))
    guard let tab = space.selectedTab, let origin = SiteOrigin.string(for: tab.url) else {
      throw MediaDeviceChoiceFailure("The media fixture tab is unavailable.")
    }
    func choose(_ id: String?, _ kind: MediaCaptureKind) {
      store.setMediaDevice(id, for: kind, origin: origin, profileID: space.profileID)
    }
    defer {
      choose(nil, .camera)
      choose(nil, .microphone)
    }

    choose("/dev/video1", .camera)
    choose("fake_audio_input_2", .microphone)
    let chosen = try await capture(tab.id, constraints: "{audio:true,video:true}")
    try expect(
      chosen["video"] as? String == "fake_device_1"
        && chosen["audio"] as? String == "Fake Audio Input 2",
      "the site's chosen fake camera and microphone are the devices granted")

    let exact = try await capture(
      tab.id,
      constraints: "{video:{deviceId:{exact:ids.fake_device_0}}}")
    try expect(
      exact["video"] as? String == "fake_device_0",
      "a page that asks for an exact camera keeps it over the site's choice")

    choose("unplugged-camera", .camera)
    let fallback = try await capture(tab.id, constraints: "{video:true}")
    try expect(
      fallback["video"] as? String == "fake_device_0",
      "an unplugged camera choice falls back to the default, and the earlier choice did not stay")
    return checks
  }

  /// Requests media with `constraints`, which may use `ids` (video device IDs by label), and
  /// reports the granted track labels. Tracks stop right away.
  private func capture(_ tab: UUID, constraints: String) async throws -> [String: Any] {
    let started = await evaluate(
      tab,
      """
      (()=>{window.arcusisChoiceResult=null;
        navigator.mediaDevices.enumerateDevices().then(all=>{const ids={};
          all.filter(d=>d.kind==='videoinput').forEach(d=>ids[d.label]=d.deviceId);
          return navigator.mediaDevices.getUserMedia(\(constraints));
        }).then(stream=>{const video=stream.getVideoTracks()[0],audio=stream.getAudioTracks()[0];
          window.arcusisChoiceResult={video:video?video.label:null,audio:audio?audio.label:null};
          stream.getTracks().forEach(t=>t.stop());
        }).catch(error=>window.arcusisChoiceResult={error:error.name});return {started:true};})()
      """)
    guard started?["started"] as? Bool == true else {
      throw MediaDeviceChoiceFailure("Could not request fake media.")
    }
    for _ in 0..<80 {
      if let result = await evaluate(tab, "window.arcusisChoiceResult") {
        if result["error"] != nil { throw MediaDeviceChoiceFailure("Fake media failed: \(result)") }
        return result
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw MediaDeviceChoiceFailure("Fake media request did not resolve.")
  }

  private func evaluate(_ tab: UUID, _ expression: String) async -> [String: Any]? {
    let json: String? = await withCheckedContinuation { continuation in
      runtime.evaluate(inTabID: tab.uuidString, script: expression) {
        continuation.resume(returning: $0)
      }
    }
    guard let data = json?.data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  }

  private func expect(_ condition: Bool, _ message: String) throws {
    guard condition else { throw MediaDeviceChoiceFailure(message) }
    checks.append(message)
  }
}

private struct MediaDeviceChoiceFailure: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}
