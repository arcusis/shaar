// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite(.serialized) @MainActor
struct PopupInitialFocusTests {
  @Test func requestedWindowFocusPolicyRequiresUserGestureAndActiveApp() {
    for type in ["normal", "popup", "app"] {
      #expect(
        !NativeBrowserHost.shouldMakeRequestedWindowKey(
          type: type, userGesture: false, appIsActive: false))
      #expect(
        !NativeBrowserHost.shouldMakeRequestedWindowKey(
          type: type, userGesture: false, appIsActive: true))
      #expect(
        !NativeBrowserHost.shouldMakeRequestedWindowKey(
          type: type, userGesture: true, appIsActive: false))
      #expect(
        NativeBrowserHost.shouldMakeRequestedWindowKey(
          type: type, userGesture: true, appIsActive: true))
    }
    #expect(
      !NativeBrowserHost.shouldMakeRequestedWindowKey(
        type: "unknown", userGesture: true, appIsActive: true))

    #expect(
      NativeBrowserHost.shouldFocusPopupPage(
        type: "popup", userGesture: true, appIsActive: true))
    #expect(
      !NativeBrowserHost.shouldFocusPopupPage(
        type: "popup", userGesture: true, appIsActive: false))
    #expect(
      !NativeBrowserHost.shouldFocusPopupPage(
        type: "popup", userGesture: false, appIsActive: true))
    #expect(
      !NativeBrowserHost.shouldFocusPopupPage(
        type: "normal", userGesture: true, appIsActive: true))
    #expect(
      !NativeBrowserHost.shouldFocusPopupPage(
        type: "app", userGesture: true, appIsActive: true))
  }

  @Test func armedUserGesturePopupFocusesWebViewOnceWhenActive() throws {
    let fixture = try makeEngineFixture(appActive: true)
    defer { fixture.cleanUp() }

    fixture.engine.armInitialPopupFocus()
    #expect(fixture.engine.pendingInitialPopupFocus)

    fixture.window.isKeyForTest = true
    fixture.engine.focusPendingInitialPopupPage()

    #expect(!fixture.engine.pendingInitialPopupFocus)
    #expect(fixture.window.firstResponder === fixture.pageView)
    #expect(fixture.runtime.focusedTabIDs == [fixture.tab.id.uuidString])

    // One-shot: subsequent calls must not re-focus the page.
    fixture.engine.focusPendingInitialPopupPage()
    #expect(fixture.runtime.focusedTabIDs == [fixture.tab.id.uuidString])
  }

  @Test func deferredPopupMountFocusesWhenContainerMovesToKeyWindow() throws {
    let fixture = try makeEngineFixture(appActive: true, mountPage: false)
    defer { fixture.cleanUp() }

    fixture.window.isKeyForTest = true
    fixture.engine.armInitialPopupFocus()
    fixture.engine.focusPendingInitialPopupPage()

    // View is not mounted in the window yet; focus remains armed.
    #expect(fixture.engine.pendingInitialPopupFocus)
    #expect(fixture.runtime.focusedTabIDs.isEmpty)

    let container = ChromiumPageContainerView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    container.onMovedToWindow = { [weak engine = fixture.engine] in
      engine?.focusPendingInitialPopupPage()
    }
    _ = container.select(fixture.pageView, tabID: fixture.tab.id, liveTabs: [fixture.tab.id])
    defer { container.dismantle() }

    fixture.window.contentView?.addSubview(container)

    #expect(!fixture.engine.pendingInitialPopupFocus)
    #expect(fixture.window.firstResponder === fixture.pageView)
    #expect(fixture.runtime.focusedTabIDs == [fixture.tab.id.uuidString])
  }

  @Test func inactiveAppDisarmsInitialPopupFocusWithoutStealingFocus() throws {
    let fixture = try makeEngineFixture(appActive: false)
    defer { fixture.cleanUp() }

    fixture.window.isKeyForTest = true
    fixture.engine.armInitialPopupFocus()
    #expect(!fixture.engine.pendingInitialPopupFocus)
    fixture.engine.focusPendingInitialPopupPage()
    #expect(fixture.runtime.focusedTabIDs.isEmpty)
    #expect(fixture.window.firstResponder !== fixture.pageView)

    // Losing app activation while armed must disarm before focusing.
    fixture.appIsActive = true
    fixture.engine.armInitialPopupFocus()
    #expect(fixture.engine.pendingInitialPopupFocus)

    fixture.appIsActive = false
    fixture.engine.focusPendingInitialPopupPage()
    #expect(!fixture.engine.pendingInitialPopupFocus)
    #expect(fixture.runtime.focusedTabIDs.isEmpty)
    #expect(fixture.window.firstResponder !== fixture.pageView)
  }

  @Test func unarmedOrCancelledPopupDoesNotFocusWebView() throws {
    let fixture = try makeEngineFixture(appActive: true)
    defer { fixture.cleanUp() }

    fixture.window.isKeyForTest = true
    fixture.engine.focusPendingInitialPopupPage()
    #expect(fixture.runtime.focusedTabIDs.isEmpty)

    fixture.engine.armInitialPopupFocus()
    fixture.engine.cancelPendingInitialPopupFocus()
    #expect(!fixture.engine.pendingInitialPopupFocus)
    fixture.engine.focusPendingInitialPopupPage()
    #expect(fixture.runtime.focusedTabIDs.isEmpty)
    #expect(fixture.window.firstResponder !== fixture.pageView)
  }

  @Test func hostUserGesturePopupWhileActiveMakesKeyAndFocusesWebView() async throws {
    let fixture = try makeHostFixture(appActive: true)
    defer { fixture.cleanUp() }

    let profileID = fixture.profileID.uuidString
    let popupNativeID = try #require(fixture.runtime.onWindowRequest?(profileID, "popup", true))
    let popupContext = try #require(
      fixture.host.contexts.values.first { $0.nativeID == popupNativeID })
    let popupWindow = try #require(fixture.runtime.windows[popupNativeID])

    #expect(fixture.workspace.workspace.focusedWindowID == popupContext.id)
    #expect(popupContext.engine.pendingInitialPopupFocus)

    let popupTab = fixture.adoptPopupTab(in: popupContext)
    await flushMainQueue()

    #expect(popupWindow.makeKeyCount == 1)
    #expect(popupWindow.orderFrontCount == 0)
    #expect(!popupContext.engine.pendingInitialPopupFocus)
    #expect(popupWindow.firstResponder === fixture.runtime.tabViews[popupTab.uuidString])
    #expect(fixture.runtime.focusedTabIDs == [popupTab.uuidString])
  }

  @Test func hostUserGesturePopupWhileInactiveDoesNotStealFocus() async throws {
    let fixture = try makeHostFixture(appActive: false)
    defer { fixture.cleanUp() }

    let mainWindowID = try #require(fixture.workspace.workspace.focusedWindowID)
    let profileID = fixture.profileID.uuidString
    let popupNativeID = try #require(fixture.runtime.onWindowRequest?(profileID, "popup", true))
    let popupContext = try #require(
      fixture.host.contexts.values.first { $0.nativeID == popupNativeID })
    let popupWindow = try #require(fixture.runtime.windows[popupNativeID])

    #expect(fixture.workspace.workspace.focusedWindowID == mainWindowID)
    #expect(!popupContext.engine.pendingInitialPopupFocus)

    let popupTab = fixture.adoptPopupTab(in: popupContext)
    await flushMainQueue()

    #expect(popupWindow.makeKeyCount == 0)
    #expect(popupWindow.orderFrontCount == 1)
    #expect(fixture.runtime.focusedTabIDs.isEmpty)
    #expect(popupWindow.firstResponder !== fixture.runtime.tabViews[popupTab.uuidString])

    // Subsequent show request while inactive must still avoid stealing key focus.
    fixture.runtime.onWindowShowRequest?(popupNativeID, true)
    await flushMainQueue()
    #expect(popupWindow.makeKeyCount == 0)
    #expect(fixture.runtime.focusedTabIDs.isEmpty)
  }

  @Test func hostNonUserGesturePopupDoesNotStealFocus() async throws {
    let fixture = try makeHostFixture(appActive: true)
    defer { fixture.cleanUp() }

    let mainWindowID = try #require(fixture.workspace.workspace.focusedWindowID)
    let profileID = fixture.profileID.uuidString
    let popupNativeID = try #require(fixture.runtime.onWindowRequest?(profileID, "popup", false))
    let popupContext = try #require(
      fixture.host.contexts.values.first { $0.nativeID == popupNativeID })
    let popupWindow = try #require(fixture.runtime.windows[popupNativeID])

    #expect(fixture.workspace.workspace.focusedWindowID == mainWindowID)
    #expect(!popupContext.engine.pendingInitialPopupFocus)

    let popupTab = fixture.adoptPopupTab(in: popupContext)
    await flushMainQueue()

    #expect(popupWindow.makeKeyCount == 0)
    #expect(popupWindow.orderFrontCount == 1)
    #expect(fixture.runtime.focusedTabIDs.isEmpty)
    #expect(popupWindow.firstResponder !== fixture.runtime.tabViews[popupTab.uuidString])

    // Even an active show request must not make a non-user-gesture popup key.
    fixture.runtime.onWindowShowRequest?(popupNativeID, true)
    await flushMainQueue()
    #expect(popupWindow.makeKeyCount == 0)
    #expect(fixture.runtime.focusedTabIDs.isEmpty)
  }

  @Test func hostPopupLosingActiveStateBeforePresentCancelsFocus() async throws {
    let fixture = try makeHostFixture(appActive: true)
    defer { fixture.cleanUp() }

    let profileID = fixture.profileID.uuidString
    let popupNativeID = try #require(fixture.runtime.onWindowRequest?(profileID, "popup", true))
    let popupContext = try #require(
      fixture.host.contexts.values.first { $0.nativeID == popupNativeID })
    let popupWindow = try #require(fixture.runtime.windows[popupNativeID])
    let popupTab = fixture.adoptPopupTab(in: popupContext)

    // User switched to another app before the popup was presented.
    fixture.appIsActive = false
    await flushMainQueue()

    #expect(popupWindow.makeKeyCount == 0)
    #expect(popupWindow.orderFrontCount == 1)
    #expect(!popupContext.engine.pendingInitialPopupFocus)
    #expect(fixture.runtime.focusedTabIDs.isEmpty)
    #expect(popupWindow.firstResponder !== fixture.runtime.tabViews[popupTab.uuidString])
  }

  @Test func hostShowRequestFocusesGesturePopupOnlyWhenActive() async throws {
    let fixture = try makeHostFixture(appActive: true)
    defer { fixture.cleanUp() }

    let profileID = fixture.profileID.uuidString
    let popupNativeID = try #require(fixture.runtime.onWindowRequest?(profileID, "popup", true))
    let popupContext = try #require(
      fixture.host.contexts.values.first { $0.nativeID == popupNativeID })
    let popupWindow = try #require(fixture.runtime.windows[popupNativeID])

    // Present before the tab view exists so focus stays armed.
    await flushMainQueue()
    #expect(popupWindow.makeKeyCount == 1)
    #expect(popupContext.engine.pendingInitialPopupFocus)

    let popupTab = fixture.adoptPopupTab(in: popupContext)
    fixture.runtime.onWindowShowRequest?(popupNativeID, true)
    await flushMainQueue()

    #expect(popupWindow.makeKeyCount == 2)
    #expect(!popupContext.engine.pendingInitialPopupFocus)
    #expect(popupWindow.firstResponder === fixture.runtime.tabViews[popupTab.uuidString])
    #expect(fixture.runtime.focusedTabIDs == [popupTab.uuidString])
  }

  private func flushMainQueue() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async {
        DispatchQueue.main.async {
          continuation.resume()
        }
      }
    }
  }

  private func makeEngineFixture(appActive: Bool, mountPage: Bool = true) throws -> EngineFixture {
    var session = BrowserSession.fresh()
    let opened = session.open(URL(string: "https://signin.example/login")!)
    let tabID = try #require(opened)
    let tab = try #require(session.selectedPage?.tab)
    #expect(tab.id == tabID)
    let store = BrowserStore(session: session)
    store.library.onLoad = nil
    let runtime = PopupFocusRuntime()
    let window = RecordingPopupWindow()
    let pageView = AcceptFirstResponderView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    if mountPage {
      window.contentView?.addSubview(pageView)
    }
    let windowID = "popup-engine-window"
    runtime.windows[windowID] = window
    runtime.tabWindows[tab.id.uuidString] = windowID
    runtime.tabViews[tab.id.uuidString] = pageView
    let events = BrowserRuntimeEvents(runtime: runtime)
    let fixture = EngineFixture(
      appIsActive: appActive, runtime: runtime, window: window, pageView: pageView, tab: tab,
      store: store)
    let engine = try BrowserEngine(
      events: events, windowID: windowID, store: store, presentsNativePanels: false,
      isAppActive: { fixture.appIsActive })
    fixture.engine = engine
    return fixture
  }

  private func makeHostFixture(appActive: Bool) throws -> HostFixture {
    let root = FileManager.default.temporaryDirectory.appending(
      path: "shaar-popup-focus-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = WorkspaceFile(
      url: root.appending(path: "workspace.json"),
      legacySessionURL: root.appending(path: "session.json"))
    var session = BrowserSession.fresh()
    let opened = session.open(URL(string: "https://app.example/")!)
    _ = try #require(opened)
    let workspace = try BrowserWorkspaceStore(file: file, initialSession: session)
    let runtime = PopupFocusRuntime()
    let box = HostFixture(
      root: root, workspace: workspace, runtime: runtime,
      profileID: session.selectedSpace.profileID, appIsActive: appActive)
    let host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
      presentation: .visible, usesPrimaryWindow: false,
      isAppActive: { box.appIsActive })
    box.host = host
    try host.restore()
    return box
  }
}

