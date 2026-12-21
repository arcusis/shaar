// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Testing

@testable import ArcusisBrowser

/// Control-Tab goes to the last used tab (#4086). The host and the tab switcher each have an event
/// monitor, and AppKit calls them in either order, so each rule is checked in both orders.
@Suite @MainActor
struct ControlTabTests {
  @Test(arguments: MonitorOrder.allCases)
  func controlTabGoesBackAndForthBetweenTheTwoLastUsedTabs(_ order: MonitorOrder) throws {
    let fixture = try ControlTabFixture(order: order)
    defer { fixture.cleanUp() }
    let tabs = fixture.tabs
    fixture.use(tabs[2], tabs[0], tabs[1])

    #expect(fixture.press(.control) == nil)
    #expect(fixture.selected == tabs[1], "The tab changes when Control is released")
    fixture.releaseControl()
    #expect(fixture.selected == tabs[0])

    #expect(fixture.press(.control) == nil)
    fixture.releaseControl()
    #expect(fixture.selected == tabs[1])
  }

  @Test(arguments: MonitorOrder.allCases)
  func holdingControlWalksFromTheLastUsedToTheOldestTabAndWraps(_ order: MonitorOrder) throws {
    let fixture = try ControlTabFixture(order: order)
    defer { fixture.cleanUp() }
    let tabs = fixture.tabs
    fixture.use(tabs[2], tabs[0], tabs[1])

    var walked: [UUID] = []
    for _ in 1...4 {
      #expect(fixture.press(.control) == nil)
      walked.append(try #require(fixture.highlighted))
    }
    #expect(walked == [tabs[0], tabs[2], tabs[1], tabs[0]])
    #expect(fixture.press([.control, .shift]) == nil)
    #expect(fixture.highlighted == tabs[1])
    #expect(fixture.selected == tabs[1])
  }

  @Test(arguments: MonitorOrder.allCases)
  func controlShiftTabStartsFromTheOldestTab(_ order: MonitorOrder) throws {
    let fixture = try ControlTabFixture(order: order)
    defer { fixture.cleanUp() }
    let tabs = fixture.tabs
    fixture.use(tabs[2], tabs[0], tabs[1])

    #expect(fixture.press([.control, .shift]) == nil)
    fixture.releaseControl()
    #expect(fixture.selected == tabs[2])
  }

  @Test(arguments: MonitorOrder.allCases)
  func aClosedTabIsSkipped(_ order: MonitorOrder) throws {
    let fixture = try ControlTabFixture(order: order)
    defer { fixture.cleanUp() }
    let tabs = fixture.tabs
    fixture.use(tabs[2], tabs[0], tabs[1])
    fixture.store.closeTab(tabs[0])

    #expect(fixture.press(.control) == nil)
    fixture.releaseControl()
    #expect(fixture.selected == tabs[2])
  }

  @Test(arguments: MonitorOrder.allCases)
  func openPanelsKeepTheTabBehindThem(_ order: MonitorOrder) throws {
    let panels: [(BrowserStore) -> Void] = [
      { $0.commandIsOpen = true },
      { $0.sheet = .downloads(profileID: $0.session.selectedSpace.profileID) },
      { _ = $0.showLibraryDrawer(.downloads) },
    ]
    for open in panels {
      let fixture = try ControlTabFixture(order: order)
      defer { fixture.cleanUp() }
      fixture.use(fixture.tabs[0], fixture.tabs[1])
      open(fixture.store)
      #expect(!TabSwitching.isAllowed(in: fixture.store, window: fixture.window))

      for modifiers in [NSEvent.ModifierFlags.control, [.control, .shift]] {
        #expect(fixture.press(modifiers) != nil)
        #expect(fixture.highlighted == nil)
        #expect(fixture.selected == fixture.tabs[1])
      }
    }
  }

  @Test(arguments: MonitorOrder.allCases)
  func otherModifiersAndKeyUpAreNotControlTab(_ order: MonitorOrder) throws {
    let fixture = try ControlTabFixture(order: order)
    defer { fixture.cleanUp() }
    let selected = fixture.selected

    for modifiers in [[], .shift, [.control, .option], [.control, .command]]
      as [NSEvent.ModifierFlags]
    {
      #expect(fixture.press(modifiers) != nil)
    }
    #expect(fixture.press(.control, type: .keyUp) != nil)
    #expect(fixture.highlighted == nil)
    #expect(fixture.selected == selected)
  }

  /// A floating video or document has the keyboard but no tabs. Its window's tabs switch.
  @Test(arguments: MonitorOrder.allCases)
  func aFloatingWindowSwitchesTheTabsOfItsOwner(_ order: MonitorOrder) throws {
    let fixture = try ControlTabFixture(order: order)
    defer { fixture.cleanUp() }
    let tabs = fixture.tabs
    fixture.use(tabs[2], tabs[0], tabs[1])
    fixture.floating.title = try #require(fixture.store.session.selectedPage?.tab.title)
    fixture.giveKeyboard(to: fixture.floating)

    #expect(fixture.press(.control) == nil)
    #expect(fixture.highlighted == tabs[0])
    fixture.releaseControl()
    #expect(fixture.selected == tabs[0])
  }

  @Test(arguments: MonitorOrder.allCases)
  func escapeKeepsTheTab(_ order: MonitorOrder) throws {
    let fixture = try ControlTabFixture(order: order)
    defer { fixture.cleanUp() }
    let selected = fixture.selected

    #expect(fixture.press(.control) == nil)
    #expect(fixture.press(.control, keyCode: 53) == nil)
    fixture.releaseControl()
    #expect(fixture.selected == selected)
  }

  @Test(arguments: MonitorOrder.allCases)
  func onlyTheWindowWithTheKeyboardSwitches(_ order: MonitorOrder) throws {
    let fixture = try ControlTabFixture(order: order, additionalWindow: true)
    defer { fixture.cleanUp() }
    let other = try #require(fixture.otherStore)
    for index in 1...2 { other.perform(.open(URL(string: "https://other\(index).example")!)) }
    let otherSelected = other.session.selectedPage?.tab.id
    fixture.use(fixture.tabs[2], fixture.tabs[0], fixture.tabs[1])

    #expect(fixture.press(.control) == nil)
    #expect(other.tabSwitcher.choices.isEmpty)
    fixture.releaseControl()
    #expect(fixture.selected == fixture.tabs[0])
    #expect(other.session.selectedPage?.tab.id == otherSelected)
  }

  /// The order of use is not saved. A restored window starts with its selected tab and then the
  /// sidebar, whatever order the tabs were used in before.
  @Test func aRestoredWindowStartsInSidebarOrder() throws {
    var session = BrowserSession.fresh()
    let spaceID = session.selectedSpaceID
    let opened = ["one", "two", "three"].map { session.open(URL(string: "https://\($0).example")!) }
    let tabs = opened.compactMap { $0 }
    let favorites = ["four", "five"].compactMap {
      session.addFavorite(
        profileID: session.selectedSpace.profileID,
        originalURL: URL(string: "https://\($0).example")!)
    }
    let favoriteTabs = favorites.compactMap { session.openFavorite($0) }
    let reordered = session.moveFavorite(
      favorites[1], in: session.selectedSpace.profileID, before: favorites[0])
    #expect(reordered)
    session.selectOrdinaryTab(tabs[1], in: spaceID)

    for _ in 1...2 {
      let store = BrowserStore(session: session)
      store.tabSwitcher.advance(store: store, reverse: false)
      #expect(
        store.tabSwitcher.choices == [
          tabs[1], tabs[0], tabs[2], favoriteTabs[1], favoriteTabs[0],
        ])
    }
  }
}

