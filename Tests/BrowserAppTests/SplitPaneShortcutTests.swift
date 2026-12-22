// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import Testing

@testable import ArcusisBrowser

/// macOS keeps the mouse-up of a drag, so the other Split View pane is selected a moment after the
/// drop. A shortcut in that moment belongs to the pane with the drag.
@Suite(.serialized, .mouseUpTurn) @MainActor
struct SplitPaneShortcutTests {
  @Test func closeTabAfterADropClosesThePageWithTheDrag() throws {
    let fixture = try SplitShortcutFixture()
    defer { fixture.cleanUp() }
    fixture.dropInTheOtherPane()

    #expect(fixture.host.routeShortcut(try keyDown("w", keyCode: 13)))
    #expect(fixture.store.session.selectedSpace.tabs.map(\.id) == [fixture.tabs[0]])
  }

  @Test func theAddressAfterADropIsThatOfThePageWithTheDrag() throws {
    let fixture = try SplitShortcutFixture()
    defer { fixture.cleanUp() }
    fixture.dropInTheOtherPane()

    #expect(fixture.host.routeShortcut(try keyDown("l", keyCode: 37)))
    #expect(fixture.store.commandIsOpen)
    #expect(fixture.store.commandQuery == "https://second.example")
    // With the panel open nothing would select the pane any more.
    #expect(fixture.selected == fixture.tabs[1])
  }

  @Test func copyAfterADropDoesNotMoveThePage() async throws {
    let fixture = try SplitShortcutFixture()
    defer { fixture.cleanUp() }
    fixture.dropInTheOtherPane()

    _ = fixture.host.routeShortcut(try keyDown("c", keyCode: 8))
    #expect(fixture.selected == fixture.tabs[0])
    #expect(await eventually { fixture.selected == fixture.tabs[1] })
  }

  @Test func aNewPressReplacesTheOneThatStillWaits() async throws {
    let store = BrowserStore()
    var ended: [String] = []
    let (first, second) = (MouseReleaseWait(), MouseReleaseWait())
    first.buttonIsDown = { false }
    second.buttonIsDown = { false }

    store.splitPanePress = first
    first.run { ended.append("first") }
    store.splitPanePress = second
    second.run { ended.append("second") }
    store.splitPanePress?.finish()
    try await Task.sleep(for: .milliseconds(400))
    #expect(ended == ["second"])
  }

  private func keyDown(_ key: String, keyCode: UInt16) throws -> NSEvent {
    try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
        context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false,
        keyCode: keyCode))
  }
}

/// A real host with one hidden window that shows two tabs side by side. The first is selected.
@MainActor
private final class SplitShortcutFixture {
  let host: NativeBrowserHost
  let store: BrowserStore
  let tabs: [UUID]
  private let runtime = SplitShortcutRuntime()
  private let pane = SplitPaneFocusView()
  private let container = ChromiumPageContainerView()
  private let page = NSView()
  private let root = FileManager.default.temporaryDirectory.appending(path: "split-\(UUID())")

  var selected: UUID? { store.session.selectedPage?.tab.id }

  init() throws {
    var session = BrowserSession.fresh()
    let tabs = ["first", "second"].compactMap {
      session.open(URL(string: "https://\($0).example")!)
    }
    let didSplit = session.splitTabs(tabs[0], tabs[1], in: session.selectedSpaceID)
    #expect(didSplit)
    session.selectTab(tabs[0], in: session.selectedSpaceID)
    self.tabs = tabs

    let runtime = runtime
    host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime),
      workspace: try BrowserWorkspaceStore(
        file: WorkspaceFile(
          url: root.appending(path: "workspace.json"),
          legacySessionURL: root.appending(path: "session.json")),
        initialSession: session),
      presentation: .hiddenProbe, usesPrimaryWindow: false,
      keyWindow: { runtime.windows.values.first })
    try host.restore()
    store = try #require(host.contexts.values.first).store

    container.addSubview(page)
    container.select(page, tabID: tabs[1], liveTabs: Set(tabs))
    pane.tabID = tabs[1]
    pane.onFocus = { [store] in store.focusVisibleSplitPane(tabs[1]) }
    pane.onPress = { [store] in store.splitPanePress = $0 }
    pane.release.buttonIsDown = { false }
  }

  /// The press reached the page. The button is up again, and no mouse-up will come.
  func dropInTheOtherPane() {
    pane.focusAfterPress(on: page, ordinaryClick: true)
    #expect(selected == tabs[0])
  }

  func cleanUp() {
    pane.release.cancel()
    container.dismantle()
    host.detach()
    for window in runtime.windows.values { window.close() }
    try? FileManager.default.removeItem(at: root)
  }
}

private final class SplitShortcutRuntime: ARCShaarRuntime, @unchecked Sendable {
  var windows: [String: NSWindow] = [:]

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {}
  override func createWindowID(_ windowID: String) throws {
    MainActor.assumeIsolated {
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720), styleMask: [.titled, .closable],
        backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      windows[windowID] = window
    }
  }
  override func closeWindowID(_ windowID: String) -> Bool { true }
  override func isWindowOpenID(_ windowID: String) -> Bool { windows[windowID] != nil }
  override func window(forID windowID: String) -> NSWindow? { windows[windowID] }
  override func hostView(forWindowID windowID: String) -> NSView? {
    MainActor.assumeIsolated { windows[windowID]?.contentView }
  }
}
