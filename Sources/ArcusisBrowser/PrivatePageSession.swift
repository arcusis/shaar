// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Observation
import SwiftUI

struct PrivateBrowserTab: Identifiable, Equatable {
  let id: String
  var url: String
  var title: String
  var loading: Bool
  var canGoBack: Bool
  var canGoForward: Bool
}

/// Connects the normal browser model to Chromium's off-the-record tab API.
@MainActor @Observable
final class PrivatePageSession: PageKeyboard, PagesOfAWindow {
  let runtime: ARCChromiumRuntime
  let contextID: String
  let windowID: String
  private(set) var pages: [UUID: PageState] = [:]
  var inspectors: [UUID: InspectorModel] = [:]
  private(set) var isClosed = false
  private(set) var failure: String?
  private(set) var pendingHTTP: URL?
  @ObservationIgnored private var pendingHTTPTabID: UUID?
  @ObservationIgnored private var approvedHTTP: Set<UUID> = []
  /// Tabs being redirected to `about:blank` after Chromium navigated them to its internal New Tab
  /// page (for example, "Back to safety" on an interstitial with no earlier history entry).
  @ObservationIgnored private var tabsReplacingChromiumNewTab: Set<UUID> = []
  @ObservationIgnored private(set) weak var store: BrowserStore?
  private(set) var liveTabs: Set<UUID>
  /// Tabs a page opened. Their blank document belongs to that page, so no start page covers it.
  private(set) var pageOpenedTabs: Set<UUID> = []
  @ObservationIgnored let sleepingTabs = SleepingTabScheduler()
  @ObservationIgnored var mediaAccess: [UUID: MediaAccessState] = [:]
  @ObservationIgnored var privateDeveloperTools: Set<UUID> = []
  @ObservationIgnored var suspensionTask: Task<Void, Never>?
  @ObservationIgnored var memoryPressureSource: DispatchSourceMemoryPressure?
  @ObservationIgnored private var reconciling = false
  @ObservationIgnored var windowClose = WindowClose()
  @ObservationIgnored var windowClosePatience: Duration = .seconds(3)
  /// The profile is being deleted, so its pages end without a question.
  @ObservationIgnored private var leavesWithoutAsking = false
  @ObservationIgnored private var receivingOpenedTab = false
  @ObservationIgnored private var receivingNativeSelection = false
  @ObservationIgnored private var selectedTabID: UUID?
  @ObservationIgnored var onEmpty: (() -> Void)?
  /// The user closes the last page. The engine ends the session with it, so the window can ask
  /// first. The page closes when the closure runs, and else stays.
  @ObservationIgnored var onLastPageCloses: ((_ close: @escaping () -> Void) -> Void)?
  @ObservationIgnored var isDownloading = false

  isolated deinit {
    suspensionTask?.cancel()
    memoryPressureSource?.cancel()
  }

  init(
    runtime: ARCChromiumRuntime, contextID: String, windowID: String,
    firstTabID: UUID, store: BrowserStore
  ) {
    self.runtime = runtime
    self.contextID = contextID
    self.windowID = windowID
    self.store = store
    liveTabs = [firstTabID]
    selectedTabID = firstTabID
    store.privatePage = self
    store.onSessionChanged = { [weak self] in self?.reconcile() }
    store.onCloseTab = { [weak self] id in self?.userCloses(id) }
    store.onReloadPage = { [weak self] id, _, mode in self?.reload(id, mode: mode) ?? false }
    store.onStopPage = { [weak self] id, _ in self?.stop(id) ?? false }
    store.onNavigatePage = { [weak self] id, _, url in self?.navigate(id, to: url) ?? false }
    store.onFindRequest = { [weak self] request, forward in
      guard let self else { return false }
      return self.runtime.find(
        inPrivateTabID: request.tabID.uuidString, windowID: self.windowID,
        contextID: self.contextID, requestID: request.requestID.uuidString,
        text: request.query, forward: forward)
    }
    store.onStopFinding = { [weak self] tabID in
      guard let self else { return }
      self.runtime.stopFinding(
        inPrivateTabID: tabID.uuidString, windowID: self.windowID, contextID: self.contextID)
    }
    store.onPrintDecision = { [weak runtime] id, accepted in
      runtime?.resolvePrintRequestID(id, accepted: accepted)
    }
    store.onJavaScriptDialogDecision = { [weak runtime] id, accepted, input in
      runtime?.resolveJavaScriptDialogRequestID(id, accepted: accepted, input: input)
    }
    store.onPageStays = { [weak self] id in self?.pageStays(id) }
    store.mayShowLeaveQuestion = { [weak self] id in self?.mayShowLeaveQuestion(id) ?? true }
    startSleepingTabWatch()
  }

