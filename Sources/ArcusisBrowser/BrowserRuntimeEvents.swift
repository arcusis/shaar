// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import os

/// Installs the shared runtime callbacks once, before any window client is created.
@MainActor
final class BrowserRuntimeEvents {
  private static let installLog = Logger(
    subsystem: "com.arcusis.browser", category: "ExtensionInstall")

  let runtime: ARCChromiumRuntime
  let router = BrowserRuntimeRouter()
  let panelLeases: TabPanelLeaseCenter
  private(set) var runningDownloads = RunningDownloads()
  var onWindowClosed: ((String, Bool) -> Void)?
  var onDeviceChooserResolution: ((String, String, String?) -> Void)?
  var onTabClosed: ((String, String) -> Void)?
  var onQuitRequested: (() -> Void)?
  var onQuitCancelled: (() -> Void)?
  /// True while Sparkle's Install and Relaunch quits the app. Every window's engine reads it, so
  /// main, mini and sign-in windows all show Shaar's update sheet.
  var isUpdateRelaunchPending: () -> Bool = { false }
  var onWindowRequest:
    (@MainActor @Sendable (String, String, Bool, ARCRequestedWindowBounds?) -> String?)?
  {
    didSet { runtime.onWindowRequest = onWindowRequest }
  }
  var onWindowShowRequest: (@MainActor @Sendable (String, Bool) -> Void)? {
    didSet { runtime.onWindowShowRequest = onWindowShowRequest }
  }
  var onDevToolsOpenURLRequest: (@MainActor @Sendable ([String: Any]) -> Void)? {
    didSet { runtime.onDevToolsOpenURLRequest = onDevToolsOpenURLRequest }
  }
  var onNewTabWillAdopt: ((String, String, String?) -> Void)?
  /// The last report about each tab while a quit runs. Pages that are torn down report too, and that
  /// must not reach the saved session, so a window gets these only when the quit is cancelled.
  private var heldChanges: [String: () -> Void] = [:]
  /// The tab that the engine selected last in each window while a quit runs.
  private var heldActivations: [String: (tab: String, profile: String)] = [:]

