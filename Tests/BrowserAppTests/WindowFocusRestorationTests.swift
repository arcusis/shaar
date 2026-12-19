// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import CoreLocation
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite(.serialized) @MainActor
struct WindowFocusRestorationTests {
  @Test func focusPageTargetsFocusableDescendantInsideNonFocusableWebContainer() async throws {
    let runtime = FocusRestorationRuntime()
    let windowID = UUID().uuidString
    try runtime.createWindowID(windowID)
    let window = try #require(runtime.windows[windowID])
    defer { window.close() }
    window.keyState = true

    var session = BrowserSession.fresh()
    let openedTab = session.open(URL(string: "https://example.com/chat")!)
    let tabID = try #require(openedTab)
    let store = BrowserStore(session: session)
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(
      events: events, windowID: windowID, store: store, presentsNativePanels: false)
    engine.reconcile()
    await waitForLiveTab(tabID, in: engine)

    let page = try #require(runtime.tabWidgets[tabID.uuidString])
    let container = ChromiumPageContainerView(frame: window.contentView!.bounds)
    window.contentView?.addSubview(container)
    container.select(page.outer, tabID: tabID, liveTabs: engine.liveTabs)

    // Hidden focusable siblings must be ignored in favor of the visible widget view.
    let hiddenSibling = FocusableWidgetView(frame: .zero)
    hiddenSibling.isHidden = true
    page.outer.addSubview(hiddenSibling, positioned: .below, relativeTo: page.widget)

    #expect(window.makeFirstResponder(nil))
    #expect(window.firstResponder === window)

    engine.focusPage(tabID)

    #expect(window.firstResponder === page.widget)
    #expect(runtime.focusedTabIDs.last == tabID.uuidString)
  }

  @Test func notificationTabActivationAndWindowKeyRestorePageFocusWithoutStealingControls()
    async throws
  {
    let runtime = FocusRestorationRuntime()
    var activeKeyWindow: NSWindow?
    let host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: try BrowserWorkspaceStore(),
      presentation: .hiddenProbe, usesPrimaryWindow: false, keyWindow: { activeKeyWindow })
    defer {
      host.detach()
      for window in runtime.windows.values { window.close() }
    }
    try host.restore()
    let context = try #require(host.contexts.values.first)
    let window = try #require(context.window as? FocusTestWindow)
    activeKeyWindow = window

    context.store.perform(.open(URL(string: "https://example.com/notifier")!))
    let senderID = try #require(context.store.session.selectedPage?.tab.id)
    context.store.perform(.open(URL(string: "https://example.com/other")!))
    let otherID = try #require(context.store.session.selectedPage?.tab.id)
    await waitForLiveTab(senderID, in: context.engine)
    await waitForLiveTab(otherID, in: context.engine)
    let profileID = context.store.session.selectedSpace.profileID

    let sender = try #require(runtime.tabWidgets[senderID.uuidString])
    let other = try #require(runtime.tabWidgets[otherID.uuidString])
    let container = ChromiumPageContainerView(frame: window.contentView!.bounds)
    window.contentView?.addSubview(container)
    container.select(other.outer, tabID: otherID, liveTabs: context.engine.liveTabs)
    #expect(window.makeFirstResponder(other.widget))

    // Case A: Banner holds focus while Chromium activates the sending tab; window is not key yet.
    window.keyState = false
    runtime.onTabActivated?(senderID.uuidString, profileID.uuidString)
    #expect(context.store.session.selectedPage?.tab.id == senderID)
    container.select(sender.outer, tabID: senderID, liveTabs: context.engine.liveTabs)
    #expect(window.makeFirstResponder(nil))
    #expect(window.firstResponder === window)

    // Once the banner disappears, the window becomes key and must restore focus to the page.
    window.keyState = true
    NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
    #expect(window.firstResponder === sender.widget)

