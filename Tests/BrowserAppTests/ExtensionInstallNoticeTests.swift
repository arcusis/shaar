// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import ObjectiveC
import ShaarEngineC
import Testing

@testable import ArcusisBrowser

private let extensionID = String(repeating: "a", count: 32)
private let storePage = URL(string: "https://chromewebstore.google.com/detail/example")!
private let failedNotice = "Couldn't start the installation. Try again."

/// An Add to Chrome click either shows the consent sheet or says why nothing started.
@Suite @MainActor struct ExtensionInstallNoticeTests {
  // MARK: App

  @Test func requestWithoutAWindowIsDeclinedWithANotice() throws {
    let app = try InstallApp(bindsTab: false)
    app.request()
    #expect(app.runtime.decisions == ["request": false])
    #expect(app.engine.notice == failedNotice)
  }

  @Test func requestWithoutAnIDStillShowsTheNotice() throws {
    let app = try InstallApp()
    app.request(["requestId": nil])
    #expect(app.runtime.decisions.isEmpty)
    #expect(app.engine.notice == failedNotice)
  }

  @Test func unreadableRequestIsDeclinedWithANotice() throws {
    let app = try InstallApp()
    app.request(["type": "unknown"])
    #expect(app.runtime.decisions == ["request": false])
    #expect(app.engine.notice == failedNotice)
  }

  @Test func requestFromAPageTheUserLeftIsDeclinedWithANotice() throws {
    let app = try InstallApp()
    app.request(["sourceURL": "https://chromewebstore.google.com/detail/other"])
    #expect(app.runtime.decisions == ["request": false])
    #expect(app.engine.notice == failedNotice)
    #expect(app.store.sheet == nil)
  }

  @Test func successfulRetryClearsTheNotice() throws {
    let app = try InstallApp()
    app.request(["requestId": "first", "type": "unknown"])
    app.request(["requestId": "second"])
    #expect(app.engine.notice == nil)
    #expect(app.store.sheet?.id == "install-second")
    #expect(app.runtime.decisions == ["first": false])
  }

  @Test func requestBehindAnotherSheetIsAnnouncedAndThenShown() throws {
    let app = try InstallApp()
    app.store.spaceEditor = .create
    #expect(!app.store.installWaitsBehindSheet)
    app.request()
    #expect(app.store.spaceEditor == .create)
    #expect(app.store.installWaitsBehindSheet)

    app.store.sheet = nil
    app.store.sheetDidDismiss()
    #expect(app.store.sheet?.id == "install-request")
    #expect(!app.store.installWaitsBehindSheet)
    #expect(app.runtime.decisions.isEmpty)
  }

  @Test func engineDeclineShowsTheNoticeInItsWindow() throws {
    let app = try InstallApp()
    app.runtime.onInstallDeclined?(nil, "other-window", true)
    #expect(app.engine.notice == nil)
    app.runtime.onInstallDeclined?(nil, "window", true)
    #expect(app.engine.notice == failedNotice)
  }

  @Test func pageThatAsksWithoutAClickShowsNoNotice() throws {
    let app = try InstallApp()
    app.request()
    #expect(app.store.sheet?.id == "install-request")
    app.runtime.onInstallDeclined?("request", "window", false)
    app.runtime.onInstallDeclined?(nil, "window", false)
    #expect(app.engine.notice == nil)
    #expect(app.store.sheet == nil)
  }

  @Test func engineTimeoutClosesTheOpenQuestionWithoutAnsweringIt() throws {
    let app = try InstallApp()
    app.request()
    app.runtime.onInstallDeclined?("request", "window", true)
    #expect(app.store.sheet == nil)
    #expect(app.store.installationRequests.isEmpty)
    #expect(app.engine.notice == failedNotice)
    #expect(app.runtime.decisions.isEmpty)
  }

