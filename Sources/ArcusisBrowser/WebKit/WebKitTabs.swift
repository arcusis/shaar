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
  let data: WebKitProfileData
  let stores: WebKitStores
  let downloads: WebKitDownloads
  let playback: WebKitBackgroundPlayback
  @ObservationIgnored weak var engine: BrowserEngine?
  private var pages: [UUID: WebKitPage] = [:]
  @ObservationIgnored private var dialogs: [String: PendingReply<(accepted: Bool, text: String?)>] =
    [:]
  @ObservationIgnored private var permissions: [String: PendingReply<Bool>] = [:]

  init(
    isEnabled: Bool = false, stores: WebKitStores = WebKitStores(),
    data: WebKitProfileData = WebKitProfileData(),
    playback: WebKitBackgroundPlayback = WebKitBackgroundPlayback()
  ) {
    self.isEnabled = isEnabled
    self.stores = stores
    self.data = data
    self.playback = playback
    downloads = WebKitDownloads(stores: stores)
    playback.tabs = self
  }

  var ids: Set<UUID> { Set(pages.keys) }
  var openPages: [WebKitPage] { Array(pages.values) }

  func page(_ id: UUID?) -> WebKitPage? { id.flatMap { pages[$0] } }

  /// Shows a tab in WebKit. Refuses while the switch is off, while Chromium has the tab open, and
  /// in a private window, whose pages may not use the profile's store.
  @discardableResult
  func open(_ id: UUID, profileID: UUID, address: URL) -> Bool {
    guard isEnabled, let engine, !engine.isClosed, engine.store?.isPrivate == false,
      pages[id] == nil,
      !engine.liveTabs.contains(id), NavigationInput.isWebURL(address)
    else { return false }
    let secureOnly = engine.store?.preferences.httpsOnlyModeEnabled(for: profileID) ?? true
    let configuration = WebKitPageSetup.configuration(
      store: stores.store(forProfile: profileID), secureConnectionsOnly: secureOnly)
    let page = WebKitPage(
      tabID: id, profileID: profileID, address: address, configuration: configuration)
    add(page)
    page.load(address)
    return true
  }

  /// Returns whether the tab had a WebKit page.
  @discardableResult
  func close(_ id: UUID) -> Bool {
    guard let page = pages.removeValue(forKey: id) else { return false }
    refuseRequests(from: id)
    page.close()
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

  private func add(_ page: WebKitPage) {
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
    playback.documentChanged(page.tabID)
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
      tabID: UUID(), profileID: page.profileID, address: address, configuration: configuration)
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
  }

  func pageBlockedExternalLink(_ page: WebKitPage) {
    engine?.store?.showToast(PanelsL10n.string("This page cannot open links in other apps."))
  }

  func pageAskedToClose(_ page: WebKitPage) {
    engine?.store?.closeTab(page.tabID)
  }
}