    // Case B: Reparenting during native activation clears first responder; restoreSelectedPage
    // reattaches the page and restores focus to its widget view.
    let detachedHost = NSView(frame: window.contentView!.bounds)
    window.contentView?.addSubview(detachedHost)
    detachedHost.addSubview(sender.outer)
    #expect(window.makeFirstResponder(nil))
    runtime.onTabActivated?(senderID.uuidString, profileID.uuidString)
    await pumpMainQueue()
    #expect(sender.outer.superview === container)
    #expect(window.firstResponder === sender.widget)

    // Case C: An active visible control outside the page keeps focus when the window becomes key.
    let sidebarField = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
    window.contentView?.addSubview(sidebarField)
    #expect(window.makeFirstResponder(sidebarField))
    let fieldResponder = window.firstResponder
    NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
    #expect(window.firstResponder === fieldResponder)

    // Command panel and Find bar also block page focus restoration.
    #expect(window.makeFirstResponder(nil))
    context.store.showCommand()
    NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
    #expect(window.firstResponder === window)
    context.store.dismissCommand()

    context.store.showPageFind()
    NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
    #expect(window.firstResponder === window)
    context.store.dismissPageFind()

    NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
    #expect(window.firstResponder === sender.widget)
  }

  @Test func privatePageFocusTargetsDescendantAndRestoresOnActivation() async throws {
    let tabID = UUID()
    let store = BrowserStore(
      privateSession: try BrowserSession.privateWindow(
        sourceProfileID: UUID(), firstTabID: tabID))
    let window = FocusTestWindow()
    window.keyState = true
    defer { window.close() }

    let outer = NonFocusableWebContainer(frame: window.contentView!.bounds)
    let widget = FocusableWidgetView(frame: outer.bounds)
    outer.addSubview(widget)
    let container = ChromiumPageContainerView(frame: window.contentView!.bounds)
    window.contentView?.addSubview(container)
    container.select(outer, tabID: tabID, liveTabs: [tabID])

    let runtime = PrivateFocusRestorationRuntime(window: window, pageView: outer)
    let session = PrivatePageSession(
      runtime: runtime, contextID: UUID().uuidString, windowID: UUID().uuidString,
      firstTabID: tabID, store: store)

    #expect(window.makeFirstResponder(nil))
    session.restorePageFocusIfNeeded()
    #expect(window.firstResponder === widget)
    #expect(runtime.focusedPrivateTabID == tabID.uuidString)

    // Reparenting during private tab selection restores both superview and widget focus.
    let detached = NSView(frame: window.contentView!.bounds)
    window.contentView?.addSubview(detached)
    detached.addSubview(outer)
    #expect(window.makeFirstResponder(nil))
    session.tabSelected(tabID)
    await pumpMainQueue()
    #expect(outer.superview === container)
    #expect(window.firstResponder === widget)
  }

  @Test func appActivationRestoresFocusedVisibleWindowOnlyWhenNoWindowIsKey() {
    let center = NotificationCenter()
    let hidden = FocusTestWindow()
    hidden.visibleState = false
    let miniaturized = FocusTestWindow()
    miniaturized.visibleState = true
    miniaturized.miniaturizedState = true
    let otherSpace = FocusTestWindow()
    otherSpace.visibleState = true
    otherSpace.activeSpaceState = false
    let visible = FocusTestWindow()
    visible.visibleState = true
    defer {
      hidden.close()
      miniaturized.close()
      otherSpace.close()
      visible.close()
    }

    var appActive = true
    var currentKey: NSWindow?
    var currentModal: NSWindow?
    var activated: [NSWindow] = []
    let restorer = AppActivationKeyWindowRestorer(
      candidateWindow: {
        AppActivationKeyWindowRestorer.selectCandidate(
          preferred: hidden, others: [miniaturized, otherSpace, visible])
      },
      notifications: center,
      isAppActive: { appActive },
      currentKeyWindow: { currentKey },
      currentModalWindow: { currentModal },
      giveKeyboard: { activated.append($0) })
    restorer.start()
    defer { restorer.stop() }

    // Active app with no key or modal window restores the eligible visible window.
    center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    #expect(activated.count == 1)
    #expect(activated.first === visible)

    // Existing key window, modal window, or inactive app prevents stealing key.
    currentKey = visible
    center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    #expect(activated.count == 1)

    currentKey = nil
    currentModal = visible
    center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    #expect(activated.count == 1)

    currentModal = nil
    appActive = false
    center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    #expect(activated.count == 1)
  }

  @Test func locationPromptRestorerReactivatesWindowAfterMacOSDecisionAndCancelsOnAppSwitch()
    async throws
  {
    let window = FocusTestWindow()
    window.visibleState = true
    window.keyState = false
    defer { window.close() }

    let workspaceCenter = NotificationCenter()
    var status: CLAuthorizationStatus = .authorizedAlways
    var emitStatus: (@Sendable (CLAuthorizationStatus) -> Void)?
    var appActive = false
    var frontmost: LocationPromptWindowRestorer.FrontmostApplicationState? = .init(
      pid: 999, bundleIdentifier: "com.apple.CoreLocationAgent", isRegular: false)
    var activateCount = 0
    var keyTargets: [NSWindow] = []
    var restoredTargets: [NSWindow] = []

    let restorer = LocationPromptWindowRestorer(
      authorizationStatus: { status },
      startObservingAuthorization: { handler in
        emitStatus = handler
        return { emitStatus = nil }
      },
      isAppActive: { appActive },
      currentModalWindow: { nil },
      frontmostApp: { frontmost },
      currentPID: 42,
      activateApp: {
        activateCount += 1
        appActive = true
      },
      giveKeyboard: { target in
        keyTargets.append(target)
        (target as? FocusTestWindow)?.keyState = true
      },
      onWindowRestored: { restoredTargets.append($0) },
      workspaceNotifications: workspaceCenter,
      settleDelay: .milliseconds(20),
      timeout: .seconds(5))

    // Already determined status does not arm.
    restorer.arm(for: window)
    #expect(!restorer.isArmed)

    // Undetermined status arms; initial .notDetermined callback does nothing.
    status = .notDetermined
    restorer.arm(for: window)
    #expect(restorer.isArmed)
    emitStatus?(.notDetermined)
    await pumpMainQueue()
    #expect(restorer.isArmed)
    #expect(activateCount == 0)
    #expect(keyTargets.isEmpty)

    // Answering CoreLocationAgent transitions authorization and reactivates Shaar and its window.
    emitStatus?(.authorizedAlways)
    try await Task.sleep(for: .milliseconds(50))
    #expect(!restorer.isArmed)
    #expect(activateCount == 1)
    #expect(keyTargets.count == 1 && keyTargets.first === window)
    #expect(restoredTargets.first === window)

    // Switching to another regular app cancels immediately and never steals focus.
    appActive = false
    window.keyState = false
    restorer.arm(for: window)
    #expect(restorer.isArmed)
    frontmost = .init(pid: 777, bundleIdentifier: "com.apple.Safari", isRegular: true)
    workspaceCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
    #expect(!restorer.isArmed)
    emitStatus?(.authorizedAlways)
    await pumpMainQueue()
    #expect(activateCount == 1)
    #expect(keyTargets.count == 1)
  }

  @Test func locationPromptRestorerDoesNotRestoreWhenModalWindowIsActive() async throws {
    let window = FocusTestWindow()
    window.visibleState = true
    window.keyState = false
    let modalWindow = FocusTestWindow()
    defer {
      modalWindow.close()
      window.close()
    }

    var emitStatus: (@Sendable (CLAuthorizationStatus) -> Void)?
    var currentModal: NSWindow? = modalWindow
    var appActive = false
    var activateCount = 0
    var keyTargets: [NSWindow] = []
    var restoredTargets: [NSWindow] = []

    let restorer = LocationPromptWindowRestorer(
      authorizationStatus: { .notDetermined },
      startObservingAuthorization: { handler in
        emitStatus = handler
        return { emitStatus = nil }
      },
      isAppActive: { appActive },
      currentModalWindow: { currentModal },
      frontmostApp: {
        .init(pid: 999, bundleIdentifier: "com.apple.CoreLocationAgent", isRegular: false)
      },
      currentPID: 42,
      activateApp: {
        activateCount += 1
        appActive = true
      },
      giveKeyboard: { target in
        keyTargets.append(target)
        (target as? FocusTestWindow)?.keyState = true
      },
      onWindowRestored: { restoredTargets.append($0) },
      workspaceNotifications: NotificationCenter(),
      settleDelay: .milliseconds(20),
      timeout: .seconds(5))

    restorer.arm(for: window)
    #expect(restorer.isArmed)
    emitStatus?(.authorizedAlways)
    try await Task.sleep(for: .milliseconds(50))
    #expect(!restorer.isArmed)
    #expect(activateCount == 0)
    #expect(keyTargets.isEmpty)
    #expect(restoredTargets.isEmpty)

    // Clearing the modal window allows subsequent restoration to proceed.
    currentModal = nil
    restorer.arm(for: window)
    emitStatus?(.authorizedAlways)
    try await Task.sleep(for: .milliseconds(50))
    #expect(activateCount == 1)
    #expect(keyTargets.count == 1 && keyTargets.first === window)
    #expect(restoredTargets.first === window)
  }

  @Test func focusPageAndRestoreSkipDuringSpaceDeletionAndPendingPrivateHTTP() async throws {
    let runtime = FocusRestorationRuntime()
    let windowID = UUID().uuidString
    try runtime.createWindowID(windowID)
    let window = try #require(runtime.windows[windowID])
    defer { window.close() }
    window.keyState = true

    var session = BrowserSession.fresh()
    let openedTab = session.open(URL(string: "https://example.com/regular")!)
    let tabID = try #require(openedTab)
    let store = BrowserStore(session: session)
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: windowID, store: store,
      presentsNativePanels: false)
    engine.reconcile()
    await waitForLiveTab(tabID, in: engine)

    let page = try #require(runtime.tabWidgets[tabID.uuidString])
    let container = ChromiumPageContainerView(frame: window.contentView!.bounds)
    window.contentView?.addSubview(container)
    container.select(page.outer, tabID: tabID, liveTabs: engine.liveTabs)

    // BrowserEngine skips focusPage and restorePageFocusIfNeeded while space deletion is pending.
    #expect(window.makeFirstResponder(nil))
    store.spacePendingDeletion = UUID()
    engine.focusPage(tabID)
    #expect(window.firstResponder === window)
    #expect(runtime.focusedTabIDs.isEmpty)
    engine.restorePageFocusIfNeeded()
    #expect(window.firstResponder === window)
    #expect(runtime.focusedTabIDs.isEmpty)

    // BrowserEngine also skips when store.privatePage?.pendingHTTP is non-nil.
    store.spacePendingDeletion = nil
    let savedCallbacks = (
      store.onSessionChanged, store.onCloseTab, store.onReloadPage, store.onStopPage,
      store.onNavigatePage, store.onFindRequest, store.onStopFinding
    )
    let enginePrivateRuntime = PrivateFocusRestorationRuntime(window: window, pageView: page.outer)
    let enginePrivateSession = PrivatePageSession(
      runtime: enginePrivateRuntime, contextID: UUID().uuidString, windowID: UUID().uuidString,
      firstTabID: tabID, store: store)
    defer {
      enginePrivateSession.cancelHTTP()
      store.privatePage = nil
      store.onSessionChanged = savedCallbacks.0
      store.onCloseTab = savedCallbacks.1
      store.onReloadPage = savedCallbacks.2
      store.onStopPage = savedCallbacks.3
      store.onNavigatePage = savedCallbacks.4
      store.onFindRequest = savedCallbacks.5
      store.onStopFinding = savedCallbacks.6
    }
    #expect(!enginePrivateSession.navigate(tabID, to: URL(string: "http://example.com/")!))
    #expect(store.privatePage?.pendingHTTP != nil)
    engine.focusPage(tabID)
    #expect(window.firstResponder === window)
    #expect(runtime.focusedTabIDs.isEmpty)
    engine.restorePageFocusIfNeeded()
    #expect(window.firstResponder === window)
    #expect(runtime.focusedTabIDs.isEmpty)

    enginePrivateSession.cancelHTTP()
    #expect(store.privatePage?.pendingHTTP == nil)
    engine.restorePageFocusIfNeeded()
    #expect(window.firstResponder === page.widget)
    #expect(runtime.focusedTabIDs == [tabID.uuidString])

    // PrivatePageSession skips focusPage and restorePageFocusIfNeeded for both guards.
    let privateTabID = UUID()
    let privateStore = BrowserStore(
      privateSession: try BrowserSession.privateWindow(
        sourceProfileID: UUID(), firstTabID: privateTabID))
    let privateWindow = FocusTestWindow()
    privateWindow.keyState = true
    defer { privateWindow.close() }

    let privateOuter = NonFocusableWebContainer(frame: privateWindow.contentView!.bounds)
    let privateWidget = FocusableWidgetView(frame: privateOuter.bounds)
    privateOuter.addSubview(privateWidget)
    let privateContainer = ChromiumPageContainerView(frame: privateWindow.contentView!.bounds)
    privateWindow.contentView?.addSubview(privateContainer)
    privateContainer.select(privateOuter, tabID: privateTabID, liveTabs: [privateTabID])

    let privateRuntime = PrivateFocusRestorationRuntime(
      window: privateWindow, pageView: privateOuter)
    let privateSession = PrivatePageSession(
      runtime: privateRuntime, contextID: UUID().uuidString, windowID: UUID().uuidString,
      firstTabID: privateTabID, store: privateStore)

    #expect(privateWindow.makeFirstResponder(nil))
    privateStore.spacePendingDeletion = UUID()
    privateSession.focusPage(privateTabID)
    #expect(privateWindow.firstResponder === privateWindow)
    #expect(privateRuntime.focusedPrivateTabID == nil)
    privateSession.restorePageFocusIfNeeded()
    #expect(privateWindow.firstResponder === privateWindow)
    #expect(privateRuntime.focusedPrivateTabID == nil)

    privateStore.spacePendingDeletion = nil
    #expect(!privateSession.navigate(privateTabID, to: URL(string: "http://example.com/")!))
    #expect(privateStore.privatePage?.pendingHTTP != nil)
    privateSession.focusPage(privateTabID)
    #expect(privateWindow.firstResponder === privateWindow)
    #expect(privateRuntime.focusedPrivateTabID == nil)
    privateSession.restorePageFocusIfNeeded()
    #expect(privateWindow.firstResponder === privateWindow)
    #expect(privateRuntime.focusedPrivateTabID == nil)

    privateSession.cancelHTTP()
    #expect(privateStore.privatePage?.pendingHTTP == nil)
    privateSession.restorePageFocusIfNeeded()
    #expect(privateWindow.firstResponder === privateWidget)
    #expect(privateRuntime.focusedPrivateTabID == privateTabID.uuidString)
  }

  @Test func appActivationPrefersMostRecentlyKeyMiniOrPrivateWindowOverFocusedWindow()
    async throws
  {
    let runtime = FocusRestorationRuntime()
    var activeKeyWindow: NSWindow?
    let host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: try BrowserWorkspaceStore(),
      presentation: .hiddenProbe, usesPrimaryWindow: false, keyWindow: { activeKeyWindow })
    defer {
      host.detach()
      for window in runtime.windows.values { window.close() }
    }
    try host.restore()
    let context = try #require(host.contexts.values.first)
    let regularWindow = try #require(context.window as? FocusTestWindow)
    regularWindow.visibleState = true
    activeKeyWindow = regularWindow

    host.perform(.newMiniWindow)
    let mini = try #require(host.miniWindows.values.first)
    let miniWindow = try #require(mini.window as? FocusTestWindow)
    miniWindow.visibleState = true

    host.perform(.newPrivateWindow)
    let privateOwner = try #require(host.privateWindowOwners.first)
    let privateWindow = try #require(privateOwner.window as? FocusTestWindow)
    privateWindow.visibleState = true

    // Before any window becomes key, workspace.focusedWindowID is preferred.
    #expect(host.appActivationRestorer.candidateWindow() === regularWindow)

    // Becoming key prefers the Mini window over workspace.focusedWindowID.
    NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: miniWindow)
    await pumpMainQueue()
    #expect(host.appActivationRestorer.candidateWindow() === miniWindow)

    // Becoming key prefers the Private window over both Mini and workspace.focusedWindowID.
    NotificationCenter.default.post(
      name: NSWindow.didBecomeKeyNotification, object: privateWindow)
    await pumpMainQueue()
    #expect(host.appActivationRestorer.candidateWindow() === privateWindow)

    // When the most recently key window is ineligible, fallback walks recency then focusedWindowID.
    privateWindow.miniaturizedState = true
    #expect(host.appActivationRestorer.candidateWindow() === miniWindow)
    miniWindow.miniaturizedState = true
    #expect(host.appActivationRestorer.candidateWindow() === regularWindow)

    privateWindow.miniaturizedState = false
    miniWindow.miniaturizedState = false
    NotificationCenter.default.post(
      name: NSWindow.didBecomeKeyNotification, object: regularWindow)
    await pumpMainQueue()
    #expect(host.appActivationRestorer.candidateWindow() === regularWindow)
  }

  @Test func browserEngineFiresLocationApprovalHookOnlyForAcceptedLocationRequests() async throws {
    let runtime = FocusRestorationRuntime()
    let windowID = UUID().uuidString
    try runtime.createWindowID(windowID)
    defer { runtime.windows[windowID]?.close() }

    var session = BrowserSession.fresh()
    let openedTab = session.open(URL(string: "https://maps.example/")!)
    let tabID = try #require(openedTab)
    let profileID = session.selectedSpace.profileID
    let store = BrowserStore(session: session)
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(
      events: events, windowID: windowID, store: store, presentsNativePanels: false)
    engine.reconcile()
    await waitForLiveTab(tabID, in: engine)

    var locationApprovals = 0
    engine.onLocationPermissionApproved = { locationApprovals += 1 }
    let frameID = "0123456789abcdef0123456789abcdef"

    // Denied location request does not arm.
    runtime.onWebsiteMediaRequest?([
      "schemaVersion": 1, "kind": "websitePermissionRequested", "id": "loc-deny",
      "profileID": profileID.uuidString, "windowID": windowID, "tabID": tabID.uuidString,
      "pageURL": "https://maps.example/", "origin": "https://maps.example/",
      "frameID": frameID, "permissions": ["location"],
    ])
    #expect(store.sheet != nil)
    store.resolveWebsitePermission("loc-deny", accepted: false)
    #expect(locationApprovals == 0)

    // Accepted notification request does not arm.
    runtime.onWebsiteMediaRequest?([
      "schemaVersion": 1, "kind": "websitePermissionRequested", "id": "notif-allow",
      "profileID": profileID.uuidString, "windowID": windowID, "tabID": tabID.uuidString,
      "pageURL": "https://maps.example/", "origin": "https://maps.example/",
      "frameID": frameID, "permissions": ["notifications"],
    ])
    #expect(store.sheet != nil)
    store.resolveWebsitePermission("notif-allow", accepted: true)
    #expect(locationApprovals == 0)

    // Accepted location request fires the hook.
    runtime.onWebsiteMediaRequest?([
      "schemaVersion": 1, "kind": "websitePermissionRequested", "id": "loc-allow",
      "profileID": profileID.uuidString, "windowID": windowID, "tabID": tabID.uuidString,
      "pageURL": "https://maps.example/", "origin": "https://maps.example/",
      "frameID": frameID, "permissions": ["location"],
    ])
    #expect(store.sheet != nil)
    store.resolveWebsitePermission("loc-allow", accepted: true)
    #expect(locationApprovals == 1)
  }

  private func waitForLiveTab(_ tabID: UUID, in engine: BrowserEngine) async {
    for _ in 0..<40 {
      if engine.liveTabs.contains(tabID) { return }
      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  private func pumpMainQueue() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
  }
}

