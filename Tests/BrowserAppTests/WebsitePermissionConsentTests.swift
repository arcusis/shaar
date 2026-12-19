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