enum MonitorOrder: CaseIterable {
  case switcherFirst, hostFirst
}

@MainActor
private func storeWithTabs(_ count: Int) -> BrowserStore {
  let store = BrowserStore()
  for index in 1...count { store.perform(.open(URL(string: "https://tab\(index).example")!)) }
  return store
}

@MainActor
private func keyEvent(
  _ modifiers: NSEvent.ModifierFlags, type: NSEvent.EventType = .keyDown, keyCode: UInt16 = 48
) -> NSEvent {
  NSEvent.keyEvent(
    with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
    context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false,
    keyCode: keyCode)!
}

/// One hidden browser window of a real host, and a floating window. Key presses pass through the
/// host's shortcuts and the window's tab switcher in the chosen order.
@MainActor
private final class ControlTabFixture {
  let store: BrowserStore
  private(set) var otherStore: BrowserStore?
  let window: NSWindow
  let floating = NativeWidgetMacControlTabWindow()
  private let order: MonitorOrder
  private let switcher = TabSwitcherMonitorView()
  private let host: NativeBrowserHost
  private let runtime = ControlTabRuntime()
  private let keyboard = KeyboardOwner()
  private let root = FileManager.default.temporaryDirectory.appending(path: "tabs-\(UUID())")

  init(order: MonitorOrder, additionalWindow: Bool = false) throws {
    self.order = order
    let keyboard = keyboard
    let workspace = try BrowserWorkspaceStore(
      file: WorkspaceFile(
        url: root.appending(path: "workspace.json"),
        legacySessionURL: root.appending(path: "session.json")),
      initialSession: storeWithTabs(3).session)
    let mainWindowID = try #require(workspace.workspace.focusedWindowID)
    if additionalWindow { _ = try workspace.newWindow(from: mainWindowID) }
    host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
      presentation: .hiddenProbe, usesPrimaryWindow: false, keyWindow: { keyboard.window })
    try host.restore()
    let context = try #require(host.contexts[mainWindowID])
    store = context.store
    otherStore = host.contexts.values.first { $0.id != mainWindowID }?.store
    window = context.window
    switcher.store = store
    window.contentView?.addSubview(switcher)
    giveKeyboard(to: window)
  }

  var tabs: [UUID] { store.session.selectedSpace.tabs.map(\.id) }
  var selected: UUID? { store.session.selectedPage?.tab.id }
  var highlighted: UUID? {
    let controller = store.tabSwitcher
    return controller.choices.isEmpty ? nil : controller.choices[controller.index]
  }

  func giveKeyboard(to window: NSWindow) { keyboard.window = window }

  func use(_ tabs: UUID...) {
    for tab in tabs {
      store.perform(.tab(space: store.session.selectedSpaceID, tab: tab))
      store.tabSwitcher.record(store: store)
    }
  }

  /// Returns nil when a monitor handled the key.
  func press(
    _ modifiers: NSEvent.ModifierFlags, type: NSEvent.EventType = .keyDown, keyCode: UInt16 = 48
  ) -> NSEvent? {
    let toHost = { [host] (event: NSEvent) in host.routeShortcut(event) ? nil : event }
    let toSwitcher = { [switcher] (event: NSEvent) in switcher.route(event) }
    let monitors = order == .hostFirst ? [toHost, toSwitcher] : [toSwitcher, toHost]
    return monitors.reduce(keyEvent(modifiers, type: type, keyCode: keyCode)) { event, monitor in
      event.flatMap(monitor)
    }
  }

  func releaseControl() { _ = switcher.route(keyEvent([], type: .flagsChanged)) }

  func cleanUp() {
    switcher.detach()
    host.detach()
    for window in runtime.windows.values { window.close() }
    try? FileManager.default.removeItem(at: root)
  }
}