@MainActor
private final class EngineFixture {
  var appIsActive: Bool
  let runtime: PopupFocusRuntime
  let window: RecordingPopupWindow
  let pageView: AcceptFirstResponderView
  let tab: BrowserTab
  let store: BrowserStore
  var engine: BrowserEngine!

  init(
    appIsActive: Bool, runtime: PopupFocusRuntime, window: RecordingPopupWindow,
    pageView: AcceptFirstResponderView, tab: BrowserTab, store: BrowserStore
  ) {
    self.appIsActive = appIsActive
    self.runtime = runtime
    self.window = window
    self.pageView = pageView
    self.tab = tab
    self.store = store
  }

  func cleanUp() {
    engine.suspensionTask?.cancel()
    window.close()
  }
}

@MainActor
private final class HostFixture {
  let root: URL
  let workspace: BrowserWorkspaceStore
  let runtime: PopupFocusRuntime
  let profileID: UUID
  var appIsActive: Bool
  var host: NativeBrowserHost!

  init(
    root: URL, workspace: BrowserWorkspaceStore, runtime: PopupFocusRuntime, profileID: UUID,
    appIsActive: Bool
  ) {
    self.root = root
    self.workspace = workspace
    self.runtime = runtime
    self.profileID = profileID
    self.appIsActive = appIsActive
  }

