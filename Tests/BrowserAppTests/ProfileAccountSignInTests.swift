// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct ProfileAccountSignInTests {
  @Test func missingSignInPageLoadingLabelIsLocalized() {
    #expect(
      ProfileAccountSignInAccessibility.loadingLabel == SettingsL10n.string("Loading sign-in…"))
  }

  @Test func loadingPageAccessibilityLabelIsLocalized() {
    #expect(
      ProfileAccountSignInAccessibility.loadingPageLabel(language: .english)
        == "Loading sign-in page…")
    #expect(
      ProfileAccountSignInAccessibility.loadingPageLabel(language: .hebrew)
        == "טעינת דף ההתחברות…")
  }

  @Test func hiddenSignInOwnsItsWindowUntilCancellationAndFinishesOnce() throws {
    let runtime = SignInWindowTestRuntime()
    let profile = BrowserProfile(id: UUID(), name: "Work")
    let flow = try ProfileAccountSignIn(
      events: BrowserRuntimeEvents(runtime: runtime), profile: profile,
      provider: .google, purpose: .signIn, visible: false)
    let windowID = try #require(flow.windowIDs.first)
    var finishCount = 0
    flow.onFinished = { account in
      #expect(account == nil)
      finishCount += 1
    }

    #expect(flow.ownsWindow(windowID))
    #expect(flow.windowIDs == [windowID])
    #expect(!flow.window.isVisible)

    flow.cancel()
    flow.cancel()
    #expect(finishCount == 1)
    #expect(runtime.closedIDs == [windowID])
  }

  /// A flow that is never signed in polls its page until the poll limit and then finishes
  /// without an account. A zero interval runs every poll on every test run.
  @Test(arguments: [ProfileAccountSignIn.Purpose.signIn, .signOut])
  func watcherPollsUntilItsLimitAndFinishesWithoutAnAccount(
    purpose: ProfileAccountSignIn.Purpose
  ) async throws {
    let runtime = SignInWindowTestRuntime()
    let flow = try ProfileAccountSignIn(
      events: BrowserRuntimeEvents(runtime: runtime),
      profile: BrowserProfile(id: UUID(), name: "Work"),
      provider: .google, purpose: purpose, visible: false, pollInterval: .zero)
    flow.store.library.onLoad = nil
    let windowID = flow.engine.windowID
    var accounts: [ConnectedAccount?] = []

    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      flow.onFinished = { account in
        accounts.append(account)
        continuation.resume()
      }
    }

    try #require(accounts.count == 1)
    #expect(accounts[0] == nil)
    #expect(runtime.closedIDs == [windowID])
    flow.cancel()
    #expect(accounts.count == 1)
  }

  @Test func cancellingSignInClosesOwnedPopupWindowsAndFinishesOnce() throws {
    let runtime = SignInWindowTestRuntime()
    let flow = try ProfileAccountSignIn(
      events: BrowserRuntimeEvents(runtime: runtime),
      profile: BrowserProfile(id: UUID(), name: "Work"),
      provider: .google, purpose: .signIn, visible: false)
    let primaryWindowID = flow.engine.windowID
    let popupWindowID = try #require(flow.requestedWindow(type: "popup", userGesture: true))
    var finishCount = 0
    flow.onFinished = { _ in finishCount += 1 }

    #expect(flow.ownsWindow(primaryWindowID))
    #expect(flow.ownsWindow(popupWindowID))
    #expect(flow.windowIDs == [primaryWindowID, popupWindowID])

    flow.cancel()
    flow.cancel()

    #expect(finishCount == 1)
    #expect(flow.windowIDs.isEmpty)
    #expect(!flow.ownsWindow(primaryWindowID))
    #expect(!flow.ownsWindow(popupWindowID))
    #expect(runtime.closedIDs == [popupWindowID, primaryWindowID])
  }

  @Test func signInWindowSuppressesAndDismissesSavePasswordPrompt() async throws {
    let runtime = SignInWindowTestRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let profile = BrowserProfile(id: UUID(), name: "Work")
    let flow = try ProfileAccountSignIn(
      events: events, profile: profile, provider: .google, purpose: .signIn, visible: false)
    flow.store.library.onLoad = nil
    defer { flow.cancel() }

    let tab = try #require(flow.store.session.selectedSpace.selectedTab)
    await waitForTabOwner(events.router, tabID: tab.id, windowID: flow.engine.windowID)
    #expect(flow.engine.savePromptKinds.isEmpty)
    #expect(events.router.tabOwnerWindowID(for: tab.id.uuidString) == flow.engine.windowID)

    let payload = savePromptPayload(
      id: "101", profileID: profile.id, tabID: tab.id, windowID: flow.engine.windowID,
      origin: "https://accounts.google.com", pageURL: tab.url.absoluteString)
    runtime.onSavePromptRequest?(payload)

    #expect(flow.store.savePrompt == nil)
    #expect(runtime.resolvedSavePrompts == ["101:ignore"])
    #expect(!events.router.owns(.savePrompt, id: "101"))
    #expect(NSApp.windows.compactMap { $0 as? ShaarSavePromptPanel }.allSatisfy { !$0.isVisible })
  }

  @Test func signInPopupSuppressesAndDismissesSavePasswordPrompt() throws {
    let runtime = SignInWindowTestRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let profile = BrowserProfile(id: UUID(), name: "Work")
    let flow = try ProfileAccountSignIn(
      events: events, profile: profile, provider: .google, purpose: .signIn, visible: false)
    flow.store.library.onLoad = nil
    defer { flow.cancel() }

    let mainTab = try #require(flow.store.session.selectedSpace.selectedTab)
    let popupWindowID = try #require(flow.requestedWindow(type: "popup", userGesture: true))
    let popupTabID = UUID()
    let popupURL = "https://accounts.google.com/v3/signin/challenge"
    runtime.tabWindows[popupTabID.uuidString] = popupWindowID
    runtime.onNewTab?(
      popupTabID.uuidString, profile.id.uuidString, popupURL, mainTab.id.uuidString, true)

    #expect(events.router.tabOwnerWindowID(for: popupTabID.uuidString) == popupWindowID)

    let payload = savePromptPayload(
      id: "102", profileID: profile.id, tabID: popupTabID, windowID: popupWindowID,
      origin: "https://accounts.google.com", pageURL: popupURL)
    runtime.onSavePromptRequest?(payload)

    #expect(runtime.resolvedSavePrompts == ["102:ignore"])
    #expect(!events.router.owns(.savePrompt, id: "102"))
    #expect(NSApp.windows.compactMap { $0 as? ShaarSavePromptPanel }.allSatisfy { !$0.isVisible })
  }

  @Test func browserWindowDeclinesPasswordOffersAndPresentsCardOffers() async throws {
    let defaultsName = "save-prompt-browser-window-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: defaultsName))
    defer { defaults.removePersistentDomain(forName: defaultsName) }
    let runtime = SignInWindowTestRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let profile = BrowserProfile(id: UUID(), name: "Personal")
    let tab = BrowserTab(url: URL(string: "https://accounts.example.com/login")!)
    let space = BrowserSpace(
      profileID: profile.id, name: "Main", symbol: "globe", tint: .ocean,
      tabs: [tab], selectedTabID: tab.id)
    let store = BrowserStore(
      session: try BrowserSession(
        profiles: [profile], spaces: [space], selectedSpaceID: space.id))
    let windowID = "normal-window"
    try runtime.createWindowID(windowID)
    let engine = try BrowserEngine(
      events: events, windowID: windowID, store: store, presentsNativePanels: false,
      savePromptKinds: { SavePromptPreferences.browserWindowKinds(defaults: defaults) })
    defer {
      engine.savePromptPresenter.close()
      engine.suspensionTask?.cancel()
      _ = runtime.closeWindowID(windowID)
    }
    store.library.onLoad = nil
    engine.reconcile()

    await waitForTabOwner(events.router, tabID: tab.id, windowID: windowID)
    #expect(engine.savePromptKinds == [.card, .address])
    #expect(events.router.tabOwnerWindowID(for: tab.id.uuidString) == windowID)

    runtime.onSavePromptRequest?(
      savePromptPayload(
        id: "103", profileID: profile.id, tabID: tab.id, windowID: windowID,
        origin: "https://accounts.example.com", pageURL: tab.url.absoluteString))

    #expect(store.savePrompt == nil)
    #expect(engine.declinedSavePromptKind == .password)
    #expect(runtime.resolvedSavePrompts == ["103:ignore"])
    #expect(!events.router.owns(.savePrompt, id: "103"))

    runtime.onSavePromptRequest?(
      savePromptPayload(
        id: "104", profileID: profile.id, tabID: tab.id, windowID: windowID,
        origin: "https://accounts.example.com", pageURL: tab.url.absoluteString,
        prompt: "card", detail: "Visa 1111"))

    #expect(store.savePrompt?.id == "104")
    #expect(store.savePrompt?.kind == .card)
    #expect(events.router.owns(.savePrompt, id: "104"))

    store.resolveSavePrompt("104", decision: .save)
    #expect(store.savePrompt == nil)
    #expect(runtime.resolvedSavePrompts == ["103:ignore", "104:save"])
    #expect(!events.router.owns(.savePrompt, id: "104"))

    defaults.set(false, forKey: SavePromptPreferences.cardsAndAddressesKey)
    runtime.onSavePromptRequest?(
      savePromptPayload(
        id: "105", profileID: profile.id, tabID: tab.id, windowID: windowID,
        origin: "https://accounts.example.com", pageURL: tab.url.absoluteString,
        prompt: "address", detail: "1 Main Street"))

    #expect(store.savePrompt == nil)
    #expect(engine.declinedSavePromptKind == .address)
    #expect(engine.declinedSavePromptCount == 2)
    #expect(runtime.resolvedSavePrompts == ["103:ignore", "104:save", "105:ignore"])
    #expect(!events.router.owns(.savePrompt, id: "105"))
  }

  /// The watcher never polls here, so it cannot cover the page before the window shows it.
  @Test func signInWindowReplacesTheLoadingCoverWithItsPage() async throws {
    let runtime = SignInWindowTestRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let flow = try ProfileAccountSignIn(
      events: events, profile: BrowserProfile(id: UUID(), name: "Work"),
      provider: .google, purpose: .signIn, visible: false, pollInterval: .seconds(3_600))
    flow.store.library.onLoad = nil
    defer { flow.cancel() }
    let host = try #require(flow.window.contentView?.subviews.first)
    let pageIndex = try #require(
      host.subviews.firstIndex { $0 is ChromiumPageContainerView })
    let pageContainer = host.subviews[pageIndex]
    let cover = host.subviews[pageIndex + 1]
    #expect(pageContainer.isHidden)
    #expect(!cover.isHidden)

    let tab = try #require(flow.store.session.selectedSpace.selectedTab)
    await waitForTabOwner(events.router, tabID: tab.id, windowID: flow.engine.windowID)
    runtime.onTabChanged?(
      tab.id.uuidString, tab.url.absoluteString, "Sign in", false, false, false)
    await waitUntil { !pageContainer.isHidden }

    #expect(!pageContainer.isHidden)
    #expect(cover.isHidden)
  }

  /// Drives the watcher's real polls, so its coverage does not depend on how long other
  /// tests happen to keep a sign-in window alive.
  @Test func googleSignInReadsTheAccountListAndFinishesWithTheFirstAccount() async throws {
    let runtime = SignInWindowTestRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let flow = try ProfileAccountSignIn(
      events: events, profile: BrowserProfile(id: UUID(), name: "Work"),
      provider: .google, purpose: .signIn, visible: false)
    flow.store.library.onLoad = nil
    defer { flow.cancel() }
    var accounts: [ConnectedAccount?] = []
    flow.onFinished = { accounts.append($0) }
    let tab = try #require(flow.store.session.selectedSpace.selectedTab)
    await waitForTabOwner(events.router, tabID: tab.id, windowID: flow.engine.windowID)

    runtime.onTabChanged?(
      tab.id.uuidString, "https://myaccount.google.com/", "Google Account", false, false, false)
    await waitUntil { !runtime.navigations.isEmpty }
    #expect(runtime.navigations == [GoogleAccountList.url.absoluteString])

    runtime.evaluationResult = try googleAccountListResult(email: "ada@example.com", name: "Ada")
    runtime.onTabChanged?(
      tab.id.uuidString, GoogleAccountList.url.absoluteString, "", false, false, false)
    await waitUntil { !accounts.isEmpty }

    #expect(accounts.count == 1)
    #expect(accounts.first??.email == "ada@example.com")
    #expect(accounts.first??.name == "Ada")
    #expect(runtime.navigations == [GoogleAccountList.url.absoluteString])
    #expect(runtime.closedIDs == [flow.engine.windowID])
  }

  private func waitUntil(_ condition: () -> Bool) async {
    for _ in 0..<1_000 where !condition() {
      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  /// The page script's reply as the engine returns it: the list body as a JSON string.
  private func googleAccountListResult(email: String, name: String) throws -> String {
    let entry: [Any] = ["gaia.l.a", 1, name, email, ""]
    let body = try JSONSerialization.data(withJSONObject: ["gaia.l.a.r", [entry]])
    let result = try JSONEncoder().encode(String(decoding: body, as: UTF8.self))
    return String(decoding: result, as: UTF8.self)
  }

  private func waitForTabOwner(
    _ router: BrowserRuntimeRouter, tabID: UUID, windowID: String
  ) async {
    for _ in 0..<40 where router.tabOwnerWindowID(for: tabID.uuidString) != windowID {
      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  private func savePromptPayload(
    id: String, profileID: UUID, tabID: UUID, windowID: String, origin: String, pageURL: String,
    prompt: String = "password", detail: String = "user@example.com"
  ) -> [String: Any] {
    [
      "schemaVersion": 1,
      "kind": "savePromptRequested",
      "id": id,
      "prompt": prompt,
      "origin": origin,
      "pageURL": pageURL,
      "detail": detail,
      "update": false,
      "profileID": profileID.uuidString,
      "tabID": tabID.uuidString,
      "windowID": windowID,
    ]
  }
  @Test @MainActor
  func shaarHostWindowDropsChromiumRedispatchedKeyEvent() throws {
    let hostWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 520, height: 680),
      styleMask: [.titled, .closable], backing: .buffered, defer: false)
    hostWindow.isReleasedWhenClosed = false
    let dispatcher = MockChromiumCommandDispatcher()
    let hiddenBrowserWindow = MockCommandDispatchingWindow(dispatcher: dispatcher)
    hiddenBrowserWindow.isReleasedWhenClosed = false
    defer {
      hostWindow.close()
      hiddenBrowserWindow.close()
    }

    let ownKey = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
        windowNumber: hostWindow.windowNumber, context: nil, characters: "d",
        charactersIgnoringModifiers: "d", isARepeat: false, keyCode: 2))
    #expect(!ARCShaarShouldDropRedispatchedKeyEvent(hostWindow, ownKey))
    #expect(dispatcher.preSendCount == 0)

    let redispatchedKey = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 2,
        windowNumber: hiddenBrowserWindow.windowNumber, context: nil, characters: "d",
        charactersIgnoringModifiers: "d", isARepeat: false, keyCode: 2))
    dispatcher.redispatching = false
    #expect(!ARCShaarShouldDropRedispatchedKeyEvent(hostWindow, redispatchedKey))
    #expect(dispatcher.preSendCount == 0)

    dispatcher.redispatching = true
    #expect(ARCShaarShouldDropRedispatchedKeyEvent(hostWindow, redispatchedKey))
    #expect(dispatcher.preSendCount == 1)

    #expect(ARCShaarShouldSuppressHiddenBrowserOrder(.above))
    #expect(ARCShaarShouldSuppressHiddenBrowserOrder(.below))
    #expect(!ARCShaarShouldSuppressHiddenBrowserOrder(.out))
  }

  @Test func extensionPopupContainerResistsAutoResizeAndUnhidesPage() {
    let container = ExtensionPopupContainerView(frame: NSRect(x: 0, y: 0, width: 380, height: 640))
    let page = NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 120))
    page.isHidden = true

    container.attach(page)
    #expect(!page.isHidden)
    #expect(page.frame == container.bounds)

    // Simulate Chromium's EmbeddedExtensionView::ResizeDueToAutoResize shrinking the NSView.
    page.setFrameSize(NSSize(width: 200, height: 300))
    #expect(page.frame == container.bounds)

    container.attach(nil)
    #expect(page.superview == nil)
  }
}