  func receivePrintRequest(_ payload: [String: Any], tabID: String) {
    guard let store, let id = payload["id"] as? String,
      let request = PrintRequest(payload: payload), request.tabID.uuidString == tabID,
      liveTabs.contains(request.tabID)
    else {
      if let id = payload["id"] as? String {
        runtime.resolvePrintRequestID(id, accepted: false)
      }
      return
    }
    store.rememberPermissionFrame(
      request.tabID, frameID: request.frameID, origin: request.requestingOrigin)
    guard store.requestPrint(request) else {
      store.forgetPermissionFrame(request.tabID, matching: request.frameID)
      runtime.resolvePrintRequestID(id, accepted: false)
      return
    }
  }

  func leaveWithoutAsking() {
    leavesWithoutAsking = true
    guard let store else { return }
    store.leavePages(ofProfile: store.session.selectedSpace.profileID)
  }

  enum LeaveQuestion { case isShown, stays, leaves }

  /// Shows the question of a page whether to leave it. A page that nobody can see leaves, as in an
  /// ordinary window: if it stayed, it could not be closed, and Shaar not quit.
  func receiveLeaveQuestion(
    _ payload: [String: Any], tabID: String, isUpdateRelaunch: Bool
  ) -> LeaveQuestion {
    guard let store, var request = JavaScriptDialogRequest(payload: payload),
      request.tabID.uuidString == tabID, liveTabs.contains(request.tabID), !leavesWithoutAsking
    else { return .leaves }
    request.isUpdateRelaunch = isUpdateRelaunch
    // After one Stay the other pages of a closing window stay too.
    guard mayAsk(request) else { return .stays }
    return store.requestJavaScriptDialog(request) ? .isShown : .leaves
  }

  var selectedState: PageState? {
    store?.session.selectedPage.flatMap { pages[$0.tab.id] }
  }

  func reconcile() {
    guard !isClosed, !reconciling, !receivingNativeSelection, !receivingOpenedTab, let store
    else { return }
    reconciling = true
    defer { reconciling = false }
    let tabs = store.session.spaces.flatMap(\.tabs)
    let expected = Set(tabs.map(\.id))
    for tab in tabs where !liveTabs.contains(tab.id) && !windowClose.ended.contains(tab.id) {
      guard allow(tab.url, for: tab.id) else { continue }
      do {
        try runtime.openPrivateTabID(
          tab.id.uuidString, windowID: windowID,
          contextID: contextID, url: tab.url.absoluteString)
        liveTabs.insert(tab.id)
      } catch {
        failure = ShellL10n.string("Could not open the private tab. Try again.")
      }
    }
    for id in liveTabs.subtracting(expected) { close(id) }
    store.syncHTMLFullscreen()
    if let selected = store.session.selectedPage?.tab.id {
      wakeIfSleeping(selected)
      if selected != selectedTabID, liveTabs.contains(selected),
        runtime.selectPrivateTabID(selected.uuidString, windowID: windowID, contextID: contextID)
      {
        selectedTabID = selected
      }
    }
    for id in store.selectedSplit?.tabIDs ?? [] {
      runtime.view(
        forPrivateTabID: id.uuidString, windowID: windowID,
        contextID: contextID)?.isHidden = false
    }
  }

  func navigateCurrentPage(to url: URL) -> Bool {
    guard let id = store?.session.selectedPage?.tab.id else { return false }
    return navigate(id, to: url)
  }

  func pageView(for id: UUID) -> NSView? {
    runtime.view(forPrivateTabID: id.uuidString, windowID: windowID, contextID: contextID)
  }

  func focusInEngine(_ id: UUID) {
    _ = runtime.focusPrivateTabID(id.uuidString, windowID: windowID, contextID: contextID)
  }

