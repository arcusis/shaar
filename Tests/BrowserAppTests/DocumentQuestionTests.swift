// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

/// Questions of an engine that ends them together with the document that asks.
@Suite @MainActor
struct DocumentQuestionTests {
  private let call = URL(string: "https://meet.example/call")!
  private let frame = "0123456789abcdef0123456789abcdef"

  private func callStore() throws -> (store: BrowserStore, tab: BrowserTab) {
    let store = BrowserStore()
    store.perform(.open(call))
    return (store, try #require(store.session.selectedSpace.selectedTab))
  }

  private func show(_ tab: BrowserTab, in store: BrowserStore) {
    store.perform(.tab(space: store.session.selectedSpace.id, tab: tab.id))
  }

  private func payload(
    _ store: BrowserStore, tab: BrowserTab, id: String = UUID().uuidString,
    adding more: [String: Any] = [:]
  ) -> [String: Any] {
    let base: [String: Any] = [
      "schemaVersion": 1, "id": id, "tabID": tab.id.uuidString,
      "profileID": store.session.selectedSpace.profileID.uuidString,
      "pageURL": call.absoluteString, "origin": "https://meet.example", "frameID": frame,
      "boundToDocument": true,
    ]
    return base.merging(more) { $1 }
  }

  private func sharing(
    _ store: BrowserStore, tab: BrowserTab, adding more: [String: Any] = [:]
  ) throws -> DesktopCaptureRequest {
    try #require(DesktopCaptureRequest(payload: payload(store, tab: tab, adding: more)))
  }

  private func sources(
    _ request: DesktopCaptureRequest, in store: BrowserStore
  ) async -> [DesktopCaptureSource] {
    let picker = DesktopCapturePicker(
      request: request, store: store,
      hasScreenRecordingAccess: {
        Issue.record("The picker of macOS needs no access to the screen")
        return false
      },
      requestScreenRecordingAccess: { false })
    await picker.loadSources()
    return DesktopCaptureCatalog.allowedSources(
      DesktopCaptureCatalog.withSystemChoices(store.tabsToShare(for: request)), for: request)
  }

  @Test func sharingStaysOpenWhenTheCallChangesItsAddress() throws {
    let (store, tab) = try callStore()
    let request = try sharing(store, tab: tab)
    var answers: [String?] = []
    store.onDesktopCaptureDecision = { _, sourceID, _ in answers.append(sourceID) }
    #expect(store.requestDesktopCapture(request))
    store.setDesktopCaptureSources(["window"], for: request.id)

    store.nativeTabChanged(tab.id, url: URL(string: "https://meet.example/call/42")!, title: "Call")
    #expect(store.sheet?.id == request.sheetID)
    store.resolveDesktopCapture(request.id, sourceID: "window")
    #expect(answers == ["window"])
  }

  @Test func questionWaitsWhileAnotherTabIsInFront() throws {
    let (store, tab) = try callStore()
    let request = try sharing(store, tab: tab)
    var answers: [String?] = []
    store.onDesktopCaptureDecision = { _, sourceID, _ in answers.append(sourceID) }
    #expect(store.requestDesktopCapture(request))
    store.setDesktopCaptureSources(["screen"], for: request.id)

    store.perform(.open(URL(string: "https://other.example")!))
    #expect(store.sheet == nil && answers.isEmpty)
    #expect(store.canUseLibraryDrawer)
    store.resolveDesktopCapture(request.id, sourceID: "screen")
    #expect(answers == [nil])

    let second = try sharing(store, tab: tab)
    #expect(store.requestDesktopCapture(second))
    #expect(store.sheet == nil)
    show(tab, in: store)
    #expect(store.sheet?.id == second.sheetID)
    #expect(answers.count == 1)
  }

  @Test func questionEndsWithItsTab() throws {
    let (store, tab) = try callStore()
    let request = try sharing(store, tab: tab)
    var answers: [String?] = []
    store.onDesktopCaptureDecision = { _, sourceID, _ in answers.append(sourceID) }
    #expect(store.requestDesktopCapture(request))
    store.nativeTabClosed(tab.id)
    #expect(answers == [nil])
    #expect(store.sheet == nil && store.consentRequests.isEmpty)
  }

  @Test func sharingOfAFrameDoesNotDependOnAnEarlierQuestionOfThePage() throws {
    let (store, tab) = try callStore()
    store.rememberPermissionFrame(
      tab.id, frameID: "fedcba9876543210fedcba9876543210", origin: URL(string: "https://a.example"))
    #expect(store.requestDesktopCapture(try sharing(store, tab: tab)))
  }

  @Test func sheetOffersTabsAndThePickerOfMacOS() async throws {
    let (store, tab) = try callStore()
    store.perform(.open(URL(string: "https://slides.example")!))
    let slides = try #require(store.session.selectedSpace.selectedTab)
    show(tab, in: store)
    let request = try sharing(
      store, tab: tab, adding: ["systemPicker": true, "ownTab": "preferred"])
    #expect(
      await sources(request, in: store).map(\.id) == [
        "tab:\(tab.id.uuidString):0", "window", "screen", "tab:\(slides.id.uuidString):0",
      ])

    let withoutOwnTab = try sharing(
      store, tab: tab,
      adding: ["systemPicker": true, "ownTab": "excluded", "sourceTypes": ["window", "tab"]])
    #expect(
      await sources(withoutOwnTab, in: store).map(\.id) == [
        "window", "tab:\(slides.id.uuidString):0",
      ])
  }

  @Test func sleepingTabIsNotOffered() async throws {
    let (store, tab) = try callStore()
    store.perform(.open(URL(string: "https://slides.example")!))
    let slides = try #require(store.session.selectedSpace.selectedTab)
    show(tab, in: store)
    store.noteTabSleeping(slides.id)
    let request = try sharing(store, tab: tab, adding: ["systemPicker": true])
    #expect(
      await sources(request, in: store).map(\.id) == [
        "tab:\(tab.id.uuidString):0", "window", "screen",
      ])
  }

  @Test func smallWindowOffersTheTabsOfItsWindowButOfNoOtherProfile() async throws {
    let (small, tab) = try callStore()
    let main = BrowserStore(session: small.session)
    let (stranger, _) = try callStore()
    main.perform(.open(URL(string: "https://slides.example")!))
    let slides = try #require(main.session.selectedSpace.selectedTab)
    let request = try sharing(small, tab: tab, adding: ["systemPicker": true])
    let own = ["tab:\(tab.id.uuidString):0", "window", "screen"]

    small.storeWithMoreTabs = { [weak main] in main }
    #expect(
      await sources(request, in: small).map(\.id) == own + ["tab:\(slides.id.uuidString):0"])
    small.storeWithMoreTabs = { [weak stranger] in stranger }
    #expect(await sources(request, in: small).map(\.id) == own)
  }

  @Test func soundIsOfferedOnlyForATabAndWhenThePageAsks() throws {
    let (store, tab) = try callStore()
    let source = DesktopCaptureSource(id: "tab:\(tab.id.uuidString):0", name: "Call", kind: .tab)
    func offers(_ wants: Bool, _ sources: [DesktopCaptureSource]) throws -> Bool {
      DesktopCapturePickerContent(
        request: try sharing(store, tab: tab, adding: ["wantsSound": wants]), sources: sources,
        loading: false, error: nil, onSelect: { _ in }, onCancel: {}
      ).offersSound
    }
    #expect(try offers(true, [source]))
    #expect(try !offers(false, [source]))
    #expect(try !offers(true, []))

    var sound: Bool?
    store.onDesktopCaptureDecision = { _, _, sharesSound in sound = sharesSound }
    let request = try sharing(store, tab: tab)
    #expect(store.requestDesktopCapture(request))
    store.setDesktopCaptureSources([source.id], for: request.id)
    store.resolveDesktopCapture(request.id, sourceID: source.id, sharesSound: true)
    #expect(sound == true)
  }

  @Test func savedYesForTheCameraWaitsUntilTheTabIsInFront() throws {
    let page = try CallPage(self)
    defer { page.close() }
    let store = page.store

    page.askForCamera("first")
    store.nativeTabChanged(
      page.tab.id, url: URL(string: "https://meet.example/call/42")!, title: "Call")
    #expect(store.sheet != nil)
    store.resolveWebsitePermission("first", decision: .allow)
    #expect(page.runtime.cameraAnswers == ["first": true])

    store.perform(.open(URL(string: "https://other.example")!))
    page.askForCamera("second")
    page.askForCamera("gone")
    page.runtime.onWebsiteMediaDismissed?("gone")
    #expect(page.runtime.cameraAnswers == ["first": true] && store.sheet == nil)
    show(page.tab, in: store)
    page.engine.reconcile()
    #expect(page.runtime.cameraAnswers == ["first": true, "second": true])
    #expect(store.sheet == nil)
  }

  /// The engine takes a question back in a task of its own, so the next one can be here first.
  @Test func lateEndOfACameraQuestionLeavesTheNextOneOpen() throws {
    let page = try CallPage(self)
    defer { page.close() }
    page.askForCamera("first")
    page.askForCamera("second")
    page.runtime.onWebsiteMediaDismissed?("first")
    page.store.sheetDidDismiss()

    #expect(page.store.websitePermissionRequests.map(\.id) == ["second"])
    #expect(page.store.sheet != nil && page.runtime.cameraAnswers.isEmpty)
    page.store.resolveWebsitePermission("second", decision: .allow)
    #expect(page.runtime.cameraAnswers == ["second": true])
  }

  @Test func lateEndOfASharingQuestionLeavesTheNextOneOpen() throws {
    let page = try CallPage(self)
    defer { page.close() }
    let (first, second) = (UUID().uuidString, UUID().uuidString)
    page.askToShare(first)
    page.askToShare(second)
    page.runtime.onDesktopCaptureDismissed?(first)
    page.store.sheetDidDismiss()

    #expect(page.store.sheet?.id == "desktop-capture-\(second)")
    #expect(page.runtime.sharingAnswers.isEmpty)
    page.store.setDesktopCaptureSources(["screen"], for: second)
    page.store.resolveDesktopCapture(second, sourceID: "screen")
    #expect(page.runtime.sharingAnswers == [second: "screen"])
  }

  /// A page with an engine whose answers the tests can read.
  @MainActor
  private struct CallPage {
    let tests: DocumentQuestionTests
    let store: BrowserStore
    let tab: BrowserTab
    let runtime = CallRuntime()
    let events: BrowserRuntimeEvents
    let engine: BrowserEngine

    init(_ tests: DocumentQuestionTests) throws {
      self.tests = tests
      (store, tab) = try tests.callStore()
      events = BrowserRuntimeEvents(runtime: runtime)
      engine = try BrowserEngine(events: events, store: store)
      engine.memoryPressureSource?.cancel()
      engine.memoryPressureSource = nil
      engine.reconcile()
      _ = events.router.bindTab(tab.id.uuidString, windowID: engine.windowID)
    }

    func close() { engine.suspensionTask?.cancel() }

    func askForCamera(_ id: String) {
      runtime.onWebsiteMediaRequest?(
        payload(id, adding: ["kind": "websiteMediaRequested", "permissions": ["camera"]]))
    }

    func askToShare(_ id: String) { runtime.onDesktopCaptureRequest?(payload(id)) }

    private func payload(_ id: String, adding more: [String: Any] = [:]) -> [String: Any] {
      tests.payload(store, tab: tab, id: id, adding: more)
        .merging(["windowID": engine.windowID]) { $1 }
    }
  }
}

private final class CallRuntime: ARCChromiumRuntime {
  var cameraAnswers: [String: Bool] = [:]
  var sharingAnswers: [String: String?] = [:]

  override func resolveWebsitePermissionRequestID(
    _ requestID: String, decision: String, audioDeviceID: String?, videoDeviceID: String?
  ) {
    cameraAnswers[requestID] = decision == "allow"
  }

  override func resolveDesktopCaptureRequestID(
    _ requestID: String, sourceID: String?, sharesSound: Bool
  ) {
    sharingAnswers[requestID] = sourceID
  }
}
