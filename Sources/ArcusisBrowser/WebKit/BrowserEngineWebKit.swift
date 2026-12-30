// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import WebKit

/// Sends the commands a WebKit page supports to it, and everything else to Chromium.
extension BrowserEngine {
  /// Pages this window can show, in any engine.
  var shownTabs: Set<UUID> { liveTabs.union(webKitTabs.ids).union(nativeFileTabs.ids) }

  /// Whether a tab of the window has a page, or gets a new one in a moment.
  var hasOpenPage: Bool {
    !shownTabs.isEmpty || tabEngines.values.contains { $0.isReopening }
      || tabsRestartingRenderer.contains { store?.session.page(forTabID: $0) != nil }
  }

  func engineView(of tabID: UUID) -> NSView? {
    webKitTabs.page(tabID)?.view ?? nativeFileTabs.page(tabID)?.view
      ?? runtime.view(forTabID: tabID.uuidString)
  }

  /// The page's view if the page belongs to this window.
  func pageView(for id: UUID) -> NSView? { ownsPage(id) ? engineView(of: id) : nil }

  /// Whether the selected page can run what only Chromium offers: extensions, printing and saving.
  var selectedPageIsChromium: Bool {
    guard let id = store?.session.selectedPage?.tab.id else { return false }
    return webKitTabs.page(id) == nil && nativeFileTabs.page(id) == nil
  }

  func ownsPage(_ tabID: UUID) -> Bool {
    webKitTabs.page(tabID) != nil || nativeFileTabs.page(tabID) != nil
      || runtime.windowID(forTabID: tabID.uuidString) == windowID
  }

  func focusInEngine(_ tabID: UUID) {
    guard let view = webKitTabs.page(tabID)?.view ?? nativeFileTabs.page(tabID)?.view else {
      runtime.focusTabID(tabID.uuidString)
      return
    }
    let focused = view.window?.firstResponder as? NSView
    if focused?.isDescendant(of: view) != true { view.window?.makeFirstResponder(view) }
  }

  func stopPage(_ tabID: UUID, profileID: UUID) -> Bool {
    if nativeFileTabs.page(tabID) != nil { return true }
    guard let page = webKitTabs.page(tabID) else {
      return runtime.stopTabID(tabID.uuidString, profileID: profileID.uuidString)
    }
    page.stop()
    return true
  }

  func goBack(_ tabID: UUID) {
    if nativeFileTabs.page(tabID) != nil {
      if tabEngines[tabID]?.earlier != nil { returnToEarlierPage(tabID) }
      return
    }
    let page = webKitTabs.page(tabID)
    let pageCanGoBack = page?.canGoBack ?? (tabEngines[tabID]?.pageCanGoBack == true)
    if !pageCanGoBack, tabEngines[tabID]?.earlier != nil { return returnToEarlierPage(tabID) }
    guard let page else { return runtime.goBack(inTabID: tabID.uuidString) }
    page.goBack()
  }

  func goForward(_ tabID: UUID) {
    if nativeFileTabs.page(tabID) != nil { return }
    guard let page = webKitTabs.page(tabID) else {
      runtime.goForward(inTabID: tabID.uuidString)
      return
    }
    page.goForward()
  }

  func find(_ request: PageFindState, forward: Bool) -> Bool {
    if let nativePage = nativeFileTabs.page(request.tabID) {
      nativePage.handleFindShortcut()
      return false
    }
    guard let page = webKitTabs.page(request.tabID) else {
      return runtime.find(
        inTabID: request.tabID.uuidString, profileID: request.profileID.uuidString,
        requestID: request.requestID.uuidString, text: request.query, forward: forward)
    }
    page.find(request.query, forward: forward) { [weak store] found, activeMatchRect in
      store?.receiveFindMatch(
        tabID: request.tabID, requestID: request.requestID, found: found,
        activeMatchRect: activeMatchRect)
    }
    return true
  }

  func stopFinding(_ tabID: UUID) {
    if nativeFileTabs.page(tabID) != nil { return }
    guard let page = webKitTabs.page(tabID) else {
      runtime.stopFinding(inTabID: tabID.uuidString)
      return
    }
    page.stopFinding()
  }

