// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import WebKit

struct WebKitDialog: Equatable {
  let kind: JavaScriptDialogKind
  let message: String
  var defaultPrompt = ""
  let origin: String
}

extension WebKitPage: WKUIDelegate {
  func webView(
    _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void
  ) {
    ask(.alert, message, frame: frame) { _, _ in
      completionHandler()
    }
  }

  func webView(
    _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void
  ) {
    ask(.confirm, message, frame: frame) { accepted, _ in
      completionHandler(accepted)
    }
  }

  func webView(
    _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
    defaultText: String?, initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping @MainActor (String?) -> Void
  ) {
    ask(
      .prompt, prompt, defaultPrompt: defaultText ?? "", frame: frame
    ) { accepted, text in
      completionHandler(accepted ? text ?? "" : nil)
    }
  }

  private func ask(
    _ kind: JavaScriptDialogKind, _ message: String, defaultPrompt: String = "",
    frame: WKFrameInfo, reply: @escaping (_ accepted: Bool, String?) -> Void
  ) {
    guard let delegate else { return reply(false, nil) }
    let dialog = WebKitDialog(
      kind: kind, message: message, defaultPrompt: defaultPrompt,
      origin: Self.origin(of: frame.securityOrigin))
    delegate.page(self, asks: dialog, reply: reply)
  }

  func webView(
    _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
    initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
    decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
  ) {
    guard let delegate else { return decisionHandler(.deny) }
    delegate.page(self, requests: Self.kinds(of: type), for: Self.origin(of: origin)) { allowed in
      decisionHandler(allowed ? .grant : .deny)
    }
  }

  static func kinds(of type: WKMediaCaptureType) -> [WebsitePermissionKind] {
    switch type {
    case .camera: [.camera]
    case .microphone: [.microphone]
    default: [.camera, .microphone]
    }
  }

  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for action: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    guard Self.opensInPage(action.request.url) else {
      delegate?.pageBlockedExternalLink(self)
      return nil
    }
    return delegate?.page(self, opensPopup: configuration)
  }

  func webViewDidClose(_ webView: WKWebView) {
    delegate?.pageAskedToClose(self)
  }

  func webView(
    _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor ([URL]?) -> Void
  ) {
    guard let window = view.window else { return completionHandler(nil) }
    let panel = NSOpenPanel()
    panel.canChooseDirectories = parameters.allowsDirectories
    panel.allowsMultipleSelection = parameters.allowsMultipleSelection
    panel.beginSheetModal(for: window) { response in
      completionHandler(response == .OK ? panel.urls : nil)
    }
  }

  /// `scheme://host[:port]`, or an empty string for a document without an origin.
  static func origin(of origin: WKSecurityOrigin) -> String {
    var parts = URLComponents()
    parts.scheme = origin.protocol
    parts.host = origin.host
    if origin.port != 0 { parts.port = origin.port }
    return parts.url.flatMap(SiteOrigin.string(for:)) ?? ""
  }
}
