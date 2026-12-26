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

  private func cameraRequest(
    _ store: BrowserStore, tab: BrowserTab
  ) throws -> WebsitePermissionRequest {
    try #require(
      WebsitePermissionRequest(
        id: UUID().uuidString, profileID: store.session.selectedSpace.profileID, tabID: tab.id,
        pageURL: call, requestingOrigin: URL(string: "https://meet.example")!, kinds: [.camera],
        isBoundToDocument: true))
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

  @Test func waitingQuestionsOfOtherTabsLeaveTheTabInFrontItsPlace() throws {
    let (store, tab) = try callStore()
    store.perform(.open(URL(string: "https://other.example")!))
    let front = try #require(store.session.selectedSpace.selectedTab)
    store.showCommand()
    for _ in 0..<10 { #expect(store.requestDesktopCapture(try sharing(store, tab: tab))) }
    #expect(!store.requestDesktopCapture(try sharing(store, tab: tab)))
    #expect(store.sheet == nil && store.commandIsOpen)

    let request = try sharing(store, tab: front)
    #expect(store.requestDesktopCapture(request))
    #expect(store.sheet?.id == request.sheetID && !store.commandIsOpen)
  }

  @Test func earlyClickIsNoYes() throws {
    let (store, tab) = try callStore()
    var time = ContinuousClock.now
    store.now = { time }
    var sharing: [String?] = []
    var camera: [WebsitePermissionDecision] = []
    store.onDesktopCaptureDecision = { _, sourceID, _ in sharing.append(sourceID) }
    store.onWebsitePermissionDecision = { _, decision in camera.append(decision) }

    let share = try self.sharing(store, tab: tab)
    #expect(store.requestDesktopCapture(share))
    store.setDesktopCaptureSources(["screen"], for: share.id)
    let picker = DesktopCapturePicker(request: share, store: store).pickerContent
    picker.onSelect("screen")
    time += .milliseconds(499)
    picker.onSelect("screen")
    #expect(sharing.isEmpty && store.sheet?.id == share.sheetID)

    store.perform(.open(URL(string: "https://other.example")!))
    time += .seconds(5)
    show(tab, in: store)
    picker.onSelect("screen")
    #expect(sharing.isEmpty)
    time += .milliseconds(500)
    store.consentDidAppear()
    picker.onSelect("screen")
    #expect(sharing.isEmpty)
    time += .milliseconds(500)
    picker.onSelect("screen")
    #expect(sharing == ["screen"])

    let request = try cameraRequest(store, tab: tab)
    #expect(store.requestWebsitePermission(request))
    let sheet = WebsitePermissionConsent(store: store, request: request)
    sheet.resolve(.allow)
    sheet.resolve(.block)
    #expect(camera.isEmpty && store.sheet != nil)
    time += .milliseconds(500)
    sheet.resolve(.allow)
    #expect(camera == [.allow])
  }

  @Test func noCountsAtOnce() throws {
    let (store, tab) = try callStore()
    let time = ContinuousClock.now
    store.now = { time }
    var answers = 0
    store.onDesktopCaptureDecision = { _, sourceID, _ in if sourceID == nil { answers += 1 } }
    store.onWebsitePermissionDecision = { _, decision in if decision == .dismiss { answers += 1 } }
    let share = try sharing(store, tab: tab)
    #expect(store.requestDesktopCapture(share))
    DesktopCapturePicker(request: share, store: store).pickerContent.onCancel()
    let camera = try cameraRequest(store, tab: tab)
    #expect(store.requestWebsitePermission(camera))
    WebsitePermissionConsent(store: store, request: camera).resolve(.dismiss)
    #expect(answers == 2 && store.sheet == nil)
  }

  /// The store may already show the next question, which a sheet that closes itself would refuse.
  @Test(arguments: [
    "WebsitePermissionConsent", "ExtensionConsent", "ExternalAppConsent", "HTTPAuthSheet",
    "DeviceChooser",
  ])
  func onlyTheStoreClosesAQuestion(sheet: String) throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent()
    let source = root.appending(path: "../../Sources/ArcusisBrowser/\(sheet).swift")
    #expect(try !String(contentsOf: source, encoding: .utf8).contains("dismiss()"))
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

  @Test func locationQuestionOfAnotherSpaceWaitsUntilItsTabIsInFront() throws {
    let page = try CallPage(self)
    defer { page.close() }
    let store = page.store
    let space = store.session.selectedSpace.id
    let profile = store.session.selectedSpace.profileID
    #expect(store.createSpace(name: "Other", sharingProfile: profile, tint: .forest))
    #expect(store.session.selectedSpace.id != space)

    page.askForLocation("waits")
    page.engine.reconcile()
    #expect(store.sheet == nil && page.engine.notice == nil && page.runtime.answers.isEmpty)
    store.perform(.tab(space: space, tab: page.tab.id))
    page.engine.reconcile()
    #expect(store.sheet?.id == "permission-waits")
    store.resolveWebsitePermission("waits", decision: .allow)
    #expect(page.runtime.answers == ["waits": "allow"])
  }

  @Test(arguments: ["notifications", "location", "loopbackNetwork", "localNetwork"])
  func questionBelongsToTheProfileOfTheHiddenTab(kind: String) throws {
    let page = try CallPage(self)
    defer { page.close() }
    let store = page.store
    let owner = store.session.selectedSpace
    let request = payload(
      store, tab: page.tab, id: "away",
      adding: [
        "windowID": page.engine.windowID, "kind": "websitePermissionRequested",
        "permissions": [kind],
      ])
    try #require(store.createSpace(name: "Other", sharingProfile: nil, tint: .forest))
    #expect(store.session.selectedSpace.profileID != owner.profileID)
    page.runtime.onWebsiteMediaRequest?(request)
    page.engine.reconcile()
    #expect(store.sheet == nil && page.runtime.answers.isEmpty && page.engine.notice == nil)

    store.perform(.tab(space: owner.id, tab: page.tab.id))
    page.engine.reconcile()
    #expect(store.sheet?.id == "permission-away")
    #expect(store.websitePermissionRequests.first?.profileID == owner.profileID)
    page.runtime.onWebsiteMediaDismissed?("away")
    #expect(store.sheet == nil && page.runtime.answers.isEmpty)
  }

  @Test func closingAnUnseenQuestionInAnotherProfileSendsNoRefusal() throws {
    let page = try CallPage(self)
    defer { page.close() }
    let store = page.store
    let request = payload(
      store, tab: page.tab, id: "unseen",
      adding: [
        "windowID": page.engine.windowID, "kind": "websitePermissionRequested",
        "permissions": ["notifications"],
      ])
    try #require(store.createSpace(name: "Other", sharingProfile: nil, tint: .forest))
    page.runtime.onWebsiteMediaRequest?(request)
    #expect(page.events.router.owns(.media, id: "unseen"))
    store.nativeTabClosed(page.tab.id)
    page.engine.reconcile()
    #expect(store.sheet == nil && store.websitePermissionRequests.isEmpty)
    #expect(page.runtime.answers.isEmpty)
    #expect(!page.events.router.owns(.media, id: "unseen"))
    page.runtime.onWebsiteMediaDismissed?("unseen")
    #expect(page.runtime.answers.isEmpty)
  }

  @Test func eachKindOfQuestionIsBoundToItsDocumentFromItsOwnEngineOn() {
    let camera = "websiteMediaRequested"
    let location = "websitePermissionRequested"
    #expect(!ARCWebsiteQuestionIsBoundToDocument(camera, 31))
    #expect(ARCWebsiteQuestionIsBoundToDocument(camera, 32))
    #expect(!ARCWebsiteQuestionIsBoundToDocument(location, 32))
    #expect(ARCWebsiteQuestionIsBoundToDocument(location, 33))
  }

  @Test func hiddenCameraQuestionEndsWhenItsTabLeaves() throws {
    let page = try CallPage(self)
    defer { page.close() }
    let store = page.store
    store.perform(.open(URL(string: "https://other.example")!))
    let front = try #require(store.session.selectedSpace.selectedTab)
    page.engine.extensionPanel = .list(
      profileID: store.session.selectedSpace.profileID, tabID: front.id)
    page.askForCamera("hidden")
    #expect(page.engine.extensionPanel != nil)
    page.engine.reconcile()
    #expect(page.runtime.cameraAnswers.isEmpty)

    store.nativeTabClosed(page.tab.id)
    page.engine.reconcile()
    #expect(page.runtime.cameraAnswers == ["hidden": false])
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

    func askForLocation(_ id: String) {
      runtime.onWebsiteMediaRequest?(
        payload(id, adding: ["kind": "websitePermissionRequested", "permissions": ["location"]]))
    }

    func askToShare(_ id: String) { runtime.onDesktopCaptureRequest?(payload(id)) }

    private func payload(_ id: String, adding more: [String: Any] = [:]) -> [String: Any] {
      tests.payload(store, tab: tab, id: id, adding: more)
        .merging(["windowID": engine.windowID]) { $1 }
    }
  }
}

private final class CallRuntime: ARCChromiumRuntime {
  var answers: [String: String] = [:]
  var cameraAnswers: [String: Bool] { answers.mapValues { $0 == "allow" } }
  var sharingAnswers: [String: String?] = [:]

  override func resolveWebsitePermissionRequestID(
    _ requestID: String, decision: String, audioDeviceID: String?, videoDeviceID: String?
  ) {
    answers[requestID] = decision
  }

  override func resolveDesktopCaptureRequestID(
    _ requestID: String, sourceID: String?, sharesSound: Bool
  ) {
    sharingAnswers[requestID] = sourceID
  }
}
