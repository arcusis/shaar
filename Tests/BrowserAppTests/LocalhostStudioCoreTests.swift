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
struct LocalhostStudioCoreTests {
  private let target = TabPanelLeaseCenter.Target(
    tabID: "tab", profileID: "profile", windowID: "window")

  @Test func overlappingSubscribersShareOneOpenAndOnlyLastReleaseCloses() async throws {
    let runtime = PanelLeaseRuntime()
    let center = TabPanelLeaseCenter(runtime: runtime)
    var firstEvents = 0
    var secondEvents = 0
    let first = center.subscribe(to: target) { _ in firstEvents += 1 }
    let second = center.subscribe(to: target) { _ in secondEvents += 1 }
    let id = try await first.ready()
    #expect(try await second.ready() == id)
    #expect(runtime.operations == [.open])
    try runtime.emit(leaseID: id, profile: "other")
    try runtime.emit(leaseID: id, window: "other")
    try runtime.emit(leaseID: id + 1)
    #expect(firstEvents == 0 && secondEvents == 0)
    try runtime.emit(leaseID: id)
    first.cancel()
    first.cancel()
    try runtime.emit(leaseID: id)
    #expect(firstEvents == 1 && secondEvents == 2)
    #expect(runtime.operations == [.open])
    second.cancel()
    #expect(runtime.operations == [.open, .close])
    #expect(runtime.closed == [id])

    let third = center.subscribe(to: target) { _ in }
    #expect(try await third.ready() != id)
    third.cancel()
    #expect(runtime.operations == [.open, .close, .open, .close])
  }

  @Test func lateSubscribersReplayOnlyRecentConsoleInCurrentDocument() async throws {
    let runtime = PanelLeaseRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let center = events.panelLeases
    let host = center.subscribe(to: target) { _ in }
    let id = try await host.ready()
    for index in 0...300 { try runtime.emit(leaseID: id, text: String(index)) }
    try runtime.emit(leaseID: id, kind: 4)
    runtime.onDocumentCommitted?("tab", "profile", true)
    var replay: [String] = []
    let listener = center.subscribe(to: target, replayConsole: true) {
      replay.append($0.details.text ?? "")
    }
    #expect(replay == (1...300).map(String.init))
    listener.cancel()
    runtime.onDocumentCommitted?("tab", "profile", false)
    let fresh = center.subscribe(to: target, replayConsole: true) { _ in
      Issue.record("Replayed a prior document")
    }
    fresh.cancel()
    host.cancel()
    #expect(runtime.operations == [.open, .close])
  }

  @Test func rendererLossAndTabCloseInvalidateOnlyMatchingTokens() async throws {
    let runtime = PanelLeaseRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let center = events.panelLeases
    let old = center.subscribe(to: target) { _ in Issue.record("Expired token") }
    let oldID = try await old.ready()
    runtime.onRendererGone?("tab", "other", "crashed", 5)
    runtime.onTabClosed?("tab", "other")
    #expect(old.isValid)
    runtime.onRendererGone?("tab", "profile", "crashed", 5)
    #expect(!old.isValid)
    await #expect(throws: CancellationError.self) { try await old.ready() }
    var delivered = 0
    let fresh = center.subscribe(to: target) { _ in delivered += 1 }
    let newID = try await fresh.ready()
    #expect(newID != oldID)
    old.cancel()
    try runtime.emit(leaseID: oldID)
    try runtime.emit(leaseID: newID)
    #expect(delivered == 1)
    runtime.onTabClosed?("tab", "window")
    #expect(!fresh.isValid)
    #expect(runtime.closed == [oldID, newID])
  }

  @Test func releaseDuringOpenClosesLateReplyOnce() async throws {
    let runtime = PanelLeaseRuntime()
    let center = TabPanelLeaseCenter(runtime: runtime)
    let lease = center.subscribe(to: target) { _ in Issue.record("Cancelled subscription") }
    runtime.onOpen = { lease.cancel() }
    await #expect(throws: CancellationError.self) { try await lease.ready() }
    #expect(runtime.closed == [1])
  }