  @Test func engineTimeoutRemovesAQuestionBehindAnotherSheet() throws {
    let app = try InstallApp()
    app.store.spaceEditor = .create
    app.request()
    app.runtime.onInstallDeclined?("request", "window", true)
    #expect(app.store.spaceEditor == .create)
    #expect(!app.store.installWaitsBehindSheet)
    #expect(app.runtime.decisions.isEmpty)
  }

  /// The user presses Allow, but the page has changed and the engine does not install.
  @Test func engineRefusalAfterApprovalShowsTheNotice() throws {
    let app = try InstallApp()
    app.request()
    app.store.resolveInstallation("request", accepted: true)
    app.runtime.onInstallDeclined?("request", "window", true)
    #expect(app.runtime.decisions == ["request": true])
    #expect(app.store.sheet == nil)
    #expect(app.engine.notice == failedNotice)
  }

  /// An engine before ABI minor 30 sends no decline, so an approval only answers the engine.
  @Test func approvalWithoutADeclineShowsNoNotice() throws {
    let app = try InstallApp()
    app.request()
    #expect(app.store.sheet?.id == "install-request")
    app.store.resolveInstallation("request", accepted: true)
    #expect(app.runtime.decisions == ["request": true])
    #expect(app.store.sheet == nil)
    #expect(app.engine.notice == nil)
  }

  // MARK: Bridge

  @Test(arguments: [
    ["type": "unknown"], ["id": "short"], ["name": ""], ["version": ""],
    ["sourceURL": "file:///tmp/page"], ["permissions": "all"],
  ])
  func bridgeDeclinesUnusableDetailsWithANotice(change: [String: String]) throws {
    let bridge = try InstallBridge()
    try bridge.send(change)
    #expect(bridge.runtime.submissions == [.decline("request", profileID: bridge.profileID)])
    #expect(bridge.notices == [failedNotice])
    #expect(bridge.received == 0)
  }

  @Test(arguments: [("other-tab", "window"), ("tab", "other-window")])
  func bridgeDeclinesARequestItCannotRoute(tabID: String, windowID: String) throws {
    let bridge = try InstallBridge()
    try bridge.send(tabID: tabID, windowID: windowID)
    #expect(bridge.runtime.submissions == [.decline("request", profileID: bridge.profileID)])
    #expect(bridge.notices == [failedNotice])
    #expect(bridge.received == 0)
  }

  @Test func bridgeReportsARequestItCannotAnswer() throws {
    let bridge = try InstallBridge()
    try bridge.send(["requestId": ""])
    #expect(bridge.runtime.submissions.isEmpty)
    #expect(bridge.notices == [failedNotice])
  }

  @Test func bridgeKeepsAskingWhenARequestRepeats() throws {
    let bridge = try InstallBridge()
    try bridge.send()
    try bridge.send()
    #expect(bridge.received == 1)
    #expect(bridge.runtime.submissions.isEmpty)
    #expect(bridge.notices.isEmpty)
  }

  @Test(arguments: [true, false])
  func bridgeForwardsAnEngineDecline(userGesture: Bool) throws {
    let bridge = try InstallBridge()
    try bridge.sendDecline(["userGesture": userGesture])
    #expect(bridge.declines == [Decline(requestID: nil, userGesture: userGesture)])
    #expect(bridge.notices.isEmpty)
    #expect(bridge.runtime.submissions.isEmpty)
  }

  /// Every kind of extension event that engines before ABI minor 30 send.
  @Test(arguments: ["installRequested", "installCompleted", "installFailed"])
  func bridgeReadsNoDeclineInEventsOfEarlierEngines(kind: String) throws {
    let bridge = try InstallBridge()
    try bridge.send(["kind": kind, "reason": "timedOut"])
    #expect(bridge.declines.isEmpty)
    #expect(bridge.runtime.submissions.isEmpty)
    #expect(bridge.received == (kind == "installRequested" ? 1 : 0))
  }

