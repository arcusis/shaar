// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// A split that shows a Chromium page beside a WebKit page has to draw both.
@Suite(.serialized) @MainActor
struct WebKitSplitTests {
  @Test(arguments: [SplitEdge.left, .right])
  func theOtherHalfStaysWhenOneChangesItsEngine(_ edge: SplitEdge) async throws {
    let window = try await SplitWindow(edge: edge)
    try await window.waitUntilDrawn([window.first, window.other])

    window.open(SplitWindow.player)
    try await window.showPlayer()
    try await window.waitUntilDrawn([window.first, window.other])
    #expect(window.selected == window.first)

    window.open(SplitWindow.ordinary)
    try await window.waitUntilDrawn([window.first, window.other])
    #expect(window.engine.webKitTabs.page(window.first) == nil)
    #expect(window.selected == window.first)
  }

  @Test(arguments: [SplitEdge.left, .right])
  func aSplitOpensWithAWebKitPage(_ edge: SplitEdge) async throws {
    let window = try await SplitWindow(edge: nil, at: SplitWindow.player)

    window.store.addToSplit(window.other, beside: window.first, edge: edge)
    try await window.waitUntilDrawn([window.first, window.other])
    #expect(window.selected == window.other)
    window.store.focusSplitTab(window.first)
    try await window.waitUntilDrawn([window.first, window.other])
  }

  @Test func bothHalvesStayWhenTheOtherOneIsSelected() async throws {
    let window = try await SplitWindow(edge: .right, at: SplitWindow.player)
    try await window.waitUntilDrawn([window.first, window.other])

    window.store.focusSplitTab(window.other)
    try await window.waitUntilDrawn([window.first, window.other])
    #expect(window.selected == window.other)

    window.store.focusSplitTab(window.first)
    try await window.waitUntilDrawn([window.first, window.other])
    #expect(window.selected == window.first)
    #expect(window.runtime.clearedActiveTab == 0)
  }

  @Test func threePagesStayWhicheverIsSelected() async throws {
    let window = try await SplitWindow(edge: .right, at: SplitWindow.player)
    window.store.addToSplit(window.third, beside: window.first, edge: .left)
    let all: Set = [window.first, window.other, window.third]
    try await window.waitUntilDrawn(all)

    for id in [window.other, window.third, window.first, window.other, window.first] {
      window.store.focusSplitTab(id)
      try await window.waitUntilDrawn(all)
      #expect(window.selected == id)
    }
  }

  @Test func bothHalvesAreBackAfterAnotherTab() async throws {
    let window = try await SplitWindow(edge: .right, at: SplitWindow.player)
    try await window.waitUntilDrawn([window.first, window.other])

    window.store.focusSplitTab(window.third)
    try await window.waitUntilDrawn([window.third])
    window.store.focusSplitTab(window.first)
    try await window.waitUntilDrawn([window.first, window.other])
    #expect(window.selected == window.first)
  }

  @Test func theRemainingHalfStaysWhenOneCloses() async throws {
    let window = try await SplitWindow(edge: .right, at: SplitWindow.player)
    window.store.addToSplit(window.third, beside: window.first, edge: .left)
    window.store.focusSplitTab(window.first)
    try await window.waitUntilDrawn([window.first, window.other, window.third])

    window.runtime.closeTabID(window.other.uuidString)
    try await window.waitUntilDrawn([window.first, window.third])
    #expect(window.selected == window.first)

    window.store.closeTab(window.first)
    window.engine.webKitTabs.close(window.first)
    try await window.waitUntilDrawn([window.third])
  }

  @Test func aHalfThatMovesOrLeavesTheSplitIsDrawnAgain() async throws {
    let window = try await SplitWindow(edge: .right, at: SplitWindow.player)
    try await window.waitUntilDrawn([window.first, window.other])

    window.store.addToSplit(window.other, beside: window.first, edge: .left)
    window.store.focusSplitTab(window.first)
    try await window.waitUntilDrawn([window.first, window.other])

    window.store.unsplitTab(window.other)
    try await window.waitUntilDrawn([window.first])
    window.store.focusSplitTab(window.other)
    try await window.waitUntilDrawn([window.other])
  }

  /// Chromium answers a moment later. By then the user may be back in the WebKit half.
  @Test func aLateAnswerDoesNotSelectTheOtherHalf() async throws {
    let window = try await SplitWindow(edge: nil, at: SplitWindow.player)
    window.store.addToSplit(window.other, beside: window.first, edge: .right)
    #expect(window.runtime.activated.last == window.other.uuidString)
    window.store.focusSplitTab(window.first)
    try await window.waitUntilDrawn([window.first, window.other])
    #expect(window.selected == window.first)
  }

  /// Only the answer to Shaar's own request leaves the selection alone.
  @Test func aTabThatChromiumActivatesIsStillSelected() async throws {
    let window = try await SplitWindow(edge: .right, at: SplitWindow.player)
    try await window.waitUntilDrawn([window.first, window.other])
    #expect(window.selected == window.first)

    window.store.focusSplitTab(window.third)
    try await window.waitUntilDrawn([window.third])
    window.store.focusSplitTab(window.first)
    try await window.waitUntilDrawn([window.first, window.other])

    window.runtime.activateByItself(window.other)
    try await waitUntil("Chromium's choice counts") { window.selected == window.other }
    window.store.focusSplitTab(window.first)
    try await window.waitUntilDrawn([window.first, window.other])
    window.runtime.activateByItself(window.third)
    try await waitUntil("Chromium's choice counts") { window.selected == window.third }
  }
}

/// The pages of one window that is never on screen. The first tab is selected.
@MainActor
private final class SplitWindow {
  static let player = URL(string: "https://player.example/watch")!
  static let ordinary = URL(string: "https://earlier.example/")!
  private static let third = URL(string: "https://third.example/")!

