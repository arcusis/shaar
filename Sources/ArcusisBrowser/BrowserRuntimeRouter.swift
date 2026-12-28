// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore

/// One window's subscriptions. The dispatcher keeps this object weakly.
@MainActor
final class BrowserRuntimeClient {
  let windowID: String
  let profileIDs: () -> Set<String>
  var onWindowClosed: ((Bool) -> Void)?
  /// Shaar is about to quit, and the engine still answers.
  var onQuitRequested: (() -> Void)?
  /// The history of this profile is about to be cleared.
  var onHistoryClearing: ((UUID) -> Void)?
  var onNotice: ((String) -> Void)?
  var onInstallRequest: (([String: Any]) -> Void)?
  var onInstallWithdrawn: ((String) -> Void)?
  var onExtensionPopup: (([String: Any]) -> Void)?
  var onExtensionPopupClosed: ((String) -> Void)?
  var onExtensionPopupSize: ((String, NSSize) -> Void)?
  var onWebsiteMediaRequest: (([String: Any]) -> Void)?
  var onWebsiteMediaDismissed: ((String) -> Void)?
  var onDesktopCaptureRequest: (([String: Any]) -> Void)?
  var onDesktopCaptureDismissed: ((String) -> Void)?
  var onWebShareRequest: (([String: Any]) -> Void)?
  var onPrintRequest: (([String: Any]) -> Void)?
  var onJavaScriptDialogRequest: (([String: Any]) -> Void)?
  var onJavaScriptDialogDismissed: ((String) -> Void)?
  var onExternalAppRequest: (([String: Any]) -> Void)?
  var onExternalAppDismissed: ((String) -> Void)?
  var onDeviceChooserEvent: (([String: Any]) -> Void)?
  var onHTTPAuthRequest: (([String: Any]) -> Void)?
  var onHTTPAuthDismissed: ((String) -> Void)?
  var onSavePromptRequest: (([String: Any]) -> Void)?
  var onSavePromptDismissed: ((String) -> Void)?
  var onMediaAccess: ((String, [String: NSNumber]) -> Void)?
  #if !SHAAR_APPSTORE
    var onAgentBridgeStatus: ((String, String, [String: Any]) -> Void)?
  #endif
  var onMediaSessionChanged: ((String, [String: Any]?) -> Void)?
  var onPictureInPictureChanged: ((String, Bool) -> Void)?
  var onTabFullscreenChanged: ((String, Bool) -> Void)?
  var onTabActivationRequest: ((String, String) -> Void)?
  var onFindResult: ((String, String, Int32, Int32, Bool) -> Void)?
  var onDownloadChanged: ((String, [String: Any]) -> Void)?
  var onDownloadRemoved: ((String, String) -> Void)?
  var onDownloadsRestored: ((String, [[String: Any]]) -> Void)?
  var onLibraryChanged: ((String, String) -> Void)?
  var onLibraryError: ((String, String, String) -> Void)?
  var onSiteSettingsChanged: ((String, String?, WebsitePermissionKind?) -> Void)?
  var onTabChanged: ((String, String, String, Bool, Bool, Bool) -> Void)?
  var onTabClosed: ((String, String) -> Void)?
  var onTabActivated: ((String, String) -> Void)?
  var onRendererGone: ((String, String, String, Int32) -> Void)?
  var onDocumentCommitted: ((String, String, Bool) -> Void)?
  var onTabLifecycle: ((String, String, Bool, Bool) -> Void)?
  var onNewTab: ((String, String, String, String?, Bool) -> Void)?
  var onUnhandledFileDrop: ((String, String, [String], Bool) -> Void)?

  init(windowID: String, profileIDs: @escaping () -> Set<String>) {
    self.windowID = windowID
    self.profileIDs = profileIDs
  }
}

enum BrowserRoutingError: Error, LocalizedError {
  case duplicateWindow

  var errorDescription: String? {
    ShellL10n.string("This native window already has an application client.")
  }
}

/// Retains ownership until close delivery, after Chromium has removed its tab mapping.
@MainActor
final class BrowserRuntimeRouter {
  enum Context: CaseIterable {
    case popup, installation, media, desktopCapture, webShare, print, externalApp, deviceChooser,
      httpAuth, javascriptDialog, savePrompt
  }