  /// Print and Save Page need the full engine. Lighter runtimes do not offer them.
  var pageOutputRuntime: ARCShaarRuntime? { runtime as? ARCShaarRuntime }

  func canPrint(_ id: UUID) -> Bool {
    !isClosed && liveTabs.contains(id) && store?.session.selectedPage?.tab.id == id
      && pageOutputRuntime?.supportsNativePrint() == true
  }

  func printPage(_ id: UUID) -> Bool {
    pageOutputRuntime?.printPrivateTabID(
      id.uuidString, windowID: windowID, contextID: contextID) == true
  }

  func savePage(_ id: UUID, to file: URL, format: SavePageFormat) -> Bool {
    pageOutputRuntime?.savePage(
      privateTabID: id.uuidString, windowID: windowID, contextID: contextID, to: file,
      format: format.engineFormat) == true
  }

  func navigate(_ id: UUID, to url: URL) -> Bool {
    guard liveTabs.contains(id), allow(url, for: id) else { return false }
    failure = nil
    let navigated = runtime.navigatePrivateTabID(
      id.uuidString, windowID: windowID,
      contextID: contextID, url: url.absoluteString)
    if navigated, url.absoluteString != "about:blank" {
      tabsReplacingChromiumNewTab.remove(id)
    }
    return navigated
  }

  func canReloadTab(_ id: UUID) -> Bool {
    !isClosed && !runtime.isQuitting && liveTabs.contains(id)
  }

  func reload(_ id: UUID, mode: PageReloadMode = .normal) -> Bool {
    guard canReloadTab(id) else { return false }
    return runtime.reloadPrivateTabID(
      id.uuidString, windowID: windowID, contextID: contextID, mode: mode.engineMode)
  }

  func stop(_ id: UUID) -> Bool {
    guard liveTabs.contains(id) else { return false }
    return runtime.stopPrivateTabID(id.uuidString, windowID: windowID, contextID: contextID)
  }

  func goBack(_ id: UUID) {
    guard liveTabs.contains(id) else { return }
    _ = runtime.goBackPrivateTabID(id.uuidString, windowID: windowID, contextID: contextID)
  }

  func goForward(_ id: UUID) {
    guard liveTabs.contains(id) else { return }
    _ = runtime.goForwardPrivateTabID(id.uuidString, windowID: windowID, contextID: contextID)
  }

  /// The user closes the window or all its pages. One of them may still ask to stay.
  var isEnding: Bool {
    windowClose.close != nil || liveTabs.isSubset(of: store?.requestedTabCloses ?? [])
  }

  private func userCloses(_ id: UUID) {
    guard let store, liveTabs.contains(id), liveTabs.isSubset(of: store.requestedTabCloses),
      let onLastPageCloses
    else { return close(id) }
    store.requestedTabCloses.remove(id)
    onLastPageCloses { [weak self] in
      guard let self, self.liveTabs.contains(id) else { return }
      self.store?.requestedTabCloses.insert(id)
      self.close(id)
    }
  }

  func close(_ id: UUID) {
    guard liveTabs.contains(id) else { return }
    windowClose.leaving.remove(id)
    endPage(id)
  }

  var hostWindow: NSWindow? {
    runtime.window(forPrivateWindowID: windowID, contextID: contextID)
  }

  func endPage(_ id: UUID) {
    privateDeveloperTools.remove(id)
    runtime.closePrivateTabID(id.uuidString, windowID: windowID, contextID: contextID) { _ in }
  }

  /// `reconcile` goes on during a quit, and has selected the page already.
  func showPageDuringQuit(_ id: UUID) {}

  func forgetPage(_ id: UUID) { pages[id] = nil }

  // A private window stays on the screen until its last page has ended.
  var hasLeftScreen: Bool { false }
  func leaveScreen() -> Bool { false }
  func returnToScreen() {}
  func returnToAsk(_ id: UUID) -> Bool { true }
  func showWaitingQuestion() {}

  func scheduleReconcileAfterEngineCallback() {
    DispatchQueue.main.async { [weak self] in self?.reconcile() }
  }

