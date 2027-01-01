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

/// The click that closes the command panel also reaches the page (#4097).
@Suite(.serialized, .keyboardTurn, .mouseUpTurn) @MainActor
struct CommandPanelClickTests {
  @Test func aClosedPanelWindowGivesUpTheKeyboard() async throws {
    let fixture = try PanelClickFixture()
    defer {
      fixture.close()
      #expect(!fixture.window.isKeyWindow)
    }
    _ = try await fixture.openPanel()
    _ = try await fixture.searchEditor()
    #expect(fixture.window.isKeyWindow)
  }

  @Test(arguments: [NSEvent.EventType.leftMouseDown, .rightMouseDown, .otherMouseDown])
  func aClickOnThePageClosesThePanelAndReachesThePage(_ type: NSEvent.EventType) async throws {
    let fixture = try PanelClickFixture()
    defer { fixture.close() }
    let monitor = try await fixture.openPanel()
    let page = fixture.pages[1]

    #expect(fixture.hit(fixture.edge(of: page)) === page)
    monitor.closePanel(for: try fixture.event(type, at: fixture.edge(of: page)))
    #expect(!fixture.store.commandIsOpen)
  }

  /// Scrolling and dragging follow the same hit test. Neither closes the panel by itself.
  @Test func thePageKeepsEveryPointAroundThePanel() async throws {
    let fixture = try PanelClickFixture()
    defer { fixture.close() }
    let closed = fixture.pageHits()
    #expect(!closed.isEmpty)

    let monitor = try await fixture.openPanel()
    let panel = monitor.convert(monitor.bounds, to: nil)
    #expect(fixture.pageHits() == closed.filter { !panel.contains($0) })
    #expect(fixture.store.commandIsOpen)
  }

  @Test func aClickInsideThePanelStaysThere() async throws {
    let fixture = try PanelClickFixture()
    defer { fixture.close() }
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
    defer { fixture.close() }
    let tabs = fixture.tabs
    // AppKit does not promise which of the two click monitors runs first.
    for (index, paneIsFirst) in [(0, true), (1, true), (0, false), (1, false)] {
      let monitor = try await fixture.openPanel()
      let pane = try fixture.pane(index)
      let page = fixture.pages[index]
      let press = try fixture.event(.leftMouseDown, at: fixture.edge(of: page))
      let before = fixture.store.session.selectedPage?.tab.id

      if paneIsFirst { pane.focusAfterPress(on: page, ordinaryClick: true) }
      monitor.closePanel(for: press)
      if !paneIsFirst { pane.focusAfterPress(on: page, ordinaryClick: true) }
      #expect(!fixture.store.commandIsOpen)
      #expect(fixture.store.session.selectedPage?.tab.id == before)

      NSApplication.shared.sendEvent(try fixture.event(.leftMouseUp, at: fixture.edge(of: page)))
      #expect(await eventually { fixture.store.session.selectedPage?.tab.id == tabs[index] })
    }
  }

  @Test func aClickForTheMenuSelectsTheOtherPaneAtOnce() async throws {
    let fixture = try PanelClickFixture()
    defer { fixture.close() }
    let clicks: [(Int, NSEvent.EventType, NSEvent.ModifierFlags)] = [
      (1, .leftMouseDown, .control), (0, .rightMouseDown, []),
    ]
    for (index, type, modifiers) in clicks {
      let monitor = try await fixture.openPanel()
      #expect(fixture.store.session.selectedPage?.tab.id != fixture.tabs[index])
      let point = fixture.edge(of: fixture.pages[index])
      monitor.closePanel(for: try fixture.event(type, at: point, modifiers: modifiers))
      #expect(fixture.store.session.selectedPage?.tab.id == fixture.tabs[index])
    }
  }

  @Test func aSheetKeepsThePanelBehindIt() async throws {
    let fixture = try PanelClickFixture()
    defer { fixture.close() }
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
      fixture.close()
      other.close()
    }
    let monitor = try await fixture.openPanel()

