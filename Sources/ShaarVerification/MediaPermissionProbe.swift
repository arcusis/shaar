// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import ChromiumBridgeVerification
import CoreFoundation
import Foundation
import SwiftUI

@testable import ArcusisBrowser

/// Uses only Chromium fake devices and its simulated system-media permission backend.
@MainActor
final class MediaPermissionProbe {
  let runtime: ARCChromiumRuntime
  let engine: BrowserEngine
  let store: BrowserStore
  let root: URL
  let phase: String
  private(set) var checks: [String] = []
  private var previewWindow: NSWindow?

  init(
    runtime: ARCChromiumRuntime, engine: BrowserEngine, store: BrowserStore, root: URL,
    phase: String
  ) {
    self.runtime = runtime
    self.engine = engine
    self.store = store
    self.root = root
    self.phase = phase
  }

  func run() async throws -> [String] {
    do {
      let result = try await exercise()
      try writeReport(error: nil)
      return result
    } catch {
      try? writeReport(error: error)
      throw error
    }
  }

  private func exercise() async throws -> [String] {
    let a = store.session.spaces[0]
    let b = store.session.spaces[1]
    let tabA = a.selectedTabID!
    let tabB = b.selectedTabID!
    store.perform(.space(a.id))
    try await start(tabA)
    var kinds: Set<WebsitePermissionKind> = []
    var capturedConsent = false
    var result: [String: Any] = [:]
    for _ in 0..<100 {
      if let request = store.websitePermissionRequests.first {
        try expect(
          request.profileID == a.profileID && request.tabID == tabA,
          "media request is bound to profile A and its selected tab")
        kinds.formUnion(request.kinds)
        if !capturedConsent {
          try await capture(
            WebsitePermissionConsent(store: store, request: request),
            size: NSSize(width: 496, height: 360), name: "\(phase)-media-consent.png")
          capturedConsent = true
        }
        store.resolveWebsitePermission(request.id, accepted: true)
        store.sheetDidDismiss()
      }
      result = await state(tabA) ?? [:]
      if Self.isAllowedResponse(result) { break }
      if result["error"] != nil { throw MediaProbeFailure("Fake media was denied: \(result)") }
      try await Task.sleep(for: .milliseconds(100))
    }
    if phase == "restart" {
      try expect(
        kinds.isEmpty,
        "saved camera and microphone grant is reused after restart without re-prompting")
    } else {
      try expect(
        kinds == Set([.camera, .microphone]),
        "camera and microphone both pass through native consent")
    }
    try expect(
      Self.hasExpectedTrackCounts(result),
      "allowing this visit creates fake audio and video tracks")
    try await waitForCapture(tabA, active: true)
    try expect(
      engine.mediaAccess[tabA]?.camera == true && engine.mediaAccess[tabA]?.microphone == true,
      "native capture state reports active camera and microphone")

    try checkPrivateWindowStillAsks(sourceProfileID: a.profileID, url: a.selectedTab!.url)

    store.perform(.space(b.id))
    guard let originB = SiteOrigin.string(for: b.selectedTab!.url) else {
      throw MediaProbeFailure("Profile B fixture URL has no origin.")
    }
    let targetB = SiteControlTarget(tabID: tabB, profileID: b.profileID, url: b.selectedTab!.url)
    if phase == "restart" {
      try await start(tabB)
      let blockedAfterRestart = try await waitForResultWithoutPrompt(tabB)
      try expect(
        blockedAfterRestart["error"] as? String == "NotAllowedError",
        "blocked site in profile B stays blocked after restart without prompting")
      try expect(
        engine.mediaAccess[tabB]?.isCapturing != true,
        "blocked site after restart does not begin capture")

      try await runtime.resetSitePermissions(forOrigin: originB, profileID: b.profileID.uuidString)
      engine.events.notifySiteSettingsChanged(
        profileID: b.profileID.uuidString, origin: originB, kind: nil)
      try await reload(tabB)
      try await start(tabB)
      let afterReset = try await waitForRequest(tabB)
      try expect(
        afterReset.profileID == b.profileID
          && Set(afterReset.kinds) == Set([.camera, .microphone]),
        "resetting a blocked site makes profile B ask again")
      store.resolveWebsitePermission(afterReset.id, accepted: false)
      store.sheetDidDismiss()
      let postResetDenial = try await waitForResult(tabB)
      try expect(
        postResetDenial["error"] as? String == "NotAllowedError",
        "dismissing after reset leaves fake devices unavailable")
    } else {
      try await start(tabB)
      let denied = try await waitForRequest(tabB)
      try expect(
        denied.profileID == b.profileID, "profile B asks independently after profile A was allowed")
      store.resolveWebsitePermission(denied.id, accepted: false)
      store.sheetDidDismiss()
      let denial = try await waitForResult(tabB)
      try expect(
        denial["error"] as? String == "NotAllowedError",
        "denying B leaves its fake devices unavailable")
      try expect(engine.mediaAccess[tabB]?.isCapturing != true, "denying B does not begin capture")

      try await engine.setPermission(.camera, allowed: false, for: targetB)
      try await engine.setPermission(.microphone, allowed: false, for: targetB)
      try await reload(tabB)
      try await start(tabB)
      let blocked = try await waitForResultWithoutPrompt(tabB)
      try expect(
        blocked["error"] as? String == "NotAllowedError",
        "blocking profile B suppresses further prompts and denies media")
      try expect(
        engine.mediaAccess[tabB]?.isCapturing != true, "blocking profile B does not begin capture")
    }
    try expect(
      engine.mediaAccess[tabA]?.isCapturing == true, "switching spaces retains A's active call")

    // Keep the stale-request scenario separate from repeated denials. Chromium
    // intentionally quiets repeatedly dismissed permission prompts.
    if let space = store.session.spaces.first(where: { $0.name == "Media consent probe" }) {
      store.perform(.space(space.id))
    } else {
      guard store.createSpace(name: "Media consent probe", sharingProfile: nil, tint: .forest)
      else {
        throw MediaProbeFailure("Could not create an isolated stale-consent context.")
      }
      store.perform(.open(a.selectedTab!.url))
    }
    let staleSpace = store.session.selectedSpace
    let staleTab = staleSpace.selectedTabID!
    try expect(
      staleSpace.profileID != a.profileID && staleSpace.profileID != b.profileID,
      "stale-consent scenario uses a third independent profile")
    try await waitForFixture(staleTab)
    try await start(staleTab)
    let stale = try await waitForRequest(staleTab)
    store.perform(.space(a.id))
    store.resolveWebsitePermission(stale.id, accepted: true)
    store.sheetDidDismiss()
    let canceled = try await waitForResult(staleTab)
    try expect(
      canceled["error"] as? String == "NotAllowedError",
      "switching profile cancels the pending media grant")
    try expect(
      !store.websitePermissionRequests.contains { $0.id == stale.id },
      "late approval cannot revive stale media consent")

    try await capture(
      BrowserWindow(store: store), size: NSSize(width: 1200, height: 780),
      name: "\(phase)-media-active.png")
    _ = await evaluate(
      tabA, "(()=>{window.arcusisProbeStream?.getTracks().forEach(t=>t.stop());return {};})()")
    try await waitForCapture(tabA, active: false)
    try expect(
      engine.mediaAccess[tabA]?.isCapturing != true,
      "stopping fake tracks clears the capture indicator")
    return checks
  }

