// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// The click that closes the command panel also reaches the page (#4097).
@Suite(.serialized) @MainActor
struct CommandPanelClickTests {
  @Test(arguments: [NSEvent.EventType.leftMouseDown, .rightMouseDown, .otherMouseDown])
  func aClickOnThePageClosesThePanelAndReachesThePage(_ type: NSEvent.EventType) async throws {
    let fixture = try PanelClickFixture()
    defer { fixture.window.close() }
    let monitor = try await fixture.openPanel()
    let page = fixture.pages[1]

    #expect(fixture.hit(fixture.edge(of: page)) === page)
    monitor.closePanel(for: try fixture.event(type, at: fixture.edge(of: page)))
    #expect(!fixture.store.commandIsOpen)
  }

  /// Scrolling and dragging follow the same hit test. Neither closes the panel by itself.
  @Test func thePageKeepsEveryPointAroundThePanel() async throws {
    let fixture = try PanelClickFixture()
    defer { fixture.window.close() }
    let closed = fixture.pageHits()
    #expect(!closed.isEmpty)

    let monitor = try await fixture.openPanel()
    let panel = monitor.convert(monitor.bounds, to: nil)
    #expect(fixture.pageHits() == closed.filter { !panel.contains($0) })
    #expect(fixture.store.commandIsOpen)
  }

  @Test func aClickInsideThePanelStaysThere() async throws {
    let fixture = try PanelClickFixture()
    defer { fixture.window.close() }
    let monitor = try await fixture.openPanel()
    let panel = monitor.convert(monitor.bounds, to: nil)

    for point in [
      NSPoint(x: panel.midX, y: panel.midY), NSPoint(x: panel.minX + 20, y: panel.maxY - 6),
      NSPoint(x: panel.maxX - 20, y: panel.minY + 6),
    ] {
      monitor.closePanel(for: try fixture.event(.leftMouseDown, at: point))
      #expect(fixture.store.commandIsOpen)
      let hit = try #require(fixture.hit(point))
      #expect(ChromiumPageContainerView.tabID(under: hit) == nil)
    }
  }

  @Test func aClickOnTheOtherSplitPaneSelectsIt() async throws {
    let fixture = try PanelClickFixture()
    defer { fixture.window.close() }
    let tabs = fixture.tabs
    for index in [0, 1] {
      let monitor = try await fixture.openPanel()
      // The pane's own click monitor can run first and must leave the open panel alone.
      fixture.store.focusVisibleSplitPane(tabs[index])

      monitor.closePanel(
        for: try fixture.event(.leftMouseDown, at: fixture.edge(of: fixture.pages[index])))
      #expect(fixture.store.session.selectedPage?.tab.id == tabs[index])
    }
  }

  @Test func aSheetKeepsThePanelBehindIt() async throws {
    let fixture = try PanelClickFixture()
    defer { fixture.window.close() }
    let monitor = try await fixture.openPanel()
    fixture.store.sheet = .downloads(profileID: fixture.store.session.selectedSpace.profileID)

    monitor.closePanel(
      for: try fixture.event(.leftMouseDown, at: fixture.edge(of: fixture.pages[0])))
    #expect(fixture.store.commandIsOpen)
  }

  @Test func aClickInAnotherWindowKeepsThePanel() async throws {
    let fixture = try PanelClickFixture()
    let other = try PanelClickFixture()
    defer {
      fixture.window.close()
      other.window.close()
    }
    let monitor = try await fixture.openPanel()

    monitor.closePanel(for: try other.event(.leftMouseDown, at: other.edge(of: other.pages[0])))
    #expect(fixture.store.commandIsOpen)
  }

  @Test func theClickThatBringsTheWindowForwardKeepsThePanel() async throws {
    let fixture = try PanelClickFixture()
    defer { fixture.window.close() }
    let monitor = try await fixture.openPanel()
    let point = fixture.edge(of: fixture.pages[0])

    fixture.window.hasKeyboard = false
    monitor.closePanel(for: try fixture.event(.leftMouseDown, at: point))
    #expect(fixture.store.commandIsOpen)

    // After another app was in front, the window is key again before its click arrives.
    let click = try fixture.event(.leftMouseDown, at: point)
    fixture.takeKeyboard()
    monitor.closePanel(for: click)
    #expect(fixture.store.commandIsOpen)

    monitor.closePanel(for: try fixture.event(.leftMouseDown, at: point))
    #expect(!fixture.store.commandIsOpen)
  }

  @Test func theTitleBarAndTheWindowButtonsKeepThePanel() async throws {
    let fixture = try PanelClickFixture()
    defer { fixture.window.close() }
    let monitor = try await fixture.openPanel()
    let dragArea = try #require(fixture.titleBarPoints { $0 is WindowDragView }.first)
    let button = try #require(fixture.window.standardWindowButton(.closeButton))
    let frame = button.convert(button.bounds, to: nil)

    for point in [
      dragArea, NSPoint(x: frame.midX, y: frame.midY),
      NSPoint(x: 1, y: fixture.window.frame.midY),
    ] {
      monitor.closePanel(for: try fixture.event(.leftMouseDown, at: point))
      #expect(fixture.store.commandIsOpen)
    }
  }