  /// Shows a tab that a page opened in this window. False when it cannot be shown.
  func tabOpened(_ id: UUID, url address: String, openerID: UUID?, foreground: Bool) -> Bool {
    guard !isClosed, !runtime.isQuitting, !liveTabs.contains(id), let store,
      let opened = URL(string: address), let blank = URL(string: "about:blank")
    else { return false }
    // The model keeps web addresses only; a document at `blob:` has none to show.
    let url = opened.scheme == "blob" ? blank : opened
    // Saving reconciles, but Chromium may still be inserting the tab.
    receivingOpenedTab = true
    defer { receivingOpenedTab = false }
    guard
      store.nativeTabOpened(
        BrowserTab(id: id, url: url), profileID: store.session.selectedSpace.profileID,
        openerID: openerID, foreground: foreground)
    else { return false }
    liveTabs.insert(id)
    pageOpenedTabs.insert(id)
    // Chromium already activated it, so whichever tab is selected next has to be attached.
    if foreground { selectedTabID = nil }
    scheduleReconcileAfterEngineCallback()
    return true
  }

  /// Back to Tab in a floating window, or a page that focuses itself.
  func showRequestedTab(_ id: UUID) -> Bool {
    guard !isClosed, liveTabs.contains(id), let store else { return false }
    store.selectPage(id)
    return true
  }

  func tabChanged(
    _ id: UUID, url: String, title: String, loading: Bool,
    back: Bool, forward: Bool
  ) {
    guard liveTabs.contains(id) || store?.session.page(forTabID: id) != nil else { return }
    if let parsed = URL(string: url), NavigationInput.isChromiumNewTabURL(parsed) {
      replaceChromiumNewTabAfterEngineCallback(id)
      return
    }
    tabsReplacingChromiumNewTab.remove(id)
    if let parsed = URL(string: url) {
      inspectors[id]?.documentChanged(
        url: parsed, committed: loading && pages[id]?.loading == false)
    }
    if loading, store?.pageFind?.tabID == id { store?.dismissPageFind() }
    pages[id] = PageState(
      loading: loading, canGoBack: back, canGoForward: forward, documentID: pages[id]?.documentID)
    if let parsed = URL(string: url) {
      if parsed.absoluteString != "about:blank" { failure = nil }
      let isNew = title.isEmpty && store?.isStartPage(id, url: parsed) == true
      store?.nativeTabChanged(id, url: parsed, title: isNew ? ShellL10n.string("New tab") : title)
    }
  }

  func documentCommitted(_ id: UUID, sameDocument: Bool) {
    guard !isClosed, !sameDocument, liveTabs.contains(id) else { return }
    pages[id]?.documentID = UUID()
    documentTookOverPage(id)
  }

  func tabSelected(_ id: UUID) {
    guard !isClosed, !receivingNativeSelection, let store,
      store.session.page(forTabID: id) != nil
    else { return }
    if pendingHTTPTabID != id { cancelHTTP() }
    selectedTabID = id
    wakeIfSleeping(id)
    // While a window ends its pages, Chromium makes the next one active each time.
    guard windowClose.close == nil else {
      // Selecting the page that asks took it out of its place in the window.
      if store.session.selectedPage?.tab.id == id { restoreSelectedPageAfterActivation(id) }
      return
    }
    receivingNativeSelection = true
    _ = store.nativeTabActivated(id, profileID: store.session.selectedSpace.profileID)
    receivingNativeSelection = false
    store.syncHTMLFullscreen()
    restoreSelectedPageAfterActivation(id)
  }