  @Test func openFailureCanRetryAndReplayUsesOnlyMatchingLease() async throws {
    let runtime = PanelLeaseRuntime()
    let center = TabPanelLeaseCenter(runtime: runtime)
    runtime.failOpen = true
    var events = 0
    let lease = center.subscribe(to: target) { _ in events += 1 }
    await #expect(throws: (any Error).self) { try await lease.ready() }
    runtime.failOpen = false
    runtime.onOpen = { [weak runtime] in
      try? runtime?.emit(leaseID: 1)
      try? runtime?.emit(leaseID: 2)
    }
    #expect(try await lease.ready() == 1)
    #expect(events == 1)
    lease.cancel()
    #expect(runtime.closed == [1])
  }

  @Test func developmentNavigationSubscribesOnceAndReleasesOnExit() async throws {
    let runtime = PanelLeaseRuntime()
    let url = try #require(URL(string: "http://localhost:3000"))
    var session = BrowserSession.fresh()
    let opened = session.open(url)
    let id = try #require(opened)
    let store = BrowserStore(session: session)
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "window", store: store)
    defer { engine.suspensionTask?.cancel() }
    engine.updateDevelopmentPage(tabID: id, url: url, loading: true)
    engine.updateDevelopmentPage(tabID: id, url: url, loading: true)
    let state = try #require(engine.localhostErrorPills[id])
    let lease = try #require(state.lease)
    let recording = try await lease.ready()
    #expect(runtime.operations == [.open])
    try runtime.emit(leaseID: recording, tab: id.uuidString, profile: lease.target.profileID)
    #expect(state.count == 1)
    engine.updateDevelopmentPage(
      tabID: id, url: try #require(URL(string: "https://example.com")), loading: true)
    #expect(engine.localhostErrorPills[id] == nil)
    #expect(runtime.closed == [recording])
  }

  @Test func errorsRespectDismissalAndDocumentLifetime() throws {
    let state = LocalhostErrorPillState()
    state.receive(try event(1, ["level": "error", "text": "handled"]))
    state.receive(try event(5, ["status": 503, "url": "https://example.com/api"]))
    state.receive(try event(5, ["status": 404, "url": "http://localhost/api"]))
    #expect(state.count == 1)
    state.receive(try event(2, ["text": "Uncaught"]))
    #expect(state.count == 2)
    state.dismiss()
    #expect(state.count == 0)
    state.receive(try event(2, ["text": "Uncaught"]))
    state.receive(try event(5, ["status": 503, "url": "http://localhost/api"]))
    #expect(state.count == 2)
    state.receive(try event(4, ["requestID": "stale", "url": "http://localhost/api"]))
    state.reset()
    state.receive(try event(7, ["requestID": "stale"]))
    #expect(state.count == 0)
  }

  @Test func failedRequestsNeedLocalTargetAndOnlyCountOnce() throws {
    let state = LocalhostErrorPillState()
    for id in ["failed", "aborted", "done", "server", "redirect"] {
      state.receive(try event(4, ["requestID": id, "url": "http://app.localhost/api"]))
    }
    state.receive(try event(4, ["requestID": "redirect", "url": "https://example.com/api"]))
    state.receive(try event(5, ["requestID": "server", "status": 500]))
    state.receive(try event(6, ["requestID": "done"]))
    state.receive(try event(7, ["requestID": "aborted", "text": "net::ERR_ABORTED"]))
    for id in ["failed", "failed", "done", "server", "redirect", "unknown"] {
      state.receive(try event(7, ["requestID": id, "text": "net::ERR_CONNECTION_REFUSED"]))
    }
    #expect(state.count == 2)
  }

