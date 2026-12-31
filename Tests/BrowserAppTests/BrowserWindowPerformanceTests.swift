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

@MainActor
private final class PerformanceEvents {
  var views: [String: NSView] = [:]
  var loaded: [String] = []
  var downloads: [String] = []
}

private final class PerformanceRuntime: PageRuntimeStandIn {
  nonisolated let events = PerformanceEvents()

  override func extensionActionTitle(forID extensionID: String, tabID: String) -> String? { nil }
  override func downloadsDirectory(forProfileID profileID: String) -> URL? { nil }
  override func extensionsDirectory(forProfileID profileID: String) -> URL? { nil }
  override func manageExtensions(
    forProfileID profileID: String, operation: ARCExtensionManagementOperation,
    extensionID: String?, enabled: Bool, completion: @escaping (String?) -> Void
  ) {
    completion("[]")
  }

  override func isWindowOpenID(_ windowID: String) -> Bool { true }
  override func view(forTabID tabID: String) -> NSView? {
    MainActor.assumeIsolated { [events] in events.views[tabID] }
  }
  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    MainActor.assumeIsolated { [events] in events.loaded.append(profileID) }
    completion(nil)
  }
  override func refreshDownloads(forProfileID profileID: String) {
    MainActor.assumeIsolated { [events] in events.downloads.append(profileID) }
  }
}

