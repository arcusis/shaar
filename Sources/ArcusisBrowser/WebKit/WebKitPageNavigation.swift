// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import WebKit

extension WebKitPage: WKNavigationDelegate {
  private static let pageSchemes: Set<String> = ["http", "https", "about", "blob", "data"]

  static func opensInPage(_ url: URL?) -> Bool {
    guard let scheme = url?.scheme?.lowercased() else { return true }
    return pageSchemes.contains(scheme)
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
    preferences: WKWebpagePreferences
  ) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
    // Where only secure connections are allowed, WebKit shows an empty page for data that the page
    // made itself. It never comes over the network.
    if action.request.url?.scheme?.lowercased() == "blob" {
      preferences.preferredHTTPSNavigationPolicy = .keepAsRequested
    }
    return (policy(for: action), preferences)
  }

  private func policy(for action: WKNavigationAction) -> WKNavigationActionPolicy {
    if refusesStoppedLoad(action) { return .cancel }
    guard Self.opensInPage(action.request.url) else {
      let concernsUser =
        action.navigationType == .linkActivated || action.targetFrame?.isMainFrame != false
      if concernsUser { delegate?.pageBlockedExternalLink(self) }
      return .cancel
    }
    if action.shouldPerformDownload { return .download }
    if action.opensNewTab, let address = action.request.url, NavigationInput.isWebURL(address) {
      let inFront = action.modifierFlags.contains(.shift)
      delegate?.page(self, opensLink: address, inFront: inFront)
      return .cancel
    }
    if let address = action.request.url, action.targetFrame?.isMainFrame == true,
      delegate?.page(self, handsOver: address) == true
    {
      return .cancel
    }
    return .allow
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor response: WKNavigationResponse
  ) async -> WKNavigationResponsePolicy {
    let isAttachment = Self.isAttachment(response.response)
    return isAttachment || !response.canShowMIMEType ? .download : .allow
  }

  static func isAttachment(_ response: URLResponse) -> Bool {
    let disposition = (response as? HTTPURLResponse)?
      .value(forHTTPHeaderField: "Content-Disposition")
    let kind = disposition?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces)
    return kind?.lowercased() == "attachment"
  }

  func webView(
    _ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload
  ) {
    delegate?.page(self, started: download)
  }

  func webView(
    _ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload
  ) {
    delegate?.page(self, started: download)
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    startedLoading(navigation)
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    committedDocument()
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    guard Self.isLoadFailure(error) else { return stoppedLoading(navigation) }
    let failed = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL
    showFailedLoad(of: failed ?? address)
  }

  /// A stopped load, and one that turned into a download, are not failures.
  static func isLoadFailure(_ error: Error) -> Bool {
    let error = error as NSError
    if error.domain == NSURLErrorDomain { return error.code != NSURLErrorCancelled }
    let frameLoadInterrupted = 102
    return error.domain != "WebKitErrorDomain" || error.code != frameLoadInterrupted
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    delegate?.page(self, failed: .processEnded)
  }
}

extension WKNavigationAction {
  /// Command-click and a click with the middle button. WebKit leaves both to the app.
  fileprivate var opensNewTab: Bool {
    let middleButton = 4
    return navigationType == .linkActivated
      && (modifierFlags.contains(.command) || buttonNumber == middleButton)
  }
}
