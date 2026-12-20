// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser
@testable import ShaarVerification

private final class MediaProbeTestRuntime: ARCChromiumRuntime {
  var resolvedDecisions: [(id: String, accepted: Bool)] = []

  override func resolveWebsiteMediaRequestID(
    _ requestID: String, accepted: Bool, audioDeviceID: String?, videoDeviceID: String?
  ) {
    resolvedDecisions.append((requestID, accepted))
  }
}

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

  @Test func privateWindowCheckPromptsEvenWhenSourceProfileIsAllowed() throws {
    let url = URL(string: "https://media.example/fixture")!
    var session = BrowserSession.fresh()
    _ = session.open(url)
    let profileID = session.selectedSpace.profileID
    let store = BrowserStore(session: session)
    let runtime = MediaProbeTestRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(
      events: events, windowID: "media-probe-normal-\(UUID().uuidString)", store: store,
      presentsNativePanels: false)
    defer {
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
      engine.memoryPressureSource = nil
    }
    let probe = MediaPermissionProbe(
      runtime: runtime, engine: engine, store: store,
      root: FileManager.default.temporaryDirectory, phase: "initial")

    try probe.checkPrivateWindowStillAsks(sourceProfileID: profileID, url: url)
    #expect(
      probe.checks.contains(
        "private window still asks even when its normal source profile is allowed"))
    #expect(
      probe.checks.contains(
        "dismissing the private media request clears the private prompt queue"))
    #expect(runtime.resolvedDecisions.count == 1)
    #expect(runtime.resolvedDecisions[0].accepted == false)
  }

  @Test func privateWindowCheckRejectsOriginlessURL() throws {
    var session = BrowserSession.fresh()
    _ = session.open(URL(string: "https://media.example/fixture")!)
    let store = BrowserStore(session: session)
    let runtime = MediaProbeTestRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(
      events: events, windowID: "media-probe-originless-\(UUID().uuidString)", store: store,
      presentsNativePanels: false)
    defer {
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
      engine.memoryPressureSource = nil
    }
    let probe = MediaPermissionProbe(
      runtime: runtime, engine: engine, store: store,
      root: FileManager.default.temporaryDirectory, phase: "initial")

    do {
      try probe.checkPrivateWindowStillAsks(
        sourceProfileID: session.selectedSpace.profileID, url: URL(string: "about:blank")!)
      Issue.record("Expected checkPrivateWindowStillAsks to reject about:blank")
    } catch {
      #expect(!error.localizedDescription.isEmpty)
    }
  }

  @Test func waitForResultWithoutPromptThrowsWhenPromptArrives() async throws {
    let url = URL(string: "https://media.example/blocked")!
    var session = BrowserSession.fresh()
    let opened = session.open(url)
    let tabID = try #require(opened)
    let profileID = session.selectedSpace.profileID
    let store = BrowserStore(session: session)
    let runtime = MediaProbeTestRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(
      events: events, windowID: "media-probe-blocked-\(UUID().uuidString)", store: store,
      presentsNativePanels: false)
    defer {
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
      engine.memoryPressureSource = nil
    }
    let request = try #require(
      WebsitePermissionRequest(
        id: "blocked-req-1", profileID: profileID, tabID: tabID,
        pageURL: url, requestingOrigin: URL(string: "https://media.example")!,
        kinds: [.camera, .microphone]))
    #expect(store.requestWebsitePermission(request))
    let probe = MediaPermissionProbe(
      runtime: runtime, engine: engine, store: store,
      root: FileManager.default.temporaryDirectory, phase: "restart")

    do {
      _ = try await probe.waitForResultWithoutPrompt(tabID)
      Issue.record("Expected waitForResultWithoutPrompt to throw when a prompt arrives")
    } catch {
      #expect(
        error.localizedDescription == "Blocked site unexpectedly prompted for native consent.")
    }
  }
}
