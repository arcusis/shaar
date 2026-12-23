// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Observation
import WebKit

/// The WebKit pages of one window. Their tabs never count as live Chromium tabs, so whatever asks
/// for one of those is off for them.
@MainActor @Observable
final class WebKitTabs {
  private struct PendingReply<Answer> {
    let tabID: UUID
    let send: (Answer) -> Void
  }

  /// On in ordinary browser windows only.
  let isEnabled: Bool
  /// Where WebKit cannot mute a page, sound in a muted tab waits for a press in the page instead.
  let canMute: Bool
  let data: WebKitProfileData
  let stores: WebKitStores
  let downloads: WebKitDownloads
  let playback: WebKitBackgroundPlayback
  private let protectedVideo: WebKitProtectedVideoWatch
  @ObservationIgnored weak var engine: BrowserEngine?
  private var pages: [UUID: WebKitPage] = [:]
  @ObservationIgnored private var dialogs: [String: PendingReply<(accepted: Bool, text: String?)>] =
    [:]
  @ObservationIgnored private var permissions: [String: PendingReply<Bool>] = [:]
  @ObservationIgnored private weak var lastClosed: WebKitPage?

  init(
    isEnabled: Bool = false, stores: WebKitStores = WebKitStores(),
    data: WebKitProfileData = WebKitProfileData(),
    playback: WebKitBackgroundPlayback = WebKitBackgroundPlayback(),
    protectedVideo: WebKitProtectedVideoWatch = WebKitProtectedVideoWatch(),
    canMute: Bool = WebKitPrivateInterface.canMute
  ) {
    self.isEnabled = isEnabled
    self.canMute = canMute
    self.stores = stores
    self.data = data
    self.playback = playback
    self.protectedVideo = protectedVideo
    downloads = WebKitDownloads(stores: stores)
    playback.tabs = self
    protectedVideo.tabs = self
  }

  var ids: Set<UUID> { Set(pages.keys) }
  var openPages: [WebKitPage] { Array(pages.values) }

  func page(_ id: UUID?) -> WebKitPage? { id.flatMap { pages[$0] } }

  /// The page that WebKit shows in the window with the keyboard, which is its own and no browser
  /// window. While a page enters fullscreen, the browser window still has it, or no window at all.
  func fullscreenPage(withKeyboardIn key: NSWindow?, of browserWindow: NSWindow) -> WebKitPage? {
    pages.values.first { page in
      let isEntering = page.view.fullscreenState == .enteringFullscreen
      return page.view.isInFullscreen && key != nil && page.view.window === key
        || isEntering && (key == nil || key === browserWindow)
    }
  }

  /// Whether WebKit has a page of an open tab in its fullscreen window, or moves it in or out.
  var hasFullscreenPage: Bool { pages.values.contains { $0.view.isInFullscreen } }

  /// Whether a closed tab still waits for the end of its fullscreen.
  var isLeavingFullscreen: Bool { lastClosed?.isLeavingFullscreen == true }

  /// Shows a tab in WebKit. Refuses while the switch is off, while Chromium has the tab open, and
  /// in a private window, whose pages may not use the profile's store.
  @discardableResult
  func open(
    _ id: UUID, profileID: UUID, address: URL, isMuted: Bool = false, openerID: UUID? = nil
  ) -> Bool {
    guard isEnabled, let engine, !engine.isClosed, engine.store?.isPrivate == false,
      pages[id] == nil,
      !engine.liveTabs.contains(id), NavigationInput.isWebURL(address)
    else { return false }
    let secureOnly = engine.store?.preferences.httpsOnlyModeEnabled(for: profileID) ?? true
    let configuration = WebKitPageSetup.configuration(
      store: stores.store(forProfile: profileID), secureConnectionsOnly: secureOnly,
      soundNeedsPress: isMuted && !canMute)
    // A popup gets a copy of this configuration, and the script and its handler with it.
    protectedVideo.attach(to: configuration)
    let page = WebKitPage(
      tabID: id, profileID: profileID, address: address, configuration: configuration,
      openerID: openerID)
    add(page)
    if isMuted, canMute { page.setMuted(true) }
    page.load(address)
    return true
  }

  /// Returns whether the tab had a WebKit page.
  @discardableResult
  func close(_ id: UUID) -> Bool {
    guard let page = pages.removeValue(forKey: id) else { return false }
    refuseRequests(from: id)
    page.close()
    lastClosed = page
    engine?.webKitPageClosed(page)
    return true
  }

  func closeAll(except kept: Set<UUID> = []) {
    for id in ids.subtracting(kept) { close(id) }
  }

  /// Closes every page and stops the window's downloads, so no part of a file stays behind.
  func closeWindow() {
    closeAll()
    Task { [downloads] in await downloads.endAll() }
  }

  /// Closes the profile's pages and stops its downloads, so nothing holds its store.
  func endProfile(_ profileID: UUID) async {
    for page in pages.values where page.profileID == profileID { close(page.tabID) }
    await downloads.endProfile(profileID)
  }

  func answerDialog(_ id: String, accepted: Bool, text: String?) -> Bool {
    guard let reply = dialogs.removeValue(forKey: id) else { return false }
    reply.send((accepted, text))
    return true
  }