  @Test func toolbarControlsAndTheSidebarCloseThePanel() async throws {
    let fixture = try PanelClickFixture()
    defer { fixture.window.close() }
    let controls = fixture.titleBarPoints { !($0 is WindowDragView) }
    for point in [try #require(controls.first), NSPoint(x: 100, y: 300)] {
      let monitor = try await fixture.openPanel()
      monitor.closePanel(for: try fixture.event(.leftMouseDown, at: point))
      #expect(!fixture.store.commandIsOpen)
    }
  }

  @Test func dockedToolsKeepTheKeyboardTheClickGaveThem() throws {
    let fixture = try PanelClickFixture()
    defer { fixture.window.close() }
    let page = fixture.pages[0]
    let tools = PanelClickPage()
    try #require(page.superview).addSubview(tools)

    #expect(fixture.window.makeFirstResponder(page))
    #expect(!ChromiumPageContainerView.dockedToolsHaveKeyboard(for: fixture.tabs[0]))
    #expect(fixture.window.makeFirstResponder(tools))
    #expect(ChromiumPageContainerView.dockedToolsHaveKeyboard(for: fixture.tabs[0]))
    #expect(!ChromiumPageContainerView.dockedToolsHaveKeyboard(for: fixture.tabs[1]))
  }
}

/// A browser window with two pages side by side. It is never shown.
@MainActor
private final class PanelClickFixture {
  let store: BrowserStore
  let window: PanelClickWindow
  let tabs: [UUID]
  private let session: PrivatePageSession
  private let runtime = PanelClickRuntime()
  private let size = NSSize(width: 1100, height: 760)

  var pages: [PanelClickPage] { tabs.compactMap { runtime.pages[$0.uuidString] } }

  init() throws {
    var browsing = BrowserSession.fresh()
    let opened = ["first", "second"].map {
      browsing.open(URL(string: "https://\($0).example")!)
    }
    tabs = opened.compactMap { $0 }
    let didSplit = browsing.splitTabs(tabs[0], tabs[1], in: browsing.selectedSpaceID)
    #expect(didSplit)
    store = BrowserStore(session: browsing)
    for tab in tabs { runtime.pages[tab.uuidString] = PanelClickPage() }
    session = PrivatePageSession(
      runtime: runtime, contextID: "context", windowID: "window", firstTabID: tabs[0],
      store: store)
    session.reconcile()
    window = PanelClickWindow(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.contentView = NSHostingView(
      rootView: BrowserWindow(store: store).transaction { $0.disablesAnimations = true })
    window.contentView?.layoutSubtreeIfNeeded()
  }

  func openPanel() async throws -> CommandPanelClickMonitorView {
    store.showCommand()
    for _ in 0..<80 {
      window.contentView?.layoutSubtreeIfNeeded()
      if let monitor = window.contentView.flatMap(clickMonitor), !monitor.bounds.isEmpty {
        return monitor
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    return try #require(window.contentView.flatMap(clickMonitor))
  }

  private func clickMonitor(in view: NSView) -> CommandPanelClickMonitorView? {
    (view as? CommandPanelClickMonitorView)
      ?? view.subviews.lazy.compactMap { self.clickMonitor(in: $0) }.first
  }

  /// A point of the page near its lower corner, away from the panel.
  func edge(of page: NSView) -> NSPoint {
    let frame = page.convert(page.bounds, to: nil)
    return NSPoint(x: frame.midX, y: frame.minY + 12)
  }

  func hit(_ point: NSPoint) -> NSView? { window.contentView?.hitTest(point) }

  /// Points right of the window buttons, in the middle of the title bar.
  func titleBarPoints(where matches: (NSView) -> Bool) -> [NSPoint] {
    let y = (window.contentLayoutRect.maxY + size.height) / 2
    return stride(from: 90, to: size.width - 20, by: 4).map { NSPoint(x: $0, y: y) }
      .filter { hit($0).map(matches) == true }
  }

  func takeKeyboard() {
    window.hasKeyboard = true
    NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
  }

  func pageHits() -> [NSPoint] {
    let columns = stride(from: 5, to: size.width, by: 30)
    let rows = stride(from: 5, to: size.height, by: 30)
    return columns.flatMap { x in rows.map { NSPoint(x: x, y: $0) } }
      .filter { hit($0) is PanelClickPage }
  }

  func event(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
    try #require(
      NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
  }
}

/// Never shown; it only says that it has the keyboard.
private final class PanelClickWindow: NSWindow {
  var hasKeyboard = true

  override var isKeyWindow: Bool { hasKeyboard }
}

private final class PanelClickPage: NSView {
  override var acceptsFirstResponder: Bool { true }
}

private final class PanelClickRuntime: ARCChromiumRuntime, @unchecked Sendable {
  var pages: [String: PanelClickPage] = [:]

  override func view(forPrivateTabID tabID: String, windowID: String, contextID: String) -> NSView?
  {
    pages[tabID]
  }
  override func openPrivateTabID(
    _ tabID: String, windowID: String, contextID: String, url: String
  ) throws {}
  override func selectPrivateTabID(_ tabID: String, windowID: String, contextID: String) -> Bool {
    true
  }
}