  func adoptPopupTab(in context: NativeBrowserContext) -> UUID {
    let tabID = UUID()
    let view = AcceptFirstResponderView(frame: NSRect(x: 0, y: 0, width: 480, height: 600))
    runtime.tabWindows[tabID.uuidString] = context.nativeID
    runtime.tabViews[tabID.uuidString] = view
    runtime.windows[context.nativeID]?.contentView?.addSubview(view)
    runtime.onNewTab?(
      tabID.uuidString, profileID.uuidString, "https://accounts.example/signin", nil, true)
    return tabID
  }

  func cleanUp() {
    host.detach()
    for window in runtime.windows.values { window.close() }
    try? FileManager.default.removeItem(at: root)
  }
}

private final class AcceptFirstResponderView: NSView {
  override var acceptsFirstResponder: Bool { true }
}

private final class RecordingPopupWindow: NSWindow {
  var isKeyForTest = false
  var makeKeyCount = 0
  var orderFrontCount = 0

  init() {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    contentView = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
  }

  override var isKeyWindow: Bool { isKeyForTest }

  override func makeKeyAndOrderFront(_ sender: Any?) {
    makeKeyCount += 1
    isKeyForTest = true
  }

  override func orderFront(_ sender: Any?) {
    orderFrontCount += 1
  }
}