  func answerPermission(_ id: String, allowed: Bool) -> Bool {
    guard let reply = permissions.removeValue(forKey: id) else { return false }
    reply.send(allowed)
    return true
  }

  func add(_ page: WebKitPage) {
    page.delegate = self
    pages[page.tabID] = page
  }

  /// WebKit requires an answer to every question, so a page that goes away gets a refusal.
  private func refuseRequests(from tabID: UUID) {
    for (id, _) in dialogs.filter({ $0.value.tabID == tabID }) {
      engine?.store?.dismissJavaScriptDialog(id)
      _ = answerDialog(id, accepted: false, text: nil)
    }
    for (id, _) in permissions.filter({ $0.value.tabID == tabID }) {
      engine?.store?.resolveWebsitePermission(id, accepted: false)
      _ = answerPermission(id, allowed: false)
    }
  }
}

extension WebKitTabs: WebKitPageDelegate {
  func pageChanged(_ page: WebKitPage) {
    engine?.webKitPageChanged(page)
  }

  func pageCommittedDocument(_ page: WebKitPage) {
    refuseRequests(from: page.tabID)
    engine?.webKitPageCommitted(page)
  }

  func page(_ page: WebKitPage, handsOver address: URL) -> Bool {
    engine?.takePlainLoad(of: address, from: page) ?? false
  }

  func page(_ page: WebKitPage, failed failure: WebKitPageFailure) {
    refuseRequests(from: page.tabID)
    playback.pageFailed(page.tabID)
    engine?.webKitPageChanged(page)
    engine?.store?.nativeRendererGone(
      page.tabID, profileID: page.profileID, status: failure.rawValue, exitCode: 0)
  }

  func page(
    _ page: WebKitPage, asks dialog: WebKitDialog,
    reply: @escaping (_ accepted: Bool, String?) -> Void
  ) {
    let id = UUID().uuidString
    let payload: [String: Any] = [
      "id": id, "profileID": page.profileID.uuidString, "tabID": page.tabID.uuidString,
      "pageURL": page.address.absoluteString, "origin": dialog.origin,
      "dialogType": dialog.kind.rawValue, "message": dialog.message,
      "defaultPrompt": dialog.defaultPrompt,
    ]
    dialogs[id] = PendingReply(tabID: page.tabID) { reply($0.accepted, $0.text) }
    guard let request = JavaScriptDialogRequest(payload: payload),
      engine?.store?.requestJavaScriptDialog(request) == true
    else {
      _ = answerDialog(id, accepted: false, text: nil)
      return
    }
  }

  func page(
    _ page: WebKitPage, requests kinds: [WebsitePermissionKind], for origin: String,
    reply: @escaping (_ allowed: Bool) -> Void
  ) {
    guard let engine else { return reply(false) }
    let id = UUID().uuidString
    permissions[id] = PendingReply(tabID: page.tabID, send: reply)
    engine.requestWebsitePermission([
      "schemaVersion": 1, "kind": "websiteMediaRequested", "id": id, "windowID": engine.windowID,
      "profileID": page.profileID.uuidString, "tabID": page.tabID.uuidString,
      "pageURL": page.address.absoluteString, "origin": origin,
      "permissions": kinds.map(\.rawValue),
    ])
  }

  /// The popup keeps WebKit and its opener's session, so the two pages stay connected. It starts
  /// empty, and the opener can write into it, so its address waits until its page arrives.
  func page(
    _ page: WebKitPage, opensPopup configuration: WKWebViewConfiguration
  ) -> WKWebView? {
    guard let address = URL(string: "about:blank"), let store = engine?.store else { return nil }
    let popup = WebKitPage(
      tabID: UUID(), profileID: page.profileID, address: address, configuration: configuration,
      openerID: page.tabID)
    add(popup)
    let opened = store.nativeTabOpened(
      BrowserTab(id: popup.tabID, url: address), profileID: page.profileID, openerID: page.tabID,
      foreground: true)
    guard opened else {
      close(popup.tabID)
      return nil
    }
    pageChanged(popup)
    return popup.view
  }

  func page(_ page: WebKitPage, started download: WKDownload) {
    downloads.start(download, profileID: page.profileID)
    // A tab that was opened only for the file has nothing to show.
    if page.openerID != nil, page.hasNoDocument { closeAndReturn(page) }
  }

  func page(_ page: WebKitPage, opensLink address: URL, inFront: Bool) {
    engine?.openLinkInNewTab(address, from: page, inFront: inFront)
  }

  func pageBlockedExternalLink(_ page: WebKitPage) {
    engine?.store?.showToast(PanelsL10n.string("This page cannot open links in other apps."))
  }

  func pageAskedToClose(_ page: WebKitPage) { closeAndReturn(page) }

  /// Closes a tab that ended by itself. If it was in front, the tab it came from is next.
  private func closeAndReturn(_ page: WebKitPage) {
    guard let store = engine?.store else { return }
    if let opener = page.openerID, store.session.selectedPage?.tab.id == page.tabID,
      store.session.page(forTabID: opener) != nil
    {
      store.selectPage(opener)
    }
    store.closeTab(page.tabID)
  }
}