@Suite(.serialized, .keyboardTurn) @MainActor
struct BrowserWindowPerformanceTests {
  @Test func spaceSwitchReusesTheNativeContainerThroughLoadingAndRebindsActions() async throws {
    var session = BrowserSession.fresh()
    let space = session.selectedSpaceID
    let firstURL = try #require(URL(string: "https://one.example"))
    let secondURL = try #require(URL(string: "https://two.example"))
    let firstID = session.open(firstURL)
    let spaceID = session.addSpace(name: "Second")
    let secondID = session.open(secondURL)
    let first = try #require(firstID)
    let secondSpace = try #require(spaceID)
    let second = try #require(secondID)
    session.selectSpace(space)
    let store = BrowserStore(session: session)
    let runtime = PerformanceRuntime()
    let engine = try BrowserEngine(events: BrowserRuntimeEvents(runtime: runtime), store: store)
    let firstPage = NSView()
    let secondPage = NSView()
    runtime.events.views[first.uuidString] = firstPage
    engine.liveTabs = [first]
    let page = PageState(loading: false, canGoBack: false, canGoForward: false)
    engine.setPage(page, for: first)
    let host = NSHostingView(rootView: BrowserWindow(store: store))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer {
      engine.suspensionTask?.cancel()
      window.contentView = nil
      window.close()
    }
    try #require(
      await eventually(within: .seconds(3)) {
        host.layoutSubtreeIfNeeded()
        return firstPage.superview != nil
      })
    let container = try #require(firstPage.superview as? ChromiumPageContainerView)
    #expect(container.contextMenuActions?.currentURL() == firstURL)
    if let screen = window.screen {
      container.layer?.contentsScale = 3
      NotificationCenter.default.post(
        name: NSWindow.didChangeBackingPropertiesNotification, object: window)
      #expect(container.layer?.contentsScale == screen.backingScaleFactor)
    }
    var widths: Set<CGFloat> = []
    firstPage.postsFrameChangedNotifications = true
    let token = NotificationCenter.default.addObserver(
      forName: NSView.frameDidChangeNotification, object: firstPage, queue: .main
    ) { _ in
      MainActor.assumeIsolated { _ = widths.insert(firstPage.frame.width) }
    }
    defer { NotificationCenter.default.removeObserver(token) }
    let pinned = container.bounds.width
    store.sidebarIsVisible = false
    #expect(
      await eventually(within: .seconds(2)) {
        host.layoutSubtreeIfNeeded()
        return container.bounds.width > pinned
      })
    #expect(widths == [container.bounds.width])
    widths.removeAll()
    let expanded = container.bounds.width
    #expect(store.showLibraryDrawer(.downloads))
    #expect(
      await eventually(within: .seconds(2)) {
        host.layoutSubtreeIfNeeded()
        return container.bounds.width < expanded
      })
    #expect(widths == [container.bounds.width])
    store.closeLibraryDrawer()
    // The runtime can still return a view from the previous window during a transfer.
    let previousParent = NSView()
    previousParent.addSubview(secondPage)
    runtime.events.views[second.uuidString] = secondPage
    store.session.selectSpace(secondSpace)
    #expect(
      await eventually(within: .seconds(2)) {
        host.layoutSubtreeIfNeeded()
        return container.pageView == nil && container.contextMenuActions?.currentURL() == secondURL
      })
    #expect(secondPage.superview === previousParent)
    engine.liveTabs.insert(second)
    engine.setPage(page, for: second)
    #expect(
      await eventually(within: .seconds(2)) {
        host.layoutSubtreeIfNeeded()
        return secondPage.superview === container
      })
    #expect(firstPage.isHidden)
    store.session.selectSpace(space)
    #expect(
      await eventually(within: .seconds(2)) {
        host.layoutSubtreeIfNeeded()
        return container.pageView === firstPage
      })
    #expect(container.contextMenuActions?.currentURL() == firstURL)
    #expect(!window.isVisible && !window.isKeyWindow && !window.isMainWindow)
  }

  @Test func offscreenAndReducedMotionSlidesSnapToTheTarget() {
    let slide = SidebarSlide(offset: 0)
    slide.move(to: -240, reduceMotion: false)
    #expect(slide.offset == -240)
    slide.move(to: 0, reduceMotion: true)
    #expect(slide.offset == 0)
  }

  @Test func hiddenPagesKeepTheirSizeUntilReactivation() {
    let view = ChromiumPageContainerView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
    defer { view.dismantle() }
    let first = NSView()
    let second = NSView()
    let a = UUID()
    let b = UUID()
    view.select(first, tabID: a, liveTabs: [a, b])
    view.select(second, tabID: b, liveTabs: [a, b])
    view.setFrameSize(NSSize(width: 960, height: 600))
    view.layoutSubtreeIfNeeded()
    #expect(first.frame.width == 640)
    #expect(second.frame == view.bounds)
    view.select(first, tabID: a, liveTabs: [a, b])
    #expect(first.frame == view.bounds)
  }

  @Test func resizeKeepsActionsAndDisablesLayerInterpolation() throws {
    let view = ChromiumPageContainerView()
    #expect(view.layerContentsPlacement == .topLeft)
    #expect(!view.preservesContentDuringLiveResize)
    let layer = try #require(view.layer)
    for key in ["bounds", "position", "frame", "contents", "sublayers"] {
      #expect(layer.actions?[key] is NSNull)
    }
    let store = BrowserStore()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: PerformanceRuntime()), store: store)
    defer { engine.suspensionTask?.cancel() }
    let tab = UUID()
    view.configureActions(engine: engine, tabID: tab)
    view.contextMenuActions?.canGoBack = { true }
    for width in 500..<522 {
      view.setFrameSize(NSSize(width: width, height: 600))
      view.configureActions(engine: engine, tabID: tab)
    }
    #expect(view.contextMenuActions?.canGoBack() == true)
    view.configureActions(engine: engine, tabID: UUID())
    #expect(view.contextMenuActions?.canGoBack() == false)
    view.dismantle()
    #expect(view.contextMenuActions == nil)
  }

  @Test func cachedPagesEvictOldestWithoutDestroyingTheSelectedView() throws {
    let view = ChromiumPageContainerView()
    defer { view.dismantle() }
    let ids = (0...HardwarePerformanceProfile.current.cachedPageLimit).map { _ in UUID() }
    let pages = ids.map { _ in NSView() }
    let live = Set(ids)
    for (tab, page) in zip(ids, pages) {
      view.select(page, tabID: tab, liveTabs: live)
    }
    #expect(pages[0].superview == nil)
    #expect(pages[1].superview === view)
    #expect(view.pageView === pages.last)
    view.select(pages[0], tabID: ids[0], liveTabs: live)
    #expect(view.pageView === pages[0])
    #expect(pages[1].superview == nil)
  }

  @Test func geometryCoalescesBurstsAndFlushesAtLiveResizeEnd() throws {
    let geometry = WindowGeometryCoalescer()
    var saves = 0
    geometry.save = { saves += 1 }
    geometry.changed(inLiveResize: false)
    let timer = try #require(geometry.timer)
    for _ in 0..<120 { geometry.changed(inLiveResize: false) }
    #expect(timer === geometry.timer)
    #expect(saves == 0)
    timer.fire()
    #expect(saves == 1)
    #expect(geometry.timer == nil)
    geometry.changed(inLiveResize: false)
    let pending = try #require(geometry.timer)
    for _ in 0..<120 { geometry.changed(inLiveResize: true) }
    #expect(!pending.isValid && geometry.timer == nil)
    #expect(saves == 1)
    geometry.flush()
    #expect(saves == 2)
    geometry.changed(inLiveResize: false)
    geometry.cancel()
    #expect(saves == 2)
  }

  @Test func launchLoadsActiveFirstAndPromotesUserSelectionBeforeIdle() async throws {
    var session = BrowserSession.fresh()
    let firstSpace = session.selectedSpaceID
    let first = session.selectedSpace.profileID.uuidString
    let background = session.spaces[1].profileID.uuidString
    _ = session.addSpace(name: "Active")
    let active = session.selectedSpace.profileID.uuidString
    let store = BrowserStore(session: session)
    let runtime = PerformanceRuntime()
    let engine = try BrowserEngine(events: BrowserRuntimeEvents(runtime: runtime), store: store)
    defer { engine.suspensionTask?.cancel() }
    var requests: [LibraryKey] = []
    store.library.onLoad = { key, _, _ in requests.append(key) }
    engine.reconcile()
    engine.reconcile()
    #expect(runtime.events.loaded == [active])
    store.session.selectSpace(firstSpace)
    engine.reconcile()
    #expect(runtime.events.loaded == [active, first])
    #expect(requests.isEmpty && runtime.events.downloads.isEmpty)
    let expectedDownloads = Set(session.profiles.map(\.id.uuidString))
    #expect(
      await eventually(within: .seconds(4)) {
        expectedDownloads.isSubset(of: Set(runtime.events.downloads))
      }
    )
    #expect(runtime.events.loaded == [active, first, background])
    for profile in session.profiles {
      #expect(requests.contains(LibraryKey(profileID: profile.id, section: .history)))
      #expect(requests.contains(LibraryKey(profileID: profile.id, section: .bookmarks)))
      #expect(runtime.events.downloads.contains(profile.id.uuidString))
    }
  }
}
