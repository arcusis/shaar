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
  private func page(_ view: FullscreenView) throws -> WebKitPage {
    WebKitPage(
      tabID: UUID(), profileID: UUID(),
      address: try #require(URL(string: "https://player.example/")), view: view)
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
    try await waitUntil("The page asks to leave fullscreen") { view.requests == 1 }
    #expect(view.isSuspended)
    // The first request came too early for WebKit.
    view.move(to: .inFullscreen)
    try await waitUntil("The page asks again") { view.requests == 2 }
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

private final class FullscreenView: WKWebView {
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