  init(runtime: ARCChromiumRuntime) {
    self.runtime = runtime
    panelLeases = TabPanelLeaseCenter(runtime: runtime)
    runtime.onQuitRequested = { [weak self] in self?.prepareForQuit() }
    runtime.onQuitCancelled = { [weak self] in self?.quitCancelled() }
    runtime.onWindowClosed = { [weak self] id, quitting in
      self?.panelLeases.invalidate { $0.windowID == id }
      self?.windowClosed(id, quitting: quitting)
    }
    runtime.onWindowClosing = { [weak self] id, closing in
      self?.router.setWindowClosing(closing, id: id)
    }
    runtime.onNotice = { [weak self] message in
      for client in self?.router.clients ?? [] { client.onNotice?(message) }
    }
    runtime.onTabChanged = { [weak self] id, address, title, loading, back, forward in
      guard let self else { return }
      let report: () -> Void = { [weak self] in
        self?.tabClient(id)?.onTabChanged?(id, address, title, loading, back, forward)
      }
      if self.router.isQuitting { self.heldChanges[id] = report } else { report() }
    }
    runtime.onTabClosed = { [weak self] id, windowID in
      self?.panelLeases.invalidate { $0.tabID == id && $0.windowID == windowID }
      self?.forgetHeldReports(of: id)
      self?.router.tabClosed(id, windowID: windowID)
      self?.onTabClosed?(id, windowID)
    }
    runtime.onTabActivated = { [weak self] id, profile in
      guard let self else { return }
      guard !self.router.isQuitting else {
        if let window = self.runtime.windowID(forTabID: id) {
          self.heldActivations[window] = (id, profile)
        }
        return
      }
      self.tabClient(id)?.onTabActivated?(id, profile)
    }
    runtime.onRendererGone = { [weak self] id, profile, status, code in
      self?.panelLeases.invalidate { $0.tabID == id && $0.profileID == profile }
      self?.tabClient(id)?.onRendererGone?(id, profile, status, code)
    }
    runtime.onDocumentCommitted = { [weak self] id, profile, sameDocument in
      if !sameDocument { self?.panelLeases.documentChanged(tabID: id, profileID: profile) }
      self?.tabClient(id)?.onDocumentCommitted?(id, profile, sameDocument)
    }
    runtime.onTabLifecycle = { [weak self] id, state, audible, capturing in
      self?.tabClient(id)?.onTabLifecycle?(id, state, audible, capturing)
    }
    runtime.onNewTab = { [weak self] id, profile, address, opener, foreground in
      guard self?.router.isQuitting == false else { return }
      guard let self, let window = self.runtime.windowID(forTabID: id),
        self.router.bindTab(id, windowID: window), let client = self.tabClient(id)
      else {
        // CloseWebContentsAt checks Chromium's TabStripModel re-entrancy guard during onNewTab.
        DispatchQueue.main.async { [weak self] in
          self?.runtime.discardTabID(id)
        }
        return
      }
      self.onNewTabWillAdopt?(id, profile, opener)
      client.onNewTab?(id, profile, address, opener, foreground)
    }
    runtime.onUnhandledFileDrop = { [weak self] windowID, tabID, urls, foreground in
      guard let self, self.router.isQuitting == false else { return }
      guard self.runtime.windowID(forTabID: tabID) == windowID,
        let client = self.tabClient(tabID), client.windowID == windowID
      else { return }
      client.onUnhandledFileDrop?(windowID, tabID, urls, foreground)
    }
    runtime.onFindResult = { [weak self] id, token, count, active, final in
      self?.tabClient(id)?.onFindResult?(id, token, count, active, final)
    }
    runtime.onMediaAccess = { [weak self] id, access in
      self?.tabClient(id)?.onMediaAccess?(id, access)
    }
    #if !SHAAR_APPSTORE
      runtime.onAgentBridgeStatus = { [weak self] id, profile, status in
        self?.tabClient(id)?.onAgentBridgeStatus?(id, profile, status)
      }
    #endif
    runtime.onMediaSessionChanged = { [weak self] id, state in
      self?.tabClient(id)?.onMediaSessionChanged?(id, state)
    }
    runtime.onPictureInPictureChanged = { [weak self] id, active in
      self?.tabClient(id)?.onPictureInPictureChanged?(id, active)
    }
    runtime.onTabFullscreenChanged = { [weak self] id, active in
      self?.tabClient(id)?.onTabFullscreenChanged?(id, active)
    }
    runtime.onTabActivationRequest = { [weak self] id, reason in
      self?.tabClient(id)?.onTabActivationRequest?(id, reason)
    }
    runtime.onExtensionPopup = { [weak self] payload in
      guard let self else { return }
      guard let id = payload["id"] as? String,
        let client = self.router.claim(.popup, id: id, payload: payload),
        let receive = client.onExtensionPopup
      else {
        if let window = payload["windowID"] as? String {
          self.runtime.closeExtensionPopup(forWindowID: window)
        }
        return
      }
      receive(payload)
    }
    runtime.onExtensionPopupClosed = { [weak self] id in
      self?.router.client(for: .popup, id: id, removing: true)?.onExtensionPopupClosed?(id)
    }
    runtime.onExtensionPopupSize = { [weak self] id, size in
      self?.router.client(for: .popup, id: id)?.onExtensionPopupSize?(id, size)
    }
    runtime.onInstallRequest = { [weak self] payload in
      guard let self else { return }
      let id = payload["requestId"] as? String ?? ""
      guard let client = self.router.claim(.installation, id: id, payload: payload),
        let receive = client.onInstallRequest
      else {
        self.dropInstall(payload, reason: "no window for this request")
        return
      }
      receive(payload)
    }
    runtime.onInstallDeclined = { [weak self] id, windowID, userGesture in
      self?.installDeclined(id, windowID: windowID, userGesture: userGesture)
    }
    runtime.onWebsiteMediaRequest = { [weak self] payload in
      guard let self, let id = payload["id"] as? String else { return }
      guard let client = self.router.claim(.media, id: id, payload: payload),
        let receive = client.onWebsiteMediaRequest
      else {
        if let owner = self.router.client(for: .media, id: id) {
          _ = self.router.consume(.media, id: id, windowID: owner.windowID)
        }
        self.runtime.resolveWebsiteMediaRequestID(id, accepted: false)
        return
      }
      receive(payload)
    }
    runtime.onWebsiteMediaDismissed = { [weak self] id in
      self?.router.client(for: .media, id: id, removing: true)?.onWebsiteMediaDismissed?(id)
    }
    runtime.onDesktopCaptureRequest = { [weak self] payload in
      guard let self, let id = payload["id"] as? String else { return }
      guard let client = self.router.claim(.desktopCapture, id: id, payload: payload) else {
        self.runtime.resolveDesktopCaptureRequestID(id, sourceID: nil)
        return
      }
      guard let receive = client.onDesktopCaptureRequest else {
        _ = self.router.consume(.desktopCapture, id: id, windowID: client.windowID)
        self.runtime.resolveDesktopCaptureRequestID(id, sourceID: nil)
        return
      }
      receive(payload)
    }
    runtime.onDesktopCaptureDismissed = { [weak self] id in
      guard let client = self?.router.client(for: .desktopCapture, id: id, removing: true) else {
        return
      }
      client.onDesktopCaptureDismissed?(id)
    }
    runtime.onWebShareRequest = { [weak self] payload in
      guard let self, let id = payload["id"] as? String else { return }
      guard let client = self.router.claim(.webShare, id: id, payload: payload) else {
        self.runtime.resolveWebShareRequestID(id, outcome: WebShareOutcome.cancelled.rawValue)
        return
      }
      guard let receive = client.onWebShareRequest else {
        _ = self.router.consume(.webShare, id: id, windowID: client.windowID)
        self.runtime.resolveWebShareRequestID(id, outcome: WebShareOutcome.cancelled.rawValue)
        return
      }
      receive(payload)
    }
    runtime.onPrintRequest = { [weak self] payload in
      guard let self, let id = payload["id"] as? String else { return }
      guard let client = self.router.claim(.print, id: id, payload: payload) else {
        self.runtime.resolvePrintRequestID(id, accepted: false)
        return
      }
      guard let receive = client.onPrintRequest else {
        _ = self.router.consume(.print, id: id, windowID: client.windowID)
        self.runtime.resolvePrintRequestID(id, accepted: false)
        return
      }
      receive(payload)
    }
    runtime.onJavaScriptDialogRequest = { [weak self] payload in
      guard let self, let id = payload["id"] as? String,
        let client = self.router.claim(.javascriptDialog, id: id, payload: payload),
        let receive = client.onJavaScriptDialogRequest
      else {
        if let id = payload["id"] as? String {
          if let owner = self?.router.client(for: .javascriptDialog, id: id) {
            _ = self?.router.consume(.javascriptDialog, id: id, windowID: owner.windowID)
          }
          self?.runtime.resolveJavaScriptDialogRequestID(
            id, accepted: JavaScriptDialogRequest.answerWhenUnseen(payload), input: nil)
        }
        return
      }
      receive(payload)
    }
    runtime.onJavaScriptDialogDismissed = { [weak self] id in
      guard let client = self?.router.client(for: .javascriptDialog, id: id, removing: true)
      else { return }
      client.onJavaScriptDialogDismissed?(id)
    }
    runtime.onExternalAppRequest = { [weak self] payload in
      guard let self, let id = payload["id"] as? String else { return }
      guard !self.router.owns(.externalApp, id: id) else { return }
      guard let client = self.router.claim(.externalApp, id: id, payload: payload) else {
        self.runtime.resolveExternalAppRequestID(id, accepted: false)
        return
      }
      guard let receive = client.onExternalAppRequest else {
        _ = self.router.consume(.externalApp, id: id, windowID: client.windowID)
        self.runtime.resolveExternalAppRequestID(id, accepted: false)
        return
      }
      receive(payload)
    }
    runtime.onExternalAppDismissed = { [weak self] id in
      self?.router.client(for: .externalApp, id: id, removing: true)?.onExternalAppDismissed?(id)
    }
    runtime.onDeviceChooserEvent = { [weak self] payload in
      guard let self, let id = payload["id"] as? String, let kind = payload["kind"] as? String
      else { return }
      if kind == "deviceChooserRequested" {
        guard let client = self.router.claim(.deviceChooser, id: id, payload: payload),
          let receive = client.onDeviceChooserEvent
        else {
          if let owner = self.router.client(for: .deviceChooser, id: id) {
            _ = self.router.consume(.deviceChooser, id: id, windowID: owner.windowID)
          }
          self.runtime.resolveDeviceChooserRequestID(id, optionID: nil)
          return
        }
        receive(payload)
        return
      }
      if kind == "deviceChooserDismissed" {
        self.router.client(for: .deviceChooser, id: id, removing: true)?.onDeviceChooserEvent?(
          payload)
        return
      }
      guard kind == "deviceChooserUpdated" else { return }
      guard let client = self.router.client(for: .deviceChooser, id: id),
        let receive = client.onDeviceChooserEvent
      else {
        if let owner = self.router.client(for: .savePrompt, id: id) {
          _ = self.router.consume(.savePrompt, id: id, windowID: owner.windowID)
        }
        if let owner = self.router.client(for: .deviceChooser, id: id)?.windowID {
          _ = self.router.consume(.deviceChooser, id: id, windowID: owner)
        }
        self.runtime.resolveDeviceChooserRequestID(id, optionID: nil)
        return
      }
      receive(payload)
    }
    runtime.onHTTPAuthRequest = { [weak self] payload in
      guard let self, let id = payload["id"] as? String else { return }
      guard let client = self.router.claim(.httpAuth, id: id, payload: payload) else {
        if let tabID = payload["tabID"] as? String {
          self.runtime.resolveHTTPAuthRequestID(id, tabID: tabID, username: nil, password: nil)
        }
        return
      }
      guard let receive = client.onHTTPAuthRequest else {
        _ = self.router.consume(.httpAuth, id: id, windowID: client.windowID)
        if let tabID = payload["tabID"] as? String {
          self.runtime.resolveHTTPAuthRequestID(id, tabID: tabID, username: nil, password: nil)
        }
        return
      }
      receive(payload)
    }
    runtime.onSavePromptRequest = { [weak self] payload in
      guard let self, let id = payload["id"] as? String else { return }
      guard let client = self.router.claim(.savePrompt, id: id, payload: payload),
        let receive = client.onSavePromptRequest
      else {
        if let owner = self.router.client(for: .savePrompt, id: id) {
          _ = self.router.consume(.savePrompt, id: id, windowID: owner.windowID)
        }
        self.runtime.resolveSavePromptRequestID(
          id, decision: SavePromptRequest.Decision.ignore.rawValue)
        return
      }
      receive(payload)
    }
    runtime.onHTTPAuthDismissed = { [weak self] id in
      self?.router.client(for: .httpAuth, id: id, removing: true)?.onHTTPAuthDismissed?(id)
    }
    runtime.onSavePromptDismissed = { [weak self] id in
      self?.router.client(for: .savePrompt, id: id, removing: true)?.onSavePromptDismissed?(id)
    }
    runtime.onDownloadChanged = { [weak self] profile, record in
      self?.runningDownloads.changed(record, profile: profile)
      for client in self?.router.clients(forProfile: profile) ?? [] {
        client.onDownloadChanged?(profile, record)
      }
    }
    runtime.onDownloadRemoved = { [weak self] profile, id in
      self?.runningDownloads.removed(id, profile: profile)
      for client in self?.router.clients(forProfile: profile) ?? [] {
        client.onDownloadRemoved?(profile, id)
      }
    }
    runtime.onDownloadsRestored = { [weak self] profile, rows in
      self?.runningDownloads.restored(rows, profile: profile)
      for client in self?.router.clients(forProfile: profile) ?? [] {
        client.onDownloadsRestored?(profile, rows)
      }
    }
    runtime.onLibraryChanged = { [weak self] profile, section in
      for client in self?.router.clients(forProfile: profile) ?? [] {
        client.onLibraryChanged?(profile, section)
      }
    }
    runtime.onLibraryError = { [weak self] profile, section, message in
      for client in self?.router.clients(forProfile: profile) ?? [] {
        client.onLibraryError?(profile, section, message)
      }
    }
    runtime.onSiteSettingsChanged = { [weak self] profile in
      self?.notifySiteSettingsChanged(profileID: profile)
    }
  }