  let fixture: WebKitTabFixture
  let runtime = PresentingRuntime()
  let window = NSWindow(
    contentRect: .init(x: 0, y: 0, width: 900, height: 500), styleMask: .borderless,
    backing: .buffered, defer: true)
  let third: UUID

  var store: BrowserStore { fixture.store }
  var engine: BrowserEngine { fixture.engine }
  var first: UUID { fixture.tab.id }
  var other: UUID { fixture.other.id }
  var selected: UUID? { store.session.selectedPage?.tab.id }

  /// `edge` is the side of the first tab where the other one is.
  init(edge: SplitEdge?, at address: URL = ordinary) async throws {
    fixture = try WebKitTabFixture(BrowserTab(url: address, title: "First"), runtime: runtime)
    let first = fixture.tab.id
    fixture.store.perform(.open(Self.third))
    third = try #require(fixture.store.session.selectedPage?.tab.id)
    fixture.store.focusSplitTab(first)
    runtime.hostWindow = window
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(
      rootView: SplitPages(store: fixture.store, engine: fixture.engine))
    fixture.store.onSessionChanged = { [weak engine = fixture.engine] in engine?.reconcile() }
    if let edge {
      fixture.store.addToSplit(fixture.other.id, beside: first, edge: edge)
      fixture.store.focusSplitTab(first)
    }
    fixture.engine.reconcile()
    try await waitUntil("The tab opens") { fixture.engine.shownTabs.contains(first) }
    if address == Self.player { try await showPlayer() }
  }

  func open(_ address: URL) { #expect(engine.navigateCurrentPage(to: address)) }

  /// The address exists nowhere, so the page gets its content from here.
  func showPlayer() async throws {
    try await waitUntil("WebKit has the tab") { engine.webKitTabs.page(first) != nil }
    let page = try #require(engine.webKitTabs.page(first))
    try await fixture.show("<title>Player</title>", at: Self.player.absoluteString, in: page)
  }

  func waitUntilDrawn(
    _ tabs: Set<UUID>, sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    // What Chromium and SwiftUI still have to do may also undo a good state.
    try await Task.sleep(for: .milliseconds(100))
    for _ in 0..<200 where drawn != tabs { try await Task.sleep(for: .milliseconds(10)) }
    #expect(drawn == tabs, sourceLocation: sourceLocation)
  }

  /// The tabs whose page is in the window and has something to draw.
  private var drawn: Set<UUID> {
    engine.shownTabs.filter { id in
      guard let view = engine.pageView(for: id), view.window === window,
        view.superview is ChromiumPageContainerView
      else { return false }
      return !view.isHiddenOrHasHiddenAncestor && runtime.presentedByChromium != id.uuidString
    }
  }
}

/// The page area of a browser window.
private struct SplitPages: View {
  let store: BrowserStore
  let engine: BrowserEngine

  var body: some View {
    if let split = store.selectedSplit {
      BrowserSplitPageView(store: store, engine: engine, split: split)
    } else if let id = store.session.selectedPage?.tab.id, engine.pages[id] != nil {
      InspectorPage(engine: engine, tabID: id)
    }
  }
}

/// Moves the pages' views like the engine. Chromium shows its active tab in a window of its own
/// that nobody sees. A page draws nothing in Shaar until Shaar has asked for it.
private final class PresentingRuntime: ChromiumTabsRuntime, @unchecked Sendable {
  nonisolated(unsafe) weak var hostWindow: NSWindow?
  nonisolated(unsafe) private(set) var presentedByChromium: String?
  /// The page that Shaar asked for last.
  nonisolated(unsafe) private var attached: String?

  override func window(forID windowID: String) -> NSWindow? { hostWindow }

  override func openTabID(_ tabID: String, profileID: String, windowID: String, url: String) throws
  {
    try super.openTabID(tabID, profileID: profileID, windowID: windowID, url: url)
    DispatchQueue.main.async { [self] in onTabChanged?(tabID, url, "", false, false, false) }
  }

  /// Chromium says nothing when it activates a tab because the active one has closed.
  override func closeTabID(_ tabID: String) {
    let neighbor = opened.last { $0 != tabID && owners[$0] != nil }
    if attached == tabID {
      attached = nil
      presentedByChromium = neighbor
    }
    super.closeTabID(tabID)
  }

  override func activateTabID(_ tabID: String) {
    super.activateTabID(tabID)
    attach(tabID)
    MainActor.assumeIsolated { answer(tabID) }
  }

  override func clearActiveTab(inWindowID windowID: String) {
    super.clearActiveTab(inWindowID: windowID)
    detach()
  }

  @MainActor
  func activateByItself(_ id: UUID) {
    attach(id.uuidString)
    onTabActivated?(id.uuidString, profiles[id.uuidString] ?? "")
  }

  /// The engine drops an answer when another page was asked for in the meantime.
  @MainActor
  private func answer(_ tabID: String) {
    DispatchQueue.main.async { [self] in
      guard attached == tabID, let profile = profiles[tabID] else { return }
      onTabActivated?(tabID, profile)
    }
  }

  private func attach(_ tabID: String) {
    if attached != tabID { detach() }
    MainActor.assumeIsolated {
      if let held = presentedByChromium, held != tabID {
        views[held]?.removeFromSuperview()
        views[held]?.isHidden = true
      }
      views[tabID]?.isHidden = false
      if attached != tabID { views[tabID]?.removeFromSuperview() }
    }
    presentedByChromium = nil
    attached = tabID
  }

  private func detach() {
    guard let attached else { return }
    MainActor.assumeIsolated { views[attached]?.removeFromSuperview() }
    self.attached = nil
  }
}