@MainActor
private final class KeyboardOwner {
  var window: NSWindow?
}

/// Never shown.
private class ControlTabWindow: NSWindow {
  init() {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
    isReleasedWhenClosed = false
  }
}

/// The class name prefix, level and Spaces behavior are what marks Chromium's own window.
@objc(NativeWidgetMacControlTabWindow)
private final class NativeWidgetMacControlTabWindow: ControlTabWindow {
  override init() {
    super.init()
    level = .floating
    collectionBehavior = .canJoinAllSpaces
  }
}

private final class ControlTabRuntime: ARCShaarRuntime, @unchecked Sendable {
  var windows: [String: NSWindow] = [:]

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    completion(nil)
  }

  override func submitExtensionsOperation(
    _ operation: UInt32, profileID: String, argumentsJSON: Data,
    completion: @escaping (Data?, Int) -> Void
  ) {
    completion(Data(#"{"schemaVersion":1,"extensions":[]}"#.utf8), 0)
  }

  override func isWindowOpenID(_ windowID: String) -> Bool { windows[windowID] != nil }
  override func createWindowID(_ windowID: String) throws {
    MainActor.assumeIsolated { windows[windowID] = ControlTabWindow() }
  }
  override func window(forID windowID: String) -> NSWindow? { windows[windowID] }
  override func hostView(forWindowID windowID: String) -> NSView? {
    MainActor.assumeIsolated { windows[windowID]?.contentView }
  }
}