  private func replaceChromiumNewTabAfterEngineCallback(_ id: UUID) {
    guard tabsReplacingChromiumNewTab.insert(id).inserted else { return }
    pageOpenedTabs.remove(id)
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.isClosed, self.tabsReplacingChromiumNewTab.contains(id) else { return }
      guard self.liveTabs.contains(id), let blank = URL(string: "about:blank") else {
        self.tabsReplacingChromiumNewTab.remove(id)
        return
      }
      if !self.navigate(id, to: blank) {
        self.tabsReplacingChromiumNewTab.remove(id)
      }
    }
  }

  private func restoreSelectedPageAfterActivation(_ selected: UUID) {
    #if !SHAAR_APPSTORE
      ZermLinkControl.shared.ducker?.noteTabOwnerAvailable(selected)
    #endif
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.isClosed,
        self.selectedTabID == selected,
        self.store?.session.selectedPage?.tab.id == selected,
        let view = self.runtime.view(
          forPrivateTabID: selected.uuidString,
          windowID: self.windowID,
          contextID: self.contextID),
        let window = self.runtime.window(
          forPrivateWindowID: self.windowID, contextID: self.contextID)
      else { return }
      _ = ChromiumPageContainerView.restoreSelectedPage(view, tabID: selected, in: window)
      self.takeFreeKeyboard(for: selected)
    }
  }

  func noteMediaAccess(_ id: UUID, camera: Bool, microphone: Bool, screen: Bool) {
    mediaAccess[id] = MediaAccessState(camera: camera, microphone: microphone, screen: screen)
  }

  func tabClosed(_ id: UUID) {
    sleepingTabs.forget(id)
    tabsReplacingChromiumNewTab.remove(id)
    pageOpenedTabs.remove(id)
    store?.noteTabAwake(id)
    mediaAccess[id] = nil
    privateDeveloperTools.remove(id)
    guard liveTabs.remove(id) != nil else { return }
    #if !SHAAR_APPSTORE
      ZermLinkControl.shared.ducker?.noteTabClosed(id)
    #endif
    store?.receiveHTMLFullscreen(id, active: false)
    if selectedTabID == id { selectedTabID = nil }
    if let inspector = inspectors.removeValue(forKey: id), inspector.isOpen { inspector.close() }
    pages[id] = nil
    if store?.pageFind?.tabID == id { store?.dismissPageFind() }
    if endedWithWindow(id) {
      approveReopening(id)
      return
    }
    store?.nativeTabClosed(id)
    if liveTabs.isEmpty, windowClose.close == nil { onEmpty?() }
  }

  /// The user approved this address before, so the page opens again without another question.
  private func approveReopening(_ id: UUID) {
    guard store?.session.page(forTabID: id)?.tab.url.scheme?.lowercased() == "http" else { return }
    approvedHTTP.insert(id)
  }

  func navigationFailed(_ message: String) { failure = message }

  func retireInspectors() {
    isClosed = true
    #if !SHAAR_APPSTORE
      for id in liveTabs { ZermLinkControl.shared.ducker?.noteTabClosed(id) }
    #endif
    stopSleepingTabWatch()
    for model in inspectors.values where model.isOpen { model.close() }
    inspectors.removeAll()
  }

  func ownsLiveTab(_ id: UUID, profileID: UUID) -> Bool {
    !isClosed && liveTabs.contains(id) && store?.session.profileID(forTabID: id) == profileID
  }

  var inspectorTarget: SiteControlTarget? {
    guard let store, let tab = store.session.selectedPage?.tab else { return nil }
    let target = SiteControlTarget(
      tabID: tab.id, profileID: store.session.selectedSpace.profileID, url: tab.url)
    return ownsInspectorTarget(target) ? target : nil
  }

  func ownsInspectorTarget(_ target: SiteControlTarget) -> Bool {
    !isClosed && liveTabs.contains(target.tabID)
      && store?.session.profileID(forTabID: target.tabID) == target.profileID
      && runtime.view(
        forPrivateTabID: target.tabID.uuidString,
        windowID: windowID, contextID: contextID) != nil
  }

  func toggleInspector() {
    guard let target = inspectorTarget else { return }
    let model = inspectors[target.tabID] ?? InspectorModel(target: target, privateSession: self)
    inspectors[target.tabID] = model
    if model.isOpen { model.close() } else { model.open() }
  }

  @discardableResult
  func openChromiumDeveloperTools(for tabID: UUID) -> Bool {
    guard !isClosed, liveTabs.contains(tabID) else { return false }
    guard !privateDeveloperTools.contains(tabID) else { return true }
    runtime.toggleDevTools(
      forPrivateTabID: tabID.uuidString,
      windowID: windowID, contextID: contextID
    ) { [weak self] error in
      guard let self else { return }
      if error != nil {
        self.failure = ShellL10n.string(
          "Could not open developer tools in this private window. Try again.")
      } else {
        self.privateDeveloperTools.insert(tabID)
      }
    }
    return true
  }

  func toggleChromiumDeveloperTools() {
    guard let target = inspectorTarget else { return }
    runtime.toggleDevTools(
      forPrivateTabID: target.tabID.uuidString,
      windowID: windowID, contextID: contextID
    ) { [weak self] error in
      guard let self else { return }
      if error != nil {
        self.failure = ShellL10n.string(
          "Could not open developer tools in this private window. Try again.")
      } else if self.privateDeveloperTools.contains(target.tabID) {
        self.privateDeveloperTools.remove(target.tabID)
      } else {
        self.privateDeveloperTools.insert(target.tabID)
      }
    }
  }

  private func allow(_ url: URL, for id: UUID) -> Bool {
    guard url.scheme?.lowercased() != "http" || approvedHTTP.remove(id) != nil else {
      pendingHTTP = url
      pendingHTTPTabID = id
      return false
    }
    return true
  }

  func confirmHTTP(useHTTPS: Bool) {
    guard let pendingHTTP, let id = pendingHTTPTabID,
      store?.session.selectedPage?.tab.id == id
    else {
      cancelHTTP()
      return
    }
    self.pendingHTTP = nil
    pendingHTTPTabID = nil
    var parts = URLComponents(url: pendingHTTP, resolvingAgainstBaseURL: false)
    if useHTTPS { parts?.scheme = "https" }
    guard let destination = parts?.url else { return }
    if liveTabs.contains(id) {
      if !useHTTPS { approvedHTTP.insert(id) }
      _ = navigate(id, to: destination)
    } else {
      do {
        try runtime.openPrivateTabID(
          id.uuidString, windowID: windowID,
          contextID: contextID, url: destination.absoluteString)
        liveTabs.insert(id)
        if runtime.selectPrivateTabID(
          id.uuidString, windowID: windowID,
          contextID: contextID)
        {
          selectedTabID = id
          restoreSelectedPageAfterActivation(id)
        }
      } catch { failure = ShellL10n.string("Could not open the private tab. Try again.") }
    }
  }

  func cancelHTTP() {
    let pendingTabID = pendingHTTPTabID
    pendingHTTP = nil
    pendingHTTPTabID = nil
    guard let pendingTabID, !liveTabs.contains(pendingTabID),
      let blank = URL(string: "about:blank")
    else { return }
    store?.nativeTabChanged(pendingTabID, url: blank, title: ShellL10n.string("New tab"))
  }
}