  func windowClosed(_ id: String, quitting: Bool) {
    let quitting = quitting || router.isQuitting || runtime.isQuitting
    guard router.windowClosed(id, quitting: quitting) else { return }
    onWindowClosed?(id, quitting)
  }

  func quit() {
    prepareForQuit()
    runtime.quit()
  }

  private func prepareForQuit() {
    guard !router.isQuitting else { return }
    router.prepareForQuit()
    for client in router.clients { client.onQuitRequested?() }
    onQuitRequested?()
  }

  func historyClearing(profileID: UUID) {
    for client in router.clients { client.onHistoryClearing?(profileID) }
  }

  /// The windows learn what happened to their tabs while the quit was open.
  private func quitCancelled() {
    router.cancelQuit()
    onQuitCancelled?()
    let (changes, activations) = (heldChanges.values, heldActivations.values)
    heldChanges = [:]
    heldActivations = [:]
    for report in changes { report() }
    for (tab, profile) in activations { tabClient(tab)?.onTabActivated?(tab, profile) }
  }

  private func forgetHeldReports(of tab: String) {
    heldChanges[tab] = nil
    heldActivations = heldActivations.filter { $0.value.tab != tab }
  }

  private func tabClient(_ id: String) -> BrowserRuntimeClient? {
    router.client(forTab: id, nativeWindowID: runtime.windowID(forTabID: id))
  }