  @Test func bridgeForgetsARequestTheEngineEnded() throws {
    let bridge = try InstallBridge()
    try bridge.send()
    try bridge.sendDecline(["requestId": "request", "reason": "timedOut"])
    #expect(bridge.declines == [Decline(requestID: "request", userGesture: true)])
    // The same ID is a new question now, not a repeat of an open one.
    try bridge.send()
    #expect(bridge.received == 2)
  }

  @Test func bridgeIgnoresAnUnusableDecline() throws {
    let bridge = try InstallBridge()
    try bridge.sendDecline(["schemaVersion": 2])
    try bridge.sendDecline(["userGesture": "yes"])
    try bridge.sendDecline(["requestId": 7])
    try bridge.sendDecline(tabID: "other-tab")
    try bridge.sendDecline(windowID: "other-window")
    #expect(bridge.declines.isEmpty)
    try bridge.sendDecline()
    #expect(bridge.declines.count == 1)
  }

  // MARK: Text

  @Test(arguments: [
    ("Shell", failedNotice), ("Bridge", failedNotice),
    ("Shell", "An extension is waiting for your approval. It appears when you finish here."),
  ])
  func noticesAreTranslated(table: String, text: String) {
    #expect(BrowserLocalization.string(text, table: table, language: .english) == text)
    #expect(BrowserLocalization.string(text, table: table, language: .hebrew) != text)
  }
}

/// One browser window on a Web Store page, with the runtime's install answers recorded.
@MainActor
private struct InstallApp {
  let runtime = DecisionRuntime()
  let events: BrowserRuntimeEvents
  let store = BrowserStore()
  let engine: BrowserEngine
  private let details: [String: Any]

  init(bindsTab: Bool = true) throws {
    store.perform(.open(storePage))
    let tabID = try #require(store.session.selectedPage?.tab.id).uuidString
    events = BrowserRuntimeEvents(runtime: runtime)
    engine = try BrowserEngine(events: events, windowID: "window", store: store)
    if bindsTab { #expect(events.router.bindTab(tabID, windowID: "window")) }
    details = [
      "requestId": "request", "type": "install", "id": extensionID, "name": "Example",
      "version": "1.0", "sourceURL": storePage.absoluteString, "tabID": tabID,
      "profileID": store.session.selectedSpace.profileID.uuidString, "windowID": "window",
    ]
  }

  func request(_ changes: [String: String?] = [:]) {
    var payload = details
    for (key, value) in changes { payload[key] = value }
    runtime.onInstallRequest?(payload)
  }
}

private final class DecisionRuntime: ARCShaarRuntime {
  var decisions: [String: Bool] = [:]

  override func resolveInstallRequestID(_ requestID: String, accepted: Bool) {
    decisions[requestID] = accepted
  }
}

private struct Decline: Equatable {
  let requestID: String?
  let userGesture: Bool
}

/// The real bridge with one known tab. Engine submissions are recorded instead of sent.
@MainActor
private final class InstallBridge {
  let runtime = SubmissionRuntime()
  let profileID = UUID().uuidString
  private(set) var notices: [String] = []
  private(set) var received = 0
  private(set) var declines: [Decline] = []

  init() throws {
    let handle = NSValue(pointer: UnsafeMutableRawPointer(bitPattern: 0x101)!)
    try set("_shaarProfiles", [profileID: handle])
    try set("_shaarWindows", ["window": handle])
    try set("_shaarTabs", ["tab": handle])
    try set("_shaarTabProfiles", ["tab": profileID])
    try set("_shaarTabWindows", ["tab": "window"])
    try set("_shaarInstallRequests", [:])
    runtime.onNotice = { [unowned self] in notices.append($0) }
    runtime.onInstallRequest = { [unowned self] _ in received += 1 }
    runtime.onInstallDeclined = { [unowned self] requestID, _, userGesture in
      declines.append(Decline(requestID: requestID, userGesture: userGesture))
    }
  }

