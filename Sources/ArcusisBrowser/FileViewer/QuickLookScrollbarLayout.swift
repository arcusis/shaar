// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Quartz
import WebKit

/// Keeps Quick Look's embedded `WKWebView` (used for `.docx` and similar documents) flush with
/// the container edges so the vertical scroll bar sits at the window edge while the rendered page
/// stays horizontally centered. Uses only public AppKit/WebKit APIs.
@MainActor
final class QuickLookEdgeScrollbarController {
  private weak var previewView: QLPreviewView?
  private weak var trackedWebView: WKWebView?
  private weak var trackedSuperview: NSView?
  private var previewFrameObserver: NSObjectProtocol?
  private var webViewFrameObserver: NSObjectProtocol?
  private var superviewFrameObserver: NSObjectProtocol?
  private var loadingObservation: NSKeyValueObservation?
  private var discoveryTask: Task<Void, Never>?
  private var originalPageWidth: CGFloat?
  private var isAdjusting = false

  isolated deinit {
    stop()
  }

  func beginTracking(preview: QLPreviewView) {
    stop()
    previewView = preview
    preview.postsFrameChangedNotifications = true
    previewFrameObserver = NotificationCenter.default.addObserver(
      forName: NSView.frameDidChangeNotification, object: preview, queue: nil
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.checkForWebViewAndSync()
      }
    }

    if attachIfPresent(in: preview) { return }

    discoveryTask = Task { @MainActor [weak self, weak preview] in
      for _ in 0..<80 {
        guard let self, let preview, !Task.isCancelled else { return }
        if self.attachIfPresent(in: preview) {
          self.discoveryTask = nil
          return
        }
        try? await Task.sleep(for: .milliseconds(50))
      }
      self?.discoveryTask = nil
    }
  }

  func stop() {
    discoveryTask?.cancel()
    discoveryTask = nil
    if let observer = previewFrameObserver {
      NotificationCenter.default.removeObserver(observer)
      previewFrameObserver = nil
    }
    detachWebView()
    previewView = nil
  }

  private func checkForWebViewAndSync() {
    if trackedWebView != nil {
      syncLayout()
    } else if let previewView {
      _ = attachIfPresent(in: previewView)
    }
  }

  @discardableResult
  private func attachIfPresent(in preview: NSView) -> Bool {
    guard let webView = Self.findEmbeddedWebView(in: preview) else { return false }
    attach(to: webView)
    return true
  }

  private func attach(to webView: WKWebView) {
    guard trackedWebView !== webView else {
      syncLayout()
      return
    }
    detachWebView()
    trackedWebView = webView
    trackedSuperview = webView.superview
    originalPageWidth = nil

    webView.postsFrameChangedNotifications = true
    webViewFrameObserver = NotificationCenter.default.addObserver(
      forName: NSView.frameDidChangeNotification, object: webView, queue: nil
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.syncLayout()
      }
    }

    if let superview = webView.superview {
      superview.postsFrameChangedNotifications = true
      superviewFrameObserver = NotificationCenter.default.addObserver(
        forName: NSView.frameDidChangeNotification, object: superview, queue: nil
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.syncLayout()
        }
      }
    }

    loadingObservation = webView.observe(\.isLoading, options: [.initial, .new]) {
      [weak self] observed, _ in
      MainActor.assumeIsolated {
        guard let self, !observed.isLoading else { return }
        self.applyCenteringCSS(to: observed)
      }
    }

    syncLayout()
  }

  private func detachWebView() {
    if let observer = webViewFrameObserver {
      NotificationCenter.default.removeObserver(observer)
      webViewFrameObserver = nil
    }
    if let observer = superviewFrameObserver {
      NotificationCenter.default.removeObserver(observer)
      superviewFrameObserver = nil
    }
    loadingObservation?.invalidate()
    loadingObservation = nil
    trackedWebView = nil
    trackedSuperview = nil
    originalPageWidth = nil
  }

  func syncLayout() {
    guard !isAdjusting, let webView = trackedWebView, let superview = webView.superview else {
      return
    }
    let superviewWidth = superview.bounds.width
    guard superviewWidth > 0 else { return }

    if let expanded = Self.expandedLayoutIfHorizontallyCentered(
      webViewFrame: webView.frame, superviewWidth: superviewWidth)
    {
      originalPageWidth = expanded.originalPageWidth
      isAdjusting = true
      webView.frame = expanded.frame
      isAdjusting = false
      applyCenteringCSS(to: webView)
    } else if originalPageWidth != nil,
      webView.frame.minX != 0 || abs(webView.frame.width - superviewWidth) > 1
    {
      isAdjusting = true
      webView.frame = NSRect(
        x: 0, y: webView.frame.minY, width: superviewWidth, height: webView.frame.height)
      isAdjusting = false
    }
  }

  private func applyCenteringCSS(to webView: WKWebView) {
    guard let pageWidth = originalPageWidth else { return }
    let script = Self.centeringScript(pageWidth: pageWidth)
    webView.evaluateJavaScript(script, completionHandler: nil)
  }

  static func findEmbeddedWebView(in root: NSView, maxDepth: Int = 8) -> WKWebView? {
    guard maxDepth >= 0 else { return nil }
    if let webView = root as? WKWebView { return webView }
    for subview in root.subviews {
      if let found = findEmbeddedWebView(in: subview, maxDepth: maxDepth - 1) {
        return found
      }
    }
    return nil
  }

  /// Computes the full-width frame when Quick Look has horizontally centered `webView` inside its
  /// superview, returning both the expanded frame and the original centered page width.
  static func expandedLayoutIfHorizontallyCentered(
    webViewFrame: NSRect, superviewWidth: CGFloat
  ) -> (frame: NSRect, originalPageWidth: CGFloat)? {
    guard superviewWidth > 0, webViewFrame.minX > 1, webViewFrame.width < superviewWidth - 1
    else { return nil }
    let expanded = NSRect(
      x: 0, y: webViewFrame.minY, width: superviewWidth, height: webViewFrame.height)
    return (expanded, webViewFrame.width)
  }

  static func centeringScript(pageWidth: CGFloat) -> String {
    let clamped = max(1, Int(pageWidth.rounded()))
    return """
      (function() {
        var id = "__shaar_ql_center";
        var el = document.getElementById(id);
        if (!el) {
          el = document.createElement("style");
          el.id = id;
          (document.head || document.documentElement).appendChild(el);
        }
        el.textContent = "html { margin: 0; min-height: 100%; background-color: #ececec; } @media (prefers-color-scheme: dark) { html { background-color: #262626; } } body { max-width: \(clamped)px; min-height: 100vh; margin-top: 0; margin-bottom: 0; margin-left: auto !important; margin-right: auto !important; background-color: #ffffff; box-sizing: border-box; }";
      })();
      """
  }
}