  static var installFailedNotice: String {
    ShellL10n.string("Couldn't start the installation. Try again.")
  }

  /// Ends an install request the app cannot ask about: declines it, tells the user and logs why.
  func dropInstall(_ payload: [String: Any], reason: String) {
    let id = payload["requestId"] as? String ?? ""
    let tabID = payload["tabID"] as? String ?? ""
    let windowID = payload["windowID"] as? String ?? ""
    Self.installLog.error(
      "Extension install request \(id, privacy: .public) dropped: \(reason, privacy: .public) (tab \(tabID, privacy: .public), window \(windowID, privacy: .public))"
    )
    if !id.isEmpty {
      _ = router.client(for: .installation, id: id, removing: true)
      runtime.resolveInstallRequestID(id, accepted: false)
    }
    let owner = router.clients.first { $0.windowID == windowID }
    for client in owner.map({ [$0] }) ?? router.clients {
      client.onNotice?(Self.installFailedNotice)
    }
  }

  /// The engine already ended the request: close its question without answering it. A page that
  /// asked without a click gets no notice.
  private func installDeclined(_ id: String?, windowID: String, userGesture: Bool) {
    if let id, let owner = router.client(for: .installation, id: id, removing: true) {
      owner.onInstallWithdrawn?(id)
    }
    guard userGesture else { return }
    router.clients.first { $0.windowID == windowID }?.onNotice?(Self.installFailedNotice)
  }