    monitor.closePanel(for: try other.event(.leftMouseDown, at: other.edge(of: other.pages[0])))
    #expect(fixture.store.commandIsOpen)
  }

  @Test func theClickThatBringsTheWindowForwardKeepsThePanel() async throws {
    let fixture = try PanelClickFixture()
    defer { fixture.close() }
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

  /// The page takes the keyboard from the same click, so the open panel must take it back (#4097).
  @Test(arguments: ReturnOrder.allCases)
  func thePanelHasTheKeyboardAfterTheClickThatBringsTheWindowForward(_ order: ReturnOrder)
    async throws
  {
    let fixture = try PanelClickFixture()
    defer { fixture.close() }
    let monitor = try await fixture.openPanel()
    var typed = "abc"
    try await fixture.searchEditor().insertText(
      typed, replacementRange: NSRange(location: NSNotFound, length: 0))

    for letter in ["d", "e"] {
      fixture.window.hasKeyboard = false
      try await fixture.clickPage(monitor, order: order)
      let editor = try await fixture.searchEditor()
      #expect(fixture.store.commandIsOpen)
      #expect(editor.string == typed)
      #expect(editor.selectedRange() == NSRange(location: typed.count, length: 0))

      editor.insertText(letter, replacementRange: NSRange(location: NSNotFound, length: 0))
      typed += letter
      #expect(fixture.store.commandQuery == typed)
    }
  }

  @Test func theFieldGetsTheKeyboardEvenIfItHadLostItBefore() async throws {
    let fixture = try PanelClickFixture()
    defer { fixture.close() }
    let monitor = try await fixture.openPanel()
    try await fixture.searchEditor().insertText(
      "abc", replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(fixture.window.makeFirstResponder(fixture.pages[1]))
    try await Task.sleep(for: .milliseconds(20))
    #expect(fixture.window.firstResponder === fixture.pages[1])

    fixture.window.hasKeyboard = false
    try await fixture.clickPage(monitor, order: .clickThenKey)
    let editor = try await fixture.searchEditor()
    #expect(editor.string == "abc")
    #expect(editor.selectedRange() == NSRange(location: 3, length: 0))
  }

  @Test func theEmptySpaceAroundTheAddressIsTitleBar() async throws {
    let fixture = try PanelClickFixture(isSplit: false)
    defer { fixture.close() }
    let monitor = try await fixture.openPanel()
    let address = try #require(fixture.widestTitleBarControl())
    // The address is short and centered in the space it can take.
    for empty in [
      NSPoint(x: address.midX - 200, y: address.midY),
      NSPoint(x: address.midX, y: address.midY + 14),
    ] {
      #expect(fixture.hit(empty) is WindowDragView)
      monitor.closePanel(for: try fixture.event(.leftMouseDown, at: empty))
      #expect(fixture.store.commandIsOpen)
    }

    let middle = NSPoint(x: address.midX, y: address.midY)
    monitor.closePanel(for: try fixture.event(.leftMouseDown, at: middle))
    #expect(!fixture.store.commandIsOpen)
  }

  @Test func theTitleBarAndTheWindowButtonsKeepThePanel() async throws {
    let fixture = try PanelClickFixture()
    defer { fixture.close() }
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
    defer { fixture.close() }
    let controls = fixture.titleBarPoints { !($0 is WindowDragView) }
    for point in [try #require(controls.first), NSPoint(x: 100, y: 300)] {
      let monitor = try await fixture.openPanel()
      monitor.closePanel(for: try fixture.event(.leftMouseDown, at: point))
      #expect(!fixture.store.commandIsOpen)
    }
  }

  @Test func dockedToolsKeepTheKeyboardTheClickGaveThem() throws {
    let fixture = try PanelClickFixture()
    defer { fixture.close() }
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

/// What AppKit can do in which order for one click on a page of a window that is not in use.
enum ReturnOrder: CaseIterable {
  /// The other window of the app was in use.
  case clickThenKey
  /// Another app was in use, and the window is key before the click arrives.
  case keyThenClick
  /// Another app was in use, and the window becomes key after the click.
  case clickThenKeyLater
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

  init(isSplit: Bool = true) throws {
    var browsing = BrowserSession.fresh()
    let opened = ["first", "second"].map {
      browsing.open(URL(string: "https://\($0).example")!)
    }
    tabs = opened.compactMap { $0 }
    if isSplit {
      let didSplit = browsing.splitTabs(tabs[0], tabs[1], in: browsing.selectedSpaceID)
      #expect(didSplit)
    }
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

  func close() {
    store.dismissCommand()
    window.contentView = nil
    window.close()
  }

  func openPanel() async throws -> CommandPanelClickMonitorView {
    store.showCommand()
    _ = await eventually {
      window.contentView?.layoutSubtreeIfNeeded()
      return window.contentView.flatMap(clickMonitor).map { !$0.bounds.isEmpty } ?? false
    }
    return try #require(window.contentView.flatMap(clickMonitor))
  }

  /// The panel's text editor, once it has the keyboard.
  func searchEditor() async throws -> NSTextView {
    _ = await eventually {
      window.contentView?.layoutSubtreeIfNeeded()
      return focusedSearchEditor != nil
    }
    return try #require(focusedSearchEditor)
  }

  private var focusedSearchEditor: NSTextView? {
    guard let editor = window.firstResponder as? NSTextView,
      (editor.delegate as? NSTextField)?.placeholderString == CommandPanel.searchPrompt
    else { return nil }
    return editor
  }

  func clickPage(_ monitor: CommandPanelClickMonitorView, order: ReturnOrder) async throws {
    let page = pages[0]
    let click = try event(.leftMouseDown, at: edge(of: page))
    if order == .keyThenClick {
      takeKeyboard()
      try await Task.sleep(for: .milliseconds(20))
    }
    monitor.closePanel(for: click)
    if order == .clickThenKey { takeKeyboard() }
    #expect(window.makeFirstResponder(page))
    try await Task.sleep(for: .milliseconds(20))
    if order == .clickThenKeyLater { takeKeyboard() }
  }

  private func clickMonitor(in view: NSView) -> CommandPanelClickMonitorView? {
    (view as? CommandPanelClickMonitorView)
      ?? view.subviews.lazy.compactMap { self.clickMonitor(in: $0) }.first
  }

  func pane(_ index: Int) throws -> SplitPaneFocusView {
    try #require(window.contentView.flatMap { pane(tabs[index], in: $0) })
  }

  private func pane(_ tab: UUID, in view: NSView) -> SplitPaneFocusView? {
    (view as? SplitPaneFocusView).flatMap { $0.tabID == tab ? $0 : nil }
      ?? view.subviews.lazy.compactMap { self.pane(tab, in: $0) }.first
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

  func widestTitleBarControl() -> NSRect? {
    let points = titleBarPoints { !($0 is WindowDragView) }
    var controls: [NSRect] = []
    for point in points {
      if let last = controls.last, point.x - last.maxX <= 4 {
        controls[controls.count - 1].size.width = point.x - last.minX
      } else {
        controls.append(NSRect(origin: point, size: .zero))
      }
    }
    return controls.max { $0.width < $1.width }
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

  func event(
    _ type: NSEvent.EventType, at point: NSPoint, modifiers: NSEvent.ModifierFlags = []
  ) throws -> NSEvent {
    try #require(
      NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: modifiers,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
  }
}

/// Never shown; it only says that it has the keyboard.
private final class PanelClickWindow: FieldTestWindow {
  var hasKeyboard = true

  override var claimsKeyboard: Bool { hasKeyboard }
}

private final class PanelClickPage: NSView {
  override var acceptsFirstResponder: Bool { true }
}

private final class PanelClickRuntime: ARCChromiumRuntime, @unchecked Sendable {
  var pages: [String: PanelClickPage] = [:]

  override func focusPrivateTabID(_ tabID: String, windowID: String, contextID: String) -> Bool {
    true
  }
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