struct PrivateBrowserPage: NSViewRepresentable {
  let session: PrivatePageSession
  let tabID: UUID
  let isLive: Bool
  var inSplit = false

  func makeNSView(context: Context) -> ChromiumPageContainerView {
    let view = ChromiumPageContainerView()
    view.wantsLayer = true
    view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    return view
  }

  func updateNSView(_ view: ChromiumPageContainerView, context: Context) {
    view.contextMenuActions = ChromiumPageContextMenuActions(
      canGoBack: { [weak session] in session?.pages[tabID]?.canGoBack == true },
      goBack: { [weak session] in session?.goBack(tabID) },
      canGoForward: { [weak session] in session?.pages[tabID]?.canGoForward == true },
      goForward: { [weak session] in session?.goForward(tabID) },
      canReload: { [weak session] in session?.canReloadTab(tabID) == true },
      reload: { [weak session] in _ = session?.reload(tabID) },
      currentURL: { [weak session] in session?.store?.session.page(forTabID: tabID)?.tab.url },
      copyURL: { [weak session] url in _ = session?.store?.copyURL(url) },
      canInspect: { [weak session] in
        guard let session else { return false }
        return !session.isClosed && session.liveTabs.contains(tabID)
      },
      inspect: { [weak session] in _ = session?.openChromiumDeveloperTools(for: tabID) },
      canPrint: { [weak session] in session?.canPrint(tabID) == true },
      printPage: { [weak session] in _ = session?.printPage(tabID) },
      focusPage: { [weak session] in session?.focusPage(tabID) },
      pageContext: { [weak session] source in
        guard let session else { return nil }
        return PageContextActions(session: session, tabID: tabID, source: source)
      }
    )
    view.offerKeyboard = { [weak session] in session?.takeFreeKeyboard(for: tabID) }
    let native =
      isLive
      ? session.runtime.view(
        forPrivateTabID: tabID.uuidString, windowID: session.windowID,
        contextID: session.contextID) : nil
    if Self.selectPage(
      native, tabID: tabID, liveTabs: session.liveTabs, in: view, inSplit: inSplit)
    {
      session.focusPage(tabID)
    }
  }

