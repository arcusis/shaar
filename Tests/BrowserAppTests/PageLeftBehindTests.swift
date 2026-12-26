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

/// The page in front stays in its window when another tab of the window ends. The windows are never
/// on screen.
@Suite(.serialized, .timeLimit(.minutes(1))) @MainActor
struct PageLeftBehindTests {
  /// With leave handlers, the tab ends a moment after it was told to.
  @Test(arguments: [false, true])
  func thePageInFrontStaysWhenATabBehindItMovesToAnotherWindow(hasLeaveHandlers: Bool) async throws
  {
    let fixture = try TwoWindows()
    defer { fixture.cleanUp() }
    fixture.runtime.pagesHaveLeaveHandlers = hasLeaveHandlers
    let first = try #require(fixture.host.contexts.values.first)
    #expect(await fixture.reaches { fixture.frontPageIsShown(in: first) })
    let moved = try #require(first.store.session.selectedPage?.tab.id)
    let front = try #require(
      first.store.duplicateTab(moved, in: first.store.session.selectedSpaceID))
    #expect(await fixture.reaches { fixture.shows(front, in: first) })

    let secondID = try fixture.host.newWindow(from: first.id)
    let second = try #require(fixture.host.contexts[secondID])
    #expect(await fixture.reaches { fixture.runtime.windows.count == 2 })
    let space = first.store.session.selectedSpaceID
    #expect(
      second.store.acceptSidebarDrop(
        .tab(sessionID: first.store.dragSessionID, sourceSpaceID: space, tabID: moved),
        into: second.store.session.selectedSpaceID))
    #expect(await fixture.reaches { fixture.shows(moved, in: second) })
    await fixture.settle()
    #expect(first.store.session.selectedPage?.tab.id == front)
    #expect(fixture.shows(front, in: first))
  }

  /// An extension's own page is one that Shaar refuses. The engine then makes the other tab active.
  @Test(arguments: [false, true])
  func thePageInFrontComesBackAfterARefusedTab(hasLeaveHandlers: Bool) async throws {
    let fixture = try TwoWindows()
    defer { fixture.cleanUp() }
    fixture.runtime.pagesHaveLeaveHandlers = hasLeaveHandlers
    let window = try #require(fixture.host.contexts.values.first)
    #expect(await fixture.reaches { fixture.frontPageIsShown(in: window) })
    let front = try #require(window.store.session.selectedPage?.tab.id)
    let other = try #require(
      window.store.duplicateTab(front, in: window.store.session.selectedSpaceID))
    #expect(await fixture.reaches { fixture.shows(other, in: window) })
    let place = try #require(
      window.store.session.selectedSpace.tabs.firstIndex { $0.id == front })
    #expect(window.store.selectTabByShortcutIndex(place))
    #expect(await fixture.reaches { fixture.shows(front, in: window) })
    await fixture.settle()

    let refused = fixture.runtime.openFromPage(
      front.uuidString, address: "chrome-extension://abcdefghijklmnopabcdefghijklmnop/welcome.html")
    #expect(!fixture.shows(front, in: window))
    #expect(await fixture.reaches { fixture.runtime.tabWindows[refused] == nil })
    #expect(await fixture.reaches { fixture.shows(front, in: window) })
    #expect(fixture.runtime.active[window.nativeID] == front.uuidString)
    #expect(window.store.session.selectedPage?.tab.id == front)
  }
}

@MainActor
private final class TwoWindows {
  let root = FileManager.default.temporaryDirectory.appending(path: "left-behind-\(UUID())")
  let runtime = StripRuntime()
  let host: NativeBrowserHost