private final class NonFocusableWebContainer: NSView {
  override var acceptsFirstResponder: Bool { false }
}

private final class FocusableWidgetView: NSView {
  override var acceptsFirstResponder: Bool { true }
}

private final class FocusTestWindow: NSWindow {
  var keyState = false
  var visibleState = false
  var miniaturizedState = false
  var activeSpaceState = true
  var canBecomeKeyState = true

  init() {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    contentView = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
  }

  override var isKeyWindow: Bool { keyState }
  override var isVisible: Bool { visibleState }
  override var isMiniaturized: Bool { miniaturizedState }
  override var isOnActiveSpace: Bool { activeSpaceState }
  override var canBecomeKey: Bool { canBecomeKeyState }
}

private final class FocusRestorationRuntime: ARCShaarRuntime, @unchecked Sendable {
  struct TabViews {
    let outer: NonFocusableWebContainer
    let widget: FocusableWidgetView
  }

  var windows: [String: FocusTestWindow] = [:]
  var tabWindows: [String: String] = [:]
  var tabProfiles: [String: String] = [:]
  var tabWidgets: [String: TabViews] = [:]
  var focusedTabIDs: [String] = []

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    completion(nil)
  }

  override func isWindowOpenID(_ windowID: String) -> Bool { windows[windowID] != nil }

  override func createWindowID(_ windowID: String) throws {
    windows[windowID] = MainActor.assumeIsolated { FocusTestWindow() }
  }

  override func window(forID windowID: String) -> NSWindow? { windows[windowID] }

  override func hostView(forWindowID windowID: String) -> NSView? {
    let window = windows[windowID]
    return MainActor.assumeIsolated { window?.contentView }
  }

  override func createPrivateContextID(
    _ contextID: String, sourceProfileID: String,
    completion: @escaping @MainActor @Sendable (Bool, Error?) -> Void
  ) {
    MainActor.assumeIsolated { completion(true, nil) }
  }

  override func createPrivateWindowID(
    _ windowID: String, contextID: String, tabID: String, url: String
  ) throws {
    windows[windowID] = MainActor.assumeIsolated { FocusTestWindow() }
  }

  override func window(forPrivateWindowID windowID: String, contextID: String) -> NSWindow? {
    windows[windowID]
  }

  override func hostView(forPrivateWindowID windowID: String, contextID: String) -> NSView? {
    let window = windows[windowID]
    return MainActor.assumeIsolated { window?.contentView }
  }

  override func openTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) throws {
    tabWindows[tabID] = windowID
    tabProfiles[tabID] = profileID
    tabWidgets[tabID] = MainActor.assumeIsolated {
      let outer = NonFocusableWebContainer(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
      let widget = FocusableWidgetView(frame: outer.bounds)
      outer.addSubview(widget)
      return TabViews(outer: outer, widget: widget)
    }
  }

  override func windowID(forTabID tabID: String) -> String? { tabWindows[tabID] }
  override func profileID(forTabID tabID: String) -> String? { tabProfiles[tabID] }
  override func view(forTabID tabID: String) -> NSView? { tabWidgets[tabID]?.outer }
  override func activateTabID(_ tabID: String) {}
  override func focusTabID(_ tabID: String) { focusedTabIDs.append(tabID) }
  override func placeTabIDs(
    _ tabIDs: [String], pinnedIDs: [String], profileID: String, windowID: String
  ) -> Bool { true }
  override func closeWindowID(_ windowID: String) -> Bool { true }
}

private final class PrivateFocusRestorationRuntime: ARCChromiumRuntime {
  let targetWindow: FocusTestWindow
  let pageView: NSView
  var focusedPrivateTabID: String?

  init(window: FocusTestWindow, pageView: NSView) {
    self.targetWindow = window
    self.pageView = pageView
    super.init()
  }

  override func window(forPrivateWindowID windowID: String, contextID: String) -> NSWindow? {
    targetWindow
  }

  override func view(forPrivateTabID tabID: String, windowID: String, contextID: String) -> NSView?
  {
    pageView
  }

  override func focusPrivateTabID(
    _ tabID: String, windowID: String, contextID: String
  ) -> Bool {
    focusedPrivateTabID = tabID
    return true
  }
}
