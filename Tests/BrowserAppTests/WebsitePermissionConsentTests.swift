// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import Foundation
import ObjectiveC
import ShaarEngineC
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
    store.onWebsitePermissionDecision = { _, decision in decisions.append(decision.isAllowed) }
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
    store.onWebsitePermissionDecision = { _, decision in
      mediaDecisions.append(decision.isAllowed)
    }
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
    store.onWebsitePermissionDecision = { id, decision in
      decisions.append("\(id):\(decision.isAllowed)")
    }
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
    store.onWebsitePermissionDecision = { _, decision in decisions.append(decision.isAllowed) }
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

  @Test func sitePermissionsUseLocalizedSharedConsentAndRememberedGrants() throws {
    let store = store()
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let cases: [(WebsitePermissionKind, String, String)] = [
      (.location, "location", "know your location"),
      (.notifications, "notifications", "show notifications"),
      (.midi, "MIDI devices", "use and reprogram your MIDI devices"),
      (.loopbackNetwork, "access to apps on this Mac", "connect to apps on this Mac"),
      (
        .localNetwork, "access to your local network", "connect to devices on your local network"
      ),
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
    store.onWebsitePermissionDecision = { _, decision in decisions.append(decision.isAllowed) }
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
    store.onWebsitePermissionDecision = { _, decision in decisions.append(decision.isAllowed) }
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
    var persistedSettings: [(type: String, value: String, origin: String, profileID: String)] = []
    var resetOrigins: [(origin: String, profileID: String)] = []
    var savedSettings: [String: [AnyHashable: Any]] = [:]
    var savedSettingsByOrigin: [String: [String: [AnyHashable: Any]]] = [:]
    var deferSiteSettings = false
    var pendingCompletions: [SettingsCompletion] = []
    var ownedWindowID: String?
    var ownedProfileID: String?

    override func windowID(forTabID tabID: String) -> String? { ownedWindowID }
    override func profileID(forTabID tabID: String) -> String? { ownedProfileID }
    override func endDeveloperSession(forTabID tabID: String, profileID: String, windowID: String) {
    }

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
        completion(savedSettingsByOrigin[origin] ?? savedSettings, nil)
      }
    }

    override func setSiteSetting(
      _ type: String, value: String, origin: String, profileID: String,
      completion: @escaping @MainActor (Error?) -> Void
    ) {
      persistedSettings.append((type, value, origin, profileID))
      var originSettings = savedSettingsByOrigin[origin] ?? savedSettings
      originSettings[type] = ["value": value, "isDefault": false]
      savedSettingsByOrigin[origin] = originSettings
      completion(nil)
    }

    override func resetSitePermissions(
      forOrigin origin: String, profileID: String,
      completion: @escaping @MainActor (Error?) -> Void
    ) {
      resetOrigins.append((origin, profileID))
      savedSettingsByOrigin[origin] = [
        "camera": ["value": "ask", "isDefault": true],
        "microphone": ["value": "ask", "isDefault": true],
      ]
      completion(nil)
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

  @Test func framedMediaRequestAutoApprovesAndPresentsConsentSheet() throws {
    let frameID = "0123456789abcdef0123456789abcdef"

    // Saved allow auto-approves a media request carrying a frameID without recording the frame.
    let allowStore = store()
    let allowTab = try #require(allowStore.session.selectedSpace.selectedTab)
    let allowProfileID = allowStore.session.selectedSpace.profileID
    let allowRuntime = SavedMediaSettingsRuntime()
    allowRuntime.savedSettings = [
      "camera": ["value": "allow", "isDefault": false],
      "microphone": ["value": "allow", "isDefault": false],
    ]
    let allowEvents = BrowserRuntimeEvents(runtime: allowRuntime)
    let allowEngine = try BrowserEngine(events: allowEvents, store: allowStore)
    defer { allowEngine.suspensionTask?.cancel() }
    allowEngine.memoryPressureSource?.cancel()
    allowEngine.memoryPressureSource = nil
    allowEngine.reconcile()
    _ = allowEvents.router.bindTab(allowTab.id.uuidString, windowID: allowEngine.windowID)

    allowRuntime.onWebsiteMediaRequest?([
      "schemaVersion": 1,
      "kind": "websiteMediaRequested",
      "id": "framed-allow",
      "windowID": allowEngine.windowID,
      "profileID": allowProfileID.uuidString,
      "tabID": allowTab.id.uuidString,
      "pageURL": allowTab.url.absoluteString,
      "origin": "https://meet.google.com",
      "permissions": ["camera", "microphone"],
      "frameID": frameID,
    ])
    #expect(allowStore.sheet == nil)
    #expect(allowRuntime.siteSettingsQueries.count == 1)
    #expect(allowRuntime.resolved.count == 1)
    #expect(allowRuntime.resolved[0].id == "framed-allow" && allowRuntime.resolved[0].accepted)
    #expect(allowStore.permissionFrames[allowTab.id] == nil)

    // Saved ask presents the consent sheet and records the frame so approval succeeds.
    let askStore = store()
    let askTab = try #require(askStore.session.selectedSpace.selectedTab)
    let askProfileID = askStore.session.selectedSpace.profileID
    let askRuntime = SavedMediaSettingsRuntime()
    askRuntime.savedSettings = [
      "camera": ["value": "ask", "isDefault": true],
      "microphone": ["value": "ask", "isDefault": true],
    ]
    let askEvents = BrowserRuntimeEvents(runtime: askRuntime)
    let askEngine = try BrowserEngine(events: askEvents, store: askStore)
    defer { askEngine.suspensionTask?.cancel() }
    askEngine.memoryPressureSource?.cancel()
    askEngine.memoryPressureSource = nil
    askEngine.reconcile()
    _ = askEvents.router.bindTab(askTab.id.uuidString, windowID: askEngine.windowID)

    askRuntime.onWebsiteMediaRequest?([
      "schemaVersion": 1,
      "kind": "websiteMediaRequested",
      "id": "framed-ask",
      "windowID": askEngine.windowID,
      "profileID": askProfileID.uuidString,
      "tabID": askTab.id.uuidString,
      "pageURL": askTab.url.absoluteString,
      "origin": "https://meet.google.com",
      "permissions": ["camera", "microphone"],
      "frameID": frameID,
    ])
    #expect(askRuntime.siteSettingsQueries.count == 1)
    #expect(askStore.sheet?.id == "permission-framed-ask")
    let pending = try #require(askStore.websitePermissionRequests.first)
    #expect(pending.frameID == frameID)
    #expect(askStore.permissionFrames[askTab.id] == frameID)
    #expect(askStore.websitePermissionIsCurrent(pending))
    askStore.resolveWebsitePermission("framed-ask", accepted: true)
    #expect(askRuntime.resolved.count == 1)
    #expect(askRuntime.resolved[0].id == "framed-ask" && askRuntime.resolved[0].accepted)
  }

  @Test func framedMediaRequestDeniedWhenDocumentChangesMidLookup() throws {
    let store = store()
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let profileID = store.session.selectedSpace.profileID
    let frameID = "0123456789abcdef0123456789abcdef"
    let runtime = SavedMediaSettingsRuntime()
    runtime.deferSiteSettings = true
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(events: events, store: store)
    defer { engine.suspensionTask?.cancel() }
    engine.memoryPressureSource?.cancel()
    engine.memoryPressureSource = nil
    engine.reconcile()
    runtime.ownedWindowID = engine.windowID
    runtime.ownedProfileID = profileID.uuidString
    _ = events.router.bindTab(tab.id.uuidString, windowID: engine.windowID)

    runtime.onTabChanged?(
      tab.id.uuidString, tab.url.absoluteString, "Meet", false, false, false)
    runtime.onDocumentCommitted?(tab.id.uuidString, profileID.uuidString, false)
    let initialDocumentID = try #require(engine.pages[tab.id]?.documentID)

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
        "permissions": ["camera", "microphone"],
        "frameID": frameID,
      ]
    }

    // Cross-document commit (even at the same URL) changes documentID and denies the request.
    runtime.onWebsiteMediaRequest?(makePayload("framed-stale-doc"))
    #expect(runtime.pendingCompletions.count == 1)
    runtime.onDocumentCommitted?(tab.id.uuidString, profileID.uuidString, false)
    #expect(engine.pages[tab.id]?.documentID != initialDocumentID)
    runtime.pendingCompletions.removeFirst()(
      [
        "camera": ["value": "allow"],
        "microphone": ["value": "allow"],
      ], nil)
    #expect(store.sheet == nil)
    #expect(runtime.resolved.count == 1)
    #expect(runtime.resolved[0].id == "framed-stale-doc" && !runtime.resolved[0].accepted)

    // Same-document commit keeps documentID intact and allows the lookup to auto-approve.
    let updatedDocumentID = engine.pages[tab.id]?.documentID
    let secondFrameID = String(repeating: "b", count: 32)
    var sameDocPayload = makePayload("framed-same-doc")
    sameDocPayload["frameID"] = secondFrameID
    runtime.onWebsiteMediaRequest?(sameDocPayload)
    #expect(runtime.pendingCompletions.count == 1)
    runtime.onDocumentCommitted?(tab.id.uuidString, profileID.uuidString, true)
    #expect(engine.pages[tab.id]?.documentID == updatedDocumentID)
    runtime.pendingCompletions.removeFirst()(
      [
        "camera": ["value": "allow"],
        "microphone": ["value": "allow"],
      ], nil)
    #expect(store.sheet == nil)
    #expect(runtime.resolved.count == 2)
    #expect(runtime.resolved[1].id == "framed-same-doc" && runtime.resolved[1].accepted)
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

    store.resolveWebsitePermission("private-mic-1", accepted: true)
    #expect(runtime.persistedSettings.isEmpty)
    #expect(runtime.resolved.count == 1)
    #expect(runtime.resolved[0].id == "private-mic-1" && runtime.resolved[0].accepted == true)
  }

  @Test func crossOriginEmbeddedFrameAsksAgainEvenWhenFrameOriginHasSavedAndSessionAllow() throws {
    let store = store()
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let profileID = store.session.selectedSpace.profileID
    let runtime = SavedMediaSettingsRuntime()
    runtime.savedSettingsByOrigin["https://meet.google.com"] = [
      "microphone": ["value": "allow", "isDefault": false]
    ]
    runtime.savedSettingsByOrigin["https://host.example"] = [
      "microphone": ["value": "ask", "isDefault": true]
    ]
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(events: events, store: store)
    defer { engine.suspensionTask?.cancel() }
    engine.memoryPressureSource?.cancel()
    engine.memoryPressureSource = nil
    engine.reconcile()
    _ = events.router.bindTab(tab.id.uuidString, windowID: engine.windowID)

    // Same-origin top-level request auto-approves from saved allow and populates session cache.
    runtime.onWebsiteMediaRequest?([
      "schemaVersion": 1,
      "kind": "websiteMediaRequested",
      "id": "top-1",
      "windowID": engine.windowID,
      "profileID": profileID.uuidString,
      "tabID": tab.id.uuidString,
      "pageURL": tab.url.absoluteString,
      "origin": "https://meet.google.com/",
      "permissions": ["microphone"],
    ])
    #expect(store.sheet == nil)
    #expect(runtime.resolved.count == 1)
    #expect(runtime.resolved[0].id == "top-1" && runtime.resolved[0].accepted == true)

    // Embedding meet.google.com inside another origin must query the top-level origin and ask again.
    let hostURL = URL(string: "https://host.example/embed")!
    store.nativeTabChanged(tab.id, url: hostURL, title: "Host")
    let makeEmbeddedPayload: (String) -> [String: Any] = { id in
      [
        "schemaVersion": 1,
        "kind": "websiteMediaRequested",
        "id": id,
        "windowID": engine.windowID,
        "profileID": profileID.uuidString,
        "tabID": tab.id.uuidString,
        "pageURL": hostURL.absoluteString,
        "origin": "https://meet.google.com/",
        "permissions": ["microphone"],
      ]
    }

    runtime.onWebsiteMediaRequest?(makeEmbeddedPayload("embed-1"))
    #expect(runtime.siteSettingsQueries.last?.origin == "https://host.example")
    #expect(store.sheet?.id == "permission-embed-1")
    #expect(runtime.resolved.count == 1)

    // Approving an embedded frame must not persist site settings or cache silent approvals.
    runtime.savedSettingsByOrigin["https://host.example"] = [
      "microphone": ["value": "allow", "isDefault": false]
    ]
    store.resolveWebsitePermission("embed-1", accepted: true)
    #expect(runtime.resolved.count == 2)
    #expect(runtime.resolved[1].id == "embed-1" && runtime.resolved[1].accepted == true)
    #expect(runtime.persistedSettings.isEmpty)

    // A second request from the embedded frame must ask again even if top-level has saved allow.
    runtime.onWebsiteMediaRequest?(makeEmbeddedPayload("embed-2"))
    #expect(runtime.siteSettingsQueries.last?.origin == "https://host.example")
    #expect(store.sheet?.id == "permission-embed-2")
    #expect(runtime.resolved.count == 2)
    let pending = try #require(store.websitePermissionRequests.first)
    #expect(!pending.isSameOriginWithPage)
  }

  @Test func blockedGlobalDefaultAutoDeniesWithoutShowingSheet() throws {
    let store = store()
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let profileID = store.session.selectedSpace.profileID
    let runtime = SavedMediaSettingsRuntime()
    runtime.savedSettings = ["microphone": ["value": "block", "isDefault": true]]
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
      "id": "default-block-same",
      "windowID": engine.windowID,
      "profileID": profileID.uuidString,
      "tabID": tab.id.uuidString,
      "pageURL": tab.url.absoluteString,
      "origin": "https://meet.google.com/",
      "permissions": ["microphone"],
    ])
    #expect(store.sheet == nil)
    #expect(runtime.siteSettingsQueries.count == 1)
    #expect(runtime.siteSettingsQueries[0].origin == "https://meet.google.com")
    #expect(runtime.resolved.count == 1)
    #expect(runtime.resolved[0].id == "default-block-same" && runtime.resolved[0].accepted == false)

    // Blocked global default also denies a cross-origin embedded frame without prompting.
    let hostURL = URL(string: "https://host.example/embed")!
    store.nativeTabChanged(tab.id, url: hostURL, title: "Host")
    runtime.onWebsiteMediaRequest?([
      "schemaVersion": 1,
      "kind": "websiteMediaRequested",
      "id": "default-block-embed",
      "windowID": engine.windowID,
      "profileID": profileID.uuidString,
      "tabID": tab.id.uuidString,
      "pageURL": hostURL.absoluteString,
      "origin": "https://meet.google.com/",
      "permissions": ["microphone"],
    ])
    #expect(store.sheet == nil)
    #expect(runtime.siteSettingsQueries.count == 2)
    #expect(runtime.siteSettingsQueries[1].origin == "https://host.example")
    #expect(runtime.resolved.count == 2)
    #expect(
      runtime.resolved[1].id == "default-block-embed" && runtime.resolved[1].accepted == false)
  }

  @Test func revokingPermissionWhilePageIsOpenClearsSessionApproval() async throws {
    let store = store()
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let profileID = store.session.selectedSpace.profileID
    let runtime = SavedMediaSettingsRuntime()
    runtime.savedSettingsByOrigin["https://meet.google.com"] = [
      "microphone": ["value": "ask", "isDefault": true]
    ]
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(events: events, store: store)
    defer { engine.suspensionTask?.cancel() }
    engine.memoryPressureSource?.cancel()
    engine.memoryPressureSource = nil
    engine.reconcile()
    runtime.ownedWindowID = engine.windowID
    engine.liveTabs.insert(tab.id)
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
        "origin": "https://meet.google.com/",
        "permissions": ["microphone"],
      ]
    }

    runtime.onWebsiteMediaRequest?(makePayload("live-1"))
    #expect(store.sheet?.id == "permission-live-1")
    store.resolveWebsitePermission("live-1", accepted: true)
    #expect(runtime.resolved.count == 1)
    #expect(runtime.resolved[0].id == "live-1" && runtime.resolved[0].accepted == true)

    // Follow-up request hits session cache while still allowed.
    runtime.onWebsiteMediaRequest?(makePayload("live-2"))
    #expect(store.sheet == nil)
    #expect(runtime.siteSettingsQueries.count == 1)
    #expect(runtime.resolved.count == 2)
    #expect(runtime.resolved[1].id == "live-2" && runtime.resolved[1].accepted == true)

    // Removing the permission via Settings resets site settings and clears session cache.
    let settingsBackend = EngineProfileSettings(runtime: runtime) { _ in nil }
    try await settingsBackend.resetPermissions(profileID, origin: "https://meet.google.com")
    runtime.onWebsiteMediaRequest?(makePayload("live-3"))
    #expect(runtime.siteSettingsQueries.count == 2)
    #expect(store.sheet?.id == "permission-live-3")
    #expect(runtime.resolved.count == 2)

    // Re-approving caches again; blocking via Site Controls clears session cache and denies.
    store.resolveWebsitePermission("live-3", accepted: true)
    #expect(runtime.resolved.count == 3)
    #expect(runtime.resolved[2].id == "live-3" && runtime.resolved[2].accepted == true)

    let target = try #require(engine.siteControlTarget)
    try await engine.setPermission(.microphone, allowed: false, for: target)
    runtime.onWebsiteMediaRequest?(makePayload("live-4"))
    #expect(runtime.siteSettingsQueries.count == 3)
    #expect(store.sheet == nil)
    #expect(runtime.resolved.count == 4)
    #expect(runtime.resolved[3].id == "live-4" && runtime.resolved[3].accepted == false)
  }

  @Test func visitDeviceChoicesOnlySurviveForOpenTabs() throws {
    let store = store()
    let first = try #require(store.session.selectedPage?.tab.id)
    store.perform(.open(URL(string: "https://other.example/")!))
    let second = try #require(store.session.selectedPage?.tab.id)
    for id in [first, second] {
      let key = VisitMediaDeviceKey(tabID: id, origin: "https://meet.google.com")
      store.visitMediaDeviceChoices[key] = MediaDeviceChoice()
    }
    store.closeTab(first)
    #expect(store.visitMediaDeviceChoices.keys.map(\.tabID) == [second])
  }

  @Test(arguments: [true, false])
  func aPendingMacOSQuestionDoesNotRetainTheEngine(closeWindow: Bool) async throws {
    let store = store()
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let runtime = SavedMediaSettingsRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    var answer: CheckedContinuation<Bool, Never>?
    var cancelled = false
    weak var released: BrowserEngine?
    do {
      let engine = try BrowserEngine(events: events, store: store)
      released = engine
      engine.askForMacNotifications = {
        let allowed = await withCheckedContinuation { answer = $0 }
        cancelled = Task.isCancelled
        return allowed
      }
      runtime.ownedWindowID = engine.windowID
      engine.liveTabs.insert(tab.id)
      #expect(events.router.bindTab(tab.id.uuidString, windowID: engine.windowID))
      runtime.onWebsiteMediaRequest?([
        "schemaVersion": 1, "kind": "websitePermissionRequested", "id": "pending",
        "windowID": engine.windowID, "tabID": tab.id.uuidString,
        "profileID": store.session.selectedSpace.profileID.uuidString,
        "pageURL": tab.url.absoluteString, "origin": "https://meet.google.com",
        "frameID": "0123456789abcdef0123456789abcdef", "permissions": ["notifications"],
      ])
      store.resolveWebsitePermission("pending", decision: .allow)
      try #require(await eventually { answer != nil })
      if closeWindow { events.windowClosed(engine.windowID, quitting: false) }
      store.engine = nil
    }
    #expect(released == nil)
    answer?.resume(returning: true)
    #expect(await eventually { cancelled })
    #expect(runtime.resolved.isEmpty)
  }

  @Test func macOSAsksForNotificationsWhenTheUserAllowsAWebsite() async throws {
    let store = store()
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let runtime = SavedMediaSettingsRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(events: events, store: store)
    defer { engine.suspensionTask?.cancel() }
    engine.memoryPressureSource?.cancel()
    engine.memoryPressureSource = nil
    var questions = 0
    var answerOfMacOS: CheckedContinuation<Bool, Never>?
    engine.askForMacNotifications = {
      questions += 1
      return await withCheckedContinuation { answerOfMacOS = $0 }
    }
    engine.reconcile()
    runtime.ownedWindowID = engine.windowID
    engine.liveTabs.insert(tab.id)
    _ = events.router.bindTab(tab.id.uuidString, windowID: engine.windowID)
    func answer(_ kind: String, _ decision: WebsitePermissionDecision) {
      let id = "\(kind)-\(decision)"
      runtime.onWebsiteMediaRequest?([
        "schemaVersion": 1, "kind": "websitePermissionRequested", "id": id,
        "windowID": engine.windowID, "tabID": tab.id.uuidString,
        "profileID": store.session.selectedSpace.profileID.uuidString,
        "pageURL": tab.url.absoluteString, "origin": "https://meet.google.com",
        "frameID": "0123456789abcdef0123456789abcdef", "permissions": [kind],
      ])
      #expect(store.sheet?.id == "permission-\(id)")
      store.resolveWebsitePermission(id, decision: decision)
    }

    answer("location", .allow)
    answer("notifications", .dismiss)
    #expect(engine.notificationNoticeTab == nil)
    #expect(questions == 0)
    #expect(runtime.resolved.map(\.accepted) == [true, false])
    // After a no of macOS the site may not send, and its next question is a new one.
    for (count, isAllowed) in [(1, false), (2, true)] {
      answer("notifications", .allow)
      #expect(await eventually { questions == count })
      // What the page shows before the answer of macOS would be lost.
      #expect(runtime.resolved.count == count + 1)
      answerOfMacOS?.resume(returning: isAllowed)
      #expect(await eventually { runtime.resolved.count == count + 2 })
      #expect(runtime.resolved.last?.id == "notifications-allow")
      #expect(runtime.resolved.last?.accepted == isAllowed)
      #expect(engine.notificationNoticeTab == (isAllowed ? nil : tab.id))
    }

    let target = try #require(engine.siteControlTarget)
    try await engine.setPermission(.notifications, allowed: false, for: target)
    try await engine.setPermission(.camera, allowed: true, for: target)
    #expect(questions == 2)
    try await engine.setPermission(.notifications, allowed: true, for: target)
    #expect(await eventually { questions == 3 })
    #expect(engine.notificationNoticeTab == tab.id)
    answerOfMacOS?.resume(returning: true)
    #expect(await eventually { engine.notificationNoticeTab == nil })
  }

  /// Two websites ask while macOS has not answered. The first page leaves.
  @Test func eachWebsiteThatWaitsForMacOSGetsItsOwnAnswer() async throws {
    let store = store()
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let runtime = SavedMediaSettingsRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(events: events, store: store)
    defer { engine.suspensionTask?.cancel() }
    engine.memoryPressureSource?.cancel()
    engine.memoryPressureSource = nil
    var answers: [CheckedContinuation<Bool, Never>] = []
    var endedEarly = 0
    engine.askForMacNotifications = {
      let isAllowed = await withCheckedContinuation { answers.append($0) }
      if Task.isCancelled { endedEarly += 1 }
      return isAllowed
    }
    engine.reconcile()
    runtime.ownedWindowID = engine.windowID
    engine.liveTabs.insert(tab.id)
    _ = events.router.bindTab(tab.id.uuidString, windowID: engine.windowID)
    for (count, id) in ["leaves", "stays"].enumerated() {
      runtime.onWebsiteMediaRequest?([
        "schemaVersion": 1, "kind": "websitePermissionRequested", "id": id,
        "windowID": engine.windowID, "tabID": tab.id.uuidString,
        "profileID": store.session.selectedSpace.profileID.uuidString,
        "pageURL": tab.url.absoluteString, "origin": "https://\(id).example",
        "frameID": "0123456789abcdef0123456789abcdef", "permissions": ["notifications"],
      ])
      #expect(store.sheet?.id == "permission-\(id)")
      store.resolveWebsitePermission(id, decision: .allow)
      #expect(await eventually { answers.count == count + 1 })
    }

    runtime.onWebsiteMediaDismissed?("leaves")
    #expect(runtime.resolved.isEmpty)
    for answer in answers { answer.resume(returning: true) }
    #expect(await eventually { runtime.resolved.count == 1 })
    #expect(runtime.resolved.first?.id == "stays")
    #expect(runtime.resolved.first?.accepted == true)
    #expect(await eventually { endedEarly == 1 })
    #expect(runtime.resolved.count == 1)
  }

  @Test func siteDataSettingsChangedEventNotifiesRuntimeCallback() {
    let runtime = ARCShaarRuntime()
    let profileID = UUID().uuidString
    let profiles = NSMutableDictionary()
    profiles[profileID] = NSValue(pointer: UnsafeMutableRawPointer(bitPattern: 1))
    runtime.setValue(profiles, forKey: "_shaarProfiles")

    var receivedProfiles: [String] = []
    runtime.onSiteSettingsChanged = { profile in receivedProfiles.append(profile) }

    func send(_ payload: [String: Any], profile: String = profileID.lowercased()) {
      let data = try! JSONSerialization.data(withJSONObject: payload)
      let profileBytes = Array(profile.utf8CString.dropLast())
      let selector = NSSelectorFromString("receiveEvent:")
      let method = class_getInstanceMethod(ARCShaarRuntime.self, selector)!
      typealias Receiver = @convention(c) (AnyObject, Selector, UnsafePointer<shaar_event>) -> Void
      let receive = unsafeBitCast(method_getImplementation(method), to: Receiver.self)
      data.withUnsafeBytes { bytes in
        profileBytes.withUnsafeBufferPointer { profileBuffer in
          var event = shaar_event()
          event.size = UInt32(MemoryLayout<shaar_event>.size)
          event.kind = SHAAR_EVENT_SITE_DATA
          event.profile_id = shaar_bytes(data: profileBuffer.baseAddress, size: profileBuffer.count)
          event.payload_json = shaar_bytes(
            data: bytes.baseAddress!.assumingMemoryBound(to: CChar.self), size: data.count)
          receive(runtime, selector, &event)
        }
      }
    }

    send(["schemaVersion": 1, "kind": "settingsChanged"])
    send(["schemaVersion": 2, "kind": "settingsChanged"])
    send(["schemaVersion": true, "kind": "settingsChanged"])
    send(["schemaVersion": 1, "kind": "clearCompleted"])
    send(["schemaVersion": 1, "kind": "settingsChanged"], profile: UUID().uuidString)
    #expect(receivedProfiles == [profileID])
  }

  @Test func notNowDismissesWhileBlockPersistsAndAutoBlocksFollowUpRequests() throws {
    final class RecordingDecisionRuntime: ARCChromiumRuntime {
      var resolved: [(String, String)] = []
      var persistedSettings: [(String, String, String)] = []

      override func resolveWebsitePermissionRequestID(
        _ requestID: String, decision: String, audioDeviceID: String?, videoDeviceID: String?
      ) {
        resolved.append((requestID, decision))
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
    let runtime = RecordingDecisionRuntime()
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

    // "Not now" dismisses without saving a block, so a subsequent request still prompts.
    runtime.onWebsiteMediaRequest?(makePayload("mic-1", ["microphone"]))
    #expect(store.sheet?.id == "permission-mic-1")
    store.resolveWebsitePermission("mic-1", decision: .dismiss)
    #expect(runtime.resolved.contains { $0.0 == "mic-1" && $0.1 == "dismiss" })
    #expect(runtime.persistedSettings.isEmpty)

    // Next request prompts again, and choosing "Block" persists "block" and stops re-prompting.
    runtime.onWebsiteMediaRequest?(makePayload("mic-2", ["microphone"]))
    #expect(store.sheet?.id == "permission-mic-2")
    store.resolveWebsitePermission("mic-2", decision: .block)
    #expect(runtime.resolved.contains { $0.0 == "mic-2" && $0.1 == "block" })
    #expect(runtime.persistedSettings.contains { $0.0 == "microphone" && $0.1 == "block" })

    runtime.onWebsiteMediaRequest?(makePayload("mic-3", ["microphone"]))
    #expect(store.sheet == nil)
    #expect(runtime.resolved.contains { $0.0 == "mic-3" && $0.1 == "block" })
  }

  @Test func blockInPrivateWindowDoesNotPersistSiteSetting() throws {
    final class RecordingDecisionRuntime: ARCChromiumRuntime {
      var resolved: [(String, String)] = []
      var persistedSettings: [(String, String, String)] = []

      override func resolveWebsitePermissionRequestID(
        _ requestID: String, decision: String, audioDeviceID: String?, videoDeviceID: String?
      ) {
        resolved.append((requestID, decision))
      }

      override func setSiteSetting(
        _ type: String, value: String, origin: String, profileID: String,
        completion: @escaping @MainActor (Error?) -> Void
      ) {
        persistedSettings.append((type, value, origin))
        completion(nil)
      }
    }

    let first = UUID()
    let session = try BrowserSession.privateWindow(sourceProfileID: UUID(), firstTabID: first)
    let store = BrowserStore(privateSession: session)
    store.perform(.open(URL(string: "https://meet.google.com/private")!))
    let tab = try #require(store.session.selectedPage?.tab)
    let profileID = store.session.selectedSpace.profileID
    let runtime = RecordingDecisionRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(events: events, store: store)
    defer { engine.suspensionTask?.cancel() }
    engine.memoryPressureSource?.cancel()
    engine.memoryPressureSource = nil
    engine.reconcile()
    _ = events.router.bindTab(tab.id.uuidString, windowID: engine.windowID)

    let payload: [String: Any] = [
      "schemaVersion": 1,
      "kind": "websiteMediaRequested",
      "id": "priv-mic-1",
      "windowID": engine.windowID,
      "profileID": profileID.uuidString,
      "tabID": tab.id.uuidString,
      "pageURL": tab.url.absoluteString,
      "origin": "https://meet.google.com",
      "permissions": ["microphone"],
    ]
    runtime.onWebsiteMediaRequest?(payload)
    #expect(store.sheet?.id == "permission-priv-mic-1")
    store.resolveWebsitePermission("priv-mic-1", decision: .block)
    #expect(runtime.resolved.contains { $0.0 == "priv-mic-1" && $0.1 == "block" })
    #expect(runtime.persistedSettings.isEmpty)
  }

  @Test func staleBlockIsDowngradedToDismiss() throws {
    let store = store()
    let request = try request(store, id: "stale-block")
    var decisions: [WebsitePermissionDecision] = []
    store.onWebsitePermissionDecision = { _, decision in decisions.append(decision) }
    #expect(store.requestWebsitePermission(request))
    store.cycleSpace(by: 1)
    store.resolveWebsitePermission(request.id, decision: .block)
    #expect(decisions == [.dismiss])
    #expect(store.websitePermissionRequests.isEmpty)
  }

  @Test func permissionDecisionPayloadGatesDecisionOnABIMinor27() {
    let dismissNew = ARCWebsitePermissionDecisionPayload("p1", "dismiss", nil, nil, true, true)
    #expect(dismissNew["accepted"] as? Bool == false)
    #expect(dismissNew["decision"] as? String == "dismiss")

    let blockNew = ARCWebsitePermissionDecisionPayload("p2", "block", nil, nil, true, true)
    #expect(blockNew["accepted"] as? Bool == false)
    #expect(blockNew["decision"] as? String == "block")

    let allowNew = ARCWebsitePermissionDecisionPayload("p3", "allow", "mic-1", nil, true, true)
    #expect(allowNew["accepted"] as? Bool == true)
    #expect(allowNew["decision"] as? String == "allow")
    #expect(allowNew["audioDeviceID"] as? String == "mic-1")

    let olderEngine = ARCWebsitePermissionDecisionPayload("p4", "block", nil, nil, true, false)
    #expect(olderEngine["accepted"] as? Bool == false)
    #expect(olderEngine["decision"] == nil)

    let unknown = ARCWebsitePermissionDecisionPayload("p5", "other", nil, nil, true, true)
    #expect(unknown["accepted"] as? Bool == false)
    #expect(unknown["decision"] as? String == "dismiss")
  }
}