  func send(
    _ changes: [String: String] = [:], tabID: String = "tab", windowID: String = "window"
  ) throws {
    let details = [
      "kind": "installRequested", "requestId": "request", "type": "install", "id": extensionID,
      "name": "Example", "version": "1.0", "sourceURL": storePage.absoluteString,
    ]
    var payload: [String: Any] = details.merging(changes) { $1 }
    payload["schemaVersion"] = 1
    try deliver(payload, tabID: tabID, windowID: windowID)
  }

  func sendDecline(
    _ changes: [String: Any] = [:], tabID: String = "tab", windowID: String = "window"
  ) throws {
    let details: [String: Any] = [
      "kind": "installDeclined", "schemaVersion": 1, "reason": "pageNotAllowed",
      "userGesture": true,
    ]
    try deliver(details.merging(changes) { $1 }, tabID: tabID, windowID: windowID)
  }

  private func deliver(_ payload: [String: Any], tabID: String, windowID: String) throws {
    let json = String(
      decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
    withBytes(json) { json in
      withBytes(profileID.lowercased()) { profile in
        withBytes(tabID) { tab in
          withBytes(windowID) { window in
            var event = shaar_event()
            event.size = UInt32(MemoryLayout<shaar_event>.size)
            event.kind = SHAAR_EVENT_EXTENSION
            event.profile_id = profile
            event.tab_id = tab
            event.window_id = window
            event.payload_json = json
            receive(&event)
          }
        }
      }
    }
  }

  private func withBytes(_ text: String, _ body: (shaar_bytes) -> Void) {
    text.withCString { body(shaar_bytes(data: $0, size: text.utf8.count)) }
  }

  private func receive(_ event: UnsafePointer<shaar_event>) {
    let selector = NSSelectorFromString("receiveEvent:")
    let method = class_getInstanceMethod(ARCShaarRuntime.self, selector)!
    typealias Receiver = @convention(c) (AnyObject, Selector, UnsafePointer<shaar_event>) -> Void
    unsafeBitCast(method_getImplementation(method), to: Receiver.self)(runtime, selector, event)
  }

  private func set(_ name: String, _ value: [String: Any]) throws {
    let ivar = try #require(class_getInstanceVariable(ARCShaarRuntime.self, name))
    object_setIvar(runtime, ivar, NSMutableDictionary(dictionary: value))
  }
}

private struct Submission: Equatable {
  let operation: UInt32
  let profileID: String?
  let tabID: String?
  let allowsProfileOnly: Bool
  let requestID: String?
  let accepted: Bool?

  /// The engine finds the request by ID, so a decline works even when the tab is unknown.
  static func decline(_ requestID: String, profileID: String) -> Submission {
    Submission(
      operation: SHAAR_OP_EXTENSION_INSTALL_DECISION.rawValue, profileID: profileID, tabID: nil,
      allowsProfileOnly: true, requestID: requestID, accepted: false)
  }
}

private final class SubmissionRuntime: ARCShaarRuntime, @unchecked Sendable {
  var submissions: [Submission] = []

  private static let recordSubmissions: Void = {
    let selector = NSSelectorFromString(
      "shaarSubmitExtensionOperation:profileID:tabID:allowsProfileOnly:payload:completion:")
    let method = class_getInstanceMethod(ARCShaarRuntime.self, selector)!
    let record:
      @convention(block) (
        SubmissionRuntime, UInt32, NSString?, NSString?, ObjCBool, NSDictionary?, AnyObject?
      ) -> ObjCBool = { runtime, operation, profileID, tabID, allowsProfileOnly, payload, _ in
        runtime.submissions.append(
          Submission(
            operation: operation, profileID: profileID as String?, tabID: tabID as String?,
            allowsProfileOnly: allowsProfileOnly.boolValue,
            requestID: payload?["consentRequestId"] as? String,
            accepted: payload?["accepted"] as? Bool))
        return true
      }
    class_addMethod(
      SubmissionRuntime.self, selector, imp_implementationWithBlock(record),
      method_getTypeEncoding(method))
  }()

  override init() {
    _ = Self.recordSubmissions
    super.init()
  }
}
