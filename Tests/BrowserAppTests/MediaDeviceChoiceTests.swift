// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation
import Security
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// Invented devices only; nothing here lists or opens real hardware.
@MainActor
private final class ChangingDeviceSource: MediaDeviceSource {
  var cameras: [MediaCaptureDevice]
  var microphones: [MediaCaptureDevice]
  private var onChange: (@MainActor () -> Void)?

  init(cameras: [MediaCaptureDevice], microphones: [MediaCaptureDevice]) {
    self.cameras = cameras
    self.microphones = microphones
  }

  func devices(_ kind: MediaCaptureKind) -> [MediaCaptureDevice] {
    kind == .camera ? cameras : microphones
  }

  func observeChanges(_ onChange: @escaping @MainActor () -> Void) { self.onChange = onChange }

  func unplug(_ id: String) {
    cameras.removeAll { $0.id == id }
    microphones.removeAll { $0.id == id }
    onChange?()
  }
}

private func device(_ id: String, _ name: String) -> MediaCaptureDevice {
  MediaCaptureDevice(id: id, name: name)!
}

private let cameras = [device("cam-1", "Desk Camera"), device("cam-2", "Studio Camera")]
private let microphones = [
  device("mic-1", "Desk Microphone"), device("mic-2", "Studio Microphone"),
]

@MainActor
private func catalog() -> MediaDeviceCatalog {
  MediaDeviceCatalog(cameras: cameras, microphones: microphones)
}

@MainActor
private func meetStore(_ store: BrowserStore = BrowserStore()) -> BrowserStore {
  store.mediaDevices = catalog()
  store.perform(.open(URL(string: "https://meet.example/call")!))
  return store
}

@MainActor
private func mediaRequest(
  _ store: BrowserStore, id: String = "m1", kinds: [WebsitePermissionKind] = [.camera, .microphone]
) throws -> WebsitePermissionRequest {
  let tab = try #require(store.session.selectedSpace.selectedTab)
  return try #require(
    WebsitePermissionRequest(
      id: id, profileID: store.session.selectedSpace.profileID, tabID: tab.id,
      pageURL: tab.url, requestingOrigin: URL(string: "https://meet.example")!, kinds: kinds))
}

private final class RecordingDeviceRuntime: ARCChromiumRuntime {
  var resolved: [(id: String, accepted: Bool, audio: String?, video: String?)] = []

  override func resolveWebsiteMediaRequestID(
    _ requestID: String, accepted: Bool, audioDeviceID: String?, videoDeviceID: String?
  ) {
    resolved.append((requestID, accepted, audioDeviceID, videoDeviceID))
  }

  override func setSiteSetting(
    _ type: String, value: String, origin: String, profileID: String,
    completion: @escaping @MainActor (Error?) -> Void
  ) {
    completion(nil)
  }
}

@MainActor
private final class DeviceSiteBackend: SiteControlBackend {
  let mediaDevices = catalog()
  var choice = MediaDeviceChoice()

  func security(of target: SiteControlTarget) -> SiteSecurity { .secure }
  func permissionValues(for target: SiteControlTarget) async throws -> [SitePermission:
    SitePermissionValue]
  {
    [.camera: .allow, .microphone: .allow]
  }
  func setPermission(_ permission: SitePermission, allowed: Bool, for target: SiteControlTarget)
    async throws
  {}
  func perform(_ action: SiteAction, for target: SiteControlTarget) async throws {}
  func certificateChain(for target: SiteControlTarget) async throws -> [SecCertificate] { [] }
  func mediaDeviceChoice(for target: SiteControlTarget) -> MediaDeviceChoice { choice }
  func setMediaDevice(_ deviceID: String?, for kind: MediaCaptureKind, target: SiteControlTarget) {
    choice[kind] = deviceID
  }
}

