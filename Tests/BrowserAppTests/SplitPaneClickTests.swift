// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// One click selects the other pane of a split and reaches its page (#4114).
@Suite(.serialized, .mouseUpTurn) @MainActor
struct SplitPaneClickTests {
  @Test func theFirstClickInTheOtherPaneReachesItsPage() async throws {
    let fixture = try SplitClickFixture()
    defer { fixture.close() }
    let page = fixture.pages[1]
    let pane = try fixture.pane(1)
    var buttonIsDown = true
    pane.release.buttonIsDown = { buttonIsDown }

    pane.focusAfterPress(on: page, ordinaryClick: true)
    page.press()
    try await fixture.settle()
    #expect(fixture.selectedTab == fixture.tabs[0])
    page.letGo()
    buttonIsDown = false

    try await fixture.wait { fixture.selectedTab == fixture.tabs[1] }
    try await fixture.wait { page.isDescendant(of: fixture.host) }
    #expect(page.clicks == 1)
    #expect(page.cancelledPresses == 0)
    #expect(fixture.runtime.moves == 1)
    try await fixture.wait { fixture.window.firstResponder === page }
  }

  @Test func aPaneThatLeavesTheWindowForgetsThePress() async throws {
    let fixture = try SplitClickFixture()
    defer { fixture.close() }
    let pane = try fixture.pane(1)
    pane.release.buttonIsDown = { false }

    pane.focusAfterPress(on: fixture.pages[1], ordinaryClick: true)
    pane.removeFromSuperview()
    try await Task.sleep(for: .milliseconds(400))
    #expect(fixture.selectedTab == fixture.tabs[0])
  }

  @Test func theMouseUpEndsTheWaitAfterItsView() async throws {
    let wait = MouseReleaseWait()
    wait.buttonIsDown = { true }
    var ended = false
    wait.run { ended = true }

    let mouseUp = try #require(
      NSEvent.mouseEvent(
        with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
    NSApplication.shared.sendEvent(mouseUp)
    #expect(!ended)
    #expect(await eventually { ended })
  }

  @Test(arguments: [true, false])
  func activationReturnsTheKeyboardOnlyToAPageThatHadIt(_ pageHadIt: Bool) async throws {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://example.com")!))
    let tab = try #require(store.session.selectedPage?.tab.id)
    let window = SplitClickWindow()
    let runtime = ActivationMoveRuntime(window: window)
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "window", store: store,
      presentsNativePanels: false)
    let container = ChromiumPageContainerView(frame: window.frame)
    let field = SplitClickPage()
    window.contentView?.addSubview(container)
    window.contentView?.addSubview(field)
    container.select(runtime.page, tabID: tab, liveTabs: [tab])
    engine.liveTabs.insert(tab)
    defer {
      engine.suspensionTask?.cancel()
      window.close()
    }
    let holder = pageHadIt ? runtime.page : field
    #expect(window.makeFirstResponder(holder))

    engine.reconcile()
    try await Task.sleep(for: .milliseconds(50))
    #expect(runtime.moves == 1)
    #expect(runtime.page.superview === container)
    #expect(window.firstResponder === holder)
  }
}

/// A private window with two pages side by side. It is never shown.
@MainActor
private final class SplitClickFixture {
  let store: BrowserStore
  let window = SplitClickWindow()
  let host: NSView
  let tabs: [UUID]
  let runtime = SplitClickRuntime()
  private let session: PrivatePageSession

  var pages: [SplitClickPage] { tabs.compactMap { runtime.pages[$0.uuidString] } }
  var selectedTab: UUID? { store.session.selectedPage?.tab.id }