  @Test func inspectorConsumesPushWithoutWaitingForSnapshot() throws {
    let site = SiteControlTarget(
      tabID: UUID(), profileID: UUID(), url: URL(string: "http://localhost")!)
    let inspector = InspectorModel(target: site, engine: nil)
    let tools = InspectorPageToolsModel(
      inspector: inspector, developer: DeveloperPageModel(target: site, engine: nil))
    inspector.open()
    tools.start()
    defer { inspector.close() }
    let exception = try event(2, ["text": "uncaught"])
    tools.receive(exception)
    tools.receive(
      try event(
        4,
        [
          "requestID": "r", "url": "http://localhost/api?secret=private",
          "requestHeaders": [
            ["name": "Referer", "value": "https://other.test/?private"],
            ["name": "Authorization", "value": "[redacted]"],
          ],
        ]))
    tools.receive(try event(5, ["requestID": "r", "status": 503]))
    tools.receive(try event(6, ["requestID": "r", "encodedBytes": 70]))
    #expect(tools.console.first?.level == "error")
    #expect(tools.requests.first?.url == "http://localhost/api")
    #expect(tools.requests.first?.status == 503 && tools.requests.first?.bytes == 70)
    var snapshot: [String: Any] = [
      "resources": [["url": "http://localhost/api?secret=private"]]
    ]
    tools.addRecording(to: &snapshot, includeSensitiveHeaders: false)
    let report = try JSONSerialization.data(withJSONObject: snapshot)
    #expect(!String(decoding: report, as: UTF8.self).contains("private"))
    #expect((snapshot["network"] as? [[String: Any]])?.first?["status"] as? Int == 503)
    tools.addRecording(to: &snapshot, includeSensitiveHeaders: true)
    let network = try #require(snapshot["network"] as? [[String: Any]])
    let headers = try #require(network.first?["headers"] as? [[String: String]])
    #expect(headers.map { $0["value"] } == ["https://other.test/?private", "[redacted]"])
    tools.stop()
    tools.receive(exception)
    #expect(tools.console.isEmpty && tools.requests.isEmpty)
  }

  @Test func pillRendersInNarrowPagesWithReducedMotion() throws {
    let state = LocalhostErrorPillState()
    state.receive(try event(2, [:]))
    let size = CGSize(width: 230, height: 72)
    for direction in [LayoutDirection.leftToRight, .rightToLeft] {
      let view = LocalhostErrorPill(
        state: state, reduceMotion: true,
        language: direction == .leftToRight ? .english : .hebrew
      )
      .frame(width: size.width, height: size.height)
      .background(Color(nsColor: .windowBackgroundColor))
      .environment(\.layoutDirection, direction)
      let data = try VisualCapture.pngOffscreen(view, size: size)
      #expect(data.count > 512)
      if let directory = ProcessInfo.processInfo.environment["SHAAR_PILL_CAPTURE"] {
        let name = direction == .leftToRight ? "pill-ltr.png" : "pill-rtl.png"
        try data.write(to: URL(filePath: directory).appending(path: name))
      }
    }
    #expect(PanelsL10n.string("Local errors: %d", language: .hebrew) == "שגיאות מקומיות: %d")
  }

  private func event(_ kind: Int, _ data: [String: Any]) throws -> TabPanelEvent {
    let json = try JSONSerialization.data(withJSONObject: [
      "schemaVersion": 1, "eventID": kind, "leaseID": 1, "data": data,
    ])
    return try JSONDecoder().decode(TabPanelEvent.self, from: json)
  }
}

@MainActor
private final class PanelLeaseRuntime: ARCChromiumRuntime {
  enum Operation: Equatable { case open, close }

  private(set) var operations: [Operation] = []
  private var nextLeaseID = 0
  private(set) var closed: [Int] = []
  var failOpen = false
  var onOpen: (() -> Void)?

  override func pageRecordRequest(
    _ operation: ARCPageRecordOperation, payload: [String: Any], tabID: String,
    profileID: String, windowID: String,
    completion: @escaping @MainActor @Sendable ([String: Any]?, (any Error)?) -> Void
  ) {
    switch operation {
    case .open:
      operations.append(.open)
      if failOpen { return completion(nil, CocoaError(.featureUnsupported)) }
      nextLeaseID += 1
      onOpen?()
      onOpen = nil
      completion(["leaseID": nextLeaseID], nil)
    case .close:
      operations.append(.close)
      closed.append(payload["leaseID"] as? Int ?? -1)
      completion([:], nil)
    default:
      completion([:], nil)
    }
  }

  func emit(
    leaseID: Int, tab: String = "tab", profile: String = "profile", window: String = "window",
    kind: Int = 2, text: String = "uncaught"
  ) throws {
    let payload = try JSONSerialization.data(withJSONObject: [
      "schemaVersion": 1, "eventID": kind, "leaseID": leaseID, "data": ["text": text],
    ])
    onDevToolsPanelEvent?(tab, profile, window, payload, 1)
  }
}