@Suite @MainActor
struct MediaDeviceChoiceTests {
  @Test func catalogListsEachDeviceOnceAndFollowsDisconnects() {
    let source = ChangingDeviceSource(
      cameras: cameras + [cameras[0]], microphones: [microphones[0]])
    let catalog = MediaDeviceCatalog(source: source)
    #expect(catalog.cameras == cameras)
    #expect(catalog.offersChoice(.camera))
    #expect(!catalog.offersChoice(.microphone))
    let choice = MediaDeviceChoice(cameraID: "cam-2", microphoneID: "mic-1")
    #expect(catalog.connected(choice) == choice)
    #expect(catalog.connected(choice, for: [.camera]) == MediaDeviceChoice(cameraID: "cam-2"))

    source.unplug("cam-2")
    #expect(catalog.devices(.camera) == [cameras[0]])
    #expect(!catalog.offersChoice(.camera))
    #expect(catalog.connected(choice) == MediaDeviceChoice(microphoneID: "mic-1"))

    #expect(MediaDeviceCatalog.unavailable.cameras.isEmpty)
    #expect(MediaDeviceCatalog.unavailable.connected(choice).isEmpty)
    #expect(MediaDeviceCatalog.forEngine(ARCChromiumRuntime()) === MediaDeviceCatalog.unavailable)
  }

