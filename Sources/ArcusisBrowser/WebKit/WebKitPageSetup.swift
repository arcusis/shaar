// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import WebKit

/// Builds the configuration and the view of a WebKit page.
@MainActor
enum WebKitPageSetup {
  /// The part of the user agent that WebKit leaves to the app. Streaming services choose the
  /// protection they serve by it.
  static let userAgentSuffix = "Version/\(systemBrowserVersion) Safari/605.1.15"
  private static let fallbackBrowserVersion = "26.0"

  static var safari: URL? {
    NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari")
  }

  private static var systemBrowserVersion: String {
    let version =
      safari.flatMap(Bundle.init(url:))?.infoDictionary?["CFBundleShortVersionString"] as? String
    return version ?? fallbackBrowserVersion
  }

  static func configuration(
    store: WKWebsiteDataStore, secureConnectionsOnly: Bool, soundNeedsPress: Bool = false
  ) -> WKWebViewConfiguration {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = store
    configuration.applicationNameForUserAgent = userAgentSuffix
    if soundNeedsPress { configuration.mediaTypesRequiringUserActionForPlayback = .audio }
    configuration.preferences.isElementFullscreenEnabled = true
    WebKitPrivateInterface.allowPictureInPicture(in: configuration.preferences)
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    // With a fallback, WebKit reports no error when a secure page cannot be loaded.
    configuration.defaultWebpagePreferences.preferredHTTPSNavigationPolicy =
      secureConnectionsOnly ? .errorOnFailure : .keepAsRequested
    return configuration
  }
}

extension WKWebView {
  /// Whether WebKit has the view in its own fullscreen window, or is about to move it. It leaves a
  /// placeholder where the view was, and puts the view back there itself.
  var isInFullscreen: Bool { fullscreenState != .notInFullscreen }
}

/// WebKit offers downloads in its page menu, but gives an app no way to receive them.
final class WebKitPageView: WKWebView {
  override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
    MenuDirection.apply(to: menu)
    super.willOpenMenu(menu, with: event)
    menu.items.removeAll { Self.isDeadItem($0) }
  }

  static func isDeadItem(_ item: NSMenuItem) -> Bool {
    item.identifier?.rawValue.hasPrefix("WKMenuItemIdentifierDownload") == true
  }
}