private final class MockChromiumCommandDispatcher: NSObject {
  var redispatching = false
  var preSendCount = 0

  @objc(isEventBeingRedispatched:)
  func isEventBeingRedispatched(_ event: NSEvent) -> Bool {
    redispatching
  }

  @objc(preSendEvent:)
  func preSendEvent(_ event: NSEvent) -> Bool {
    preSendCount += 1
    return redispatching
  }
}

private final class MockCommandDispatchingWindow: NSWindow {
  private let mockDispatcher: MockChromiumCommandDispatcher

  init(dispatcher: MockChromiumCommandDispatcher) {
    self.mockDispatcher = dispatcher
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
      styleMask: [.titled], backing: .buffered, defer: false)
  }

  @objc var commandDispatcher: AnyObject { mockDispatcher }
}

private final class SignInWindowTestRuntime: ARCChromiumRuntime, @unchecked Sendable {
  var windows: [String: NSWindow] = [:]
  var closedIDs: [String] = []
  var tabWindows: [String: String] = [:]
  var resolvedSavePrompts: [String] = []
  var tabProfiles: [String: String] = [:]
  var navigations: [String] = []
  var evaluationResult: String?

  override func isWindowOpenID(_ windowID: String) -> Bool {
    MainActor.assumeIsolated { windows[windowID] != nil }
  }

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    completion(nil)
  }

  override func openTabID(_ tabID: String, profileID: String, windowID: String, url: String) throws
  {
    MainActor.assumeIsolated {
      tabWindows[tabID] = windowID
      tabProfiles[tabID] = profileID
    }
  }

  override func profileID(forTabID tabID: String) -> String? {
    MainActor.assumeIsolated { tabProfiles[tabID] }
  }

  override func navigateTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) -> Bool {
    MainActor.assumeIsolated {
      navigations.append(url)
      return true
    }
  }

  override func evaluate(
    inTabID tabID: String, script: String, completion: @escaping (String?) -> Void
  ) {
    completion(MainActor.assumeIsolated { evaluationResult })
  }

  override func beginDeveloperSession(
    forTabID tabID: String, profileID: String, windowID: String
  ) -> Bool { false }

  override func endDeveloperSession(forTabID tabID: String, profileID: String, windowID: String) {}

  override func windowID(forTabID tabID: String) -> String? {
    MainActor.assumeIsolated { tabWindows[tabID] }
  }

  override func resolveSavePromptRequestID(_ requestID: String, decision: String) {
    MainActor.assumeIsolated {
      resolvedSavePrompts.append("\(requestID):\(decision)")
    }
  }

  override func placeTabIDs(
    _ tabIDs: [String], pinnedIDs: [String], profileID: String, windowID: String
  ) -> Bool { true }

  override func extensions(forProfileID profileID: String) -> [[String: Any]] { [] }

  override func refreshDownloads(forProfileID profileID: String) {}

  override func createWindowID(_ windowID: String) throws {
    MainActor.assumeIsolated {
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 520, height: 680),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      windows[windowID] = window
    }
  }

  override func closeWindowID(_ windowID: String) -> Bool {
    MainActor.assumeIsolated {
      closedIDs.append(windowID)
      windows.removeValue(forKey: windowID)?.close()
      return true
    }
  }

  override func window(forID windowID: String) -> NSWindow? {
    MainActor.assumeIsolated { windows[windowID] }
  }

  override func hostView(forWindowID windowID: String) -> NSView? {
    MainActor.assumeIsolated { windows[windowID]?.contentView }
  }
}