  private struct Subscription {
    weak var client: BrowserRuntimeClient?
  }
  private var subscriptions: [String: Subscription] = [:]
  private var retiredWindows: Set<String> = []
  /// Releases tab-scoped resources even when the runtime skips individual close events.
  var onTabRetired: ((String) -> Void)?
  private var tabOwners: [String: String] = [:]
  private var closingWindows: Set<String> = []
  private var contexts: [Context: [String: String]] = [:]
  private(set) var isQuitting = false

  func prepareForQuit() { isQuitting = true }
  func cancelQuit() { isQuitting = false }

  func register(_ client: BrowserRuntimeClient) throws {
    guard subscriptions[client.windowID] == nil, !retiredWindows.contains(client.windowID) else {
      throw BrowserRoutingError.duplicateWindow
    }
    subscriptions[client.windowID] = Subscription(client: client)
  }

  var clients: [BrowserRuntimeClient] { subscriptions.values.compactMap(\.client) }

  func clients(forProfile id: String) -> [BrowserRuntimeClient] {
    clients.filter { $0.profileIDs().contains(id) }
  }

  @discardableResult
  func bindTab(_ id: String, windowID: String) -> Bool {
    guard subscriptions[windowID]?.client != nil,
      tabOwners[id] == nil || tabOwners[id] == windowID
    else { return false }
    tabOwners[id] = windowID
    return true
  }

  func forgetTab(_ id: String, windowID: String) {
    guard tabOwners[id] == windowID else { return }
    tabOwners[id] = nil
  }

  func tabOwnerWindowID(for id: String) -> String? { tabOwners[id] }

  /// The tabs that other windows hold.
  func tabIDs(outsideWindow windowID: String) -> Set<UUID> {
    Set(tabOwners.lazy.filter { $0.value != windowID }.compactMap { UUID(uuidString: $0.key) })
  }

  func client(forTab id: String, nativeWindowID: String?) -> BrowserRuntimeClient? {
    guard let owner = tabOwners[id], owner == nativeWindowID else { return nil }
    return subscriptions[owner]?.client
  }

  func tabClosed(_ id: String, windowID: String) {
    guard tabOwners[id] == windowID else { return }
    tabOwners[id] = nil
    onTabRetired?(id)
    guard !isQuitting, !closingWindows.contains(windowID) else { return }
    subscriptions[windowID]?.client?.onTabClosed?(id, windowID)
  }

  /// True while the runtime is closing this window on purpose (app or engine initiated).
  func isWindowClosing(_ id: String) -> Bool { closingWindows.contains(id) }

  func setWindowClosing(_ closing: Bool, id: String) {
    if closing {
      closingWindows.insert(id)
    } else {
      closingWindows.remove(id)
    }
  }

  /// A context can only be introduced by a bound tab in the declared window.
  func claim(_ context: Context, id: String, payload: [String: Any]) -> BrowserRuntimeClient? {
    if context == .externalApp, contexts[context]?[id] != nil { return nil }
    guard !id.isEmpty, let window = payload["windowID"] as? String,
      let tab = payload["tabID"] as? String, tabOwners[tab] == window,
      let client = subscriptions[window]?.client,
      contexts[context]?[id] == nil || contexts[context]?[id] == window
    else { return nil }
    contexts[context, default: [:]][id] = window
    return client
  }

  func client(for context: Context, id: String, removing: Bool = false) -> BrowserRuntimeClient? {
    guard let owner = contexts[context]?[id] else { return nil }
    if removing { contexts[context]?[id] = nil }
    return subscriptions[owner]?.client
  }

  func consume(_ context: Context, id: String, windowID: String) -> Bool {
    guard contexts[context]?[id] == windowID else { return false }
    contexts[context]?[id] = nil
    return true
  }

  func owns(_ context: Context, id: String) -> Bool { contexts[context]?[id] != nil }

  @discardableResult
  func windowClosed(_ id: String, quitting: Bool) -> Bool {
    guard !retiredWindows.contains(id) else { return false }
    let client = subscriptions.removeValue(forKey: id)?.client
    closingWindows.remove(id)
    retiredWindows.insert(id)
    // The host consults this flag during close delivery to distinguish a lost renderer.
    defer { closingWindows.remove(id) }
    let retired = tabOwners.compactMap { $0.value == id ? $0.key : nil }
    tabOwners = tabOwners.filter { $0.value != id }
    for tab in retired { onTabRetired?(tab) }
    for context in Context.allCases {
      contexts[context] = contexts[context]?.filter { $0.value != id }
    }
    client?.onWindowClosed?(quitting || isQuitting)
    return true
  }
}