  func resolveInstall(_ id: String, windowID: String, accepted: Bool) {
    guard router.consume(.installation, id: id, windowID: windowID) else { return }
    runtime.resolveInstallRequestID(id, accepted: accepted)
  }

  /// `devices` names the camera and microphone the site uses; nil IDs keep the system default.
  func resolveMedia(
    _ id: String, windowID: String, decision: WebsitePermissionDecision,
    devices: MediaDeviceChoice = MediaDeviceChoice()
  ) {
    guard router.consume(.media, id: id, windowID: windowID) else { return }
    runtime.resolveWebsitePermissionRequestID(
      id, decision: decision.rawValue, audioDeviceID: devices.microphoneID,
      videoDeviceID: devices.cameraID)
  }

  func resolveDesktopCapture(
    _ id: String, windowID: String, sourceID: String?, sharesSound: Bool = false
  ) {
    guard router.consume(.desktopCapture, id: id, windowID: windowID) else { return }
    runtime.resolveDesktopCaptureRequestID(id, sourceID: sourceID, sharesSound: sharesSound)
  }

  func resolveWebShare(_ id: String, windowID: String, outcome: WebShareOutcome) {
    guard router.consume(.webShare, id: id, windowID: windowID) else { return }
    runtime.resolveWebShareRequestID(id, outcome: outcome.rawValue)
  }

