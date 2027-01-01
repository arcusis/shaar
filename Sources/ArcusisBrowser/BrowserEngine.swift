// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Observation
import SwiftUI

struct PageState: Equatable {
  var loading: Bool
  var canGoBack: Bool
  var canGoForward: Bool
  /// Changes only on a committed document replacement, including same-URL reloads.
  var documentID: UUID?
}

struct MediaAccessState: Equatable {
  let camera: Bool
  let microphone: Bool
  let screen: Bool
  var isCapturing: Bool { camera || microphone || screen }
}

private struct NativeTabPlacement: Equatable {
  let id: UUID
  let pinned: Bool
}

/// Answers which save offers a window shows at the moment an offer arrives.
typealias SavePromptKindsProvider = @MainActor () -> Set<SavePromptRequest.Kind>

/// Owns one window's live tabs independently of its selected SwiftUI space.
@MainActor @Observable
final class BrowserEngine: PageKeyboard {
  static let extensionInstallRefreshDelaysMilliseconds = [250, 750, 1_500, 3_000, 4_500]
  let runtime: ARCChromiumRuntime
  let events: BrowserRuntimeEvents
  let downloadDirectoryApplier: ProfileDownloadDirectoryApplier?
  let windowID: String
  private let callbacks: BrowserRuntimeClient
  let autoPictureInPicture: AutoPictureInPicture
  @ObservationIgnored var windowPresence = WindowPresence()
  @ObservationIgnored var popupKeyboard: PopupKeyboard?
  @ObservationIgnored var windowPresenceRecheck: Task<Void, Never>?
  @ObservationIgnored var spaceReturnRecheck: Task<Void, Never>?
  @ObservationIgnored var frontWindowRecheck: Task<Void, Never>?
  @ObservationIgnored var frontWindowRecheckGeneration: UInt64 = 0
  @ObservationIgnored var windowReport: ((NSWindow?) -> WindowReport)?
  let pictureInPictureEnterGate = PictureInPictureEnterGate()
  let pictureInPictureControls = PictureInPictureControls()
  let savePromptPresenter = SavePromptPresenter()
  private(set) var isClosed = false
  var onClosed: ((Bool) -> Void)?
  var onNativeWindowLost: (() -> Void)?
  /// A page asks whether to leave it, because the app quits or its tab moves; the window should
  /// come forward.
  var onQuitPromptPresented: (() -> Void)?
  /// Overrides default handling of unhandled external OS file drops on regular windows.
  var onUnhandledFileDrop: (([URL], Bool) -> Void)?
  var inspectors: [UUID: InspectorModel] = [:]
  var developerModels: [UUID: DeveloperPageModel] = [:]
  var developmentPages: [UUID: DevelopmentPage] = [:]
  var localhostErrorPills: [UUID: LocalhostErrorPillState] = [:]
  @ObservationIgnored var developmentPageURLs: [UUID: URL] = [:]
  @ObservationIgnored var developmentProbedURLs: [UUID: URL] = [:]
  @ObservationIgnored var developmentProbeRequests: [UUID: UUID] = [:]
  @ObservationIgnored var developmentProbeTasks: [UUID: Task<Void, Never>] = [:]
  let downloads: DownloadsModel
  let fileViewerPane: FileViewerPaneController
  @ObservationIgnored let webKitTabs: WebKitTabs
  @ObservationIgnored let nativeFileTabs: NativeFileTabs
  @ObservationIgnored let textInputSessionGuard: TextInputSessionGuard
  @ObservationIgnored var tabEngines: [UUID: TabEngineState] = [:]
  @ObservationIgnored var longestArrivalWait = PageArrival.longestWait
  var engineNotices: [UUID: PageEngineNotice] = [:]
  private(set) var pages: [UUID: PageState] = [:]
  private(set) var notice: String?
  private var noticeTabID: UUID?
  private(set) var mediaAccess: [UUID: MediaAccessState] = [:]
  private(set) var extensions: [BrowserExtension] = []
  private(set) var extensionPopupSize = CGSize(width: 480, height: 560)
  var presentsNativePanels: Bool
  /// The save offers this window shows. It declines every other offer. Read for each offer, so a
  /// Settings change applies to the next offer without reopening the window.
  var savePromptKinds: Set<SavePromptRequest.Kind> { allowedSavePromptKinds() }
  @ObservationIgnored private let allowedSavePromptKinds: SavePromptKindsProvider
  /// The kind of the last offer this window declined because it does not show that kind.
  private(set) var declinedSavePromptKind: SavePromptRequest.Kind?
  /// How many offers this window declined because it does not show their kind.
  private(set) var declinedSavePromptCount = 0
  let lazyPinnedTabs: Bool
  var extensionPanel: ExtensionPanelRoute? {
    didSet {
      if extensionPanel == nil { runtime.closeExtensionPopup(forWindowID: windowID) }
    }
  }

  /// Closes the Extensions toolbar popover list while leaving a docked extension popup open.
  func dismissExtensionList() {
    if case .list = extensionPanel { extensionPanel = nil }
  }

  /// The docked extension popup when it should be shown beside the current page.
  /// Returns `nil` (hiding the drawer without closing the popup) while a WebKit tab
  /// or empty page of the same profile is selected.
  var visibleExtensionPopup: ExtensionPopupContext? {
    guard case .popup(let context) = extensionPanel,
      let store, !store.isPrivate,
      store.session.selectedSpace.profileID == context.profileID,
      selectedPageIsChromium
    else { return nil }
    return context
  }

  /// True when an extension popup is alive in this window but hidden (for example on a WebKit tab).
  var isExtensionPopupHidden: Bool {
    guard case .popup = extensionPanel else { return false }
    return visibleExtensionPopup == nil
  }

  /// True when an extension install/permission request originates from the currently hidden
  /// extension popup (for example while viewing a WebKit or native file tab). Requests from
  /// Settings, Load Unpacked, or a visible Chrome Web Store tab are unaffected.
  func isRequestFromHiddenExtensionPopup(_ request: ExtensionInstallRequest) -> Bool {
    guard isExtensionPopupHidden, case .popup(let popup) = extensionPanel else { return false }
    return request.profileID == popup.profileID
      && request.browserExtension.id == popup.extensionID
      && request.sourceURL.scheme == "chrome-extension"
      && request.sourceURL.host == popup.extensionID
  }

  private func reconcileExtensionPanel(for session: BrowserSession, store: BrowserStore) {
    guard let panel = extensionPanel else { return }
    switch panel {
    case .list:
      extensionPanel = nil
    case .popup(let popup):
      guard !store.isPrivate, session.selectedSpace.profileID == popup.profileID else {
        extensionPanel = nil
        return
      }
      if let nextTab = session.selectedPage?.tab.id, selectedPageIsChromium,
        popup.tabID != nextTab
      {
        extensionPanel = .popup(
          ExtensionPopupContext(
            id: popup.id, profileID: popup.profileID, tabID: nextTab,
            extensionID: popup.extensionID, name: popup.name))
      }
    }
  }
  @ObservationIgnored private(set) weak var store: BrowserStore?
  @ObservationIgnored private var backgroundProfilesReady = false
  @ObservationIgnored private var loadedProfiles: Set<UUID> = []
  @ObservationIgnored private var loadingProfiles: Set<UUID> = []
  @ObservationIgnored private var failedProfiles: Set<UUID> = []
  /// Profiles being deleted must stay quiescent while Chromium tears down their data.
  @ObservationIgnored private var deletingProfiles: Set<UUID> = []
  #if !SHAAR_APPSTORE
    @ObservationIgnored var agentWaiters: AgentEngineWaiters?
  #endif
  @ObservationIgnored var liveTabs: Set<UUID> = [] {
    didSet {
      #if !SHAAR_APPSTORE
        agentWaiters?.scheduleFlush()
      #endif
    }
  }
  /// Tabs that need their page although nobody has shown them yet.
  @ObservationIgnored var tabsToOpenBehind: Set<UUID> = []
  /// Tabs that a page behind opened for an agent. The engine puts them in front once.
  @ObservationIgnored private var tabsKeptBehind: Set<UUID> = []
  /// Tabs whose close call is on the stack.
  @ObservationIgnored private var closesInFlight: Set<UUID> = []
  /// macOS asks when the user allows the first website, and not when Shaar starts.
  @ObservationIgnored var askForMacNotifications: () async -> Bool = MacNotifications.askPermission
  var notificationNoticeTab: UUID?
  /// Requests of websites that wait for macOS.
  @ObservationIgnored private var waitsForMacOS: [String: (tab: UUID, task: Task<Void, Never>)] =
    [:]
  @ObservationIgnored var windowClose = WindowClose()
  @ObservationIgnored var offScreen = ClosingOffScreen()
  /// Whether no other window has the keyboard, or gets it back when the user returns to the app.
  @ObservationIgnored var mayTakeKeyboard: () -> Bool = {
    NSApp?.isActive == true && NSApp.keyWindow == nil
  }
  /// Whether another Shaar window currently holds the keyboard (false in headless tests).
  @ObservationIgnored var anotherWindowIsKey: () -> Bool = {
    NSApp?.keyWindow != nil
  }
  /// Whether Shaar is currently the frontmost app (defaults to true in headless tests).
  @ObservationIgnored var isAppActive: () -> Bool = {
    NSApp?.isActive == true
  }
  @ObservationIgnored var pageLeaves = PageLeaves()
  /// How long a closing window waits when no page ends and nobody is asked.
  @ObservationIgnored var windowClosePatience: Duration = .seconds(3)
  /// Tabs being closed after Chromium navigated them to its internal New Tab page
  /// (for example, "Back to safety" on an interstitial with no earlier history entry).
  @ObservationIgnored private var tabsClosingChromiumNewTab: Set<UUID> = []
  /// Reassigned tabs must wait for Chromium to release their old profile ownership.
  @ObservationIgnored private var tabsAwaitingProfileReassignment: Set<UUID> = []
  /// Tabs moved from another window stay in the workspace while Chromium closes the old owner.
  @ObservationIgnored private(set) var tabsAwaitingWindowTransfer: Set<UUID> = []
  @ObservationIgnored var failedTabs: Set<UUID> = [] {
    didSet {
      #if !SHAAR_APPSTORE
        agentWaiters?.scheduleFlush()
      #endif
    }
  }
  @ObservationIgnored var inaccessibleFiles: Set<UUID> = []
  /// Crashed documents whose native reload failed before the close event arrived.
  @ObservationIgnored private var tabsAwaitingReload: Set<UUID> = []
  /// Restart Page closes the native document and opens the same tab again.
  /// Session selection stays, and the exiting renderer is not a page failure.
  @ObservationIgnored var tabsRestartingRenderer: Set<UUID> = []
  /// Tabs that the user muted in Shaar. The sound setting of a site and extensions mute a tab
  /// inside Chromium and are not listed here.
  @ObservationIgnored var tabsMutedByUser: Set<UUID> = []
  @ObservationIgnored private var reconciling = false
  @ObservationIgnored private var reconciliationGeneration: UInt64 = 0
  @ObservationIgnored private var receivingNativeSelection = false
  /// Latest engine activation that arrived while reconcile held the callback.
  /// A rapid tabs.update burst overlaps that window; the final target must still land.
  @ObservationIgnored private var queuedNativeActivation: (id: UUID, profile: UUID)?
  /// True while an engine-opened tab is adopted inside the event callback.
  /// InsertDetachedTabAt still holds TabStripModel's reentrancy guard until
  /// that callback returns. place-tabs must not run until the next turn.
  @ObservationIgnored private var adoptingEngineTab = false
  @ObservationIgnored private var refusedEngineTabs: Set<UUID> = []
  @ObservationIgnored private var reconcileAfterAdoption = false
  @ObservationIgnored private var lastSpaceID: UUID?
  @ObservationIgnored private var lastTabID: UUID?
  @ObservationIgnored private var lastActivatedProfileID: UUID?
  @ObservationIgnored var lastActivatedTabID: UUID?
  /// The page that Shaar asked Chromium for last, until Chromium answers.
  @ObservationIgnored private var tabAwaitingActivation: UUID?
  @ObservationIgnored private var lastExtensionsProfileID: UUID?
  @ObservationIgnored private var lastTabOrders: [UUID: [NativeTabPlacement]] = [:]
  @ObservationIgnored let sleepingTabs = SleepingTabScheduler()
  @ObservationIgnored var memoryPressureSource: DispatchSourceMemoryPressure?
  @ObservationIgnored var suspensionTask: Task<Void, Never>?
  @ObservationIgnored private var delayedRefreshTasks: [UUID: Task<Void, Never>] = [:]
  @ObservationIgnored private var unhandledFileDropTasks: [UUID: Task<Void, Never>] = [:]
  @ObservationIgnored var onProfileLoaded: ((UUID) -> Void)?
  var onHTMLFullscreenChanged: ((Bool) -> Void)? {
    get { store?.onHTMLFullscreenChanged }
    set { store?.onHTMLFullscreenChanged = newValue }
  }
  private struct ApprovedPermissionKey: Hashable {
    let profileID: UUID
    let origin: String
    let kind: WebsitePermissionKind
    let privateTabID: UUID?
  }
  @ObservationIgnored private var approvedSessionPermissions: Set<ApprovedPermissionKey> = []
  @ObservationIgnored private var blockedSessionPermissions: Set<ApprovedPermissionKey> = []
  @ObservationIgnored private var pendingPermissionRequests: [String: WebsitePermissionRequest] =
    [:]
  @ObservationIgnored private var inFlightPermissionLookups: [String: UUID] = [:]
  /// Camera and microphone requests of pages that are not in front. The engine takes a yes, also
  /// a saved one, only while the page is shown, so nothing is decided before that.
  @ObservationIgnored private var hiddenMediaRequests: [WebsitePermissionRequest] = []
  @ObservationIgnored private var siteSettingsRevision: UInt64 = 0
  private(set) var favicons: [UUID: NSImage] = [:]
  /// Site host last associated with each tab's icon. An empty query for that host
  /// leaves the icon in place. A different host drops the live icon and the saved file.
  @ObservationIgnored private var faviconHosts: [UUID: String] = [:]
  /// Last image written for a tab. Loading ticks update the live icon without changing this,
  /// so the bitmap compare still sees the saved icon when the page finishes loading.
  @ObservationIgnored private var persistedFaviconImages: [UUID: NSImage] = [:]

  isolated deinit {
    windowPresenceRecheck?.cancel()
    spaceReturnRecheck?.cancel()
    frontWindowRecheck?.cancel()
    cancelNotificationWaits()
    suspensionTask?.cancel()
    memoryPressureSource?.cancel()
    for task in delayedRefreshTasks.values { task.cancel() }
    for task in unhandledFileDropTasks.values { task.cancel() }
    for task in developmentProbeTasks.values { task.cancel() }
    #if !SHAAR_APPSTORE
      agentWaiters?.invalidate()
    #endif
  }

  func seedFavicon(_ image: NSImage, for tabID: UUID) {
    favicons[tabID] = image
  }

  /// Records the icon Chromium returned for this document host.
  /// The live icon updates immediately. A pinned tab or Favorite is saved only after loading
  /// finishes, and only when that saved image changed.
  func noteDocumentFavicon(
    _ icon: NSImage?, for tabID: UUID, host: String?, loading: Bool = false
  ) {
    let documentHost = host?.lowercased()
    if let icon {
      favicons[tabID] = icon
      guard !loading else { return }
      let persist =
        store?.isPrivate != true && store?.remembersFavicon(forTab: tabID) == true
      if persist, savedIconChanged(icon, for: tabID, host: documentHost) {
        persistedFaviconImages[tabID] = icon
        store?.rememberFavicon(icon, forTab: tabID, host: documentHost)
      }
      faviconHosts[tabID] = documentHost
      return
    }
    // A loading tick, or a tick that names no site, is not a different site.
    guard !loading, let documentHost, !documentHost.isEmpty else { return }
    let previous = faviconHosts[tabID] ?? store?.faviconHost(forTab: tabID, expecting: documentHost)
    guard let previous else {
      faviconHosts[tabID] = documentHost
      return
    }
    guard previous != documentHost else {
      faviconHosts[tabID] = documentHost
      return
    }
    clearFavicon(tabID)
    faviconHosts[tabID] = documentHost
    store?.forgetFavicon(forTab: tabID)
  }

