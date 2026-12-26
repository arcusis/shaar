// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Testing
import WebKit

@testable import ArcusisBrowser

/// WebKit owns the view while a video fills the screen. No test shows a window, so a view that
/// only says it is in fullscreen stands for it.
@Suite(.serialized) @MainActor
struct WebKitFullscreenTests {
  /// Other tests can hold up the main thread, so the limit is long unless it is what is tested.
  private func page(_ view: FullscreenView, limit: Duration = .seconds(600)) throws -> WebKitPage {
    let page = WebKitPage(
      tabID: UUID(), profileID: UUID(),
      address: try #require(URL(string: "https://player.example/")), view: view)
    page.longestFullscreenExit = limit
    return page
  }

  @Test func anExitRequestDoesNotRetainAnUnownedPage() throws {
    let view = FullscreenView(state: .enteringFullscreen)
    var current: WebKitPage? = try page(view)
    weak var released: WebKitPage?
    released = current
    current?.leaveFullscreen { Issue.record("The page has gone away") }
    current = nil
    #expect(released == nil)
    view.move(to: .notInFullscreen)
  }

  @Test func aClosedPageKeepsItsViewUntilFullscreenHasEnded() async throws {
    let view = FullscreenView(state: .enteringFullscreen)
    let webKitWindow = NSView()
    webKitWindow.addSubview(view)
    weak var closing: WebKitPage?
    do {
      let page = try page(view)
      closing = page
      page.close()
    }
    #expect(view.isSuspended)
    try await Task.sleep(for: .milliseconds(50))
    #expect(view.requests == 0, "A request while WebKit enters fullscreen leaves its window behind")
    view.move(to: .inFullscreen)
    try await waitUntil("The page asks to leave fullscreen") { view.requests == 1 }
    view.move(to: .exitingFullscreen)
    try await Task.sleep(for: .milliseconds(50))
    #expect(view.superview === webKitWindow)
    #expect(view.emptied == 0)
    #expect(closing != nil)

    view.move(to: .notInFullscreen)
    try await waitUntil("The view leaves") { view.superview == nil }
    #expect(view.emptied == 1)
    try await waitUntil("Nothing keeps the page") { closing == nil }
  }

  @Test func aPageThatNeverArrivesInFullscreenEndsAnyway() async throws {
    let view = FullscreenView(state: .enteringFullscreen)
    try page(view, limit: .milliseconds(50)).close()
    try await waitUntil("The page ends") { view.emptied == 1 }
    #expect(view.requests == 1)
  }

  @Test func theWayOutHasALimitOfItsOwn() async throws {
    let view = FullscreenView(state: .enteringFullscreen)
    let webKitWindow = NSView()
    webKitWindow.addSubview(view)
    let page = try page(view, limit: .milliseconds(300))
    page.close()
    page.longestFullscreenExit = .seconds(600)
    view.move(to: .inFullscreen)
    try await waitUntil("The page asks to leave fullscreen") { view.requests == 1 }
    view.move(to: .exitingFullscreen)
    try await Task.sleep(for: .milliseconds(600))
    #expect(view.superview === webKitWindow)
    #expect(view.emptied == 0)
    view.move(to: .notInFullscreen)
    try await waitUntil("The page ends") { view.emptied == 1 }
  }

  @Test func aPageOutsideFullscreenEndsAtOnce() throws {
    let view = FullscreenView(state: .notInFullscreen)
    let container = NSView()
    container.addSubview(view)
    try page(view).close()
    #expect(view.superview == nil)
    #expect(view.emptied == 1)
    #expect(view.requests == 1, "A video may still float in Picture in Picture")
  }

  @Test func theWindowDoesNotTakeAViewOutOfFullscreen() {
    let view = FullscreenView(state: .notInFullscreen)
    let container = ChromiumPageContainerView()
    let id = UUID()
    container.select(view, tabID: id, liveTabs: [id])
    #expect(view.superview === container)
    let webKitWindow = NSView()
    webKitWindow.addSubview(view)
    view.move(to: .inFullscreen)
    container.select(view, tabID: id, liveTabs: [id])
    #expect(view.superview === webKitWindow)
    view.move(to: .notInFullscreen)
    container.select(view, tabID: id, liveTabs: [id])
    #expect(view.superview === container)
  }
}

final class FullscreenView: WKWebView {
  private var state: WKWebView.FullscreenState
  private(set) var requests = 0
  private(set) var emptied = 0
  private(set) var isSuspended = false

  init(state: WKWebView.FullscreenState) {
    self.state = state
    super.init(frame: .zero, configuration: WKWebViewConfiguration())
  }

  required init?(coder: NSCoder) { nil }

  override var fullscreenState: WKWebView.FullscreenState { state }

  func move(to state: WKWebView.FullscreenState) {
    willChangeValue(for: \.fullscreenState)
    self.state = state
    didChangeValue(for: \.fullscreenState)
  }

  override func closeAllMediaPresentations(completionHandler: (@MainActor () -> Void)? = nil) {
    requests += 1
  }

  override func setAllMediaPlaybackSuspended(
    _ suspended: Bool, completionHandler: (@MainActor () -> Void)? = nil
  ) {
    isSuspended = suspended
  }

  override func loadHTMLString(_ string: String, baseURL: URL?) -> WKNavigation? {
    emptied += 1
    return nil
  }
}