  func connectWebKitTabs() {
    webKitTabs.engine = self
    webKitTabs.downloads.directory = { [weak self] profileID in
      self?.store?.preferences.downloadDirectory(for: profileID)
        ?? self?.runtime.downloadsDirectory(forProfileID: profileID.uuidString)
    }
    webKitTabs.downloads.changed = { [weak downloads] record, profileID in
      downloads?.changed(record, profileID: profileID)
    }
    webKitTabs.downloads.removed = { [weak downloads] id, profileID in
      downloads?.removed(id, profileID: profileID)
    }
  }

  func performWebKitDownload(
    _ action: DownloadAction, id: String, completion: @escaping @MainActor (String?) -> Void
  ) {
    Task { [downloads = webKitTabs.downloads] in
      let done = await downloads.perform(action, id: id)
      completion(DownloadsModel.commandFailure(for: done ? nil : CocoaError(.featureUnsupported)))
    }
  }

  func webKitPageChanged(_ page: WebKitPage) {
    let id = page.tabID
    let loading = page.isLoading
    if loading, pages[id]?.loading != true, store?.pageFind?.tabID == id {
      store?.dismissPageFind()
    }
    setPage(
      PageState(
        loading: loading, canGoBack: canGoBack(id, inPage: page.canGoBack),
        canGoForward: page.canGoForward,
        documentID: pages[id]?.documentID),
      for: id)
    setMediaAccess(
      MediaAccessState(
        camera: page.view.cameraCaptureState == .active,
        microphone: page.view.microphoneCaptureState == .active, screen: false),
      for: id)
    store?.nativePageLoading(id, loading: loading)
    store?.nativeTabChanged(id, url: page.address, title: page.title)
    // WebKit gives apps no site icon. The tab keeps an icon that Chromium loaded for this site.
    noteDocumentFavicon(nil, for: id, host: page.address.host(), loading: loading)
    noteVisit(of: page)
    webKitTabs.playback.pageChanged(id)
  }

  private func noteVisit(of page: WebKitPage) {
    page.visits.titleChanged(page.title)
    guard page.isSettled, let time = page.visits.settled(at: page.address) else { return }
    Task { [weak self, weak page] in
      try? await Task.sleep(for: .seconds(1))
      guard let self, let page else { return }
      addToHistory(page.visits.takeWaiting(from: time), of: page)
    }
  }

  /// Once Shaar quits, the engine takes no more visits, and the pages close only after that.
  func saveWaitingVisits() {
    for page in webKitTabs.openPages { addToHistory(page.visits.takeWaiting(), of: page) }
  }

  /// A visit from before the history was cleared must not come back into it.
  func forgetWaitingVisits(of profileID: UUID) {
    for page in webKitTabs.openPages where page.profileID == profileID {
      _ = page.visits.takeWaiting()
    }
  }

  /// Chromium keeps the history of both engines. Its import takes a visit with the time it had,
  /// and then Library and the address suggestions read the history again. The import needs one of
  /// its known sources, and the source does not show anywhere.
  private func addToHistory(_ visit: WebKitVisit?, of page: WebKitPage) {
    guard let visit else { return }
    runtime.importHistoryRows(
      [visit.historyRow], source: BrowserImportSource.safari.rawValue,
      profileID: page.profileID.uuidString
    ) { _ in }
  }

  func webKitPageCommitted(_ page: WebKitPage) {
    addToHistory(page.visits.arrived(at: page.address), of: page)
    webKitTabs.playback.documentChanged(page.tabID)
    dismissSafariOffer(for: page.tabID)
    guard var state = pages[page.tabID] else { return }
    state.documentID = UUID()
    setPage(state, for: page.tabID)
    store?.nativeDocumentCommitted(page.tabID, profileID: page.profileID)
  }

  func webKitPageClosed(_ page: WebKitPage) {
    let id = page.tabID
    addToHistory(page.visits.takeWaiting(), of: page)
    webKitTabs.playback.forget(id)
    dismissEngineNotice(for: id)
    setPage(nil, for: id)
    setMediaAccess(nil, for: id)
    // A tab that moves to Chromium has its page there before this runs.
    Task { [weak self] in
      guard let self, !isClosed else { return }
      events.onTabClosed?(id.uuidString, windowID)
    }
  }
}