  /// Compares against the last image written for this site. Callers check the pin or Favorite
  /// gate first, so an ordinary tab never pays for the bitmap compare.
  private func savedIconChanged(_ icon: NSImage, for tabID: UUID, host: String?) -> Bool {
    guard faviconHosts[tabID] == host, let saved = persistedFaviconImages[tabID] else {
      return true
    }
    return !FaviconCache.sameImage(saved, icon)
  }

  private func clearFavicon(_ id: UUID) {
    favicons[id] = nil
    faviconHosts[id] = nil
    persistedFaviconImages[id] = nil
  }

  func setPage(_ state: PageState?, for tabID: UUID) {
    if pages[tabID] != state { pages[tabID] = state }
  }

  func setMediaAccess(_ state: MediaAccessState?, for tabID: UUID) {
    if mediaAccess[tabID] != state { mediaAccess[tabID] = state }
  }

  /// A page in fullscreen has a window of its own.
  private var windowOfSelectedPage: NSWindow? {
    let page = store?.session.selectedPage.flatMap { pageView(for: $0.tab.id) }
    return page?.window ?? runtime.window(forID: windowID)
  }

  func navigateCurrentPage(to url: URL) -> Bool {
    store?.session.selectedPage.map { navigatePage($0.tab.id, to: url) } ?? false
  }

  func navigatePage(_ id: UUID, to url: URL) -> Bool {
    if tabEngines[id]?.refusesLocalNetwork == true {
      if store?.isPrivate == false, NativeFileTabs.routesToNativeViewer(url) {
        return navigateOutsideChromium(id, to: url)
      }
      if nativeFileTabs.page(id) != nil {
        return navigateFromNativeFileForAgent(id, to: url, preservingEarlier: true)
      }
      return navigateIsolatedPage(id, to: url)
    }
    return navigateOutsideChromium(id, to: url) || navigateInChromium(id, to: url)
  }

  func navigateInChromium(_ id: UUID, to url: URL) -> Bool {
    guard !isClosed, let profile = store?.session.profileID(forTabID: id),
      liveTabs.contains(id), runtime.windowID(forTabID: id.uuidString) == windowID
    else { return false }
    let navigated = runtime.navigateTabID(
      id.uuidString, profileID: profile.uuidString, windowID: windowID, url: url.absoluteString)
    if navigated && !NavigationInput.isChromiumNewTabURL(url) {
      tabsClosingChromiumNewTab.remove(id)
    }
    return navigated
  }

  /// Gives a tab its page without showing it.
  func openBehind(_ id: UUID) {
    guard !hasPage(id) else { return }
    failedTabs.remove(id)
    tabsToOpenBehind.insert(id)
    reconcile()
  }

  @discardableResult
  func performPageZoomAction(_ action: String, tabID: UUID) -> Bool {
    guard !isClosed, let store, let page = store.session.selectedPage,
      page.tab.id == tabID, ownsPage(tabID),
      let profileID = store.session.profileID(forTabID: page.tab.id)
    else { return false }
    if let page = webKitTabs.page(tabID) { return page.zoom(action) }
    if nativeFileTabs.page(tabID) != nil { return false }
    return runtime.performPageZoomAction(
      action, tabID: page.tab.id.uuidString, profileID: profileID.uuidString)
  }