  init() throws {
    var browsing = BrowserSession.fresh()
    tabs = ["first", "second"].compactMap {
      browsing.open(URL(string: "https://\($0).example")!)
    }
    let didSplit = browsing.splitTabs(tabs[0], tabs[1], in: browsing.selectedSpaceID)
    #expect(didSplit)
    browsing.selectTab(tabs[0], in: browsing.selectedSpaceID)
    store = BrowserStore(session: browsing)
    for tab in tabs { runtime.pages[tab.uuidString] = SplitClickPage() }
    session = PrivatePageSession(
      runtime: runtime, contextID: "context", windowID: "window", firstTabID: tabs[0],
      store: store)
    session.reconcile()
    runtime.hostWindow = window
    runtime.onSelected = { [weak session] in session?.tabSelected($0) }
    host = NSHostingView(
      rootView: BrowserWindow(store: store).transaction { $0.disablesAnimations = true })
    window.contentView = host
    host.layoutSubtreeIfNeeded()
  }

  func pane(_ index: Int) throws -> SplitPaneFocusView {
    try #require(paneViews(in: host).first { $0.tabID == tabs[index] })
  }

  private func paneViews(in view: NSView) -> [SplitPaneFocusView] {
    (view as? SplitPaneFocusView).map { [$0] } ?? view.subviews.flatMap { paneViews(in: $0) }
  }

  func settle() async throws {
    for _ in 0..<5 {
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  func wait(until condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while ContinuousClock.now < deadline, !condition() {
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(condition())
  }

  func close() {
    window.contentView = nil
    window.close()
  }
}

/// Never shown; it only says that it has the keyboard.
private final class SplitClickWindow: NSWindow {
  init() {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760), styleMask: .borderless,
      backing: .buffered, defer: false)
    isReleasedWhenClosed = false
  }

  override var isKeyWindow: Bool { true }
}

/// Ends an open press when it changes windows, as Chromium's page view does.
private final class SplitClickPage: NSView {
  private(set) var clicks = 0
  private(set) var cancelledPresses = 0
  private var isPressed = false

  override var acceptsFirstResponder: Bool { true }

  func press() {
    isPressed = true
    window?.makeFirstResponder(self)
  }

  func letGo() {
    if isPressed { clicks += 1 }
    isPressed = false
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if isPressed { cancelledPresses += 1 }
    isPressed = false
  }
}

/// Selecting a tab takes its page out of the app's container, as the engine does.
private final class SplitClickRuntime: ARCChromiumRuntime, @unchecked Sendable {
  var pages: [String: SplitClickPage] = [:]
  var moves = 0
  var hostWindow: NSWindow?
  var onSelected: (@MainActor (UUID) -> Void)?

  override func window(forPrivateWindowID windowID: String, contextID: String) -> NSWindow? {
    hostWindow
  }
  override func view(forPrivateTabID tabID: String, windowID: String, contextID: String) -> NSView?
  {
    pages[tabID]
  }
  override func openPrivateTabID(
    _ tabID: String, windowID: String, contextID: String, url: String
  ) throws {}
  override func selectPrivateTabID(_ tabID: String, windowID: String, contextID: String) -> Bool {
    let page = pages[tabID]
    let onSelected = onSelected
    let id = UUID(uuidString: tabID)
    moves += 1
    MainActor.assumeIsolated {
      page?.removeFromSuperview()
      if let id { onSelected?(id) }
    }
    return true
  }
  override func focusPrivateTabID(_ tabID: String, windowID: String, contextID: String) -> Bool {
    true
  }
}

private final class ActivationMoveRuntime: ARCChromiumRuntime, @unchecked Sendable {
  let page: SplitClickPage
  var moves = 0
  private let hostWindow: NSWindow

  @MainActor init(window: NSWindow) {
    page = SplitClickPage()
    hostWindow = window
    super.init()
  }

  override func windowID(forTabID tabID: String) -> String? { "window" }
  override func window(forID windowID: String) -> NSWindow? { hostWindow }
  override func isWindowOpenID(_ windowID: String) -> Bool { true }
  override func view(forTabID tabID: String) -> NSView? { page }
  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {}
  override func focusTabID(_ tabID: String) {}
  override func activateTabID(_ tabID: String) {
    let page = page
    MainActor.assumeIsolated { page.removeFromSuperview() }
    moves += 1
  }
}