  @Test func preferencesSaveTheChoicePerProfileAndSite() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "preferences.json")
    let profile = UUID()
    let other = UUID()
    let choice = MediaDeviceChoice(cameraID: "cam-2", microphoneID: "mic-2")
    let preferences = BrowserPreferencesStore(fileURL: file)
    preferences.setMediaDeviceChoice(choice, on: "https://meet.example", for: profile)
    preferences.setMediaDeviceChoice(
      MediaDeviceChoice(cameraID: "cam-1"), on: "https://meet.example", for: other)

    preferences.flush()
    let reloaded = BrowserPreferencesStore(fileURL: file)
    #expect(reloaded.mediaDeviceChoice(on: "https://meet.example", for: profile) == choice)
    #expect(reloaded.mediaDeviceChoice(on: "https://other.example", for: profile).isEmpty)
    reloaded.setMediaDeviceChoice(MediaDeviceChoice(), on: "https://meet.example", for: profile)
    #expect(reloaded.mediaDeviceChoice(on: "https://meet.example", for: profile).isEmpty)
    try reloaded.removeProfile(other)
    #expect(
      BrowserPreferencesStore(fileURL: file)
        .mediaDeviceChoice(on: "https://meet.example", for: other).isEmpty)
  }

  @Test func allowingSavesOnlyThePickedKindsAndGrantsConnectedDevices() throws {
    let store = meetStore()
    let request = try mediaRequest(store)
    let profile = request.profileID
    store.setMediaDevice(
      "mic-1", for: .microphone, origin: "https://meet.example", profileID: profile)
    var decisions: [Bool] = []
    store.onWebsitePermissionDecision = { _, decision in decisions.append(decision.isAllowed) }
    #expect(store.requestWebsitePermission(request))

    store.resolveWebsitePermission(
      request, accepted: true,
      pickedDevices: MediaDeviceChoice(cameraID: "cam-2", microphoneID: "mic-2"),
      pickedKinds: [.camera])

    #expect(decisions == [true])
    let saved = MediaDeviceChoice(cameraID: "cam-2", microphoneID: "mic-1")
    #expect(store.mediaDeviceChoice(forOrigin: "https://meet.example", profileID: profile) == saved)
    #expect(store.savedMediaDeviceChoice(for: request) == saved)
    #expect(store.grantedMediaDevices(for: request) == saved)
    let cameraOnly = try mediaRequest(store, id: "m2", kinds: [.camera])
    #expect(store.grantedMediaDevices(for: cameraOnly) == MediaDeviceChoice(cameraID: "cam-2"))
  }

  @Test func denyingOrAStaleRequestKeepsTheSavedChoice() throws {
    let store = meetStore()
    let request = try mediaRequest(store)
    let picked = MediaDeviceChoice(cameraID: "cam-2")
    #expect(store.requestWebsitePermission(request))
    store.resolveWebsitePermission(
      request, accepted: false, pickedDevices: picked, pickedKinds: [.camera])
    #expect(store.savedMediaDeviceChoice(for: request).isEmpty)

    let stale = try mediaRequest(store, id: "m2")
    #expect(store.requestWebsitePermission(stale))
    store.perform(.open(URL(string: "https://elsewhere.example")!))
    store.resolveWebsitePermission(
      stale, accepted: true, pickedDevices: picked, pickedKinds: [.camera])
    #expect(store.savedMediaDeviceChoice(for: stale).isEmpty)
  }

  @Test func unpluggedChoiceFallsBackToTheSystemDefault() throws {
    let source = ChangingDeviceSource(cameras: cameras, microphones: microphones)
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://meet.example/call")!))
    store.mediaDevices = MediaDeviceCatalog(source: source)
    let request = try mediaRequest(store)
    let choice = MediaDeviceChoice(cameraID: "cam-2", microphoneID: "mic-2")
    store.setMediaDevice(
      "cam-2", for: .camera, origin: "https://meet.example", profileID: request.profileID)
    store.setMediaDevice(
      "mic-2", for: .microphone, origin: "https://meet.example", profileID: request.profileID)
    #expect(store.grantedMediaDevices(for: request) == choice)

    source.unplug("cam-2")
    #expect(store.grantedMediaDevices(for: request) == MediaDeviceChoice(microphoneID: "mic-2"))
    // The saved choice stays, so the camera is used again once it is plugged back in.
    #expect(store.savedMediaDeviceChoice(for: request) == choice)
  }

  @Test func privateWindowsKeepTheChoiceForTheVisitOnly() throws {
    let preferences = BrowserPreferencesStore()
    let store = meetStore(BrowserStore(privateSession: .fresh()))
    store.usePreferences(preferences)
    let request = try mediaRequest(store)
    #expect(store.requestWebsitePermission(request))
    store.resolveWebsitePermission(
      request, accepted: true, pickedDevices: MediaDeviceChoice(cameraID: "cam-2"),
      pickedKinds: [.camera])

    #expect(store.grantedMediaDevices(for: request) == MediaDeviceChoice(cameraID: "cam-2"))
    #expect(
      preferences.mediaDeviceChoice(on: "https://meet.example", for: request.profileID).isEmpty)
    store.setMediaDevice(
      "cam-1", for: .camera, origin: "https://meet.example", profileID: request.profileID)
    #expect(
      preferences.mediaDeviceChoice(on: "https://meet.example", for: request.profileID).isEmpty)
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: ARCChromiumRuntime()), store: store)
    defer { engine.suspensionTask?.cancel() }
    engine.memoryPressureSource?.cancel()
    engine.memoryPressureSource = nil
    #expect(engine.mediaDevices === MediaDeviceCatalog.unavailable)
    store.perform(.open(URL(string: "https://meet.example/other")!))
    let otherTab = try mediaRequest(store, id: "m2")
    #expect(otherTab.tabID != request.tabID)
    #expect(store.grantedMediaDevices(for: otherTab).isEmpty)
  }

  @Test func engineSendsTheChosenDevicesWithEachMediaDecision() throws {
    let store = meetStore()
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let profile = store.session.selectedSpace.profileID
    let runtime = RecordingDeviceRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(events: events, store: store)
    defer { engine.suspensionTask?.cancel() }
    engine.memoryPressureSource?.cancel()
    engine.memoryPressureSource = nil
    engine.reconcile()
    _ = events.router.bindTab(tab.id.uuidString, windowID: engine.windowID)
    func payload(_ id: String, _ kinds: [String]) -> [String: Any] {
      [
        "schemaVersion": 1, "kind": "websiteMediaRequested", "id": id,
        "windowID": engine.windowID, "profileID": profile.uuidString,
        "tabID": tab.id.uuidString, "pageURL": tab.url.absoluteString,
        "origin": "https://meet.example", "permissions": kinds,
      ]
    }

    runtime.onWebsiteMediaRequest?(payload("call-1", ["camera", "microphone"]))
    let request = try #require(store.websitePermissionRequests.first)
    store.resolveWebsitePermission(
      request, accepted: true,
      pickedDevices: MediaDeviceChoice(cameraID: "cam-2", microphoneID: "mic-2"),
      pickedKinds: [.camera, .microphone])
    #expect(runtime.resolved.last?.id == "call-1")
    #expect(runtime.resolved.last?.audio == "mic-2" && runtime.resolved.last?.video == "cam-2")

    // A follow-up request is approved without a prompt and still uses the saved devices.
    runtime.onWebsiteMediaRequest?(payload("call-2", ["camera"]))
    #expect(store.sheet == nil)
    #expect(runtime.resolved.last?.id == "call-2" && runtime.resolved.last?.accepted == true)
    #expect(runtime.resolved.last?.video == "cam-2" && runtime.resolved.last?.audio == nil)

    let other = try #require(
      WebsitePermissionRequest(
        id: "call-3", profileID: profile, tabID: tab.id, pageURL: tab.url,
        requestingOrigin: URL(string: "https://meet.example")!, kinds: [.camera]))
    #expect(store.grantedMediaDevices(for: other) == MediaDeviceChoice(cameraID: "cam-2"))
  }

  @Test func deniedDecisionsCarryNoDevices() throws {
    let store = meetStore()
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let profile = store.session.selectedSpace.profileID
    store.setMediaDevice("cam-2", for: .camera, origin: "https://meet.example", profileID: profile)
    let runtime = RecordingDeviceRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(events: events, store: store)
    defer { engine.suspensionTask?.cancel() }
    engine.memoryPressureSource?.cancel()
    engine.memoryPressureSource = nil
    engine.reconcile()
    _ = events.router.bindTab(tab.id.uuidString, windowID: engine.windowID)
    runtime.onWebsiteMediaRequest?([
      "schemaVersion": 1, "kind": "websiteMediaRequested", "id": "call-1",
      "windowID": engine.windowID, "profileID": profile.uuidString,
      "tabID": tab.id.uuidString, "pageURL": tab.url.absoluteString,
      "origin": "https://meet.example", "permissions": ["camera"],
    ])
    store.resolveWebsitePermission("call-1", accepted: false)
    #expect(runtime.resolved.last?.id == "call-1" && runtime.resolved.last?.accepted == false)
    #expect(runtime.resolved.last?.video == nil)
  }

  @Test func decisionPayloadIncludesDevicesOnlyWhenTheEngineAcceptsThem() {
    let allowed = ARCWebsiteMediaDecisionPayload("r1", true, "mic-2", "cam-2", true)
    #expect(allowed["audioDeviceID"] as? String == "mic-2")
    #expect(allowed["videoDeviceID"] as? String == "cam-2")
    #expect(allowed["schemaVersion"] as? Int == 1 && allowed["id"] as? String == "r1")
    #expect(allowed["accepted"] as? Bool == true)

    let older = ARCWebsiteMediaDecisionPayload("r1", true, "mic-2", "cam-2", false)
    #expect(Set(older.keys) == ["schemaVersion", "id", "accepted"])
    let denied = ARCWebsiteMediaDecisionPayload("r1", false, "mic-2", "cam-2", true)
    #expect(Set(denied.keys) == ["schemaVersion", "id", "accepted"])
    let invalid = ARCWebsiteMediaDecisionPayload(
      "r1", true, "", String(repeating: "c", count: 513), true)
    #expect(Set(invalid.keys) == ["schemaVersion", "id", "accepted"])
    let cameraOnly = ARCWebsiteMediaDecisionPayload("r1", true, nil, "cam-2", true)
    #expect(Set(cameraOnly.keys) == ["schemaVersion", "id", "accepted", "videoDeviceID"])
    #expect(!ARCChromiumRuntime().websiteMediaDeviceChoiceSupported)
  }

  @Test func siteControlsEditTheSavedDeviceForWebPages() async {
    let backend = DeviceSiteBackend()
    let page = SiteControlTarget(
      tabID: UUID(), profileID: UUID(), url: URL(string: "https://meet.example/call")!)
    let model = SiteControlsModel(target: page, backend: backend)
    #expect(model.offersDeviceChoice(.camera) && model.offersDeviceChoice(.microphone))
    await model.load()
    let panel = NSHostingView(
      rootView: SiteControlsPanel(
        model: model, extensions: ExtensionManagerModel(profileID: page.profileID, extensions: []),
        profileName: "Personal",
        actions: SiteControlsPanelActions(
          runExtension: { _ in }, addExtensions: {}, showCertificate: {},
          showDeveloperTools: {}, close: {})
      )
      .environment(\.siteControlsRefreshesOnAppear, false))
    panel.frame = NSRect(x: 0, y: 0, width: 320, height: 780)
    panel.layoutSubtreeIfNeeded()
    #expect(panel.fittingSize.height > 0)
    model.setMediaDevice("cam-2", for: .camera)
    #expect(model.mediaDeviceChoice == MediaDeviceChoice(cameraID: "cam-2"))
    model.setMediaDevice(nil, for: .camera)
    #expect(model.mediaDeviceChoice.isEmpty)

    let file = SiteControlTarget(
      tabID: UUID(), profileID: UUID(), url: URL(fileURLWithPath: "/tmp/page.html"))
    let local = SiteControlsModel(target: file, backend: backend)
    #expect(!local.offersDeviceChoice(.camera))
    local.setMediaDevice("cam-1", for: .camera)
    #expect(backend.choice.isEmpty)
    #expect(SitePermission.camera.mediaCaptureKind == .camera)
    #expect(SitePermission.microphone.mediaCaptureKind == .microphone)
    #expect(SitePermission.sound.mediaCaptureKind == nil)
  }

  @Test func browserEngineReadsSavedDevicesAndIgnoresStaleSiteControlTargets() throws {
    let store = meetStore()
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let profile = store.session.selectedSpace.profileID
    store.setMediaDevice("cam-2", for: .camera, origin: "https://meet.example", profileID: profile)
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: ARCChromiumRuntime()), store: store)
    defer { engine.suspensionTask?.cancel() }
    engine.memoryPressureSource?.cancel()
    engine.memoryPressureSource = nil
    let target = SiteControlTarget(tabID: tab.id, profileID: profile, url: tab.url)
    #expect(engine.mediaDevices === store.mediaDevices)
    #expect(engine.mediaDeviceChoice(for: target) == MediaDeviceChoice(cameraID: "cam-2"))
    // The tab is not live in an engine window, so it is not a site control target.
    engine.setMediaDevice("cam-1", for: .camera, target: target)
    #expect(engine.mediaDeviceChoice(for: target) == MediaDeviceChoice(cameraID: "cam-2"))
  }

  @Test func consentShowsAPickerPerRequestedKindWithAChoice() throws {
    let store = meetStore()
    let request = try mediaRequest(store)
    let withPickers = NSHostingView(
      rootView: WebsitePermissionConsent(store: store, request: request))
    #expect(withPickers.fittingSize.height > 0)
    #expect(
      WebsitePermissionConsent(store: store, request: request).devicePickerKinds
        == [.camera, .microphone])
    store.mediaDevices = MediaDeviceCatalog(cameras: [cameras[0]], microphones: microphones)
    #expect(
      WebsitePermissionConsent(store: store, request: request).devicePickerKinds == [.microphone])
    let cameraRequest = try mediaRequest(store, id: "m2", kinds: [.camera])
    #expect(
      WebsitePermissionConsent(store: store, request: cameraRequest).devicePickerKinds.isEmpty)
    store.mediaDevices = .unavailable
    #expect(WebsitePermissionConsent(store: store, request: request).devicePickerKinds.isEmpty)

    let backend = DeviceSiteBackend()
    let row = NSHostingView(
      rootView: SiteMediaDeviceRow(
        model: SiteControlsModel(
          target: SiteControlTarget(
            tabID: UUID(), profileID: UUID(), url: URL(string: "https://meet.example")!),
          backend: backend),
        kind: .microphone))
    #expect(row.fittingSize.height > 0)
    #expect(MediaCaptureKind.camera.pickerHelp != MediaCaptureKind.microphone.pickerHelp)
  }
}