  @discardableResult
  static func selectPage(
    _ page: NSView?, tabID: UUID, liveTabs: Set<UUID>, in container: ChromiumPageContainerView,
    inSplit: Bool = false
  ) -> Bool {
    let selected = container.select(page, tabID: tabID, liveTabs: liveTabs)
    if inSplit { page?.isHidden = false }
    return selected
  }

  static func dismantleNSView(_ view: ChromiumPageContainerView, coordinator: ()) {
    ChromiumPageContainerView.dismantlePrivatePage(view)
  }
}

// Verification fixtures exercise the same browser model used by the product window.
extension BrowserStore {
  var tabs: [PrivateBrowserTab] {
    session.selectedSpace.tabs.map(privateTab)
  }
  var selectedTabID: String { session.selectedPage?.tab.id.uuidString ?? "" }
  var selectedTab: PrivateBrowserTab? { session.selectedPage.map { privateTab($0.tab) } }
  private func privateTab(_ tab: BrowserTab) -> PrivateBrowserTab {
    let state = privatePage?.pages[tab.id]
    return PrivateBrowserTab(
      id: tab.id.uuidString, url: tab.url.absoluteString, title: tab.title,
      loading: state?.loading ?? false, canGoBack: state?.canGoBack ?? false,
      canGoForward: state?.canGoForward ?? false)
  }
  var windowID: String { privatePage?.windowID ?? "" }
  var contextID: String { privatePage?.contextID ?? "" }
  var showsStartPage: Bool {
    guard let tab = session.selectedPage?.tab else { return false }
    return isStartPage(tab.id, url: tab.url)
  }
  /// A new tab of a private window. A blank page that a website opened is not one.
  func isStartPage(_ id: UUID, url: URL) -> Bool {
    isPrivate && url.absoluteString == "about:blank"
      && privatePage?.pageOpenedTabs.contains(id) != true
  }
  var searchEngine: BrowserSearchEngine {
    preferences.searchEngine(for: session.selectedSpace.profileID)
  }

  func openTab() {
    let tab = BrowserTab(url: URL(string: "about:blank")!, title: ShellL10n.string("New tab"))
    _ = nativeTabOpened(
      tab, profileID: session.selectedSpace.profileID,
      openerID: nil, foreground: true)
  }
  func selectTab(_ id: String) {
    guard let id = UUID(uuidString: id) else { return }
    session.selectTab(id, in: session.selectedSpaceID)
    save()
  }
  func navigate(_ value: String) {
    guard let url = NavigationInput.destination(for: value, searchEngine: searchEngine) else {
      return
    }
    _ = privatePage?.navigateCurrentPage(to: url)
  }
  func confirmHTTP(useHTTPS: Bool) { privatePage?.confirmHTTP(useHTTPS: useHTTPS) }
  func submitCommand() {
    guard !commandQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    navigate(commandQuery)
    dismissCommand()
  }
  func goBack() {
    guard let id = session.selectedPage?.tab.id else { return }
    privatePage?.goBack(id)
  }
  func goForward() {
    guard let id = session.selectedPage?.tab.id else { return }
    privatePage?.goForward(id)
  }
  func reload() { _ = reloadCurrentPage() }
}

/// No AI agent works in a private window, so none is asked there.
extension PrivatePageSession {
  var agentIsAskedToLeave: Bool { false }
  func showHiddenQuestion(in tab: UUID) {}
}

/// A private tab never moves to another window or profile, so no page leaves for that.
extension PrivatePageSession {
  func isLeaving(_ id: UUID) -> Bool { false }
  func showLeavingPage(_ id: UUID) {}
  func finishLeave(_ id: UUID, _ result: PageLeaveResult) {}
  func giveUpLeaves() {}
}