  init() throws {
    _ = NSApplication.shared
    var session = BrowserSession.fresh()
    _ = session.open(URL(string: "https://moved.example/")!)
    host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime),
      workspace: try BrowserWorkspaceStore(
        file: WorkspaceFile(
          url: root.appending(path: "workspace.json"),
          legacySessionURL: root.appending(path: "session.json")),
        initialSession: session),
      presentation: .visible, usesPrimaryWindow: false, keyWindow: { nil },
      screens: { [NSRect(x: 0, y: 0, width: 1600, height: 1000)] },
      revealWindows: { _ in })
    try host.restore()
  }

  func shows(_ tab: UUID, in context: NativeBrowserContext) -> Bool {
    guard let page = runtime.pages[tab.uuidString] else { return false }
    return page.superview is ChromiumPageContainerView && page.window === context.window
      && !page.isHiddenOrHasHiddenAncestor
  }

  func frontPageIsShown(in context: NativeBrowserContext) -> Bool {
    context.store.session.selectedPage.map { shows($0.tab.id, in: context) } ?? false
  }

  /// Whether the state is reached.
  func reaches(_ state: @MainActor () -> Bool) async -> Bool {
    await eventually {
      for window in runtime.windows.values { window.contentView?.layoutSubtreeIfNeeded() }
      return state()
    }
  }

  func settle() async {
    for _ in 0..<6 {
      for window in runtime.windows.values { window.contentView?.layoutSubtreeIfNeeded() }
      try? await Task.sleep(for: .milliseconds(25))
    }
  }

  func cleanUp() {
    host.detach()
    for window in runtime.windows.values { window.close() }
    try? FileManager.default.removeItem(at: root)
  }
}

private final class UnseenWindow: NSWindow {
  override func makeKeyAndOrderFront(_ sender: Any?) {}
  override func orderFront(_ sender: Any?) {}
}

/// Keeps the tabs of a window in a strip with an active tab, as the engine does. Activating a tab
/// takes the earlier page out of the window. When the active tab ends, the next one becomes active
/// without a word to the app, and its page leaves the window too.
private final class StripRuntime: ARCShaarRuntime, @unchecked Sendable {
  var windows: [String: NSWindow] = [:]
  var strips: [String: [String]] = [:]
  var active: [String: String] = [:]
  var tabWindows: [String: String] = [:]
  var tabProfiles: [String: String] = [:]
  var pages: [String: NSView] = [:]
  var pagesHaveLeaveHandlers = false

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    completion(nil)
  }
  override func createWindowID(_ windowID: String) throws {
    MainActor.assumeIsolated {
      let window = UnseenWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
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
  override func windowID(forTabID tabID: String) -> String? { tabWindows[tabID] }
  override func profileID(forTabID tabID: String) -> String? { tabProfiles[tabID] }
  override func view(forTabID tabID: String) -> NSView? { pages[tabID] }

  override func openTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) throws {
    tabWindows[tabID] = windowID
    tabProfiles[tabID] = profileID
    strips[windowID, default: []].append(tabID)
    if active[windowID] == nil { active[windowID] = tabID }
    MainActor.assumeIsolated { pages[tabID] = NSView() }
    onTabChanged?(tabID, url, "Page", false, false, false)
  }

  /// A page opens a tab, and the engine puts it in front before the app can refuse it.
  func openFromPage(_ opener: String, address: String) -> String {
    let tabID = UUID().uuidString
    guard let window = tabWindows[opener], let profile = tabProfiles[opener] else { return tabID }
    tabWindows[tabID] = window
    tabProfiles[tabID] = profile
    strips[window]?.append(tabID)
    active[window] = tabID
    MainActor.assumeIsolated { pages[tabID] = NSView() }
    takeOut(opener)
    onNewTab?(tabID, profile, address, opener, true)
    return tabID
  }

  override func activateTabID(_ tabID: String) {
    guard let window = tabWindows[tabID] else { return }
    if let earlier = active[window], earlier != tabID { takeOut(earlier) }
    active[window] = tabID
    let profile = tabProfiles[tabID] ?? ""
    DispatchQueue.main.async { [self] in onTabActivated?(tabID, profile) }
  }

  override func closeTabID(_ tabID: String) { discardTabID(tabID) }

  override func discardTabID(_ tabID: String) {
    guard pagesHaveLeaveHandlers else { return end(tabID) }
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) { [self] in end(tabID) }
  }

  private func end(_ tabID: String) {
    guard let window = tabWindows[tabID], let index = strips[window]?.firstIndex(of: tabID) else {
      return
    }
    strips[window]?.remove(at: index)
    takeOut(tabID)
    pages[tabID] = nil
    if active[window] == tabID {
      active[window] = strips[window]?.last
      active[window].map(takeOut)
    }
    DispatchQueue.main.async { [self] in
      tabWindows[tabID] = nil
      tabProfiles[tabID] = nil
      onTabClosed?(tabID, window)
    }
  }

  private func takeOut(_ tabID: String) {
    MainActor.assumeIsolated { pages[tabID]?.removeFromSuperview() }
  }
}
