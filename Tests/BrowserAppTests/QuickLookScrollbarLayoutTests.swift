// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Quartz
import Testing
import WebKit

@testable import ArcusisBrowser

@Suite @MainActor
struct QuickLookScrollbarLayoutTests {
  @Test func expandedLayoutHelperOnlyExpandsHorizontallyCenteredFrames() {
    let centered = QuickLookEdgeScrollbarController.expandedLayoutIfHorizontallyCentered(
      webViewFrame: NSRect(x: 187, y: 0, width: 625, height: 700),
      superviewWidth: 1000)
    #expect(centered?.frame == NSRect(x: 0, y: 0, width: 1000, height: 700))
    #expect(centered?.originalPageWidth == 625)

    // Full-width and zero-width containers are left untouched.
    #expect(
      QuickLookEdgeScrollbarController.expandedLayoutIfHorizontallyCentered(
        webViewFrame: NSRect(x: 0, y: 0, width: 1000, height: 700),
        superviewWidth: 1000) == nil)
    #expect(
      QuickLookEdgeScrollbarController.expandedLayoutIfHorizontallyCentered(
        webViewFrame: NSRect(x: 10, y: 0, width: 200, height: 700),
        superviewWidth: 0) == nil)

    let script = QuickLookEdgeScrollbarController.centeringScript(pageWidth: 625.4)
    #expect(script.contains("max-width: 625px"))
    #expect(script.contains("margin-left: auto !important"))
    #expect(script.contains("margin-right: auto !important"))
    #expect(script.contains("background-color: #ececec"))
    #expect(script.contains("background-color: #262626"))
    #expect(script.contains("background-color: #ffffff"))
  }

  @Test func controllerExpandsCenteredEmbeddedWebViewToContainerEdgeAcrossResizes() async throws {
    // Deterministic in-process fixture mimicking Quick Look's `QLWeb2CenteringView` + `WKWebView`
    // without depending on macOS's `QuickLookUIService` XPC daemon in headless CI.
    let preview = try #require(
      QLPreviewView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700), style: .normal))
    preview.autostarts = false
    preview.shouldCloseWithWindow = false

    let controller = QuickLookEdgeScrollbarController()
    defer {
      controller.stop()
      preview.close()
    }

    // Start tracking before the embedded WKWebView is inserted to verify async discovery.
    controller.beginTracking(preview: preview)

    let centeringView = CenteringContainerView(
      frame: preview.bounds, centeredPageWidth: 625)
    centeringView.autoresizingMask = [.width, .height]
    let webView = WKWebView(frame: NSRect(x: 187, y: 0, width: 625, height: 700))
    centeringView.addSubview(webView)
    preview.addSubview(centeringView)
    centeringView.layoutSubtreeIfNeeded()

    let deadline = Date().addingTimeInterval(2.0)
    while (webView.frame.minX != 0 || abs(webView.frame.maxX - centeringView.bounds.width) >= 1)
      && Date() < deadline
    {
      try await Task.sleep(for: .milliseconds(25))
    }

    #expect(webView.frame.minX == 0)
    #expect(abs(webView.frame.maxX - 1000) < 1)

    // Widening, narrowing below page width, and widening again keep the scrollbar flush.
    for targetWidth in [1200.0, 500.0, 1100.0, 900.0] {
      preview.frame = NSRect(x: 0, y: 0, width: targetWidth, height: 700)
      centeringView.frame = preview.bounds
      centeringView.layoutSubtreeIfNeeded()
      #expect(webView.frame.minX == 0)
      #expect(abs(webView.frame.maxX - targetWidth) < 1)
    }

    // After stop(), controller no longer overrides container layout.
    controller.stop()
    preview.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
    centeringView.frame = preview.bounds
    centeringView.layoutSubtreeIfNeeded()
    #expect(webView.frame.minX == 187)
    #expect(webView.frame.width == 625)
  }
}

/// Mimics Quick Look's `QLWeb2CenteringView`, which horizontally centers its child `WKWebView`
/// to a fixed page width whenever the container is wider than the page.
private final class CenteringContainerView: NSView {
  let centeredPageWidth: CGFloat

  init(frame: NSRect, centeredPageWidth: CGFloat) {
    self.centeredPageWidth = centeredPageWidth
    super.init(frame: frame)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layout() {
    super.layout()
    guard let child = subviews.first else { return }
    if bounds.width > centeredPageWidth {
      let x = floor((bounds.width - centeredPageWidth) / 2)
      child.frame = NSRect(x: x, y: 0, width: centeredPageWidth, height: bounds.height)
    } else {
      child.frame = bounds
    }
  }
}