  private func start(_ tab: UUID) async throws {
    let started = await evaluate(
      tab,
      """
      (()=>{window.arcusisMediaResult=null;
        navigator.mediaDevices.getUserMedia({audio:true,video:true}).then(stream=>{
          window.arcusisProbeStream=stream;window.arcusisMediaResult={allowed:true,
            audio:stream.getAudioTracks().length,video:stream.getVideoTracks().length};
        }).catch(error=>window.arcusisMediaResult={error:error.name});return {started:true};})()
      """)
    guard started?["started"] as? Bool == true else {
      throw MediaProbeFailure("Could not request fake media.")
    }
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

  private func state(_ tab: UUID) async -> [String: Any]? {
    await evaluate(tab, "window.arcusisMediaResult")
  }

  static func isAllowedResponse(_ result: [String: Any]) -> Bool {
    guard let value = result["allowed"] as? NSNumber,
      CFGetTypeID(value) == CFBooleanGetTypeID()
    else { return false }
    return value.boolValue
  }

  static func hasExpectedTrackCounts(_ result: [String: Any]) -> Bool {
    exactInteger(result["audio"]) == 1 && exactInteger(result["video"]) == 1
  }

  private static func exactInteger(_ value: Any?) -> Int? {
    guard let number = value as? NSNumber,
      CFGetTypeID(number) != CFBooleanGetTypeID()
    else { return nil }
    let encoding = String(cString: number.objCType)
    if encoding == "f" || encoding == "d" {
      return Int(exactly: number.doubleValue)
    }
    return Int(number.stringValue)
  }

  private func waitForRequest(_ tab: UUID) async throws -> WebsitePermissionRequest {
    for _ in 0..<80 {
      if let request = store.websitePermissionRequests.first(where: { $0.tabID == tab }) {
        return request
      }
      if let response = await state(tab), response["error"] != nil || response["allowed"] != nil {
        throw MediaProbeFailure("Media resolved without native consent: \(response)")
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw MediaProbeFailure("Native media request did not arrive.")
  }

  /// Loads the page again, as a person does after a change of the site's settings. After a no, an
  /// engine may refuse further requests until the person clicks in the page or loads it again.
  private func reload(_ tab: UUID) async throws {
    _ = await evaluate(tab, "(()=>{window.arcusisBeforeReload=true;return {};})()")
    runtime.reloadTabID(tab.uuidString)
    try await waitForFixture(tab)
  }

  private func waitForFixture(_ tab: UUID) async throws {
    let loaded = "document.documentElement.dataset.arcusisFixture==='v1'"
    for _ in 0..<80 {
      if await evaluate(tab, "({ready:\(loaded)&&!window.arcusisBeforeReload})")?["ready"] as? Bool
        == true
      {
        return
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw MediaProbeFailure("The isolated media fixture did not load.")
  }

  func checkPrivateWindowStillAsks(sourceProfileID: UUID, url: URL) throws {
    guard let origin = SiteOrigin.string(for: url) else {
      throw MediaProbeFailure("Profile A fixture URL has no origin.")
    }
    let session = try BrowserSession.privateWindow(
      sourceProfileID: sourceProfileID, firstTabID: UUID())
    let privateStore = BrowserStore(privateSession: session)
    privateStore.perform(.open(url))
    guard let privateTab = privateStore.session.selectedPage?.tab else {
      throw MediaProbeFailure("Could not open fixture tab in private probe window.")
    }
    let privateWindowID = "media-probe-private-\(UUID().uuidString)"
    let privateEngine = try BrowserEngine(
      events: engine.events, windowID: privateWindowID, store: privateStore,
      presentsNativePanels: false)
    defer {
      privateEngine.suspensionTask?.cancel()
      privateEngine.memoryPressureSource?.cancel()
      privateEngine.memoryPressureSource = nil
      engine.events.router.forgetTab(privateTab.id.uuidString, windowID: privateWindowID)
      engine.events.router.windowClosed(privateWindowID, quitting: false)
    }
    guard engine.events.router.bindTab(privateTab.id.uuidString, windowID: privateWindowID) else {
      throw MediaProbeFailure("Could not bind private probe tab to router.")
    }
    let requestID = "private-media-probe-\(UUID().uuidString)"
    runtime.onWebsiteMediaRequest?([
      "schemaVersion": 1,
      "kind": "websiteMediaRequested",
      "id": requestID,
      "windowID": privateWindowID,
      "profileID": sourceProfileID.uuidString,
      "tabID": privateTab.id.uuidString,
      "pageURL": privateTab.url.absoluteString,
      "origin": origin,
      "permissions": ["camera", "microphone"],
    ])
    let privateRequest = privateStore.websitePermissionRequests.first {
      $0.id == requestID && $0.tabID == privateTab.id && $0.profileID == sourceProfileID
    }
    let privateMatches =
      privateRequest.map { Set($0.kinds) == Set([.camera, .microphone]) } ?? false
    try expect(
      privateMatches && privateStore.sheet?.id == "permission-\(requestID)",
      "private window still asks even when its normal source profile is allowed")
    privateStore.resolveWebsitePermission(requestID, accepted: false)
    privateStore.sheetDidDismiss()
    try expect(
      privateStore.websitePermissionRequests.isEmpty,
      "dismissing the private media request clears the private prompt queue")
  }

  func waitForResultWithoutPrompt(_ tab: UUID) async throws -> [String: Any] {
    for _ in 0..<80 {
      if store.websitePermissionRequests.contains(where: { $0.tabID == tab }) {
        throw MediaProbeFailure("Blocked site unexpectedly prompted for native consent.")
      }
      if let response = await state(tab) { return response }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw MediaProbeFailure("Blocked fake media request did not resolve.")
  }

  private func waitForResult(_ tab: UUID) async throws -> [String: Any] {
    for _ in 0..<80 {
      if let response = await state(tab) { return response }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw MediaProbeFailure("Fake media request did not resolve.")
  }

  private func waitForCapture(_ tab: UUID, active: Bool) async throws {
    for _ in 0..<80 {
      if (engine.mediaAccess[tab]?.isCapturing == true) == active { return }
      try await Task.sleep(for: .milliseconds(100))
    }
    let page = await evaluate(
      tab,
      "({tracks:(window.arcusisProbeStream?.getTracks()||[]).map(t=>t.kind+':'+t.readyState)})")
    throw MediaProbeFailure(
      Self.captureTimeoutMessage(
        expected: active, reported: engine.mediaAccess[tab]?.isCapturing,
        tracks: page?["tracks"] as? [String]))
  }

  /// Says whether the engine never reported capture for the tab or reported the wrong state, and
  /// what the page's fake tracks were doing. Engine shaar.32 never sent capture changes (#1769).
  static func captureTimeoutMessage(expected: Bool, reported: Bool?, tracks: [String]?) -> String {
    let engineState =
      reported.map { "the engine last reported capturing \($0)" }
      ?? "the engine sent no capture state for this tab"
    let pageState = describe(tracks: tracks)
    return
      "Capture indicator did not reach expected state \(expected): \(engineState); \(pageState)."
  }

  private static func describe(tracks: [String]?) -> String {
    guard let tracks else { return "page tracks could not be read" }
    if tracks.isEmpty { return "the page has no tracks" }
    return "page tracks: \(tracks.joined(separator: ", "))"
  }

  private func capture<V: View>(_ view: V, size: NSSize, name: String) async throws {
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    previewWindow = window
    try await Task.sleep(for: .milliseconds(100))
    host.layoutSubtreeIfNeeded()
    guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
      throw MediaProbeFailure("Could not render native media UI.")
    }
    host.cacheDisplay(in: host.bounds, to: bitmap)
    guard let png = bitmap.representation(using: .png, properties: [.compressionFactor: 1]) else {
      throw MediaProbeFailure("Could not encode native media UI.")
    }
    try png.write(to: root.appending(path: name), options: .atomic)
  }

  private func expect(_ condition: Bool, _ message: String) throws {
    guard condition else { throw MediaProbeFailure(message) }
    checks.append(message)
  }

  private func writeReport(error: Error?) throws {
    let report: [String: Any] = [
      "passed": error == nil, "phase": phase, "checks": checks,
      "error": error?.localizedDescription as Any? ?? NSNull(),
      "scope":
        "Chromium fake camera/microphone and simulated system permission only. No physical hardware or real macOS permission changes.",
    ]
    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
      .write(to: root.appending(path: "\(phase)-media.json"), options: .atomic)
  }
}

private struct MediaProbeFailure: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}