  func resolvePrint(_ id: String, windowID: String, accepted: Bool) {
    guard router.consume(.print, id: id, windowID: windowID) else { return }
    runtime.resolvePrintRequestID(id, accepted: accepted)
  }

  func resolveJavaScriptDialog(
    _ id: String, windowID: String, accepted: Bool, input: String?
  ) {
    guard router.consume(.javascriptDialog, id: id, windowID: windowID) else { return }
    runtime.resolveJavaScriptDialogRequestID(id, accepted: accepted, input: input)
  }

  func resolveExternalApp(_ id: String, windowID: String, accepted: Bool) {
    guard router.consume(.externalApp, id: id, windowID: windowID) else { return }
    runtime.resolveExternalAppRequestID(id, accepted: accepted)
  }

  func resolveDeviceChooser(_ id: String, windowID: String, optionID: String?) {
    guard router.consume(.deviceChooser, id: id, windowID: windowID) else { return }
    if let onDeviceChooserResolution {
      onDeviceChooserResolution(id, windowID, optionID)
      return
    }
    runtime.resolveDeviceChooserRequestID(id, optionID: optionID)
  }

  func resolveHTTPAuth(_ request: HTTPAuthRequest, username: String?, password: String?) {
    guard router.consume(.httpAuth, id: request.id, windowID: request.windowID) else { return }
    runtime.resolveHTTPAuthRequestID(
      request.id, tabID: request.tabID.uuidString,
      username: username, password: password)
  }

  func rejectHTTPAuth(_ id: String, tabID: String, windowID: String) {
    guard router.consume(.httpAuth, id: id, windowID: windowID) else { return }
    runtime.resolveHTTPAuthRequestID(id, tabID: tabID, username: nil, password: nil)
  }

  func resolveSavePrompt(_ id: String, windowID: String, decision: String) {
    guard router.consume(.savePrompt, id: id, windowID: windowID) else { return }
    runtime.resolveSavePromptRequestID(id, decision: decision)
  }

  func applyBookmarkOperation(
    _ operation: [String: Any], profileID: String, completion: @escaping @MainActor (Error?) -> Void
  ) {
    runtime.applyBookmarkOperation(operation, profileID: profileID) { [weak self] error in
      // The pinned apply endpoint does not emit bookmark events for its own writes.
      // Every window using this profile must refresh after an acknowledged mutation.
      if error == nil {
        for client in self?.router.clients(forProfile: profileID) ?? [] {
          client.onLibraryChanged?(profileID, "bookmarks")
        }
      }
      completion(error)
    }
  }

  func notifySiteSettingsChanged(
    profileID: String, origin: String? = nil, kind: WebsitePermissionKind? = nil
  ) {
    let normalized = UUID(uuidString: profileID)?.uuidString ?? profileID.uppercased()
    for client in router.clients(forProfile: normalized) {
      client.onSiteSettingsChanged?(normalized, origin, kind)
    }
  }

  func deleteHistoryURL(
    _ address: String, profileID: String, completion: @escaping @MainActor (Error?) -> Void
  ) {
    runtime.deleteHistoryURL(address, profileID: profileID) { [weak self] error in
      if error == nil {
        for client in self?.router.clients(forProfile: profileID) ?? [] {
          client.onLibraryChanged?(profileID, "history")
        }
      }
      completion(error)
    }
  }
}