private final class PopupFocusRuntime: ARCShaarRuntime, @unchecked Sendable {
  var windows: [String: RecordingPopupWindow] = [:]
  var tabWindows: [String: String] = [:]
  var tabViews: [String: NSView] = [:]
  var focusedTabIDs: [String] = []

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {}

  override func createWindowID(_ windowID: String) throws {
    MainActor.assumeIsolated {
      windows[windowID] = RecordingPopupWindow()
    }
  }

  override func closeWindowID(_ windowID: String) -> Bool {
    MainActor.assumeIsolated {
      windows.removeValue(forKey: windowID) != nil
    }
  }

  override func isWindowOpenID(_ windowID: String) -> Bool {
    MainActor.assumeIsolated {
      windows[windowID] != nil
    }
  }

  override func window(forID windowID: String) -> NSWindow? {
    MainActor.assumeIsolated {
      windows[windowID]
    }
  }

  override func hostView(forWindowID windowID: String) -> NSView? {
    MainActor.assumeIsolated {
      windows[windowID]?.contentView
    }
  }

  override func windowID(forTabID tabID: String) -> String? {
    MainActor.assumeIsolated {
      tabWindows[tabID]
    }
  }

  override func view(forTabID tabID: String) -> NSView? {
    MainActor.assumeIsolated {
      tabViews[tabID]
    }
  }

  override func activateTabID(_ tabID: String) {}

  override func focusTabID(_ tabID: String) {
    MainActor.assumeIsolated {
      focusedTabIDs.append(tabID)
    }
  }
}
