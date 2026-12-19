// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct WebsitePermissionConsentTests {
  @Test func permissionConsentTitleIsVoiceOverHeading() {
    #expect(WebsitePermissionConsent.headingTraits == .isHeader)
  }

  private func store() -> BrowserStore {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://meet.google.com/example")!))
    return store
  }

  private func request(_ store: BrowserStore, id: String = "p1") throws -> WebsitePermissionRequest
  {
    let tab = try #require(store.session.selectedSpace.selectedTab)
    return try #require(
      WebsitePermissionRequest(
        id: id, profileID: store.session.selectedSpace.profileID,
        tabID: tab.id, pageURL: tab.url, requestingOrigin: URL(string: "https://meet.google.com")!,
        kinds: [.camera, .microphone]))
  }

  @Test func staleProfileCannotApproveMediaAndLateApprovalIsIgnored() throws {
    let store = store()
    let request = try request(store)
    var decisions: [Bool] = []
    store.onWebsitePermissionDecision = { _, accepted in decisions.append(accepted) }
    #expect(store.requestWebsitePermission(request))
    store.cycleSpace(by: 1)
    store.resolveWebsitePermission(request.id, accepted: true)
    #expect(decisions == [false])
    #expect(store.websitePermissionRequests.isEmpty)
  }

  @Test func extensionAndMediaRequestsShareOneModalQueueWithoutGrantingUnseenRequests() throws {
    let store = store()
    let media = try request(store, id: "same-id")
    let extensionInfo = try #require(
      BrowserExtension(id: String(repeating: "a", count: 32), name: "Example", version: "1"))
    let install = try #require(
      ExtensionInstallRequest(
        id: "same-id", profileID: media.profileID,
        tabID: media.tabID, sourceURL: media.pageURL, browserExtension: extensionInfo,
        kind: .install, permissions: []))
    var mediaDecisions: [Bool] = []
    var installDecisions: [Bool] = []
    store.onWebsitePermissionDecision = { _, accepted in mediaDecisions.append(accepted) }
    store.onInstallDecision = { _, accepted in installDecisions.append(accepted) }
    #expect(store.requestInstallation(install))
    #expect(store.requestWebsitePermission(media))
    store.resolveWebsitePermission(media.id, accepted: true)
    #expect(mediaDecisions == [false])
    #expect(installDecisions.isEmpty)
    store.resolveInstallation(install.id, accepted: true)
    #expect(installDecisions == [true])
  }

  @Test func closingPermissionSheetDeniesOnceAndDoesNotLoseQueuedConsent() throws {
    let store = store()
    let first = try request(store)
    let second = try request(store, id: "p2")
    var decisions: [String] = []
    store.onWebsitePermissionDecision = { id, accepted in decisions.append("\(id):\(accepted)") }
    #expect(store.requestWebsitePermission(first))
    #expect(store.requestWebsitePermission(second))
    store.sheet = nil
    store.sheetDidDismiss()
    store.resolveWebsitePermission(second.id, accepted: true)
    #expect(decisions == ["p1:false", "p2:true"])
  }

  @Test func nativeDismissalCancelsOnlyItsOwnRequest() throws {
    let store = store()
    let request = try request(store)
    var decisions: [Bool] = []
    store.onWebsitePermissionDecision = { _, accepted in decisions.append(accepted) }
    #expect(store.requestWebsitePermission(request))
    store.resolveWebsitePermission(request.id, accepted: false)
    store.resolveWebsitePermission(request.id, accepted: true)
    #expect(decisions == [false])
    #expect(store.sheet == nil)
  }

  @Test func protocolHandlerUsesTheSharedConsentSheet() throws {
    let store = store()
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let request = try #require(
      WebsitePermissionRequest(
        id: "protocol-1", profileID: store.session.selectedSpace.profileID,
        tabID: tab.id, pageURL: tab.url, requestingOrigin: URL(string: "https://meet.google.com")!,
        kinds: [.protocolHandler]))
    #expect(store.requestWebsitePermission(request))
    #expect(store.sheet?.id == "permission-protocol-1")
    #expect(WebsitePermissionKind.protocolHandler.title == PanelsL10n.string("this protocol"))
    #expect(
      WebsitePermissionKind.protocolHandler.purpose
        == PanelsL10n.string("open links that use this protocol"))
    #expect(WebsitePermissionKind.protocolHandler.symbol == "link")
    let allowsOneTime = request.kinds.allSatisfy { $0.supportsOneTimeGrant }
    #expect(!allowsOneTime)
  }

  @Test func locationNotificationsAndMidiUseLocalizedSharedConsentAndRememberedGrants() throws {
    let store = store()
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let cases: [(WebsitePermissionKind, String, String)] = [
      (.location, "location", "know your location"),
      (.notifications, "notifications", "show notifications"),
      (.midi, "MIDI devices", "use and reprogram your MIDI devices"),
    ]
    for (index, (kind, title, purpose)) in cases.enumerated() {
      let request = try #require(
        WebsitePermissionRequest(
          id: "permission-\(index)", profileID: store.session.selectedSpace.profileID,
          tabID: tab.id, pageURL: tab.url,
          requestingOrigin: URL(string: "https://meet.google.com")!, kinds: [kind]))
      #expect(kind.title == PanelsL10n.string(title))
      #expect(kind.purpose == PanelsL10n.string(purpose))
      #expect(WebsitePermissionSheetCopy.allowButton(isPrivate: false, oneTime: false) == "Allow")
      #expect(
        WebsitePermissionSheetCopy.duration(isPrivate: false, oneTime: false)
          == PanelsL10n.string(
            "The site keeps this permission in this profile until you change it."))
      #expect(store.requestWebsitePermission(request))
      #expect(store.sheet?.id == "permission-\(request.id)")
      store.resolveWebsitePermission(request.id, accepted: true)
    }
  }

  @Test func permissionPromptDismissesPendingSplitCommand() throws {
    let store = store()
    let tab = try #require(store.session.selectedSpace.selectedTab)
    store.openSplitPane(beside: tab.id, edge: .right)
    #expect(store.commandIsOpen)
    #expect(store.pendingSplitPlacement != nil)

    let request = try request(store)
    #expect(store.requestWebsitePermission(request))
    #expect(store.sheet?.id == "permission-\(request.id)")
    #expect(!store.commandIsOpen)
    #expect(store.pendingSplitPlacement == nil)
  }

  @Test func privateSheetSaysThisVisitOnlyAndDoesNotKeepTheGrant() throws {
    let first = UUID()
    let session = try BrowserSession.privateWindow(sourceProfileID: UUID(), firstTabID: first)
    let store = BrowserStore(privateSession: session)
    store.perform(.open(URL(string: "https://notes.example/private")!))
    let tab = try #require(store.session.selectedPage?.tab)
    let request = try #require(
      WebsitePermissionRequest(
        id: "private-note", profileID: store.session.selectedSpace.profileID,
        tabID: tab.id, pageURL: tab.url, requestingOrigin: URL(string: "https://notes.example")!,
        kinds: [.notifications], frameID: "0123456789abcdef0123456789abcdef"))
    #expect(store.isPrivate)
    #expect(
      WebsitePermissionSheetCopy.allowButton(isPrivate: true, oneTime: false) == "this visit only")
    #expect(
      WebsitePermissionSheetCopy.duration(isPrivate: true, oneTime: false)
        == "Only for this visit.")
    #expect(WebsitePermissionSheetCopy.allowButton(isPrivate: false, oneTime: false) == "Allow")
    store.rememberPermissionFrame(tab.id, frameID: try #require(request.frameID))
    var decisions: [Bool] = []
    store.onWebsitePermissionDecision = { _, accepted in decisions.append(accepted) }
    #expect(store.requestWebsitePermission(request))
    #expect(store.websitePermissionIsCurrent(request))
    store.resolveWebsitePermission(request.id, accepted: true)
    #expect(decisions == [true])
    #expect(store.websitePermissionRequests.isEmpty)
  }

  @Test func aReplacedFrameCannotReceiveTheGrant() throws {
    let store = store()
    let tab = try #require(store.session.selectedPage?.tab)
    let request = try #require(
      WebsitePermissionRequest(
        id: "framed", profileID: store.session.selectedSpace.profileID,
        tabID: tab.id, pageURL: tab.url, requestingOrigin: URL(string: "https://meet.google.com")!,
        kinds: [.notifications], frameID: "0123456789abcdef0123456789abcdef"))
    let replacement = String(repeating: "a", count: 32)
    store.rememberPermissionFrame(tab.id, frameID: try #require(request.frameID))
    var decisions: [Bool] = []
    store.onWebsitePermissionDecision = { _, accepted in decisions.append(accepted) }
    #expect(store.requestWebsitePermission(request))
    store.nativeTabChanged(tab.id, url: tab.url, title: "Renamed")
    #expect(store.websitePermissionIsCurrent(request))
    store.rememberPermissionFrame(tab.id, frameID: replacement)
    #expect(!store.websitePermissionIsCurrent(request))
    store.resolveWebsitePermission(request.id, accepted: true)
    #expect(decisions == [false])
    store.nativeTabChanged(
      tab.id, url: URL(string: "https://meet.google.com/moved")!, title: "Moved")
    #expect(!store.websitePermissionIsCurrent(request))
  }

  @Test func approvingMediaPermissionOnceAutoApprovesFollowUpRequestsAndPersistsSiteSetting() throws
  {
    final class RecordingMediaRuntime: ARCChromiumRuntime {
      var resolved: [(String, Bool)] = []
      var persistedSettings: [(String, String, String)] = []

      override func resolveWebsiteMediaRequestID(
        _ requestID: String, accepted: Bool, audioDeviceID: String?, videoDeviceID: String?
      ) {
        resolved.append((requestID, accepted))
      }

      override func setSiteSetting(
        _ type: String, value: String, origin: String, profileID: String,
        completion: @escaping @MainActor (Error?) -> Void
      ) {
        persistedSettings.append((type, value, origin))
        completion(nil)
      }
    }

    let store = store()
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let profileID = store.session.selectedSpace.profileID
    let runtime = RecordingMediaRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(events: events, store: store)
    defer { engine.suspensionTask?.cancel() }
    engine.memoryPressureSource?.cancel()
    engine.memoryPressureSource = nil
    engine.reconcile()
    _ = events.router.bindTab(tab.id.uuidString, windowID: engine.windowID)

    let makePayload: (String, [String]) -> [String: Any] = { id, kinds in
      [
        "schemaVersion": 1,
        "kind": "websiteMediaRequested",
        "id": id,
        "windowID": engine.windowID,
        "profileID": profileID.uuidString,
        "tabID": tab.id.uuidString,
        "pageURL": tab.url.absoluteString,
        "origin": "https://meet.google.com",
        "permissions": kinds,
      ]
    }

    runtime.onWebsiteMediaRequest?(makePayload("meet-1", ["microphone", "camera"]))
    #expect(store.sheet?.id == "permission-meet-1")
    store.resolveWebsitePermission("meet-1", accepted: true)

    #expect(runtime.resolved.contains { $0.0 == "meet-1" && $0.1 == true })
    #expect(runtime.persistedSettings.contains { $0.0 == "microphone" && $0.1 == "allow" })
    #expect(runtime.persistedSettings.contains { $0.0 == "camera" && $0.1 == "allow" })

    // Second request from the same Meet origin must auto-approve without showing another sheet.
    runtime.onWebsiteMediaRequest?(makePayload("meet-2", ["microphone"]))
    #expect(store.sheet == nil)
    #expect(runtime.resolved.contains { $0.0 == "meet-2" && $0.1 == true })
  }

  @Test func mediaPermissionSheetSaysGrantIsSavedInRegularWindow() throws {
    let store = store()
    let request = try request(store)
    let oneTime = request.kinds.allSatisfy(\.supportsOneTimeGrant)
    #expect(!oneTime)
    #expect(
      WebsitePermissionSheetCopy.allowButton(isPrivate: false, oneTime: oneTime)
        == PanelsL10n.string("Allow"))
    #expect(
      WebsitePermissionSheetCopy.duration(isPrivate: false, oneTime: oneTime)
        == PanelsL10n.string(
          "The site keeps this permission in this profile until you change it."))
  }

  private final class SavedMediaSettingsRuntime: ARCChromiumRuntime {
    typealias SettingsCompletion = @MainActor ([String: [AnyHashable: Any]]?, Error?) -> Void
    var resolved: [(id: String, accepted: Bool, audio: String?, video: String?)] = []
    var siteSettingsQueries: [(origin: String, profileID: String)] = []
    var savedSettings: [String: [AnyHashable: Any]] = [:]
    var deferSiteSettings = false
    var pendingCompletions: [SettingsCompletion] = []

    override func resolveWebsiteMediaRequestID(
      _ requestID: String, accepted: Bool, audioDeviceID: String?, videoDeviceID: String?
    ) {
      resolved.append((requestID, accepted, audioDeviceID, videoDeviceID))
    }

    override func siteSettings(
      forOrigin origin: String, profileID: String,
      completion: @escaping @MainActor ([String: [AnyHashable: Any]]?, Error?) -> Void
    ) {
      siteSettingsQueries.append((origin, profileID))
      if deferSiteSettings {
        pendingCompletions.append(completion)
      } else {
        completion(savedSettings, nil)
      }
    }
  }

  @Test func savedMediaAllowAutoApprovesAfterRestartWithoutShowingSheet() throws {
    let store = store()
    store.mediaDevices = MediaDeviceCatalog(
      cameras: [],
      microphones: [try #require(MediaCaptureDevice(id: "mic-saved", name: "Saved Mic"))])
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let profileID = store.session.selectedSpace.profileID
    store.setMediaDevice(
      "mic-saved", for: .microphone, origin: "https://meet.google.com", profileID: profileID)
    let runtime = SavedMediaSettingsRuntime()
    runtime.savedSettings = [
      "microphone": ["value": "allow", "isDefault": false],
      "camera": ["value": "allow", "isDefault": false],
    ]
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(events: events, store: store)
    defer { engine.suspensionTask?.cancel() }
    engine.memoryPressureSource?.cancel()
    engine.memoryPressureSource = nil
    engine.reconcile()
    _ = events.router.bindTab(tab.id.uuidString, windowID: engine.windowID)

    let makePayload: (String, [String]) -> [String: Any] = { id, kinds in
      [
        "schemaVersion": 1,
        "kind": "websiteMediaRequested",
        "id": id,
        "windowID": engine.windowID,
        "profileID": profileID.uuidString,
        "tabID": tab.id.uuidString,
        "pageURL": tab.url.absoluteString,
        "origin": "https://meet.google.com",
        "permissions": kinds,
      ]
    }

    runtime.onWebsiteMediaRequest?(makePayload("restart-1", ["microphone"]))
    #expect(store.sheet == nil)
    #expect(runtime.siteSettingsQueries.count == 1)
    #expect(runtime.resolved.count == 1)
    #expect(runtime.resolved[0].id == "restart-1" && runtime.resolved[0].accepted == true)
    #expect(runtime.resolved[0].audio == "mic-saved")

    // Once auto-approved from saved settings, follow-up requests hit the session cache.
    runtime.onWebsiteMediaRequest?(makePayload("restart-2", ["microphone"]))
    #expect(store.sheet == nil)
    #expect(runtime.siteSettingsQueries.count == 1)
    #expect(runtime.resolved.count == 2)
    #expect(runtime.resolved[1].id == "restart-2" && runtime.resolved[1].accepted == true)
  }

  @Test func savedMediaBlockAutoDeniesWithoutShowingSheet() throws {
    let store = store()
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let profileID = store.session.selectedSpace.profileID
    let runtime = SavedMediaSettingsRuntime()
    runtime.savedSettings = [
      "camera": ["value": "allow", "isDefault": false],
      "microphone": ["value": "block", "isDefault": false],
    ]
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(events: events, store: store)
    defer { engine.suspensionTask?.cancel() }
    engine.memoryPressureSource?.cancel()
    engine.memoryPressureSource = nil
    engine.reconcile()
    _ = events.router.bindTab(tab.id.uuidString, windowID: engine.windowID)

    runtime.onWebsiteMediaRequest?([
      "schemaVersion": 1,
      "kind": "websiteMediaRequested",
      "id": "blocked-1",
      "windowID": engine.windowID,
      "profileID": profileID.uuidString,
      "tabID": tab.id.uuidString,
      "pageURL": tab.url.absoluteString,
      "origin": "https://meet.google.com",
      "permissions": ["camera", "microphone"],
    ])
    #expect(store.sheet == nil)
    #expect(runtime.resolved.count == 1)
    #expect(runtime.resolved[0].id == "blocked-1" && runtime.resolved[0].accepted == false)
  }

  @Test func staleOrDismissedRequestDuringAsyncLookupDoesNotApprove() throws {
    let store = store()
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let profileID = store.session.selectedSpace.profileID
    let runtime = SavedMediaSettingsRuntime()
    runtime.deferSiteSettings = true
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(events: events, store: store)
    defer { engine.suspensionTask?.cancel() }
    engine.memoryPressureSource?.cancel()
    engine.memoryPressureSource = nil
    engine.reconcile()
    _ = events.router.bindTab(tab.id.uuidString, windowID: engine.windowID)

    let makePayload: (String) -> [String: Any] = { id in
      [
        "schemaVersion": 1,
        "kind": "websiteMediaRequested",
        "id": id,
        "windowID": engine.windowID,
        "profileID": profileID.uuidString,
        "tabID": tab.id.uuidString,
        "pageURL": tab.url.absoluteString,
        "origin": "https://meet.google.com",
        "permissions": ["microphone"],
      ]
    }

    // Duplicate event arriving while lookup is in flight must be ignored, not denied or re-queried.
    runtime.onWebsiteMediaRequest?(makePayload("inflight-1"))
    runtime.onWebsiteMediaRequest?(makePayload("inflight-1"))
    #expect(runtime.siteSettingsQueries.count == 1)
    #expect(runtime.resolved.isEmpty)

    // Dismissing while lookup is in flight drops the late allow response completely.
    runtime.onWebsiteMediaDismissed?("inflight-1")
    runtime.pendingCompletions.removeFirst()(["microphone": ["value": "allow"]], nil)
    #expect(store.sheet == nil)
    #expect(runtime.resolved.isEmpty)

    // Navigating away while lookup is in flight must deny even when saved setting is allow.
    runtime.onWebsiteMediaRequest?(makePayload("stale-1"))
    #expect(runtime.pendingCompletions.count == 1)
    store.nativeTabChanged(
      tab.id, url: URL(string: "https://other.example/")!, title: "Other")
    runtime.pendingCompletions.removeFirst()(["microphone": ["value": "allow"]], nil)
    #expect(store.sheet == nil)
    #expect(runtime.resolved.count == 1)
    #expect(runtime.resolved[0].id == "stale-1" && runtime.resolved[0].accepted == false)
  }

  @Test func privateWindowDoesNotReadSavedMediaSiteSettings() throws {
    let first = UUID()
    let session = try BrowserSession.privateWindow(sourceProfileID: UUID(), firstTabID: first)
    let store = BrowserStore(privateSession: session)
    store.perform(.open(URL(string: "https://meet.google.com/private")!))
    let tab = try #require(store.session.selectedPage?.tab)
    let profileID = store.session.selectedSpace.profileID
    let runtime = SavedMediaSettingsRuntime()
    runtime.savedSettings = ["microphone": ["value": "allow", "isDefault": false]]
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(events: events, store: store)
    defer { engine.suspensionTask?.cancel() }
    engine.memoryPressureSource?.cancel()
    engine.memoryPressureSource = nil
    engine.reconcile()
    _ = events.router.bindTab(tab.id.uuidString, windowID: engine.windowID)

    runtime.onWebsiteMediaRequest?([
      "schemaVersion": 1,
      "kind": "websiteMediaRequested",
      "id": "private-mic-1",
      "windowID": engine.windowID,
      "profileID": profileID.uuidString,
      "tabID": tab.id.uuidString,
      "pageURL": tab.url.absoluteString,
      "origin": "https://meet.google.com",
      "permissions": ["microphone"],
    ])
    #expect(runtime.siteSettingsQueries.isEmpty)
    #expect(store.sheet?.id == "permission-private-mic-1")
    #expect(runtime.resolved.isEmpty)
  }
}