  init(
    events: BrowserRuntimeEvents, windowID: String? = nil, store: BrowserStore,
    presentsNativePanels: Bool = true, lazyPinnedTabs: Bool = false,
    savePromptKinds: @escaping SavePromptKindsProvider = { Set(SavePromptRequest.Kind.allCases) },
    downloadDirectoryApplier: ProfileDownloadDirectoryApplier? = nil,
    webKitTabs: WebKitTabs = WebKitTabs(),
    nativeFileTabs: NativeFileTabs = NativeFileTabs(),
    textInputSessionGuard: TextInputSessionGuard = .shared
  ) throws {
    let runtime = events.runtime
    self.runtime = runtime
    self.events = events
    self.downloadDirectoryApplier = downloadDirectoryApplier
    self.webKitTabs = webKitTabs
    self.nativeFileTabs = nativeFileTabs
    self.textInputSessionGuard = textInputSessionGuard
    self.windowID = windowID ?? runtime.primaryWindowID
    autoPictureInPicture = AutoPictureInPicture(
      engine: .chromium(runtime, gate: pictureInPictureEnterGate, store: store))
    callbacks = BrowserRuntimeClient(windowID: self.windowID) { [weak store] in
      Set(store?.session.profiles.map { $0.id.uuidString } ?? [])
    }
    self.store = store
    downloads = DownloadsModel(profileDirectory: { [weak runtime, weak store] profileID in
      store?.preferences.downloadDirectory(for: profileID)
        ?? runtime?.downloadsDirectory(forProfileID: profileID.uuidString)
    })
    fileViewerPane = FileViewerPaneController()
    self.presentsNativePanels = presentsNativePanels
    if !presentsNativePanels { isAppActive = { true } }
    allowedSavePromptKinds = savePromptKinds
    self.lazyPinnedTabs = lazyPinnedTabs
    setWindowNotice(runtime.startupNotice)
    try events.router.register(callbacks)
    store.engine = self
    fileViewerPane.attach(to: self)
    connectWebKitTabs()
    connectNativeFileTabs()
    store.onReloadPage = { [weak self] tab, profile, mode in
      self?.reloadPage(tab, profile: profile, mode: mode) ?? false
    }
    store.onStopPage = { [weak self] tab, profile in
      self?.stopPage(tab, profileID: profile) == true
    }
    store.onNavigatePage = { [weak self] tab, profile, url in
      if self?.navigateOutsideChromium(tab, to: url) == true { return true }
      guard let self, !self.isClosed, let store = self.store,
        self.liveTabs.contains(tab),
        self.runtime.windowID(forTabID: tab.uuidString) == self.windowID,
        store.session.profileID(forTabID: tab) == profile,
        store.session.favoritePages.contains(where: { $0.tab.id == tab }),
        self.events.router.client(forTab: tab.uuidString, nativeWindowID: self.windowID)
          === self.callbacks
      else { return false }
      let navigated = self.runtime.navigateTabID(
        tab.uuidString, profileID: profile.uuidString, windowID: self.windowID,
        url: url.absoluteString)
      if navigated && !NavigationInput.isChromiumNewTabURL(url) {
        self.tabsClosingChromiumNewTab.remove(tab)
      }
      return navigated
    }
    // The engine takes nothing more once it quits, and the windows close only after that.
    callbacks.onQuitRequested = { [weak self] in
      self?.saveWaitingVisits()
      self?.store?.historyPage?.deleteNow()
      self?.showWaitingQuestion()
    }
    callbacks.onHistoryClearing = { [weak self] profileID in
      self?.forgetWaitingVisits(of: profileID)
      self?.store?.historyClearing(ofProfile: profileID)
    }
    callbacks.onWindowClosed = { [weak self] quitting in
      guard let self else { return }
      self.store?.closeHistoryPage()
      for request in self.store?.externalAppRequests ?? [] {
        self.store?.resolveExternalApp(request.id, accepted: false)
      }
      if let prompt = self.store?.savePrompt {
        self.runtime.resolveSavePromptRequestID(
          prompt.id, decision: SavePromptRequest.Decision.ignore.rawValue)
        self.store?.dismissSavePrompt(prompt.id)
      }
      self.savePromptPresenter.close()
      if quitting { self.showPageFromBeforeClosing() }
      self.giveUpLeaves()
      self.windowClose.silence?.cancel()
      self.windowClose = WindowClose()
      self.pageLeaves = PageLeaves()
      self.cancelNotificationWaits()
      self.pendingPermissionRequests.removeAll()
      self.approvedSessionPermissions.removeAll()
      self.blockedSessionPermissions.removeAll()
      self.inFlightPermissionLookups.removeAll()
      self.hiddenMediaRequests.removeAll()
      self.isClosed = true
      self.store?.separateFullscreen?.cancelPictureInPicture()
      self.suspensionTask?.cancel()
      self.windowPresenceRecheck?.cancel()
      self.spaceReturnRecheck?.cancel()
      self.cancelFrontWindowRecheck()
      self.memoryPressureSource?.cancel()
      self.memoryPressureSource = nil
      self.cancelDelayedRefreshes()
      for task in self.unhandledFileDropTasks.values { task.cancel() }
      self.unhandledFileDropTasks.removeAll()
      for model in self.inspectors.values where model.isOpen { model.close() }
      self.inspectors.removeAll()
      for model in self.developerModels.values { model.close() }
      self.developerModels.removeAll()
      self.developmentPages.removeAll()
      self.developmentPageURLs.removeAll()
      self.developmentProbedURLs.removeAll()
      self.developmentProbeRequests.removeAll()
      self.cancelDevelopmentProbeTasks()
      for state in self.localhostErrorPills.values { state.lease?.cancel() }
      self.localhostErrorPills.removeAll()
      self.extensionPanel = nil
      self.fileViewerPane.handleWindowClosed()
      self.store?.dismissPageFind()
      self.webKitTabs.closeWindow()
      self.nativeFileTabs.closeWindow()
      self.store?.fileAccess.release(keeping: [])
      #if !SHAAR_APPSTORE
        for id in self.liveTabs where self.runtime.windowID(forTabID: id.uuidString) == nil {
          ZermLinkControl.shared.ducker?.noteTabClosed(id)
        }
      #endif
      self.liveTabs.removeAll()
      self.sleepingTabs.forgetAll()
      self.pictureInPictureEnterGate.startSwitch()
      self.tabEngines.removeAll()
      self.engineNotices.removeAll()
      self.tabsToOpenBehind.removeAll()
      self.tabsKeptBehind.removeAll()
      self.closesInFlight.removeAll()
      self.tabsClosingChromiumNewTab.removeAll()
      self.tabsAwaitingProfileReassignment.removeAll()
      self.tabsAwaitingWindowTransfer.removeAll()
      self.tabsAwaitingReload.removeAll()
      self.tabsRestartingRenderer.removeAll()
      self.tabsMutedByUser.removeAll()
      self.inaccessibleFiles.removeAll()
      self.refusedEngineTabs.removeAll()
      self.failedTabs.removeAll()
      self.loadedProfiles.removeAll()
      self.loadingProfiles.removeAll()
      self.failedProfiles.removeAll()
      self.deletingProfiles.removeAll()
      self.lastTabOrders.removeAll()
      self.queuedNativeActivation = nil
      self.tabAwaitingActivation = nil
      self.lastSpaceID = nil
      self.lastTabID = nil
      self.lastActivatedProfileID = nil
      self.lastActivatedTabID = nil
      self.lastExtensionsProfileID = nil
      self.pages.removeAll()
      self.mediaAccess.removeAll()
      self.store?.media.removeAll()
      self.pictureInPictureEnterGate.startSwitch()
      self.autoPictureInPicture.forgetAll()
      self.pictureInPictureControls.detach()
      self.favicons.removeAll()
      self.faviconHosts.removeAll()
      self.persistedFaviconImages.removeAll()
      self.clearTabNotice()
      self.onClosed?(quitting)
    }
    callbacks.onRendererGone = { [weak self] identity, owner, status, code in
      guard let self, self.runtime.windowID(forTabID: identity) == self.windowID,
        let tab = UUID(uuidString: identity), let profile = UUID(uuidString: owner)
      else { return }
      if self.fileViewerPane.handleRendererGone(tabID: tab, status: status, exitCode: Int(code)) {
        return
      }
      // Closing the document can report the renderer exiting with it.
      // The close request stays in force and a saved pin archives.
      // A window close is the same teardown: recording it would make the host
      // rebuild a window the caller just closed.
      if self.closesInFlight.contains(tab) || self.tabsRestartingRenderer.contains(tab)
        || self.events.router.isWindowClosing(self.windowID)
      {
        return
      }
      if self.crashedWithWindow(tab) || self.crashedInLeave(tab) { return }
      self.pages[tab]?.loading = false
      self.localhostErrorPills.removeValue(forKey: tab)?.lease?.cancel()
      self.inspectors[tab]?.pageTools?.documentChanged()
      if self.store?.session.profileID(forTabID: tab) == profile {
        self.store?.receiveHTMLFullscreen(tab, active: false)
      }
      self.mediaAccess[tab] = nil
      self.forgetMedia(tab)
      if case .popup(let popup) = self.extensionPanel, popup.tabID == tab {
        self.extensionPanel = nil
      }
      self.store?.nativeRendererGone(tab, profileID: profile, status: status, exitCode: Int(code))
    }
    callbacks.onDocumentCommitted = { [weak self] identity, owner, sameDocument in
      guard let self, self.runtime.windowID(forTabID: identity) == self.windowID,
        let tab = UUID(uuidString: identity), let profile = UUID(uuidString: owner)
      else {
        return
      }
      if !sameDocument, self.store?.session.profileID(forTabID: tab) == profile {
        if self.lastActivatedTabID == tab {
          let pageHadKeyboard = self.textInputSessionGuard.endSessionForDepartingPage(
            self.pageView(for: tab),
            in: self.runtime.window(forID: self.windowID),
            reason: "document-committed",
            onlyIfSecureInputEnabled: true)
          if pageHadKeyboard {
            DispatchQueue.main.async { [weak self] in
              guard let self, self.lastActivatedTabID == tab else { return }
              self.takeFreeKeyboard(for: tab)
            }
          }
        }
        if self.notificationNoticeTab == tab { self.notificationNoticeTab = nil }
        self.pages[tab]?.documentID = UUID()
        self.localhostErrorPills[tab]?.reset()
        if self.popupKeyboard == .requested, let documentID = self.pages[tab]?.documentID {
          self.popupKeyboard = .committed(documentID)
        } else {
          self.popupKeyboard = nil
        }
        self.documentTookOverPage(tab)
        self.autoPictureInPicture.documentCommitted(tab)
        self.store?.separateFullscreen?.cancelPictureInPicture(for: tab)
        self.pictureInPictureEnterGate.cancelPending(for: tab)
      }
      self.tabsRestartingRenderer.remove(tab)
      self.store?.nativeDocumentCommitted(tab, profileID: profile)
      if !sameDocument { self.chromiumPageArrived(tab, profileID: profile) }
      if let model = self.developerModels[tab] {
        model.update(target: model.target, committed: true)
      }
      if let inspector = self.inspectors[tab] {
        inspector.documentChanged(url: inspector.target.url, committed: true)
      }
    }
    #if !SHAAR_APPSTORE
      callbacks.onAgentBridgeStatus = { [weak self] identity, owner, payload in
        guard let self, let tab = UUID(uuidString: identity),
          let profile = UUID(uuidString: owner),
          self.store?.session.profileID(forTabID: tab) == profile,
          self.runtime.windowID(forTabID: identity) == self.windowID,
          let enabled = payload["enabled"] as? Bool,
          let count = payload["connectionCount"] as? Int
        else { return }
        self.developerModels[tab]?.agentBridge.receive(enabled: enabled, connectionCount: count)
      }
    #endif
    store.library.onLoad = { [weak self] key, limit, completion in
      guard let self, !self.isClosed else {
        completion(.failure(LibraryDataError.invalidBookmarks))
        return
      }
      switch key.section {
      case .bookmarks:
        self.runtime.bookmarks(forProfileID: key.profileID.uuidString) { value, error in
          if let error {
            completion(.failure(error))
          } else if let value {
            let reply = BookmarkReply(payload: value)
            Task {
              do { completion(.success(try await reply.decode(for: key.profileID))) } catch {
                completion(.failure(error))
              }
            }
          } else {
            completion(.failure(LibraryDataError.invalidBookmarks))
          }
        }
      case .history:
        self.runtime.history(forProfileID: key.profileID.uuidString, limit: limit) { value, error in
          if let error {
            completion(.failure(error))
          } else if let value {
            completion(.success(value))
          } else {
            completion(.failure(LibraryDataError.invalidHistory))
          }
        }
      }
    }
    store.library.historySearch.onSearch = { [weak self] profile, query, completion in
      guard let self, !self.isClosed else {
        completion(.failure(LibraryDataError.invalidHistory))
        return
      }
      self.runtime.history(
        forProfileID: profile.uuidString, matching: query, limit: BrowserLibraryModel.historyLimit
      ) { rows, error in
        guard let rows = rows as? [[String: Any]] else {
          completion(.failure(error ?? LibraryDataError.invalidHistory))
          return
        }
        completion(.success(rows))
      }
    }
    store.library.onMutation = { [weak self] profile, mutation, completion in
      guard let self, !self.isClosed else {
        completion(PanelsL10n.string("The browser engine is unavailable."))
        return
      }
      let done: @MainActor (Error?) -> Void = { error in
        completion(
          error == nil ? nil : PanelsL10n.string("Could not update the Library. Try again."))
      }
      switch mutation {
      case .bookmark(let operation):
        self.events.applyBookmarkOperation(
          operation, profileID: profile.uuidString, completion: done)
      case .bookmarks(let operations):
        self.applyImportedBookmarks(operations, profileID: profile, completion: done)
      case .deleteHistory(let url):
        self.events.deleteHistoryURL(url, profileID: profile.uuidString, completion: done)
      case .importHistory(let source, let rows):
        self.runtime.importHistoryRows(
          rows, source: source.engineName, profileID: profile.uuidString, completion: done)
      }
    }
    callbacks.onLibraryChanged = { [weak store] owner, value in
      guard let store, let profile = UUID(uuidString: owner),
        let section = LibrarySection(rawValue: value),
        store.session.profiles.contains(where: { $0.id == profile })
      else { return }
      if section == .history { store.historyChanged(ofProfile: profile) }
      if section == .history && !store.isHistorySurfaceOpen && store.library.history[profile] == nil
      {
        store.library.markDirty(profile, section: .history)
      } else {
        store.library.invalidate(profile, section: section)
      }
    }
    callbacks.onLibraryError = { [weak store] owner, value, message in
      guard let store, let profile = UUID(uuidString: owner),
        let section = LibrarySection(rawValue: value),
        store.session.profiles.contains(where: { $0.id == profile })
      else { return }
      store.library.serviceFailed(profile, section: section, message: message)
    }
    callbacks.onSiteSettingsChanged = { [weak self] owner, origin, kind in
      guard let self, let profile = UUID(uuidString: owner) else { return }
      self.clearApprovedSessionPermissions(forProfileID: profile, origin: origin, kind: kind)
    }
    callbacks.onNotice = { [weak self] message in self?.setWindowNotice(message) }
    downloads.onCommand = { [weak self] action, id, profile, completion in
      guard let self, !self.isClosed else {
        completion(PanelsL10n.string("Download controls are unavailable."))
        return
      }
      if self.webKitTabs.downloads.owns(id) {
        self.performWebKitDownload(action, id: id, completion: completion)
        return
      }
      self.runtime.downloadCommand(action.rawValue, downloadID: id, profileID: profile.uuidString) {
        error in
        MainActor.assumeIsolated { completion(DownloadsModel.commandFailure(for: error)) }
      }
    }
    callbacks.onDownloadChanged = { [weak self] owner, record in
      guard let self, let profile = UUID(uuidString: owner),
        self.store?.session.profiles.contains(where: { $0.id == profile }) == true
      else { return }
      self.downloads.changed(record, profileID: profile)
    }
    callbacks.onDownloadRemoved = { [weak self] owner, id in
      guard let self, let profile = UUID(uuidString: owner) else { return }
      self.downloads.removed(id, profileID: profile)
    }
    callbacks.onDownloadsRestored = { [weak self] owner, rows in
      guard let self, let profile = UUID(uuidString: owner),
        self.store?.session.profiles.contains(where: { $0.id == profile }) == true
      else { return }
      self.downloads.restore(rows, profileID: profile)
      self.webKitTabs.downloads.reportAgain(for: profile)
      self.clearRecoveredDownloadListNotice()
    }
    store.onFindRequest = { [weak self] request, forward in
      self?.find(request, forward: forward) ?? false
    }
    store.onStopFinding = { [weak self] tabID in
      self?.stopFinding(tabID)
    }
    callbacks.onFindResult = { [weak store] identity, token, count, active, final in
      guard let tabID = UUID(uuidString: identity), let requestID = UUID(uuidString: token) else {
        return
      }
      store?.receiveFindResult(
        tabID: tabID, requestID: requestID, count: Int(count), active: Int(active), final: final)
    }
    store.onWebsitePermissionDecision = { [weak self] id, decision in
      guard let self else { return }
      let request = self.pendingPermissionRequests.removeValue(forKey: id)
      if decision == .allow, let request, request.kinds.contains(.notifications) {
        return self.allowNotifications(request)
      }
      let devices =
        decision == .allow ? request.flatMap { self.store?.grantedMediaDevices(for: $0) } : nil
      self.resolveMedia(id, decision: decision, devices: devices ?? MediaDeviceChoice())
      guard let request, let store = self.store else { return }
      switch decision {
      case .allow:
        self.recordApprovedWebsitePermission(request, in: store)
      case .block:
        self.recordBlockedWebsitePermission(request, in: store)
      case .dismiss:
        break
      }
    }
    store.onSavePromptDecision = { [weak self] id, decision in
      guard let self else { return }
      self.savePromptPresenter.close()
      self.events.resolveSavePrompt(id, windowID: self.windowID, decision: decision.rawValue)
    }
    store.onDesktopCaptureDecision = { [weak self] id, sourceID, sharesSound in
      guard let self else { return }
      if sourceID.map(DesktopCaptureSource.opensSystemPicker) == true, self.presentsNativePanels {
        KeyboardAfterSharing.shared.pickerOpens(for: self.windowOfSelectedPage)
      }
      self.events.resolveDesktopCapture(
        id, windowID: self.windowID, sourceID: sourceID, sharesSound: sharesSound)
    }
    store.onWebShareDecision = { [weak self] id, outcome in
      guard let self else { return }
      self.events.resolveWebShare(id, windowID: self.windowID, outcome: outcome)
    }
    store.onPrintDecision = { [weak self] id, accepted in
      guard let self else { return }
      self.events.resolvePrint(id, windowID: self.windowID, accepted: accepted)
    }
    store.onJavaScriptDialogDecision = { [weak self] id, accepted, input in
      self?.dialogEnded(id)
      guard let self, !self.webKitTabs.answerDialog(id, accepted: accepted, text: input)
      else { return }
      self.leaveDialogAnswered(id, accepted: accepted)
      self.events.resolveJavaScriptDialog(
        id, windowID: self.windowID, accepted: accepted, input: input)
    }
    store.onPageStays = { [weak self] id in self?.pageStays(id) }
    store.mayShowLeaveQuestion = { [weak self] id in self?.mayShowLeaveQuestion(id) ?? true }
    store.onInstallUpdateAnyway = { [weak self] in
      // A quit cancelled while the sheet was open must not start a new one; the sheet then
      // sends its plain answer.
      guard let runtime = self?.events.runtime, runtime.isQuitting else { return false }
      return runtime.quitWithoutBeforeUnloadPrompts()
    }
    callbacks.onDesktopCaptureRequest = { [weak self] payload in
      guard let self, let id = payload["id"] as? String else { return }
      if self.fileViewerPane.handleDesktopCaptureRequest(payload) { return }
      guard let request = DesktopCaptureRequest(payload: payload) else {
        self.events.resolveDesktopCapture(id, windowID: self.windowID, sourceID: nil)
        return
      }
      if self.shouldHoldModalForAgent(request.tabID) {
        self.reportAgentPageQuestion(in: request.tabID, asking: "screen sharing")
        self.events.resolveDesktopCapture(id, windowID: self.windowID, sourceID: nil)
        return
      }
      guard let store = self.store, store.requestDesktopCapture(request) else {
        self.events.resolveDesktopCapture(id, windowID: self.windowID, sourceID: nil)
        return
      }
    }
    callbacks.onDesktopCaptureDismissed = { [weak store] id in
      store?.dismissDesktopCapture(id)
    }
    callbacks.onWebShareRequest = { [weak self] payload in
      guard let self, let id = payload["id"] as? String else { return }
      if self.fileViewerPane.handleWebShareRequest(payload) { return }
      guard let request = WebShareRequest(payload: payload), let store = self.store else {
        self.events.resolveWebShare(id, windowID: self.windowID, outcome: .cancelled)
        return
      }
      if self.shouldHoldModalForAgent(request.tabID) {
        self.noteAgentPageQuestion(in: request.tabID, asking: "sharing")
        self.events.resolveWebShare(id, windowID: self.windowID, outcome: .cancelled)
        return
      }
      store.rememberPermissionFrame(
        request.tabID, frameID: request.frameID, origin: request.requestingOrigin)
      guard store.requestWebShare(request)
      else {
        self.events.resolveWebShare(id, windowID: self.windowID, outcome: .cancelled)
        return
      }
    }
    callbacks.onPrintRequest = { [weak self] payload in
      guard let self, let id = payload["id"] as? String else { return }
      if self.fileViewerPane.handlePrintRequest(payload) { return }
      guard let request = PrintRequest(payload: payload), let store = self.store else {
        self.events.resolvePrint(id, windowID: self.windowID, accepted: false)
        return
      }
      if self.shouldHoldModalForAgent(request.tabID) {
        self.reportAgentPageQuestion(in: request.tabID, asking: "printing")
        self.events.resolvePrint(id, windowID: self.windowID, accepted: false)
        return
      }
      store.rememberPermissionFrame(
        request.tabID, frameID: request.frameID, origin: request.requestingOrigin)
      guard store.requestPrint(request) else {
        store.forgetPermissionFrame(request.tabID, matching: request.frameID)
        self.events.resolvePrint(id, windowID: self.windowID, accepted: false)
        return
      }
    }
    callbacks.onJavaScriptDialogRequest = { [weak self] payload in
      if self?.fileViewerPane.handleJavaScriptDialogRequest(payload) == true { return }
      guard let self, let id = payload["id"] as? String,
        var request = JavaScriptDialogRequest(payload: payload), let store = self.store
      else {
        if let id = payload["id"] as? String {
          self?.events.resolveJavaScriptDialog(
            id, windowID: self?.windowID ?? "",
            accepted: JavaScriptDialogRequest.answerWhenUnseen(payload), input: nil)
        }
        return
      }
      request.isUpdateRelaunch =
        request.kind == .beforeUnload && self.events.runtime.isQuitting
        && self.events.isUpdateRelaunchPending()
      // A page whose tab is in no list any more, such as one of a deleted Space, can be shown
      // nowhere. If it stayed, nobody could close it, and Shaar could not quit.
      if request.kind == .beforeUnload,
        self.deletingProfiles.contains(request.profileID) || !request.matches(store.session)
      {
        self.events.resolveJavaScriptDialog(
          id, windowID: self.windowID, accepted: true, input: nil)
        return
      }
      if request.kind == .beforeUnload { self.tabEngines[request.tabID]?.leaveDialogID = id }
      let mayAsk = self.mayAsk(request)
      guard mayAsk, self.offerDialog(request) else {
        // After one Stay the other pages of a closing window stay too.
        let leaves = mayAsk && JavaScriptDialogRequest.answerWhenUnseen(payload)
        self.leaveDialogAnswered(id, accepted: leaves)
        self.events.resolveJavaScriptDialog(
          id, windowID: self.windowID, accepted: leaves, input: nil)
        return
      }
      if request.kind == .beforeUnload && self.events.runtime.isQuitting {
        self.onQuitPromptPresented?()
      }
    }
    callbacks.onJavaScriptDialogDismissed = { [weak self] id in
      self?.dialogEnded(id)
      self?.store?.dismissJavaScriptDialog(id)
      self?.leaveDialogDismissed(id)
    }
    callbacks.onWebsiteMediaRequest = { [weak self] payload in
      if self?.fileViewerPane.handleWebsitePermissionRequest(payload) == true { return }
      self?.requestWebsitePermission(payload)
    }
    callbacks.onWebsiteMediaDismissed = { [weak self] id in
      self?.inFlightPermissionLookups.removeValue(forKey: id)
      self?.hiddenMediaRequests.removeAll { $0.id == id }
      self?.waitsForMacOS.removeValue(forKey: id)?.task.cancel()
      self?.store?.resolveWebsitePermission(id, accepted: false)
    }
    callbacks.onSavePromptRequest = { [weak self] payload in
      if self?.fileViewerPane.handleSavePromptRequest(payload) == true { return }
      self?.requestSavePrompt(payload)
    }
    callbacks.onSavePromptDismissed = { [weak self] id in
      guard let self else { return }
      self.store?.dismissSavePrompt(id)
      self.savePromptPresenter.close()
    }
    store.onExternalAppDecision = { [weak self] id, accepted in
      guard let self else { return }
      self.events.resolveExternalApp(id, windowID: self.windowID, accepted: accepted)
    }
    store.onDeviceChooserDecision = { [weak self] request, optionID in
      self?.settleDeviceChooser(request, optionID: optionID)
    }
    store.onHTTPAuthDecision = { [weak self] request, username, password in
      self?.events.resolveHTTPAuth(request, username: username, password: password)
    }
    callbacks.onDeviceChooserEvent = { [weak self] payload in
      if self?.fileViewerPane.handleDeviceChooserEvent(payload) == true { return }
      self?.receiveDeviceChooser(payload)
    }
    callbacks.onHTTPAuthRequest = { [weak self] payload in
      guard let self, let id = payload["id"] as? String else { return }
      if self.fileViewerPane.handleHTTPAuthRequest(payload) { return }
      guard let request = HTTPAuthRequest(payload: payload) else {
        if let tabID = payload["tabID"] as? String {
          self.events.rejectHTTPAuth(
            id, tabID: tabID,
            windowID: payload["windowID"] as? String ?? "")
        }
        return
      }
      if self.shouldHoldModalForAgent(request.tabID) {
        self.reportAgentPageQuestion(in: request.tabID, asking: "HTTP sign-in")
        self.events.rejectHTTPAuth(
          id, tabID: request.tabID.uuidString,
          windowID: payload["windowID"] as? String ?? self.windowID)
        return
      }
      guard let store = self.store, store.requestHTTPAuth(request) else {
        if let tabID = payload["tabID"] as? String {
          self.events.rejectHTTPAuth(
            id, tabID: tabID,
            windowID: payload["windowID"] as? String ?? "")
        }
        return
      }
    }
    callbacks.onHTTPAuthDismissed = { [weak store] id in store?.dismissHTTPAuth(id) }
    callbacks.onExternalAppRequest = { [weak self] payload in
      if self?.fileViewerPane.handleExternalAppRequest(payload) == true { return }
      self?.requestExternalApp(payload)
    }
    callbacks.onExternalAppDismissed = { [weak self] id in
      self?.store?.resolveExternalApp(id, accepted: false)
    }
    callbacks.onMediaAccess = { [weak self] identity, state in
      guard let self, self.runtime.windowID(forTabID: identity) == self.windowID,
        let id = UUID(uuidString: identity)
      else { return }
      self.mediaAccess[id] = MediaAccessState(
        camera: state["camera"]?.boolValue ?? false,
        microphone: state["microphone"]?.boolValue ?? false,
        screen: state["screen"]?.boolValue ?? false)
      self.handOffPictureInPicture()
    }
    callbacks.onMediaSessionChanged = { [weak self] identity, payload in
      self?.receiveMediaSession(identity, payload: payload)
    }
    store.onMediaCommand = { [weak self] tab, command in
      self?.performMedia(command, tabID: tab) ?? false
    }
    callbacks.onPictureInPictureChanged = { [weak self] identity, active in
      if let id = UUID(uuidString: identity),
        self?.fileViewerPane.handlePictureInPictureChanged(tabID: id, active: active) == true
      {
        return
      }
      self?.receivePictureInPicture(identity, active: active)
    }
    callbacks.onTabFullscreenChanged = { [weak self] identity, active in
      if let id = UUID(uuidString: identity),
        self?.fileViewerPane.handleTabFullscreenChanged(tabID: id, active: active) == true
      {
        return
      }
      self?.receiveTabFullscreen(identity, active: active)
    }
    pictureInPictureControls.onCommand = { [weak self] tab, command in
      self?.performPictureInPicture(command, tabID: tab)
    }
    callbacks.onTabActivationRequest = { [weak self] identity, _ in
      self?.handleTabActivationRequest(identity)
    }
    store.onAutomaticPictureInPictureChanged = { [weak self] site, profile in
      self?.applyAutomaticPictureInPicture(site: site, profileID: profile)
    }
    store.onInstallDecision = { [weak self] id, accepted in
      guard let self else { return }
      self.events.resolveInstall(id, windowID: self.windowID, accepted: accepted)
      if accepted {
        self.scheduleDelayedRefreshes(after: Self.extensionInstallRefreshDelaysMilliseconds) {
          [weak self] in
          guard let self else { return }
          self.refreshExtensions()
          ExtensionManagerModel.refreshInstalled()
        }
      }
    }
    callbacks.onInstallRequest = { [weak self] payload in self?.requestInstallation(payload) }
    callbacks.onInstallWithdrawn = { [weak self] id in
      self?.store?.resolveInstallation(id, accepted: false)
    }
    callbacks.onExtensionPopup = { [weak self] payload in self?.receivedPopup(payload) }
    callbacks.onExtensionPopupClosed = { [weak self] id in
      guard let self, case .popup(let context) = self.extensionPanel, context.id == id else {
        return
      }
      self.extensionPanel = nil
    }
    callbacks.onExtensionPopupSize = { [weak self] id, size in
      guard let self, case .popup(let context) = self.extensionPanel, context.id == id else {
        return
      }
      self.extensionPopupSize = CGSize(
        width: min(max(size.width, 200), 800),
        height: min(max(size.height, 100), 600))
    }
    store.onSessionChanged = { [weak self] in
      guard let self else { return }
      if self.adoptingEngineTab {
        self.scheduleReconcileAfterEngineCallback()
        return
      }
      self.reconcile()
    }
    store.onCloseTab = { [weak self] id in
      guard let self else { return }
      self.clearTabNotice(for: id)
      self.cancelMove(id)
      self.closesInsteadOfLeaving(id)
      if self.webKitTabs.close(id) { self.tabsMutedByUser.remove(id) }
      _ = self.nativeFileTabs.close(id)
      self.windowClose.leaving.remove(id)
      if self.liveTabs.contains(id) {
        self.endPage(id)
      } else {
        self.forgetTabState(id)
        self.store?.nativeTabClosed(id)
      }
    }
    callbacks.onTabChanged = { [weak self] identity, address, title, loading, back, forward in
      guard let self, self.runtime.windowID(forTabID: identity) == self.windowID,
        let id = UUID(uuidString: identity)
      else { return }
      if self.fileViewerPane.handleTabAddressChanged(tabID: id, address: address) {
        return
      }
      guard let ownerProfile = self.runtime.profileID(forTabID: identity),
        let profile = self.store?.session.profileID(forTabID: id),
        ownerProfile == profile.uuidString
      else { return }
      let document = URL(string: address)
      if let url = document, NavigationInput.isChromiumNewTabURL(url) {
        self.closeChromiumNewTabAfterEngineCallback(id)
        return
      }
      self.tabsClosingChromiumNewTab.remove(id)
      let documentHost = document?.host?.lowercased()
      let startedLoading = loading && self.pages[id]?.loading != true
      if startedLoading && self.store?.pageFind?.tabID == id {
        self.store?.dismissPageFind()
      }
      self.tabEngines[id, default: .init()].pageCanGoBack = back
      let nextPage = PageState(
        loading: loading, canGoBack: self.canGoBack(id, inPage: back), canGoForward: forward,
        documentID: self.pages[id]?.documentID)
      if self.pages[id] != nextPage {
        self.pages[id] = nextPage
      }
      self.store?.nativePageLoading(id, loading: loading)
      if let url = document {
        if !loading, !address.isEmpty, let local = self.tabEngines[id]?.localPage, local.url != url
        {
          if Self.sharesAllowedLocalOrigin(url, with: local.url) {
            switch local {
            case .existing: self.tabEngines[id]?.localPage = .existing(url)
            case .allowed: self.tabEngines[id]?.localPage = .allowed(url)
            }
          } else {
            self.tabEngines[id]?.localPage = nil
          }
        }
        self.inspectors[id]?.documentChanged(url: url)
        self.developerDocumentChanged(id, url: url, profileID: profile)
        self.updateDevelopmentPage(tabID: id, url: url, loading: loading)
        if let profile = self.store?.session.profileID(forTabID: id),
          self.store?.session.favoritePages.contains(where: { $0.tab.id == id }) == true
        {
          self.store?.nativeFavoritePageChanged(id, profileID: profile, url: url, title: title)
        } else {
          self.store?.nativeTabChanged(id, url: url, title: title)
        }
        self.withholdAutomaticPictureInPictureIfOff(id, url: url)
      }
      if !loading || self.favicons[id] == nil {
        var icon: NSImage?
        if let profile = self.store?.session.profileID(forTabID: id) {
          icon = self.runtime.favicon(
            forTabID: identity, profileID: profile.uuidString, windowID: self.windowID)
        }
        self.noteDocumentFavicon(icon, for: id, host: documentHost, loading: loading)
      }
    }
    callbacks.onTabLifecycle = { [weak self] identity, state, audible, capturing in
      guard let self, let id = UUID(uuidString: identity), let store = self.store else { return }
      self.sleepingTabs.apply(
        state: state, audible: audible, capturing: capturing, id: id, store: store,
        wakeIfDebugging: self.wakeIfDebugging)
      #if !SHAAR_APPSTORE
        if let ducker = ZermLinkControl.shared.ducker, ducker.isDuckingActive {
          ducker.noteTabAudioStateChanged(self.duckableTabSnapshot(for: id))
        }
      #endif
    }
    callbacks.onTabClosed = { [weak self] identity, closedWindowID in
      guard let self, closedWindowID == self.windowID,
        self.runtime.windowID(forTabID: identity) == nil,
        self.events.router.tabOwnerWindowID(for: identity) == nil,
        let id = UUID(uuidString: identity)
      else { return }
      if self.fileViewerPane.handleTabClosed(tabID: id) { return }
      #if !SHAAR_APPSTORE
        ZermLinkControl.shared.ducker?.noteTabClosed(id)
      #endif
      if self.lastActivatedTabID == id {
        self.textInputSessionGuard.endSessionForDepartingPage(
          self.pageView(for: id),
          in: self.runtime.window(forID: self.windowID),
          reason: "tab-closed")
      }
      self.tabsClosingChromiumNewTab.remove(id)
      self.store?.dismissHTTPAuth(forTabID: id)
      if self.tabsAwaitingProfileReassignment.remove(id) != nil {
        self.pages[id] = nil
        self.cancelDevelopmentProbe(tabID: id)
        self.reopenSoon(id)
        return
      }
      if self.refusedEngineTabs.remove(id) != nil {
        self.forgetTabState(id)
        self.bringSelectedPageBack()
        return
      }
      self.sleepingTabs.forget(id)
      self.store?.noteTabAwake(id)
      // A page of a deleted profile is forgotten already, but its closing window waits for it.
      guard
        self.liveTabs.contains(id) || self.pages[id] != nil
          || self.windowClose.leaving.contains(id)
      else { return }
      self.liveTabs.remove(id)
      let endedInLeave = self.endedInLeave(id)
      let staysInList = self.endedWithWindow(id) || endedInLeave
      if self.windowClose.toForget.contains(id) {
        // Notices and fullscreen must end now, even while page cleanup is batched.
        self.clearDocumentPresentation(id)
        self.cancelMove(id)
        self.scheduleReloadRecreation(id)
        return
      }
      let keepsPin =
        self.store?.requestedTabCloses.contains(id) == false
        && self.store?.session.page(forTabID: id)?.tab.isPinned == true
      let keepsTab =
        staysInList || keepsPin || self.tabsRestartingRenderer.contains(id)
        || self.tabsAwaitingReload.contains(id)
      self.forgetClosedPage(id, keepingTab: keepsTab)
      if staysInList {
        self.cancelMove(id)
      } else if self.openAfterChromiumClosed(id) {
        self.tabsAwaitingReload.remove(id)
        return
      }
      // Restart Page, a closing window and a page that leaves first keep the session entry. A
      // normal close still deletes an unpinned tab and archives a pin.
      if !self.tabsRestartingRenderer.contains(id), !staysInList {
        self.store?.nativeTabClosed(id)
        if let store = self.store, store.session.page(forTabID: id)?.tab.isPinned == true,
          let profile = store.session.profileID(forTabID: id)
        {
          // Wait for Reload instead of immediately recreating a failing renderer
          // inside its close callback (or repeatedly during reconciliation).
          self.failedTabs.insert(id)
          self.lastTabOrders[profile] = nil
          store.nativeRendererGone(id, profileID: profile, status: "native_tab_closed", exitCode: 0)
        }
      }
      if !self.tabsAwaitingReload.contains(id), !staysInList,
        self.store?.rendererFailures[id] == nil
      {
        self.tabsMutedByUser.remove(id)
      }
      self.scheduleReloadRecreation(id)
      if let previewProfile = self.fileViewerPane.activeProfileID {
        self.fileViewerPane.closeIfProfileHasNoNormalTabs(profileID: previewProfile)
      }
    }
    callbacks.onTabActivated = { [weak self] identity, owner in
      guard let self, self.runtime.windowID(forTabID: identity) == self.windowID,
        let id = UUID(uuidString: identity), let profile = UUID(uuidString: owner)
      else { return }
      if self.fileViewerPane.handleTabActivated(tabID: id) { return }
      if self.tabsRestartingRenderer.contains(id) { return }
      if self.reconciling || self.receivingNativeSelection {
        guard !self.isClosed, self.liveTabs.contains(id),
          self.store?.session.profileID(forTabID: id) == profile
        else { return }
        self.queuedNativeActivation = (id: id, profile: profile)
        return
      }
      self.applyNativeActivation(id: id, profile: profile)
    }
    callbacks.onNewTab = { [weak self] identity, owner, address, opener, foreground in
      guard let self, self.runtime.windowID(forTabID: identity) == self.windowID else { return }
      guard let id = UUID(uuidString: identity), let profile = UUID(uuidString: owner),
        !self.deletingProfiles.contains(profile),
        let url = URL(string: address.isEmpty ? "about:blank" : address)
      else {
        // CloseWebContentsAt checks the same guard. Drop the tab next turn.
        self.discardAdoptedTabAfterEngineCallback(identity)
        return
      }
      self.liveTabs.insert(id)
      let openerID = opener.flatMap(UUID.init(uuidString:))
      let openedFromPreview = self.fileViewerPane.isPreviewOpener(openerID)
      let effectiveOpenerID = openedFromPreview ? nil : openerID
      let openedByAgent = effectiveOpenerID.map(self.isLastInputByAgent) == true
      let isKeptBehind =
        foreground
        && (openedByAgent || effectiveOpenerID.map(self.shouldSuppressFocusForAgent) == true)
      if openedByAgent || isKeptBehind { self.recordAgentInput(in: id) }
      if isKeptBehind { self.tabsKeptBehind.insert(id) }
      var allowedChildLocalURL: URL?
      if let opener = effectiveOpenerID.flatMap({ self.tabEngines[$0] }) {
        self.tabEngines[id, default: .init()].visit.opens(from: opener.visit)
        self.tabEngines[id]?.refusesLocalNetwork = opener.refusesLocalNetwork
        if opener.refusesLocalNetwork,
          case .allowed(let openerURL) = opener.localPage,
          Self.sharesAllowedLocalOrigin(url, with: openerURL)
        {
          allowedChildLocalURL = url
        }
      }
      // nativeTabOpened saves, and that save reconciles. Doing it here calls
      // place-tabs while Chromium is still notifying the insertion.
      self.adoptingEngineTab = true
      let accepted =
        self.store?.nativeTabOpened(
          BrowserTab(id: id, url: url), profileID: profile, openerID: effectiveOpenerID,
          foreground: foreground && !isKeptBehind) ?? false
      self.adoptingEngineTab = false
      if accepted {
        if let allowedChildLocalURL { _ = self.navigateIsolatedPage(id, to: allowedChildLocalURL) }
        if let openerID { self.tellAgent(id, openedBy: openerID) }
        self.scheduleReconcileAfterEngineCallback()
      } else {
        self.liveTabs.remove(id)
        self.tabsKeptBehind.remove(id)
        self.refusedEngineTabs.insert(id)
        self.discardAdoptedTabAfterEngineCallback(identity)
      }
    }
    callbacks.onUnhandledFileDrop = { [weak self] droppedWindowID, tabID, urls, foreground in
      guard let self, !self.isClosed, droppedWindowID == self.windowID,
        self.runtime.windowID(forTabID: tabID) == self.windowID,
        let store = self.store, !store.isPrivate
      else { return }
      let candidates = Array(urls.prefix(IncomingFileOpenPolicy.maximumFiles))
      guard !candidates.isEmpty else { return }
      let taskID = UUID()
      self.unhandledFileDropTasks[taskID] = Task { @MainActor [weak self] in
        defer { self?.unhandledFileDropTasks.removeValue(forKey: taskID) }
        let fileURLs = await IncomingFileOpenPolicy.resolveReadableFileURLs(from: candidates)
        guard !Task.isCancelled, let self, !self.isClosed,
          self.runtime.windowID(forTabID: tabID) == self.windowID,
          let store = self.store, !store.isPrivate, !fileURLs.isEmpty
        else { return }
        if let handler = self.onUnhandledFileDrop {
          handler(fileURLs, foreground)
        } else {
          NativeBrowserHost.openValidatedDroppedFiles(
            fileURLs, isPrivate: store.isPrivate, foreground: foreground, in: store)
        }
      }
    }
    suspensionTask = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(30), tolerance: .seconds(3)) } catch { return }
        guard let self, !self.isClosed else { return }
        if !self.liveTabs.isEmpty { self.suspendInactiveTabs() }
      }
    }
    startSleepingTabWatch()
  }

  private func clearDocumentPresentation(_ id: UUID) {
    store?.receiveHTMLFullscreen(id, active: false)
    clearTabNotice(for: id)
    if lastActivatedTabID == id { lastActivatedTabID = nil }
    if queuedNativeActivation?.id == id { queuedNativeActivation = nil }
    if tabAwaitingActivation == id { tabAwaitingActivation = nil }
  }

  /// A renderer can leave while its tab stays for a reload, transfer or engine switch.
  private func forgetDocumentState(_ id: UUID) {
    liveTabs.remove(id)
    failedTabs.remove(id)
    sleepingTabs.forget(id)
    store?.noteTabAwake(id)
    clearDocumentPresentation(id)
    pages[id] = nil
    if let inspector = inspectors.removeValue(forKey: id), inspector.isOpen { inspector.close() }
    developerModels.removeValue(forKey: id)?.close()
    forgetDevelopmentPage(id)
    engineNotices[id] = nil
    mediaAccess[id] = nil
    forgetMedia(id)
    clearFavicon(id)
    var dismissed = Set(hiddenMediaRequests.filter { $0.tabID == id }.map(\.id))
    hiddenMediaRequests.removeAll { $0.tabID == id }
    for (key, wait) in waitsForMacOS where wait.tab == id {
      waitsForMacOS[key] = nil
      wait.task.cancel()
      dismissed.insert(key)
    }
    for (key, tab) in inFlightPermissionLookups where tab == id {
      inFlightPermissionLookups[key] = nil
      dismissed.insert(key)
    }
    for (key, request) in pendingPermissionRequests where request.tabID == id {
      pendingPermissionRequests[key] = nil
      dismissed.insert(key)
    }
    for key in dismissed { resolveMedia(key, decision: .dismiss) }
  }

  func forgetTabState(_ id: UUID) {
    forgetDocumentState(id)
    tabEngines[id] = nil
    tabsToOpenBehind.remove(id)
    tabsKeptBehind.remove(id)
    closesInFlight.remove(id)
    tabsClosingChromiumNewTab.remove(id)
    tabsAwaitingProfileReassignment.remove(id)
    tabsAwaitingWindowTransfer.remove(id)
    tabsAwaitingReload.remove(id)
    tabsRestartingRenderer.remove(id)
    tabsMutedByUser.remove(id)
    inaccessibleFiles.remove(id)
    refusedEngineTabs.remove(id)
    if store?.isPrivate == true {
      approvedSessionPermissions = approvedSessionPermissions.filter { $0.privateTabID != id }
      blockedSessionPermissions = blockedSessionPermissions.filter { $0.privateTabID != id }
    }
    closesInsteadOfLeaving(id)
    pageLeaves.ended.remove(id)
    // A profile can disappear before its native close callback advances the window close.
    if windowClose.close == nil || !windowClose.leaving.contains(id) {
      windowClose.leaving.remove(id)
      windowClose.asked.remove(id)
      windowClose.ended.remove(id)
    }
    windowClose.toForget.remove(id)
  }

  /// Close all live tabs owned by a profile before Chromium deletes the profile.
  func prepareForProfileDeletion(_ profileID: UUID) async {
    deletingProfiles.insert(profileID)
    let closedPreviewTabs = fileViewerPane.closeForProfileDeletion(profileID)
    store?.leavePages(ofProfile: profileID)
    leavePagesOfAgents(inProfile: profileID)
    await webKitTabs.endProfile(profileID)
    nativeFileTabs.endProfile(profileID)
    if lastActivatedProfileID == profileID { lastActivatedProfileID = nil }
    if lastExtensionsProfileID == profileID { lastExtensionsProfileID = nil }
    var profileTabs = Set<UUID>()
    if let session = store?.session {
      for space in session.spaces where space.profileID == profileID {
        profileTabs.formUnion(space.tabs.map(\.id))
      }
      let ownedFavorites = Set(session.favorites.filter { $0.profileID == profileID }.map(\.id))
      for page in session.favoritePages where ownedFavorites.contains(page.favoriteID) {
        profileTabs.insert(page.tab.id)
      }
    }
    for tabID in liveTabs
    where runtime.profileID(forTabID: tabID.uuidString)?.caseInsensitiveCompare(
      profileID.uuidString) == .orderedSame
    {
      profileTabs.insert(tabID)
    }
    var awaitingClose: [UUID] = Array(closedPreviewTabs)
    for id in profileTabs {
      let wasLive = liveTabs.contains(id)
      forgetTabState(id)
      guard wasLive || runtime.windowID(forTabID: id.uuidString) != nil else { continue }
      runtime.discardTabID(id.uuidString)
      awaitingClose.append(id)
    }
    guard !awaitingClose.isEmpty else { return }
    for _ in 0..<80 {
      guard !isClosed else { return }
      let allReleased = awaitingClose.allSatisfy { id in
        runtime.windowID(forTabID: id.uuidString) == nil
          && events.router.tabOwnerWindowID(for: id.uuidString) == nil
      }
      if allReleased { return }
      do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
    }
  }

  /// Resume reconciliation after profile deletion completes or rolls back.
  func finishProfileDeletion(_ profileID: UUID, deleted: Bool) {
    deletingProfiles.remove(profileID)
    if deleted {
      downloads.removeProfile(profileID)
      loadedProfiles.remove(profileID)
      loadingProfiles.remove(profileID)
      failedProfiles.remove(profileID)
      lastTabOrders.removeValue(forKey: profileID)
      approvedSessionPermissions = approvedSessionPermissions.filter { $0.profileID != profileID }
      blockedSessionPermissions = blockedSessionPermissions.filter { $0.profileID != profileID }
      if lastActivatedProfileID == profileID { lastActivatedProfileID = nil }
      if lastExtensionsProfileID == profileID { lastExtensionsProfileID = nil }
    }
    reconcile()
  }

  /// Drop documents before their saved tabs acquire a different engine profile.
  func discardReassignedTabs(_ ids: Set<UUID>) {
    for id in ids {
      let wasInWebKit = webKitTabs.close(id)
      let wasNativeFile = nativeFileTabs.close(id)
      let wasLive = liveTabs.contains(id)
      forgetOverriddenMute(id)
      forgetDocumentState(id)
      // Only the refusal follows the tab. The old profile's page and local allowance expire.
      let isolated = tabEngines[id]?.refusesLocalNetwork == true
      tabEngines[id] = isolated ? TabEngineState(refusesLocalNetwork: true) : nil
      if wasInWebKit || wasNativeFile { reopenSoon(id) }
      guard wasLive else { continue }
      tabsAwaitingProfileReassignment.insert(id)
      runtime.discardTabID(id.uuidString)
      waitForProfileReassignmentClose(id)
    }
  }

  private func waitForProfileReassignmentClose(_ id: UUID) {
    Task { @MainActor [weak self] in
      for _ in 0..<40 {
        guard let self, !self.isClosed,
          self.tabsAwaitingProfileReassignment.contains(id)
        else { return }
        if self.runtime.windowID(forTabID: id.uuidString) == nil,
          self.events.router.tabOwnerWindowID(for: id.uuidString) == nil
        {
          self.tabsAwaitingProfileReassignment.remove(id)
          self.reconcile()
          return
        }
        do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
      }
      guard let self, self.tabsAwaitingProfileReassignment.remove(id) != nil else { return }
      self.failedTabs.insert(id)
      self.setTabNotice(
        ShellL10n.string("This tab could not be reopened after its profile changed."), for: id)
    }
  }

  /// The engine lets a page run its leave handlers first. Activating the tab now would put it in
  /// front in the window that it leaves, in place of the page there.
  private func isLeavingAnotherWindow(_ id: UUID) -> Bool {
    guard let owner = runtime.windowID(forTabID: id.uuidString) else { return false }
    return owner != windowID
  }

  /// The other window can take long to let go of the tab, for example while its page asks whether to
  /// leave. After two seconds the user is told, but the tab still opens here as soon as it can.
  private func waitForTransferredTabRelease(_ id: UUID) {
    guard tabsAwaitingWindowTransfer.insert(id).inserted else { return }
    Task { @MainActor [weak self] in
      var looks = 0
      let maxLooks = 240
      while let self, looks < maxLooks, self.stillWaitsForTransferredTab(id) {
        if self.runtime.windowID(forTabID: id.uuidString) == nil,
          self.events.router.tabOwnerWindowID(for: id.uuidString) == nil
        {
          self.tabsAwaitingWindowTransfer.remove(id)
          self.failedTabs.remove(id)
          self.openReleasedTransferredTab(id)
          self.reconcile()
          return
        }
        looks += 1
        if looks == 40 {
          self.failedTabs.insert(id)
          self.setTabNotice(
            ShellL10n.string("This tab could not be moved to this window."), for: id)
        }
        do {
          try await Task.sleep(for: .milliseconds(looks < 40 ? 50 : 250))
        } catch { break }
      }
      guard let self else { return }
      self.tabsAwaitingWindowTransfer.remove(id)
      if self.store?.session.page(forTabID: id) == nil { self.clearTabNotice(for: id) }
    }
  }

  /// Not if the tab was closed, moved on, or opened here in another way meanwhile.
  private func stillWaitsForTransferredTab(_ id: UUID) -> Bool {
    !isClosed && !shownTabs.contains(id) && store?.session.page(forTabID: id) != nil
  }

  private func openReleasedTransferredTab(_ id: UUID) {
    guard !isClosed, let store,
      let page = store.session.page(forTabID: id),
      case .tab(let tab) = page,
      let profile = store.session.profileID(forTabID: id),
      loadedProfiles.contains(profile), !shownTabs.contains(id)
    else { return }
    _ = openAndBindTab(
      tab, profileID: profile,
      duplicateWindowNotice: ShellL10n.string("A saved tab already belongs to another window."))
  }

  func canReloadTab(_ id: UUID) -> Bool {
    guard !isClosed, !runtime.isQuitting else { return false }
    if shownTabs.contains(id) { return true }
    guard let store else { return false }
    if let space = store.session.spaces.first(where: { $0.tabs.contains(where: { $0.id == id }) }),
      let tab = space.tabs.first(where: { $0.id == id })
    {
      let isSelected =
        space.id == store.session.selectedSpaceID
        && (store.session.selectedPage?.tab.id == id
          || store.selectedSplit?.tabIDs.contains(id) == true)
      return TabMaterializationPolicy.decision(
        isSelected: isSelected,
        isLive: false,
        lazy: lazyPinnedTabs,
        keepAlive: tab.keepAlive) == .materialize
    }
    if let favoritePage = store.session.favoritePages.first(where: { $0.tab.id == id }) {
      let isSelected = store.session.selectedSpace.selectedFavoriteID == favoritePage.favoriteID
      return TabMaterializationPolicy.decision(
        isSelected: isSelected,
        isLive: false,
        lazy: lazyPinnedTabs,
        keepAlive: favoritePage.tab.keepAlive) == .materialize
    }
    return false
  }

  private func reloadPage(_ tab: UUID, profile: UUID, mode: PageReloadMode) -> Bool {
    guard !isClosed, !runtime.isQuitting, store?.session.profileID(forTabID: tab) == profile
    else { return false }
    if let page = webKitTabs.page(tab) {
      page.reload(bypassingCache: mode == .bypassingCache)
      return true
    }
    if let page = nativeFileTabs.page(tab) {
      page.reload()
      nativeFilePageChanged(page)
      return true
    }
    guard ensureLiveWindow() else { return false }
    if liveTabs.contains(tab) {
      // The first reload of a user page needs to install its host-and-port allowance.
      // Further reloads can use the native reload path on the same handle.
      if mode != .newRenderer, case .existing(let url) = tabEngines[tab]?.localPage,
        store?.session.page(forTabID: tab)?.tab.url == url
      {
        return navigateIsolatedPage(tab, to: url)
      }
      if pages[tab]?.loading == true, mode == .normal,
        let destination = store?.session.page(forTabID: tab)?.tab.url,
        NavigationInput.isWebURL(destination) || destination.absoluteString == "about:blank"
      {
        let restarted = Self.restartPendingNavigation(
          stop: {
            self.runtime.stopTabID(tab.uuidString, profileID: profile.uuidString)
          },
          navigate: {
            self.runtime.navigateTabID(
              tab.uuidString, profileID: profile.uuidString, windowID: self.windowID,
              url: destination.absoluteString)
          })
        if restarted { tabsClosingChromiumNewTab.remove(tab) }
        return restarted
      }
      if mode == .newRenderer {
        // A temporary page would be gone once its document closes, so it is never restarted.
        if let url = store?.session.page(forTabID: tab)?.tab.url,
          NavigationInput.isTemporaryPageURL(url)
        {
          return false
        }
        // Engine reload only accepts normal and bypass-cache. Closing the
        // native document and opening this same tab releases the renderer
        // without dropping the session entry or its site data.
        if lastActivatedTabID == tab { lastActivatedTabID = nil }
        tabsClosingChromiumNewTab.remove(tab)
        forgetOverriddenMute(tab)
        tabsRestartingRenderer.insert(tab)
        tabsAwaitingReload.insert(tab)
        runtime.closeTabID(tab.uuidString)
        return true
      }
      if runtime.reloadTabID(
        tab.uuidString, profileID: profile.uuidString, mode: mode.engineMode)
      {
        tabsClosingChromiumNewTab.remove(tab)
        return true
      }
      // WebContentsDestroyed unbinds the document immediately and posts the
      // closed event later. Reload in that gap still sees a live tab and the
      // native call fails. Recreate once the close event drops the stale target.
      guard store?.rendererFailures[tab] != nil else { return false }
      tabsClosingChromiumNewTab.remove(tab)
      return recreateAfterRejectedReload(tab)
    }
    let opened = openRetainedDocument(tab, profile: profile)
    if opened { tabsClosingChromiumNewTab.remove(tab) }
    return opened
  }

  static func restartPendingNavigation(stop: () -> Bool, navigate: () -> Bool) -> Bool {
    guard stop() else { return false }
    return navigate()
  }

  private func recreateAfterRejectedReload(_ tab: UUID) -> Bool {
    if lastActivatedTabID == tab { lastActivatedTabID = nil }
    tabsAwaitingReload.insert(tab)
    runtime.closeTabID(tab.uuidString)
    return true
  }

  private func scheduleReloadRecreation(_ tab: UUID) {
    guard tabsAwaitingReload.remove(tab) != nil else { return }
    Task { @MainActor [weak self] in
      self?.openReplacementDocument(tab)
    }
  }

  private func openReplacementDocument(_ tab: UUID) {
    guard !isClosed, let profile = store?.session.profileID(forTabID: tab) else {
      tabsRestartingRenderer.remove(tab)
      return
    }
    _ = openRetainedDocument(tab, profile: profile)
  }

  private func openRetainedDocument(_ tab: UUID, profile: UUID) -> Bool {
    // A failed open or destroyed WebContents has no native target to reload.
    // Materialize the retained session entry again with its original identity.
    failedTabs.remove(tab)
    failedProfiles.remove(profile)
    reconcile()
    return liveTabs.contains(tab) || loadingProfiles.contains(profile)
  }

  /// Forgets what the engine said about a page that is gone.
  func forgetPage(_ id: UUID) {
    forgetClosedPage(id, keepingTab: true)
  }

  private func forgetClosedPage(_ id: UUID, keepingTab: Bool) {
    if keepingTab {
      forgetDocumentState(id)
    } else {
      forgetTabState(id)
    }
    if let prompt = store?.savePrompt, prompt.tabID == id {
      store?.dismissSavePrompt(prompt.id)
      savePromptPresenter.close()
    }
  }

  func endPage(_ id: UUID) {
    if lastActivatedTabID == id {
      self.textInputSessionGuard.endSessionForDepartingPage(
        pageView(for: id),
        in: runtime.window(forID: windowID),
        reason: "tab-close")
    }
    closesInFlight.insert(id)
    runtime.closeTabID(id.uuidString)
    closesInFlight.remove(id)
  }

  /// Places tabs after InsertDetachedTabAt releases its reentrancy guard.
  func scheduleReconcileAfterEngineCallback() {
    guard !reconcileAfterAdoption else { return }
    reconcileAfterAdoption = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.reconcileAfterAdoption = false
      if self.adoptingEngineTab {
        self.scheduleReconcileAfterEngineCallback()
        return
      }
      self.reconcile()
    }
  }

  private func discardAdoptedTabAfterEngineCallback(_ identity: String) {
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.isClosed else { return }
      self.runtime.discardTabID(identity)
    }
  }

  /// The engine had put a tab in front that is refused or stays behind. When a refused tab ends, the
  /// engine makes another one active and does not say so, and the selected page is no longer in our
  /// window.
  private func bringSelectedPageBack() {
    lastActivatedTabID = nil
    scheduleReconcileAfterEngineCallback()
  }

  private func closeChromiumNewTabAfterEngineCallback(_ id: UUID) {
    guard tabsClosingChromiumNewTab.insert(id).inserted else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.isClosed else { return }
      guard self.tabsClosingChromiumNewTab.remove(id) != nil else { return }
      guard self.store?.session.page(forTabID: id) != nil else { return }
      self.store?.closeTab(id)
    }
  }

  func reconcile() {
    guard !isClosed, !runtime.isQuitting, !reconciling, !receivingNativeSelection, let store
    else { return }
    reconciliationGeneration &+= 1
    let generation = reconciliationGeneration
    guard ensureLiveWindow() else { return }
    reconciling = true
    defer {
      reconciling = false
      drainQueuedNativeActivation()
    }
    let session = store.session
    if lastSpaceID != session.selectedSpaceID || lastTabID != session.selectedPage?.tab.id {
      reconcileExtensionPanel(for: session, store: store)
      lastSpaceID = session.selectedSpaceID
      lastTabID = session.selectedPage?.tab.id
      #if !SHAAR_APPSTORE
        if let lastTabID { showHiddenDialog(in: lastTabID) }
      #endif
    }
    let wantedTabs = Set(
      session.spaces.flatMap { $0.tabs.map(\.id) } + session.favoritePages.map { $0.tab.id })
    if let notificationNoticeTab, !store.visiblePageIDs.contains(notificationNoticeTab) {
      self.notificationNoticeTab = nil
    }
    if let noticeTabID,
      !wantedTabs.contains(noticeTabID) || !store.visiblePageIDs.contains(noticeTabID)
    {
      clearTabNotice(for: noticeTabID)
    }
    inaccessibleFiles.formIntersection(wantedTabs)
    var removedTabs = liveTabs.subtracting(wantedTabs)
    removedTabs.formUnion(webKitTabs.ids.subtracting(wantedTabs))
    removedTabs.formUnion(nativeFileTabs.ids.subtracting(wantedTabs))
    for id in tabEngines.keys where !wantedTabs.contains(id) { removedTabs.insert(id) }
    for id in favicons.keys where !wantedTabs.contains(id) { removedTabs.insert(id) }
    removedTabs.formUnion(failedTabs.subtracting(wantedTabs))
    removedTabs.formUnion(tabsMutedByUser.subtracting(wantedTabs))
    removedTabs.formUnion(tabsAwaitingWindowTransfer.subtracting(wantedTabs))
    webKitTabs.closeAll(except: wantedTabs)
    nativeFileTabs.closeAll(except: wantedTabs)
    for removed in removedTabs {
      // Space removal is already confirmed. Ignore any synchronous native close callback.
      let wasLive = liveTabs.contains(removed)
      forgetTabState(removed)
      if wasLive { runtime.discardTabID(removed.uuidString) }
    }
    let active = session.selectedSpace.profileID
    loadProfileIfNeeded(active, store: store)
    if backgroundProfilesReady {
      for profile in Set(session.spaces.map(\.profileID)) where profile != active {
        loadProfileIfNeeded(profile, store: store)
      }
    }
    let tabsElsewhere = events.router.tabIDs(outsideWindow: windowID)
    for space in session.spaces
    where loadedProfiles.contains(space.profileID) && !deletingProfiles.contains(space.profileID) {
      for tab in space.tabs
      where !failedTabs.contains(tab.id) && !windowClose.ended.contains(tab.id)
        && webKitTabs.page(tab.id) == nil && nativeFileTabs.page(tab.id) == nil
      {
        guard !tabsAwaitingProfileReassignment.contains(tab.id),
          !pageLeaves.ended.contains(tab.id)
        else { continue }
        let decision = TabMaterializationPolicy.decision(
          isSelected: space.id == session.selectedSpaceID
            && (session.selectedPage?.tab.id == tab.id
              || store.selectedSplit?.tabIDs.contains(tab.id) == true),
          isLive: liveTabs.contains(tab.id),
          lazy: lazyPinnedTabs,
          keepAlive: tab.keepAlive || tabsToOpenBehind.contains(tab.id))
        // Most saved tabs have no page yet. The engine knows nothing about them, so do not ask it.
        if decision == .deferred, !tabsElsewhere.contains(tab.id) { continue }
        let nativeOwner = runtime.windowID(forTabID: tab.id.uuidString)
        let routedOwner = events.router.tabOwnerWindowID(for: tab.id.uuidString)
        if (nativeOwner != nil && nativeOwner != windowID)
          || (routedOwner != nil && routedOwner != windowID)
        {
          waitForTransferredTabRelease(tab.id)
          continue
        }
        guard decision == .materialize else { continue }
        if !openAndBindTab(
          tab, profileID: space.profileID,
          duplicateWindowNotice: ShellL10n.string("A saved tab already belongs to another window."))
        {
          return
        }
      }
    }
    let favoritePages = Dictionary(
      uniqueKeysWithValues: session.favoritePages.map { ($0.favoriteID, $0) })
    for favorite in session.favorites
    where loadedProfiles.contains(favorite.profileID)
      && !deletingProfiles.contains(favorite.profileID)
    {
      guard let page = favoritePages[favorite.id], !failedTabs.contains(page.tab.id),
        !windowClose.ended.contains(page.tab.id), webKitTabs.page(page.tab.id) == nil,
        nativeFileTabs.page(page.tab.id) == nil
      else { continue }
      let decision = TabMaterializationPolicy.decision(
        isSelected: session.selectedSpace.selectedFavoriteID == favorite.id,
        isLive: liveTabs.contains(page.tab.id),
        lazy: lazyPinnedTabs,
        keepAlive: page.tab.keepAlive || tabsToOpenBehind.contains(page.tab.id))
      guard decision == .materialize else { continue }
      if !openAndBindTab(
        page.tab, profileID: favorite.profileID,
        duplicateWindowNotice: ShellL10n.string(
          "A saved Favorite page already belongs to another window."))
      {
        return
      }
    }
    // A background restore can fail before the user ever selects that tab.
    if notice == nil, let id = session.selectedPage?.tab.id, inaccessibleFiles.contains(id) {
      setTabNotice(
        ShellL10n.string("This file is unavailable. Choose Open File to select it again."), for: id)
    }
    let spacesWithPages = Dictionary(
      grouping: session.spaces.filter { $0.tabs.contains { liveTabs.contains($0.id) } },
      by: \.profileID)
    var lastPlacedProfile: UUID?
    for profile in loadedProfiles where !deletingProfiles.contains(profile) {
      let tabs = (spacesWithPages[profile] ?? []).flatMap(\.orderedTabs)
        .filter { liveTabs.contains($0.id) }
      let favoriteTabs = session.favorites.compactMap { favorite -> BrowserTab? in
        guard favorite.profileID == profile, let page = favoritePages[favorite.id],
          liveTabs.contains(page.tab.id)
        else { return nil }
        return page.tab
      }
      let ordered = Self.orderedTabs(tabs, favorites: favoriteTabs)
      let positions = ordered.map { NativeTabPlacement(id: $0.id, pinned: $0.isPinned) }
      // A profile with no live tab here has no engine browser in this window, so there is
      // nothing to place; the engine would refuse it with SHAAR_NOT_FOUND, once per profile
      // and window at launch.
      guard lastTabOrders[profile] != positions else { continue }
      if !positions.isEmpty {
        lastPlacedProfile = profile
        guard
          runtime.placeTabIDs(
            ordered.map { $0.id.uuidString },
            pinnedIDs: ordered.filter(\.isPinned).map { $0.id.uuidString },
            profileID: profile.uuidString, windowID: windowID)
        else { continue }
      }
      lastTabOrders[profile] = positions
    }
    // Placing tabs binds the window to that profile's native browser, which Find consults.
    // A delayed background load can do this after selection has already been reconciled.
    if let lastPlacedProfile, lastPlacedProfile != active, lastActivatedProfileID == active {
      runtime.activateProfileID(active.uuidString, windowID: windowID)
    }
    // Ask for picture-in-picture before the leaving tab is hidden. YouTube pauses
    // on hide, and a paused video is skipped. PiP confirmation, enter failure, or
    // a short fallback activates the next tab. A switch that is not leaving a playing
    // video does not wait. Re-entrant reconciles for the same target preserve the wait.
    if let previewProfile = fileViewerPane.activeProfileID {
      fileViewerPane.closeIfProfileHasNoNormalTabs(profileID: previewProfile)
    }
    store.syncHTMLFullscreen()
    webKitTabs.playback.pagesOnScreenChanged(to: store.selectedPageIDs)
    let targetVisiblePageIDs = store.visiblePageIDs
    if pictureInPictureEnterGate.updatePendingSwitch(
      for: targetVisiblePageIDs,
      perform: { [weak self] in
        self?.activateReconciledSelection(generation: generation)
      })
    {
      return
    }
    pictureInPictureEnterGate.startSwitch(target: targetVisiblePageIDs)
    handOffPictureInPicture()
    let waitingToHidePlayingVideo = pictureInPictureEnterGate.deferActivationIfRequested {
      [weak self] in
      self?.activateReconciledSelection(generation: generation)
    }
    if waitingToHidePlayingVideo { return }
    activateReconciledSelection(generation: generation)
  }

  static func orderedTabs(_ tabs: [BrowserTab], favorites: [BrowserTab]) -> [BrowserTab] {
    let partition = tabs.reduce(into: (pinned: [BrowserTab](), unpinned: [BrowserTab]())) {
      if $1.isPinned { $0.pinned.append($1) } else { $0.unpinned.append($1) }
    }
    return partition.pinned + partition.unpinned + favorites
  }

  /// Opens a tab in the native runtime, routing validated local files to `openFileTabID` and
  /// everything else to `openTabID` with no fallback between the two. Every new native document
  /// of a tab starts here, so the user's mute is set here too.
  private func openNativeTab(id: UUID, profile: UUID, url: URL) throws {
    let isolated = tabEngines[id]?.refusesLocalNetwork == true
    if NavigationInput.isLocalFileURL(url) {
      // The file-only entry point cannot install a rule before the document loads.
      guard !isolated else { throw CocoaError(.featureUnsupported) }
      try runtime.openFileTabID(
        id.uuidString, profileID: profile.uuidString, windowID: windowID,
        url: url.absoluteString)
    } else {
      // A recreated tab has a new native handle. Never give it a saved URL before the mark.
      try runtime.openTabID(
        id.uuidString, profileID: profile.uuidString, windowID: windowID,
        url: isolated ? "" : url.absoluteString)
      if isolated {
        let restoreLocal = tabEngines[id]?.localPage?.url == url
        guard refuseLocalNetwork(id),
          url.absoluteString == "about:blank"
            || (restoreLocal ? navigateIsolatedPage(id, to: url) : navigateInChromium(id, to: url))
        else {
          // A synchronous close of this blank handle must not delete the user's saved tab.
          events.router.forgetTab(id.uuidString, windowID: windowID)
          runtime.discardTabID(id.uuidString)
          throw CocoaError(.featureUnsupported)
        }
      }
    }
    restoreUserMute(id)
  }

  /// Binds and opens a tab in the native runtime. Returns `false` if the window was missing
  /// and recovery was triggered (caller should abort `reconcile()`).
  private func openAndBindTab(
    _ tab: BrowserTab, profileID: UUID, duplicateWindowNotice: String
  ) -> Bool {
    tabsToOpenBehind.remove(tab.id)
    if openInWebKitIfNeeded(tab, profileID: profileID) { return true }
    if openInNativeFileTabsIfNeeded(tab, profileID: profileID) { return true }
    guard events.router.bindTab(tab.id.uuidString, windowID: windowID) else {
      failedTabs.insert(tab.id)
      setTabNotice(duplicateWindowNotice, for: tab.id)
      return true
    }
    liveTabs.insert(tab.id)
    inaccessibleFiles.remove(tab.id)
    guard let url = store?.launchURL(for: tab) else {
      events.router.forgetTab(tab.id.uuidString, windowID: windowID)
      liveTabs.remove(tab.id)
      failedTabs.insert(tab.id)
      inaccessibleFiles.insert(tab.id)
      return true
    }
    do {
      try openNativeTab(id: tab.id, profile: profileID, url: url)
      #if !SHAAR_APPSTORE
        ZermLinkControl.shared.ducker?.noteTabOwnerAvailable(tab.id)
      #endif
      clearTabNotice(for: tab.id)
    } catch {
      store?.fileAccess.release(tab.id)
      if recoverMissingWindow() { return false }
      events.router.forgetTab(tab.id.uuidString, windowID: windowID)
      liveTabs.remove(tab.id)
      failedTabs.insert(tab.id)
      setTabNotice(ShellL10n.string("This tab could not be opened. Try reloading it."), for: tab.id)
    }
    return true
  }

  /// Applies an engine activation, or remembers it when reconcile is already on the stack.
  private func applyNativeActivation(id: UUID, profile: UUID) {
    guard !isClosed, runtime.windowID(forTabID: id.uuidString) == windowID,
      liveTabs.contains(id), store?.session.profileID(forTabID: id) == profile
    else { return }
    let isKeptBehind = tabsKeptBehind.remove(id) != nil
    #if !SHAAR_APPSTORE
      ZermLinkControl.shared.ducker?.noteTabOwnerAvailable(id)
    #endif
    // Reconciliation requests activation, whose acknowledgment comes back here.
    // An already-selected tab must not start another reconcile/activate cycle.
    // The answer for the page beside a selected WebKit page must not select it either.
    let isAnswer = tabAwaitingActivation == id
    if isAnswer { tabAwaitingActivation = nil }
    if store?.session.selectedPage?.tab.id == id
      || isAnswer && chromiumPageToShow == id
    {
      restorePagesAfterActivation(of: id)
      return
    }
    // While a window ends its pages, Chromium makes the next one active each time.
    guard windowClose.close == nil, !pageInFrontIsLeaving else { return }
    if isKeptBehind {
      bringSelectedPageBack()
      return
    }
    receivingNativeSelection = true
    let accepted: Bool
    if store?.session.favoritePages.contains(where: { $0.tab.id == id }) == true {
      accepted = store?.nativeFavoriteActivated(id, profileID: profile) ?? false
    } else {
      accepted = store?.nativeTabActivated(id, profileID: profile) ?? false
    }
    receivingNativeSelection = false
    store?.syncHTMLFullscreen()
    if !accepted {
      lastActivatedTabID = nil
    }
    drainQueuedNativeActivation()
    // Chromium is still notifying its tab strip. The model is current before
    // other saves can run, but opening/reordering tabs must wait until it unwinds.
    DispatchQueue.main.async { [weak self] in self?.reconcile() }
  }

  private func drainQueuedNativeActivation() {
    guard !reconciling, !receivingNativeSelection, let queued = queuedNativeActivation else {
      return
    }
    queuedNativeActivation = nil
    applyNativeActivation(id: queued.id, profile: queued.profile)
  }

  /// Selects the current page. Picture-in-picture may defer this until the page
  /// has been asked to enter, so a second switch cannot run inside the first one.
  private func activateReconciledSelection(generation: UInt64) {
    guard generation == reconciliationGeneration,
      !isClosed, !runtime.isQuitting, let session = store?.session
    else { return }
    let alreadyReconciling = reconciling
    reconciling = true
    defer {
      reconciling = alreadyReconciling
      if !alreadyReconciling { drainQueuedNativeActivation() }
    }
    let profileID = session.selectedSpace.profileID
    if deletingProfiles.contains(profileID) {
      if lastActivatedTabID != nil {
        runtime.clearActiveTab(inWindowID: windowID)
        lastActivatedTabID = nil
      }
      lastActivatedProfileID = nil
      lastExtensionsProfileID = nil
      return
    }
    let profileLoaded = loadedProfiles.contains(profileID)
    let profileChanged = !profileLoaded || lastActivatedProfileID != profileID
    if profileChanged {
      runtime.activateProfileID(profileID.uuidString, windowID: windowID)
      lastActivatedProfileID = profileLoaded ? profileID : nil
    }
    if let shown = chromiumPageToShow {
      let isLive = liveTabs.contains(shown)
      if isLeavingAnotherWindow(shown) {
        // Its release reconciles again. The page of this window's last tab stays until then.
        lastActivatedTabID = nil
      } else if !isLive || lastActivatedTabID != shown {
        if let departing = lastActivatedTabID, departing != shown {
          TextInputSessionGuard.shared.deactivateForTabSwitch(
            departingPageView: pageView(for: departing))
        }
        tabAwaitingActivation = shown
        wakeIfSleeping(shown)
        runtime.activateTabID(shown.uuidString)
        // Chromium can move the active WebContents to its own BrowserView while
        // processing native activation. Restore the page after that queued call.
        restorePagesAfterActivation(of: shown)
        lastActivatedTabID = isLive ? shown : nil
      }
    } else if lastActivatedTabID != nil || profileChanged {
      tabAwaitingActivation = nil
      runtime.clearActiveTab(inWindowID: windowID)
      lastActivatedTabID = nil
    }
    if profileChanged || (profileLoaded && lastExtensionsProfileID != profileID) {
      refreshExtensions()
    }
    settleHiddenMediaRequests()
    // Sync Auto-PiP visible pages when activation runs asynchronously after the PiP gate fires
    // (e.g. a profile finished loading or the user double-switched during the gate wait).
    if !alreadyReconciling {
      handOffPictureInPicture()
    }
  }

  private func ensureLiveWindow() -> Bool {
    guard runtime.isWindowOpenID(windowID) else {
      nativeWindowLost()
      return false
    }
    return true
  }

  private func recoverMissingWindow() -> Bool {
    guard !runtime.isWindowOpenID(windowID) else { return false }
    nativeWindowLost()
    return true
  }

  private func nativeWindowLost() {
    lastActivatedProfileID = nil
    lastActivatedTabID = nil
    lastExtensionsProfileID = nil
    if let onNativeWindowLost {
      onNativeWindowLost()
    } else {
      runtime.retireClosedWindowID(windowID)
      events.windowClosed(windowID, quitting: false)
    }
  }

  /// The page that Chromium has to show: the selected one, or one beside a selected WebKit page.
  /// When a tab closes, Chromium shows the next one in its own window, and that page draws nothing
  /// in this window until Shaar asks for it.
  private var chromiumPageToShow: UUID? {
    guard let store, let selected = store.session.selectedPage?.tab.id else { return nil }
    guard webKitTabs.page(selected) != nil || nativeFileTabs.page(selected) != nil else {
      return selected
    }
    let beside = store.visiblePageIDs.intersection(liveTabs)
    if let shown = lastActivatedTabID, beside.contains(shown) { return shown }
    return store.selectedSplit?.tabIDs.first(where: beside.contains)
  }

  /// Asking for a page takes the one before it out of the window, so every page of a split goes
  /// back to its place.
  func restorePagesAfterActivation(of shown: UUID) {
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.isClosed, self.chromiumPageToShow == shown, let store = self.store
      else { return }
      for id in store.visiblePageIDs.intersection(self.liveTabs) {
        guard self.runtime.windowID(forTabID: id.uuidString) == self.windowID,
          let view = self.runtime.view(forTabID: id.uuidString),
          let window = self.runtime.window(forID: self.windowID)
        else { continue }
        _ = ChromiumPageContainerView.restoreSelectedPage(view, tabID: id, in: window)
        self.takeFreeKeyboard(for: id)
      }
    }
  }

  private func loadProfileIfNeeded(_ profile: UUID, store: BrowserStore) {
    guard !deletingProfiles.contains(profile), !loadedProfiles.contains(profile),
      !loadingProfiles.contains(profile), !failedProfiles.contains(profile)
    else { return }
    loadingProfiles.insert(profile)
    runtime.loadProfileID(
      profile, httpsOnly: store.preferences.httpsOnlyChoice(for: profile)
    ) { [weak self] error in
      Task { @MainActor [weak self] in
        await self?.finishLoadingProfile(profile, error: error)
      }
    }
  }

  private func finishLoadingProfile(_ profile: UUID, error: Error?) async {
    defer { loadingProfiles.remove(profile) }
    guard !isClosed else { return }
    if error != nil {
      failedProfiles.insert(profile)
      setWindowNotice(ShellL10n.string("Could not load this profile. Try again."))
    } else {
      do {
        if let directory = store?.preferences.downloadDirectory(for: profile),
          let downloadDirectoryApplier
        {
          do {
            let acknowledged = try await downloadDirectoryApplier(profile, directory)
            if store?.preferences.downloadDirectory(for: profile) == directory {
              guard let acknowledged else { throw CocoaError(.fileWriteUnknown) }
              recordDownloadDirectoryAcknowledgement(
                acknowledged, requested: directory, for: profile)
            }
          } catch {
            if store?.preferences.downloadDirectory(for: profile) == directory { throw error }
          }
        }
        guard !isClosed, !deletingProfiles.contains(profile),
          store?.session.profiles.contains(where: { $0.id == profile }) == true
        else { return }
        loadedProfiles.insert(profile)
        onProfileLoaded?(profile)
      } catch {
        guard !isClosed else { return }
        failedProfiles.insert(profile)
        setWindowNotice(ShellL10n.string("Could not load this profile. Try again."))
      }
    }
    // Reconcile the selected tab first. A newly selected profile always bypasses the delay.
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.isClosed else { return }
      self.reconcile()
      self.scheduleDelayedRefreshes(after: [150]) { [weak self] in
        guard let self else { return }
        if !self.backgroundProfilesReady {
          self.backgroundProfilesReady = true
          self.reconcile()
        }
        self.refreshLoadedProfile(profile)
      }
    }
  }

  private func refreshLoadedProfile(_ profile: UUID) {
    guard loadedProfiles.contains(profile), !deletingProfiles.contains(profile) else { return }
    store?.library.refresh(profile, section: .bookmarks)
    store?.library.refresh(profile, section: .history)
    // Download history initializes asynchronously and can return an empty early list.
    scheduleDelayedRefreshes(after: [300, 700, 2_000]) { [weak self] in
      guard let self, self.loadedProfiles.contains(profile),
        !self.deletingProfiles.contains(profile)
      else { return }
      self.runtime.refreshDownloads(forProfileID: profile.uuidString)
    }
  }

  var pendingDelayedRefreshTaskCount: Int { delayedRefreshTasks.count }

  func receiveTabFullscreen(_ identity: String, active: Bool) {
    guard !isClosed, let id = UUID(uuidString: identity),
      runtime.windowID(forTabID: identity) == windowID
    else { return }
    if active && shouldSuppressFocusForAgent(id) {
      if let profile = store?.session.profileID(forTabID: id) {
        _ = runtime.exitFullscreen(
          forTabID: identity, windowID: windowID, profileID: profile.uuidString)
      }
      return
    }
    store?.receiveHTMLFullscreen(id, active: active)
  }

  func scheduleDelayedRefreshes(
    after delays: [Int],
    wait: @escaping @MainActor (Int) async throws -> Void = {
      try await Task.sleep(for: .milliseconds($0))
    },
    action: @escaping @MainActor () -> Void
  ) {
    let id = UUID()
    delayedRefreshTasks[id] = Task { @MainActor [weak self] in
      defer { self?.delayedRefreshTasks[id] = nil }
      for delay in delays {
        do { try await wait(delay) } catch { return }
        guard let self, !self.isClosed else { return }
        // Once Quit starts, Chromium closes its browsers and can destroy a profile before this
        // window's closed callback arrives; a late refresh would then reach that profile (#2787).
        // Skip only this step: a cancelled quit keeps the later refreshes.
        if self.runtime.isQuitting { continue }
        action()
      }
    }
  }

  private func cancelDelayedRefreshes() {
    let tasks = Array(delayedRefreshTasks.values)
    delayedRefreshTasks.removeAll()
    for task in tasks { task.cancel() }
  }

  func recordDownloadDirectoryAcknowledgement(
    _ acknowledged: URL, requested: URL, for profile: UUID
  ) {
    guard store?.preferences.downloadDirectory(for: profile) == requested else { return }
    store?.preferences.setDownloadDirectory(acknowledged, for: profile)
  }

  func refreshExtensions() {
    guard !isClosed, let profile = store?.session.selectedSpace.profileID,
      !deletingProfiles.contains(profile),
      ExtensionManagementOperation.isValidProfileID(profile.uuidString),
      loadedProfiles.contains(profile)
    else {
      lastExtensionsProfileID = nil
      if !extensions.isEmpty { extensions = [] }
      return
    }
    lastExtensionsProfileID = profile
    let next: [BrowserExtension] = runtime.extensions(forProfileID: profile.uuidString).compactMap {
      record in
      guard let id = record["id"] as? String, let name = record["name"] as? String,
        let version = record["version"] as? String
      else { return nil }
      return BrowserExtension(id: id, name: name, version: version)
    }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    if extensions != next { extensions = next }
  }

  /// Matches the exhausted download-list notice from ChromiumEngineServices.
  static var downloadListUnavailableNotice: String {
    ARCBridgeLocalizedString("Downloads could not be restored.")
  }

  func reportNotice(_ message: String) { setWindowNotice(message) }

  private func clearRecoveredDownloadListNotice() {
    guard notice == Self.downloadListUnavailableNotice else { return }
    setWindowNotice(nil)
  }

  private func setWindowNotice(_ message: String?) {
    noticeTabID = nil
    notice = message
  }

  func setTabNotice(_ message: String, for tabID: UUID) {
    noticeTabID = tabID
    notice = message
  }

  func clearTabNotice(for tabID: UUID) {
    if notificationNoticeTab == tabID { notificationNoticeTab = nil }
    guard noticeTabID == tabID else { return }
    noticeTabID = nil
    notice = nil
  }

  private func clearTabNotice() {
    notificationNoticeTab = nil
    guard noticeTabID != nil else { return }
    noticeTabID = nil
    notice = nil
  }

  func revealDownload(_ id: String, profileID: UUID, open: Bool) {
    guard let selected = store?.session.selectedSpace.profileID, selected == profileID else {
      return
    }
    guard
      let candidate = downloads.fileToOpen(
        id: id, profileID: profileID, selectedProfileID: selected),
      let directory = runtime.downloadsDirectory(forProfileID: profileID.uuidString),
      let url = Self.validatedDownloadURL(candidate, in: directory)
    else {
      downloads.fileActionFailed(profileID: profileID)
      return
    }
    if !Self.performDownloadFileAction(
      url, open: open,
      openFile: { NSWorkspace.shared.open($0) },
      revealFile: { NSWorkspace.shared.activateFileViewerSelecting([$0]) })
    {
      downloads.fileActionFailed(profileID: profileID)
    }
  }

  static func performDownloadFileAction(
    _ url: URL, open: Bool, openFile: (URL) -> Bool, revealFile: (URL) -> Void
  ) -> Bool {
    if open { return openFile(url) }
    revealFile(url)
    return true
  }

  static func validatedDownloadURL(_ candidate: URL, in directory: URL) -> URL? {
    guard candidate.isFileURL, directory.isFileURL else { return nil }
    let root = directory.resolvingSymlinksInPath().standardizedFileURL
    let file = candidate.resolvingSymlinksInPath().standardizedFileURL
    guard file.path.hasPrefix(root.path + "/"),
      let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
      values.isRegularFile == true, values.isSymbolicLink != true
    else { return nil }
    return file
  }

  func showExtensionList() {
    guard let store, store.sheet == nil else { return }
    extensionPanel = nil
    store.dismissCommand()
    refreshExtensions()
    extensionPanel = .list(
      profileID: store.session.selectedSpace.profileID,
      tabID: store.session.selectedPage?.tab.id)
  }

  func executeExtension(_ id: String) {
    guard let tab = store?.session.selectedPage?.tab.id else { return }
    extensionPanel = nil
    do { try runtime.executeExtensionID(id, tabID: tab.uuidString) } catch {
      setWindowNotice(PanelsL10n.string("Could not run the extension. Try again."))
    }
  }

  private func receivedPopup(_ payload: [String: Any]) {
    guard let store, store.sheet == nil, let id = payload["id"] as? String,
      payload["windowID"] as? String == windowID,
      let profile = (payload["profileID"] as? String).flatMap(UUID.init(uuidString:)),
      let tab = (payload["tabID"] as? String).flatMap(UUID.init(uuidString:)),
      let extensionID = payload["extensionID"] as? String, BrowserExtension.isValidID(extensionID),
      profile == store.session.selectedSpace.profileID,
      tab == store.session.selectedPage?.tab.id
    else {
      if let owner = payload["windowID"] as? String {
        runtime.closeExtensionPopup(forWindowID: owner)
      }
      return
    }
    if store.libraryDrawerSection != nil {
      store.closeLibraryDrawer()
    }
    extensionPopupSize = CGSize(width: 480, height: 560)
    extensionPanel = .popup(
      ExtensionPopupContext(
        id: id, profileID: profile, tabID: tab, extensionID: extensionID,
        name: extensions.first { $0.id == extensionID }?.name ?? ShellL10n.string("Extension")))
  }

  private func requestInstallation(_ payload: [String: Any]) {
    guard payload["windowID"] as? String == windowID, let store else {
      events.dropInstall(payload, reason: "window is not available")
      return
    }
    let kind = (payload["type"] as? String).flatMap(ExtensionInstallKind.init(rawValue:))
    guard let kind, let request = Self.installRequest(payload, kind: kind) else {
      if kind != .permissions { extensionPanel = nil }
      events.dropInstall(payload, reason: "invalid request details")
      return
    }
    if shouldHoldModalForAgent(request.tabID) {
      reportAgentPageQuestion(in: request.tabID, asking: "installing an extension")
      events.dropInstall(payload, reason: "tab is used by an agent")
      return
    }
    if isRequestFromHiddenExtensionPopup(request) {
      events.dropInstall(payload, reason: "extension popup is hidden")
      return
    }
    if kind != .permissions {
      extensionPanel = nil
    }
    if let rejection = store.consentRejection(for: .extensionInstall(request)) {
      events.dropInstall(payload, reason: rejection.rawValue)
      return
    }
    if notice == BrowserRuntimeEvents.installFailedNotice { setWindowNotice(nil) }
    store.requestInstallation(request)
  }

  private static func installRequest(
    _ payload: [String: Any], kind: ExtensionInstallKind
  ) -> ExtensionInstallRequest? {
    let permissions = payload["permissions"] as? [String]
    let hostPermissions = payload["hostPermissions"] as? [String]
    guard let id = payload["requestId"] as? String,
      let profile = (payload["profileID"] as? String).flatMap(UUID.init(uuidString:)),
      let tab = (payload["tabID"] as? String).flatMap(UUID.init(uuidString:)),
      let source = (payload["sourceURL"] as? String).flatMap(URL.init(string:)),
      let extensionID = payload["id"] as? String, let name = payload["name"] as? String,
      let version = payload["version"] as? String,
      permissions?.allSatisfy({ $0.utf8.count <= 8192 }) != false,
      hostPermissions?.allSatisfy({ $0.utf8.count <= 8192 }) != false,
      let browserExtension = BrowserExtension(id: extensionID, name: name, version: version)
    else { return nil }
    return ExtensionInstallRequest(
      id: id, profileID: profile, tabID: tab, sourceURL: source,
      browserExtension: browserExtension, kind: kind,
      permissions: ExtensionConsentPermissions.displayValues(
        permissions: permissions ?? [], hostPermissions: hostPermissions,
        complete: permissions != nil && payload["permissionsComplete"] as? Bool == true))
  }

  /// Every offer this window declines on its own ends without a user decision.
  private func requestSavePrompt(_ payload: [String: Any]) {
    guard let id = payload["id"] as? String else { return }
    let ignored = SavePromptRequest.Decision.ignore.rawValue
    guard payload["windowID"] as? String == windowID,
      let kind = (payload["prompt"] as? String).flatMap(SavePromptRequest.Kind.init(rawValue:))
    else {
      events.resolveSavePrompt(id, windowID: windowID, decision: ignored)
      return
    }
    guard savePromptKinds.contains(kind) else {
      declinedSavePromptKind = kind
      declinedSavePromptCount += 1
      events.resolveSavePrompt(id, windowID: windowID, decision: ignored)
      return
    }
    guard let store, let request = SavePromptRequest(payload: payload) else {
      events.resolveSavePrompt(id, windowID: windowID, decision: ignored)
      return
    }
    if shouldHoldModalForAgent(request.tabID) {
      events.resolveSavePrompt(id, windowID: windowID, decision: ignored)
      return
    }
    guard store.requestSavePrompt(request) else {
      events.resolveSavePrompt(id, windowID: windowID, decision: ignored)
      return
    }
    savePromptPresenter.sync(
      request: store.savePrompt,
      browserWindow: runtime.window(forID: windowID),
      forceOffscreen: !presentsNativePanels,
      onDecision: { [weak store] promptID, decision in
        store?.resolveSavePrompt(promptID, decision: decision)
      })
  }

  func requestWebsitePermission(_ payload: [String: Any]) {
    guard let id = payload["id"] as? String else { return }
    guard let store else {
      resolveMedia(id, decision: .dismiss)
      return
    }
    let knownTabs = Set(
      store.session.spaces.flatMap(\.tabs).map(\.id) + store.session.favoritePages.map(\.tab.id))
    let outstanding = Set((store.websitePermissionRequests + hiddenMediaRequests).map(\.id))
      .union(inFlightPermissionLookups.keys).union(waitsForMacOS.keys)
    let request: WebsitePermissionRequest
    switch WebsitePermissionEvent.intake(
      from: payload, windowID: windowID, outstandingIDs: outstanding, knownTabs: knownTabs)
    {
    case .ignoreDuplicate:
      return
    case .deny:
      resolveMedia(id, decision: .dismiss)
      setWindowNotice(
        ShellL10n.string(
          "This permission request is unavailable for the current page and profile."))
      return
    case .show(let shown):
      request = shown
    }
    if request.matches(store.session) { extensionPanel = nil }
    guard !tabsClosingChromiumNewTab.contains(request.tabID) else {
      resolveMedia(id, decision: .dismiss)
      return
    }
    decideWebsitePermission(request, in: store)
  }

  /// True when the request has to wait until its tab is in front of the user.
  private func keepsHidden(_ request: WebsitePermissionRequest, in store: BrowserStore) -> Bool {
    guard request.stays(in: store.session) else { return false }
    if !request.matches(store.session) {
      if isUsedByAgent(request.tabID) {
        noteAgentPageQuestion(in: request.tabID, asking: "site permissions")
      }
      hiddenMediaRequests.append(request)
      return true
    }
    if shouldHoldModalForAgent(request.tabID) {
      noteAgentPageQuestion(in: request.tabID, asking: "site permissions")
      hiddenMediaRequests.append(request)
      return true
    }
    return false
  }

  /// Decides what waited for the tab in front, and ends what waits for a tab that left.
  func settleHiddenMediaRequests() {
    guard let store else { return }
    let shown = hiddenMediaRequests.filter {
      $0.matches(store.session) && !shouldHoldModalForAgent($0.tabID)
    }
    let left = hiddenMediaRequests.filter { !$0.stays(in: store.session) }
    let settled = Set((shown + left).map(\.id))
    hiddenMediaRequests.removeAll { settled.contains($0.id) }
    for request in left {
      if !Self.usesSavedMediaSiteSettings(request),
        store.session.page(forTabID: request.tabID) == nil
      {
        // Chromium ends the prompt with its document. Sending Dismiss before teardown would
        // count an unseen question toward the site's automatic block.
        _ = events.router.consume(.media, id: request.id, windowID: windowID)
      } else {
        resolveMedia(request.id, decision: .dismiss)
      }
    }
    for request in shown { decideWebsitePermission(request, in: store) }
  }

  private func decideWebsitePermission(
    _ request: WebsitePermissionRequest, in store: BrowserStore
  ) {
    if keepsHidden(request, in: store) { return }
    let id = request.id
    if isAlreadyBlockedInSession(request, isPrivate: store.isPrivate) {
      resolveMedia(id, decision: .block)
      return
    }
    if isAlreadyApprovedInSession(request, isPrivate: store.isPrivate) {
      resolveMedia(id, decision: .allow, devices: store.grantedMediaDevices(for: request))
      return
    }
    if !store.isPrivate && Self.usesSavedMediaSiteSettings(request),
      let topOrigin = request.pageOrigin
    {
      guard request.matches(store.session), store.rendererFailures[request.tabID] == nil else {
        resolveMedia(id, decision: .dismiss)
        setWindowNotice(
          ShellL10n.string(
            "This permission request is unavailable for the current page and profile."))
        return
      }
      let documentID = pages[request.tabID]?.documentID
      resolveWithSavedMediaSiteSettings(request, topOrigin: topOrigin, documentID: documentID)
      return
    }
    presentWebsitePermissionRequest(request, in: store)
  }

  private func resolveWithSavedMediaSiteSettings(
    _ request: WebsitePermissionRequest, topOrigin: String, documentID: UUID?,
    retried: Bool = false
  ) {
    let id = request.id
    let revision = siteSettingsRevision
    inFlightPermissionLookups[id] = request.tabID
    runtime.siteSettings(forOrigin: topOrigin, profileID: request.profileID.uuidString) {
      [weak self] settings, _ in
      guard let self, !self.isClosed, self.inFlightPermissionLookups.removeValue(forKey: id) != nil,
        let store = self.store
      else { return }
      if self.keepsHidden(request, in: store) { return }
      guard !self.tabsClosingChromiumNewTab.contains(request.tabID),
        request.matches(store.session), store.rendererFailures[request.tabID] == nil,
        self.pages[request.tabID]?.documentID == documentID
      else {
        self.resolveMedia(id, decision: .dismiss)
        return
      }
      if self.siteSettingsRevision != revision {
        if !retried {
          self.resolveWithSavedMediaSiteSettings(
            request, topOrigin: topOrigin, documentID: documentID, retried: true)
        } else {
          self.presentWebsitePermissionRequest(request, in: store)
        }
        return
      }
      if self.isAlreadyBlockedInSession(request, isPrivate: store.isPrivate) {
        self.resolveMedia(id, decision: .block)
        return
      }
      if self.isAlreadyApprovedInSession(request, isPrivate: store.isPrivate) {
        self.resolveMedia(
          id, decision: .allow,
          devices: store.grantedMediaDevices(for: request))
        return
      }
      if let savedDecision = Self.savedMediaPermissionDecision(for: request, in: settings) {
        if savedDecision {
          for kind in request.kinds {
            if let key = self.permissionKey(request, kind: kind, isPrivate: store.isPrivate) {
              self.approvedSessionPermissions.insert(key)
              self.blockedSessionPermissions.remove(key)
            }
          }
          self.resolveMedia(
            id, decision: .allow,
            devices: store.grantedMediaDevices(for: request))
        } else {
          for kind in request.kinds {
            if let key = self.permissionKey(request, kind: kind, isPrivate: store.isPrivate) {
              self.blockedSessionPermissions.insert(key)
              self.approvedSessionPermissions.remove(key)
            }
          }
          self.resolveMedia(id, decision: .block)
        }
        return
      }
      self.presentWebsitePermissionRequest(request, in: store)
    }
  }

  private static func usesSavedMediaSiteSettings(_ request: WebsitePermissionRequest) -> Bool {
    !request.kinds.isEmpty && request.kinds.allSatisfy { $0 == .camera || $0 == .microphone }
  }

  private static func savedMediaPermissionDecision(
    for request: WebsitePermissionRequest, in settings: [String: [AnyHashable: Any]]?
  ) -> Bool? {
    guard let settings, !request.kinds.isEmpty else { return nil }
    let values = request.kinds.map { settings[$0.rawValue]?["value"] as? String }
    if values.contains("block") { return false }
    guard request.isSameOriginWithPage else { return nil }
    if values.allSatisfy({ $0 == "allow" }) { return true }
    return nil
  }

  private func presentWebsitePermissionRequest(
    _ request: WebsitePermissionRequest, in store: BrowserStore
  ) {
    if let frameID = request.frameID, !request.isBoundToDocument {
      store.rememberPermissionFrame(
        request.tabID, frameID: frameID, origin: request.requestingOrigin)
    }
    pendingPermissionRequests[request.id] = request
    guard store.requestWebsitePermission(request) else {
      pendingPermissionRequests.removeValue(forKey: request.id)
      store.forgetPermissionFrame(request.tabID, matching: request.frameID)
      resolveMedia(request.id, decision: .dismiss)
      setWindowNotice(
        ShellL10n.string(
          "This permission request is unavailable for the current page and profile."))
      return
    }
  }

  private func permissionKey(
    _ request: WebsitePermissionRequest, kind: WebsitePermissionKind, isPrivate: Bool
  ) -> ApprovedPermissionKey? {
    guard request.isSameOriginWithPage, let origin = request.pageOrigin else { return nil }
    return ApprovedPermissionKey(
      profileID: request.profileID,
      origin: origin,
      kind: kind,
      privateTabID: isPrivate ? request.tabID : nil)
  }

  private func isAlreadyApprovedInSession(
    _ request: WebsitePermissionRequest, isPrivate: Bool
  ) -> Bool {
    guard request.isSameOriginWithPage, !request.kinds.isEmpty else { return false }
    return request.kinds.allSatisfy { kind in
      guard let key = permissionKey(request, kind: kind, isPrivate: isPrivate) else {
        return false
      }
      return approvedSessionPermissions.contains(key)
    }
  }

  func clearApprovedSessionPermissions(
    forProfileID profileID: UUID, origin: String? = nil, kind: WebsitePermissionKind? = nil
  ) {
    siteSettingsRevision &+= 1
    approvedSessionPermissions = approvedSessionPermissions.filter { key in
      guard key.profileID == profileID, key.privateTabID == nil else { return true }
      if let origin, key.origin != origin { return true }
      if let kind, key.kind != kind { return true }
      return false
    }
    blockedSessionPermissions = blockedSessionPermissions.filter { key in
      guard key.profileID == profileID, key.privateTabID == nil else { return true }
      if let origin, key.origin != origin { return true }
      if let kind, key.kind != kind { return true }
      return false
    }
  }

  private func isAlreadyBlockedInSession(
    _ request: WebsitePermissionRequest, isPrivate: Bool
  ) -> Bool {
    guard request.isSameOriginWithPage, !request.kinds.isEmpty else { return false }
    return request.kinds.contains { kind in
      guard let key = permissionKey(request, kind: kind, isPrivate: isPrivate) else {
        return false
      }
      return blockedSessionPermissions.contains(key)
    }
  }

  private func cancelNotificationWaits() {
    for wait in waitsForMacOS.values { wait.task.cancel() }
    waitsForMacOS.removeAll()
  }

  /// macOS has the last word, and drops what a page shows before that. Without its yes the page hears
  /// that nobody decided, so that it can ask again when macOS allows Shaar later.
  private func allowNotifications(_ request: WebsitePermissionRequest) {
    notificationNoticeTab = request.tabID
    waitsForMacOS[request.id]?.task.cancel()
    let task = Task { [weak self, askForMacNotifications] in
      guard !Task.isCancelled else { return }
      let isAllowed = await askForMacNotifications()
      // The page may have gone meanwhile.
      guard !Task.isCancelled, let self, !isClosed,
        waitsForMacOS.removeValue(forKey: request.id) != nil
      else { return }
      if isAllowed, notificationNoticeTab == request.tabID { notificationNoticeTab = nil }
      resolveMedia(request.id, decision: isAllowed ? .allow : .dismiss)
      if isAllowed, let store { recordApprovedWebsitePermission(request, in: store) }
    }
    waitsForMacOS[request.id] = (request.tabID, task)
  }

  private func recordApprovedWebsitePermission(
    _ request: WebsitePermissionRequest, in store: BrowserStore
  ) {
    guard request.isSameOriginWithPage, let origin = request.pageOrigin else { return }
    for kind in request.kinds {
      if let key = permissionKey(request, kind: kind, isPrivate: store.isPrivate) {
        approvedSessionPermissions.insert(key)
        blockedSessionPermissions.remove(key)
      }
      if !store.isPrivate && (kind == .camera || kind == .microphone) {
        runtime.setSiteSetting(
          kind.rawValue, value: "allow", origin: origin, profileID: request.profileID.uuidString
        ) { _ in }
      }
    }
    let matchingQueued = store.websitePermissionRequests.filter { queued in
      queued.id != request.id && isAlreadyApprovedInSession(queued, isPrivate: store.isPrivate)
    }
    for queued in matchingQueued {
      store.resolveWebsitePermission(queued.id, decision: .allow)
    }
  }

  private func recordBlockedWebsitePermission(
    _ request: WebsitePermissionRequest, in store: BrowserStore
  ) {
    guard request.isSameOriginWithPage, let origin = request.pageOrigin else { return }
    for kind in request.kinds {
      if let key = permissionKey(request, kind: kind, isPrivate: store.isPrivate) {
        blockedSessionPermissions.insert(key)
        approvedSessionPermissions.remove(key)
      }
      if !store.isPrivate && (kind == .camera || kind == .microphone) {
        runtime.setSiteSetting(
          kind.rawValue, value: "block", origin: origin, profileID: request.profileID.uuidString
        ) { _ in }
      }
    }
    let matchingQueued = store.websitePermissionRequests.filter { queued in
      queued.id != request.id && isAlreadyBlockedInSession(queued, isPrivate: store.isPrivate)
    }
    for queued in matchingQueued {
      store.resolveWebsitePermission(queued.id, decision: .block)
    }
  }

  /// Answers the engine that asked.
  private func resolveMedia(
    _ id: String, decision: WebsitePermissionDecision,
    devices: MediaDeviceChoice = MediaDeviceChoice()
  ) {
    if webKitTabs.answerPermission(id, allowed: decision.isAllowed) { return }
    events.resolveMedia(id, windowID: windowID, decision: decision, devices: devices)
  }

  private func requestExternalApp(_ payload: [String: Any]) {
    guard let id = payload["id"] as? String else { return }
    guard let request = Self.externalAppRequest(from: payload, windowID: windowID),
      let store
    else {
      events.resolveExternalApp(id, windowID: windowID, accepted: false)
      return
    }
    if shouldHoldModalForAgent(request.tabID) {
      noteAgentPageQuestion(in: request.tabID, asking: "opening an external app")
      events.resolveExternalApp(id, windowID: windowID, accepted: false)
      return
    }
    guard request.matches(store.session) else {
      events.resolveExternalApp(id, windowID: windowID, accepted: false)
      return
    }
    extensionPanel = nil
    guard store.requestExternalApp(request) else {
      events.resolveExternalApp(id, windowID: windowID, accepted: false)
      return
    }
  }

  private func applyImportedBookmarks(
    _ operations: [[String: Any]], profileID: UUID,
    completion: @escaping @MainActor (Error?) -> Void
  ) {
    BrowserImport.apply(
      operations,
      using: { [weak self] operation, done in
        guard let self else {
          done(LibraryDataError.invalidBookmarks)
          return
        }
        self.events.applyBookmarkOperation(
          operation, profileID: profileID.uuidString, completion: done)
      }, completion: completion)
  }

  static func externalAppRequest(
    from payload: [String: Any], windowID: String
  ) -> ExternalAppRequest? {
    let keys: Set<String> = [
      "id", "profileID", "tabID", "windowID", "pageURL", "scheme", "origin", "app",
    ]
    guard Set(payload.keys) == keys,
      let id = payload["id"] as? String,
      let profileID = (payload["profileID"] as? String).flatMap(UUID.init(uuidString:)),
      let tabID = (payload["tabID"] as? String).flatMap(UUID.init(uuidString:)),
      let payloadWindowID = payload["windowID"] as? String, payloadWindowID == windowID,
      let pageURL = (payload["pageURL"] as? String).flatMap(URL.init(string:)),
      let scheme = payload["scheme"] as? String,
      let rawOrigin = payload["origin"],
      let rawApplicationName = payload["app"]
    else { return nil }

    let origin: URL?
    if rawOrigin is NSNull {
      origin = nil
    } else if let value = rawOrigin as? String, let url = URL(string: value) {
      origin = url
    } else {
      return nil
    }

    let applicationName: String?
    if rawApplicationName is NSNull {
      applicationName = nil
    } else if let value = rawApplicationName as? String {
      applicationName = value
    } else {
      return nil
    }

    return ExternalAppRequest(
      id: id, profileID: profileID, tabID: tabID, pageURL: pageURL, scheme: scheme,
      requestingOrigin: origin, applicationName: applicationName, windowID: windowID)
  }
}
