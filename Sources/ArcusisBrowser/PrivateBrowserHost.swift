// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import SwiftUI

@MainActor
final class PrivateBrowserHost {
  struct Owner {
    let contextID: String
    let sourceProfileID: String
    let windowID: String
    let store: BrowserStore
    let page: PrivatePageSession
    let window: NSWindow
    let pageWindows: FullscreenPageWindows
    let htmlFullscreen: any HTMLFullscreenPresenting
    let hosting: NSHostingView<BrowserWindow?>
  }

  private let runtime: ARCChromiumRuntime
  private let keyWindow: () -> NSWindow?
  private let toggleFullScreen: (NSWindow) -> Void
  private let bringForward: (NSWindow) -> Void
  private let floatingWindowIsInUse: () -> Bool
  private let isUpdateRelaunchPending: () -> Bool
  private let sourceProfileID: () -> String?
  private let presentsWindows: Bool
  private let preferences: BrowserPreferencesStore
  private let fullscreen: (FullscreenPageWindows) -> any HTMLFullscreenPresenting
  private let showSettings: () -> Void
  private let reportError: (Error) -> Void
  /// How long the windows of a deleted profile may take to close.
  var deletionPatience: Duration = .seconds(5)
  let downloadQuestion: PrivateDownloadQuestion
  /// Read when the first private window of a profile opens. It then counts until the last one closed.
  private let keepsSiteData: () -> Bool
  private var owners: [String: Owner] = [:]
  private var contextsBySource: [String: String] = [:]
  private var windowsByContext: [String: Set<String>] = [:]
  private var pendingWindowRequests: [String: [(window: String, tab: String, url: URL?)]] = [:]
  private var contextsAwaitingRelease: Set<String> = []
  private var contextReleaseAttempts: [String: Int] = [:]
  private var contextReleaseRetryTask: Task<Void, Never>?
  private var isDetached = false

  init(
    runtime: ARCChromiumRuntime, presentsWindows: Bool = true,
    keyWindow: @escaping () -> NSWindow? = { NSApp?.keyWindow ?? NSApp?.mainWindow },
    toggleFullScreen: @escaping (NSWindow) -> Void = { $0.toggleFullScreen(nil) },
    bringForward: @escaping (NSWindow) -> Void = { $0.bringForward() },
    floatingWindowIsInUse: @escaping () -> Bool = { FloatingPageWindows.isInUse() },
    isUpdateRelaunchPending: @escaping () -> Bool = { false },
    preferences: BrowserPreferencesStore = BrowserPreferencesStore(),
    fullscreen: @escaping (FullscreenPageWindows) -> any HTMLFullscreenPresenting = { _ in
      HTMLFullscreenPresentation()
    },
    showSettings: @escaping () -> Void = {},
    reportError: @escaping (Error) -> Void = { NSApp.presentError($0) },
    downloadQuestion: PrivateDownloadQuestion? = nil,
    keepsSiteData: @escaping () -> Bool = { PrivateWindowPreferences.keepsSiteData() },
    sourceProfileID: @escaping () -> String?
  ) {
    self.runtime = runtime
    self.downloadQuestion = downloadQuestion ?? PrivateDownloadQuestion(runtime: runtime)
    self.presentsWindows = presentsWindows
    self.keyWindow = keyWindow
    self.toggleFullScreen = toggleFullScreen
    self.bringForward = bringForward
    self.floatingWindowIsInUse = floatingWindowIsInUse
    self.isUpdateRelaunchPending = isUpdateRelaunchPending
    self.preferences = preferences
    self.fullscreen = fullscreen
    self.showSettings = showSettings
    self.reportError = reportError
    self.keepsSiteData = keepsSiteData
    self.sourceProfileID = sourceProfileID
  }

  isolated deinit {
    guard !isDetached else { return }
    detach(allowingSelfRetry: false)
  }

  var activeOwner: Owner? {
    var window = keyWindow()
    while let parent = window?.sheetParent { window = parent }
    return owners.values.first {
      $0.window === window || (window != nil && $0.htmlFullscreen.pageWindow === window)
    }
  }
  var hasActiveWindow: Bool { activeOwner != nil }
  var ownedWindows: [Owner] { Array(owners.values) }
  var windowCount: Int { owners.count }

  /// Closes the windows of a profile that is being deleted. Neither a question nor a page that
  /// hangs holds them.
  func closeWindows(sourceProfileID: String) async throws {
    let ending = owners.values.filter { $0.sourceProfileID == sourceProfileID }
    for owner in ending {
      owner.page.leaveWithoutAsking()
      endWindow(owner)
    }
    let end = ContinuousClock.now + deletionPatience
    while ending.contains(where: isOpen), ContinuousClock.now < end {
      try await Task.sleep(for: .milliseconds(25))
    }
    for owner in ending where isOpen(owner) { owner.window.close() }
    guard !ending.contains(where: isOpen) else {
      throw CocoaError(
        .fileWriteUnknown,
        userInfo: [NSLocalizedDescriptionKey: "A private window could not be closed."])
    }
  }

  private func isOpen(_ owner: Owner) -> Bool { owners[owner.windowID] != nil }

  func installCallbacks() {
    runtime.onPrivateNavigationFailed = { [weak self] context, window, tab, message in
      guard let owner = self?.owner(context: context, window: window),
        owner.store.session.selectedPage?.tab.id.uuidString == tab
      else { return }
      owner.page.navigationFailed(message)
    }
    runtime.onPrivateTabChanged = {
      [weak self] context, window, tab, url, title, loading, back, forward in
      guard let owner = self?.owner(context: context, window: window),
        let id = UUID(uuidString: tab)
      else { return }
      owner.page.tabChanged(
        id, url: url, title: title, loading: loading,
        back: back, forward: forward)
    }
    runtime.onPrivateTabOpened = { [weak self] context, window, tab, url, opener, foreground in
      guard let owner = self?.owner(context: context, window: window),
        let id = UUID(uuidString: tab)
      else { return false }
      return owner.page.tabOpened(
        id, url: url, openerID: opener.flatMap(UUID.init(uuidString:)), foreground: foreground)
    }
    runtime.onPrivateTabActivationRequest = { [weak self] context, window, tab in
      guard let self, let owner = self.owner(context: context, window: window),
        let id = UUID(uuidString: tab), owner.page.showRequestedTab(id), self.presentsWindows,
        // A page can ask for its tab too. That must not take the user away from another window.
        self.floatingWindowIsInUse()
      else { return }
      self.bringForward(owner.window)
    }
    runtime.onPrivateDocumentCommitted = { [weak self] context, window, tab, sameDocument in
      guard let owner = self?.owner(context: context, window: window),
        let id = UUID(uuidString: tab)
      else { return }
      owner.page.documentCommitted(id, sameDocument: sameDocument)
      if !sameDocument { owner.store.separateFullscreen?.cancelPictureInPicture(for: id) }
    }
    runtime.onPrivateTabSelected = { [weak self] context, window, tab in
      guard let owner = self?.owner(context: context, window: window),
        let id = UUID(uuidString: tab)
      else { return }
      owner.page.tabSelected(id)
    }
    runtime.onPrivateFindResult = {
      [weak self] context, window, tab, request, count, active, final in
      guard let owner = self?.owner(context: context, window: window),
        let id = UUID(uuidString: tab), let token = UUID(uuidString: request)
      else { return }
      owner.store.receiveFindResult(
        tabID: id, requestID: token, count: Int(count), active: Int(active), final: final)
    }
    runtime.onPrivateTabClosed = { [weak self] context, window, tab in
      guard let owner = self?.owner(context: context, window: window),
        let id = UUID(uuidString: tab)
      else { return }
      owner.page.tabClosed(id)
    }
    runtime.onPrivateTabFullscreenChanged = { [weak self] context, window, tab, active in
      guard let owner = self?.owner(context: context, window: window),
        let id = UUID(uuidString: tab), let profile = UUID(uuidString: owner.sourceProfileID),
        owner.page.ownsLiveTab(id, profileID: profile)
      else { return }
      owner.store.receiveHTMLFullscreen(id, active: active)
    }
    runtime.onPrivateVideoChanged = { [weak self] context, window, tab, video in
      guard let owner = self?.owner(context: context, window: window),
        let id = UUID(uuidString: tab)
      else { return }
      guard let video else {
        owner.store.separateFullscreen?.cancelPictureInPicture(for: id)
        return
      }
      owner.store.presentFloatingVideo(video, for: id)
    }
    runtime.onPrivateTabLifecycle = {
      [weak self] context, window, tab, state, audible, capturing in
      guard let owner = self?.owner(context: context, window: window),
        let id = UUID(uuidString: tab)
      else { return }
      owner.page.applyLifecycle(id, state: state, audible: audible, capturing: capturing)
    }
    runtime.onPrivateMediaAccess = { [weak self] context, window, tab, access in
      guard let owner = self?.owner(context: context, window: window),
        let id = UUID(uuidString: tab)
      else { return }
      owner.page.noteMediaAccess(
        id, camera: access["camera"]?.boolValue ?? false,
        microphone: access["microphone"]?.boolValue ?? false,
        screen: access["screen"]?.boolValue ?? false)
    }
    runtime.onPrivatePrintRequest = { [weak self] context, window, tab, request in
      guard let owner = self?.owner(context: context, window: window),
        let tabID = UUID(uuidString: tab),
        let profileID = UUID(uuidString: request["profileID"] as? String ?? ""),
        owner.page.ownsLiveTab(tabID, profileID: profileID)
      else {
        if let id = request["id"] as? String {
          self?.runtime.resolvePrintRequestID(id, accepted: false)
        }
        return
      }
      owner.page.receivePrintRequest(request, tabID: tab)
    }
    runtime.onPrivateLeaveQuestion = { [weak self] context, window, tab, request in
      self?.receiveLeaveQuestion(request, context: context, window: window, tab: tab)
    }
    runtime.onPrivateLeaveQuestionDismissed = { [weak self] context, window, id in
      self?.owner(context: context, window: window)?.store.dismissJavaScriptDialog(id)
    }
    runtime.onPrivateWindowClosed = { [weak self] context, window in
      self?.windowClosed(context: context, window: window)
    }
  }

  private func owner(context: String, window: String) -> Owner? {
    guard let owner = owners[window], owner.contextID == context else { return nil }
    return owner
  }

  func quitCancelled() {
    for owner in owners.values { owner.page.quitCancelled() }
  }

  private func receiveLeaveQuestion(
    _ request: [String: Any], context: String, window: String, tab: String
  ) {
    downloadQuestion.hide(window: window)
    let owner = owner(context: context, window: window)
    let question = owner?.page.receiveLeaveQuestion(
      request, tabID: tab, isUpdateRelaunch: runtime.isQuitting && isUpdateRelaunchPending())
    guard let owner, question == .isShown else {
      if let id = request["id"] as? String {
        let leaves = question != .stays && JavaScriptDialogRequest.answerWhenUnseen(request)
        runtime.resolveJavaScriptDialogRequestID(id, accepted: leaves, input: nil)
      }
      return
    }
    if runtime.isQuitting, presentsWindows { bringForward(owner.window) }
  }

  func openDevToolsRequestedURL(_ request: DevToolsOpenURLRequest) {
    guard let contextID = request.contextID,
      let owner = owner(context: contextID, window: request.windowID),
      owner.page.ownsLiveTab(request.tabID, profileID: request.profileID)
    else { return }
    _ = owner.store.openDevToolsRequestedTab(
      request.url, sourceTabID: request.tabID, profileID: request.profileID)
  }

  func detach() {
    detach(allowingSelfRetry: true)
  }

  private func detach(allowingSelfRetry: Bool) {
    guard !isDetached else {
      if allowingSelfRetry { retryPendingContextReleases() }
      return
    }
    isDetached = true
    contextReleaseRetryTask?.cancel()
    contextReleaseRetryTask = nil
    runtime.onPrivateNavigationFailed = nil
    runtime.onPrivateTabChanged = nil
    runtime.onPrivateTabOpened = nil
    runtime.onPrivateTabActivationRequest = nil
    runtime.onPrivateDocumentCommitted = nil
    runtime.onPrivateTabSelected = nil
    runtime.onPrivateFindResult = nil
    runtime.onPrivateTabClosed = nil
    runtime.onPrivateTabFullscreenChanged = nil
    runtime.onPrivateVideoChanged = nil
    runtime.onPrivateTabLifecycle = nil
    runtime.onPrivateMediaAccess = nil
    runtime.onPrivatePrintRequest = nil
    runtime.onPrivateLeaveQuestion = nil
    runtime.onPrivateLeaveQuestionDismissed = nil
    runtime.onPrivateWindowClosed = nil
    for owner in owners.values { retire(owner) }
    owners.removeAll()
    if allowingSelfRetry {
      retryPendingContextReleases()
    } else {
      for context in Array(contextsAwaitingRelease) {
        let remaining = max(1, 15 - contextReleaseAttempts[context, default: 0])
        Self.retryContextRelease(context, runtime: runtime, attemptsRemaining: remaining)
      }
      contextsAwaitingRelease.removeAll()
      contextReleaseAttempts.removeAll()
    }
  }

  static func retireHostingContent<Content: View>(_ hosting: NSHostingView<Content?>) {
    hosting.rootView = nil
    hosting.layoutSubtreeIfNeeded()
    hosting.removeFromSuperview()
  }

  private func retire(_ owner: Owner) {
    owner.htmlFullscreen.detach()
    owner.pageWindows.stop()
    owner.store.onHTMLFullscreenChanged = nil
    owner.page.retireInspectors()
    owner.window.endEditing(for: nil)
    _ = owner.window.makeFirstResponder(nil)
    Self.retireHostingContent(owner.hosting)
    owner.store.onSessionChanged = nil
    owner.store.onCloseTab = nil
    owner.store.onReloadPage = nil
    owner.store.onStopPage = nil
    owner.store.onNavigatePage = nil
    owner.store.onFindRequest = nil
    owner.store.onStopFinding = nil
    owner.store.privatePage = nil
  }

  /// Opens a private window for `profile`, or for the profile in front, on `url` or a blank page.
  func openWindow(from profile: String? = nil, showing url: URL? = nil) throws {
    guard !isDetached, !runtime.isQuitting, let source = profile ?? sourceProfileID() else {
      throw WorkspaceError.invalidState
    }
    retryPendingContextReleases()
    let contextID = contextsBySource[source] ?? UUID().uuidString.uppercased()
    let windowID = UUID().uuidString.uppercased()
    let tabID = UUID().uuidString.uppercased()
    if let context = contextsBySource[source] {
      if pendingWindowRequests[context] != nil {
        pendingWindowRequests[context, default: []].append((windowID, tabID, url))
      } else {
        createWindow(context: context, source: source, window: windowID, tab: tabID, url: url)
      }
      return
    }
    contextsBySource[source] = contextID
    windowsByContext[contextID] = []
    pendingWindowRequests[contextID] = [(windowID, tabID, url)]
    let runtime = self.runtime
    runtime.keepsPrivateSiteData = keepsSiteData()
    runtime.createPrivateContextID(contextID, sourceProfileID: source) {
      [weak self, runtime] success, error in
      guard let self else {
        if success {
          Self.retryContextRelease(contextID, runtime: runtime, attemptsRemaining: 15)
        }
        return
      }
      if self.isDetached {
        self.pendingWindowRequests.removeValue(forKey: contextID)
        if self.contextsBySource[source] == contextID {
          self.contextsBySource.removeValue(forKey: source)
        }
        self.windowsByContext.removeValue(forKey: contextID)
        if success {
          self.releaseContext(contextID)
          self.retryPendingContextReleases()
        }
        return
      }
      guard success else {
        self.pendingWindowRequests.removeValue(forKey: contextID)
        if self.contextsBySource[source] == contextID {
          self.contextsBySource.removeValue(forKey: source)
        }
        self.windowsByContext.removeValue(forKey: contextID)
        if !self.runtime.isQuitting {
          self.reportError(
            error
              ?? NSError(
                domain: "org.arcusis.shaar.private-window", code: 1,
                userInfo: [
                  NSLocalizedDescriptionKey: ShellL10n.string(
                    "The private window context could not be created.")
                ]
              ))
        }
        return
      }
      guard !self.runtime.isQuitting, self.contextsBySource[source] == contextID,
        self.windowsByContext[contextID] != nil
      else {
        self.pendingWindowRequests.removeValue(forKey: contextID)
        if self.contextsBySource[source] == contextID {
          self.contextsBySource.removeValue(forKey: source)
        }
        if self.windowsByContext[contextID]?.isEmpty == true {
          self.windowsByContext.removeValue(forKey: contextID)
        }
        if self.windowsByContext[contextID] == nil {
          self.releaseContext(contextID)
        }
        return
      }
      let requests = self.pendingWindowRequests[contextID] ?? []
      for (index, request) in requests.enumerated() {
        self.pendingWindowRequests[contextID] = Array(requests.dropFirst(index + 1))
        self.createWindow(
          context: contextID, source: source, window: request.window, tab: request.tab,
          url: request.url)
      }
      self.pendingWindowRequests.removeValue(forKey: contextID)
    }
  }

  static func supportsPrivateCommand(_ command: BrowserMenuCommand) -> Bool {
    switch command {
    case .addFavorite, .bookmarkPage, .bookmarks, .exportBookmarks, .importFromBrowser, .history,
      .downloads, .extensions, .newMiniWindow, .checkForUpdates:
      false
    default: true
    }
  }

  func canPerform(_ command: BrowserMenuCommand) -> Bool {
    guard let owner = activeOwner, !runtime.isQuitting,
      Self.supportsPrivateCommand(command), owner.store.sheet == nil,
      owner.window.attachedSheet == nil
    else { return false }
    return Self.windowCanPerform(
      command, store: owner.store, pasteboard: NSPasteboard.general,
      searchEngine: preferences.searchEngine(for: owner.store.session.selectedSpace.profileID))
  }

  static func windowCanPerform(
    _ command: BrowserMenuCommand, store: BrowserStore,
    pasteboard: any PasteAndGoPasteboard = NSPasteboard.general,
    searchEngine: BrowserSearchEngine = .google
  ) -> Bool {
    return switch command {
    case .back:
      store.session.selectedPage.flatMap { store.privatePage?.pages[$0.tab.id] }?.canGoBack == true
    case .forward:
      store.session.selectedPage.flatMap { store.privatePage?.pages[$0.tab.id] }?.canGoForward
        == true
    case .closeTab: !store.commandIsOpen || store.session.selectedPage == nil
    case .developerTools, .chromiumDeveloperTools, .inspector:
      !store.commandIsOpen && store.privatePage?.inspectorTarget != nil
    case .inspectorCopy, .inspectorSource, .inspectorAgentCopy:
      store.session.selectedPage.flatMap { store.privatePage?.inspectors[$0.tab.id] }?
        .aiCopy.canCopy == true
    case .reopenClosed: store.canReopenClosedTab
    case .splitView: store.canSplitSelectedTab
    case .nextSpace, .previousSpace: store.canCycleSpace
    case .reload, .hardReload: store.canReloadCurrentPage
    case .stopLoading: store.canStopCurrentPage
    case .zoomIn, .zoomOut, .actualSize: store.session.selectedPage != nil
    case .find: store.canFindCurrentPage
    case .findNext, .findPrevious: store.pageFind?.canMove == true
    case .sharePage:
      !store.commandIsOpen && NativeBrowserHost.shareURL(for: store) != nil
    case .pasteAndGo:
      PasteAndGoCommand.destination(in: pasteboard, searchEngine: searchEngine) != nil
    case .print:
      NativeBrowserHost.printCommandIsAvailable(
        hasSelectedPage: store.session.selectedPage != nil, commandIsOpen: store.commandIsOpen,
        hasNativePrint: store.privatePage?.pageOutputRuntime?.supportsNativePrint() == true)
    case .savePage:
      SavePageCommand.isAvailable(
        pageURL: store.session.selectedPage?.tab.url, commandIsOpen: store.commandIsOpen,
        engineSupportsSavePage: store.privatePage?.pageOutputRuntime?.supportsSavePage() == true)
    default: true
    }
  }

  func perform(_ command: BrowserMenuCommand) {
    guard let owner = activeOwner, canPerform(command) else { return }
    let store = owner.store
    if owner.htmlFullscreen.endsFullscreen(
      of: store, for: command, thenRun: { [weak self] in self?.perform(command) })
    {
      return
    }
    switch command {
    case .back:
      if let id = store.session.selectedPage?.tab.id { owner.page.goBack(id) }
    case .forward:
      if let id = store.session.selectedPage?.tab.id { owner.page.goForward(id) }
    case .developerTools: owner.page.toggleChromiumDeveloperTools()
    case .chromiumDeveloperTools: owner.page.toggleChromiumDeveloperTools()
    case .inspector: owner.page.toggleInspector()
    case .inspectorCopy:
      if let target = owner.page.inspectorTarget,
        let inspector = owner.page.inspectors[target.tabID]
      {
        Task { await inspector.aiCopy.copyElement() }
      }
    case .inspectorSource:
      if let target = owner.page.inspectorTarget,
        let inspector = owner.page.inspectors[target.tabID]
      {
        Task { await inspector.sourceActions.open() }
      }
    case .inspectorAgentCopy:
      if let target = owner.page.inspectorTarget,
        let inspector = owner.page.inspectors[target.tabID]
      {
        Task { await inspector.sourceActions.copyForAgent() }
      }
    case .newTab: store.showCommand()
    case .search: store.showAddressEditor()
    case .newSpace: store.spaceEditor = .create
    case .editSpace: store.spaceEditor = .edit(store.session.selectedSpaceID)
    case .createFolder:
      store.showFolderEditor(.create(spaceID: store.session.selectedSpaceID, parentID: nil))
    case .closeTab:
      if store.session.selectedPage != nil { store.closeCurrentPage() } else { closeWindow(owner) }
    case .closeWindow: closeWindow(owner)
    case .reopenClosed: store.reopenLastClosedTab()
    case .recentlyClosed: store.showRecentlyClosed()
    case .sidebar: store.sidebarIsVisible.toggle()
    case .nextSpace: store.cycleSpace(by: 1)
    case .previousSpace: store.cycleSpace(by: -1)
    case .reload: _ = store.reloadCurrentPage()
    case .hardReload: _ = store.reloadCurrentPage(.bypassingCache)
    case .stopLoading: _ = store.stopCurrentPage()
    case .zoomIn, .zoomOut, .actualSize:
      _ = PageZoomMenuRouter.route(command, focusedTabID: store.session.selectedPage?.tab.id) {
        action, tab in
        runtime.performPrivatePageZoomAction(
          action, tabID: tab.uuidString, windowID: owner.windowID, contextID: owner.contextID)
      }
    case .sharePage:
      if let url = NativeBrowserHost.shareURL(for: store) {
        NativeBrowserHost.presentSharePicker(for: url, in: owner.window)
      }
    case .pasteAndGo:
      _ = PasteAndGoCommand.route(
        in: NSPasteboard.general, store: store,
        searchEngine: preferences.searchEngine(for: store.session.selectedSpace.profileID),
        navigate: owner.page.navigateCurrentPage(to:))
    case .print: printPage(in: owner)
    case .savePage: savePage(in: owner)
    case .find: store.showPageFind()
    case .findNext: store.movePageFind(forward: true)
    case .findPrevious: store.movePageFind(forward: false)
    case .splitView: store.splitSelectedTab()
    case .help:
      if let url = URL(string: "https://github.com/arcusis/shaar") { store.perform(.open(url)) }
    case .minimizeWindow: owner.window.performMiniaturize(nil)
    case .zoomWindow: owner.window.zoom(nil)
    case .fullScreen:
      if owner.store.isHTMLFullscreen {
        owner.store.exitHTMLFullscreen()
      } else {
        toggleFullScreen(owner.window)
      }
    case .bringAllToFront:
      for item in owners.values { item.window.orderFront(nil) }
      owner.window.makeKeyAndOrderFront(nil)
    case .settings: showSettings()
    default: break
    }
  }

  private func printPage(in owner: Owner) {
    guard presentsWindows, let id = owner.store.session.selectedPage?.tab.id else { return }
    if !owner.page.printPage(id) {
      reportPageOutputFailure(ShellL10n.string("Could not open print panel"))
    }
  }

  /// Asks where to save the selected page, then has the engine save that same tab.
  private func savePage(in owner: Owner) {
    guard presentsWindows, let tab = owner.store.session.selectedPage?.tab else { return }
    SavePageCommand.present(pageTitle: tab.title, in: owner.window) { [weak page = owner.page] in
      page?.savePage(tab.id, to: $0, format: $1) == true
    } failed: { [weak self] in
      self?.reportPageOutputFailure(SavePageCommand.failureMessage)
    }
  }

  private func reportPageOutputFailure(_ message: String) {
    reportError(
      NSError(
        domain: "com.arcusis.browser.page-output", code: 1,
        userInfo: [NSLocalizedDescriptionKey: message]))
  }

  private func createWindow(
    context: String, source: String, window: String, tab: String, url: URL?
  ) {
    guard !runtime.isQuitting, let sourceID = UUID(uuidString: source),
      let firstTabID = UUID(uuidString: tab),
      let session = try? BrowserSession.privateWindow(
        sourceProfileID: sourceID, firstTabID: firstTabID,
        firstTabTitle: ShellL10n.string("New tab"))
    else { return }
    do {
      try runtime.createPrivateWindowID(
        window, contextID: context, tabID: tab,
        url: "about:blank")
    } catch {
      releaseEmptyContext(context, source: source)
      return
    }
    guard let nativeWindow = runtime.window(forPrivateWindowID: window, contextID: context),
      let container = runtime.hostView(forPrivateWindowID: window, contextID: context)
    else {
      runtime.closePrivateWindowID(window, contextID: context) { [weak self] _ in
        // The runtime may report that the window is already gone. Either way this
        // host never acquired it, so release the context if no other owner needs it.
        self?.releaseEmptyContext(context, source: source)
      }
      return
    }
    nativeWindow.title = ProductIdentity.name
    nativeWindow.isRestorable = false
    nativeWindow.titleVisibility = .hidden
    nativeWindow.titlebarAppearsTransparent = true
    nativeWindow.styleMask.insert(.fullSizeContentView)
    nativeWindow.isMovable = true
    nativeWindow.minSize = NSSize(width: 760, height: 520)
    nativeWindow.setFrame(
      NativeWindowPlacement.frame(
        saved: nil, source: nil, screens: NSScreen.screens.map(\.visibleFrame)),
      display: false)
    let store = BrowserStore(privateSession: session)
    store.usePreferences(preferences)
    store.mediaDevices = MediaDeviceCatalog.forEngine(runtime)
    let page = PrivatePageSession(
      runtime: runtime, contextID: context, windowID: window,
      firstTabID: firstTabID, store: store)
    let hosting = NSHostingView<BrowserWindow?>(rootView: BrowserWindow(store: store))
    hosting.frame = container.bounds
    hosting.autoresizingMask = [.width, .height]
    container.addSubview(hosting)
    let pageWindows = FullscreenPageWindows(store: store, page: page)
    let owner = Owner(
      contextID: context, sourceProfileID: source, windowID: window,
      store: store, page: page, window: nativeWindow,
      pageWindows: pageWindows, htmlFullscreen: fullscreen(pageWindows),
      hosting: hosting)
    owners[window] = owner
    windowsByContext[context, default: []].insert(window)
    page.onLastPageCloses = { [weak self] close in
      guard let self, let owner = self.owners[window] else { return }
      self.whenDownloadsMayEnd(with: owner, close)
    }
    // A page that closes itself is gone, and its downloads with it. There is nothing left to ask.
    page.onEmpty = { [weak self] in
      guard let self, let owner = self.owners[window] else { return }
      self.endWindow(owner)
    }
    store.launcherActions = LauncherActions(
      available: { [weak self] in self?.launcherCommands(window: window) ?? [] },
      run: { [weak self] name in self?.performLauncherCommand(name, window: window) })
    if presentsWindows {
      owner.htmlFullscreen.attach(to: nativeWindow)
      owner.htmlFullscreen.onCloseRequest = { [weak self] in
        guard let self, let owner = self.owners[window] else { return }
        self.closeWindow(owner)
      }
      store.bindHTMLFullscreen(owner.htmlFullscreen)
      nativeWindow.makeKeyAndOrderFront(nil)
    }
    if let url { _ = page.navigate(firstTabID, to: url) }
  }

  private func launcherCommands(window: String) -> [LauncherCommand] {
    guard owners[window] != nil else { return [] }
    return LauncherCommands.catalog.filter {
      guard let command = BrowserMenuCommand(rawValue: $0.id) else { return false }
      // Print and Save Page belong to the menus, as in every other window.
      return Self.supportsPrivateCommand(command) && ![.print, .savePage].contains(command)
    }
  }

  private func performLauncherCommand(_ name: String, window: String) {
    guard let command = BrowserMenuCommand(rawValue: name), owners[window] != nil,
      Self.supportsPrivateCommand(command)
    else { return }
    if activeOwner?.windowID == window { perform(command) }
  }

  /// Asks about running downloads before any page ends.
  private func closeWindow(_ owner: Owner) {
    whenDownloadsMayEnd(with: owner) { [weak self] in self?.endWindow(owner) }
  }

  /// How many downloads of private windows would end with the app.
  func countDownloads(_ answer: @escaping (Int) -> Void) {
    downloadQuestion.count(in: Array(windowsByContext.keys), answer: answer)
  }

  private func whenDownloadsMayEnd(with owner: Owner, _ close: @escaping () -> Void) {
    guard owner.page.windowClose.close == nil, !runtime.isQuitting, isLastOfItsContext(owner)
    else { return close() }
    // Not on the window of a page in fullscreen, which can go away under the question.
    downloadQuestion.whenDownloadsMayEnd(
      context: owner.contextID, window: owner.windowID, in: owner.window
    ) { [weak self] in
      if self?.isOpen(owner) == true { close() }
    }
  }

  /// The downloads go on in another private window of the profile, but not in one that closes too.
  private func isLastOfItsContext(_ owner: Owner) -> Bool {
    !owners.values.contains {
      $0.contextID == owner.contextID && $0.windowID != owner.windowID
        && !$0.page.isEnding
    }
  }

  private func endWindow(_ owner: Owner) {
    owner.page.closeWindow { [runtime, page = owner.page] in
      runtime.closePrivateWindowID(owner.windowID, contextID: owner.contextID) { closed in
        if !closed { page.keepWindow() }
      }
      return true
    }
  }

  private func releaseEmptyContext(_ context: String, source: String) {
    guard pendingWindowRequests[context]?.isEmpty != false,
      windowsByContext[context]?.isEmpty == true,
      contextsBySource[source] == context
    else { return }
    windowsByContext.removeValue(forKey: context)
    contextsBySource.removeValue(forKey: source)
    releaseContext(context)
  }

  private func windowClosed(context: String, window: String) {
    guard let owner = owner(context: context, window: window) else { return }
    owners.removeValue(forKey: window)
    downloadQuestion.withdraw(window: window)
    retire(owner)
    windowsByContext[context]?.remove(window)
    if windowsByContext[context]?.isEmpty == true {
      windowsByContext.removeValue(forKey: context)
      // All close paths, including AppKit's timeout and profile deletion, meet here.
      // Until the last window actually closes, a page can still keep its downloads.
      runtime.cancelDownloads(inPrivateContextID: context)
      if contextsBySource[owner.sourceProfileID] == context {
        contextsBySource.removeValue(forKey: owner.sourceProfileID)
      }
      releaseContext(context)
    }
  }

  private func retryPendingContextReleases() {
    for context in Array(contextsAwaitingRelease) { releaseContext(context) }
  }

  private static func retryContextRelease(
    _ context: String, runtime: ARCChromiumRuntime, attemptsRemaining: Int
  ) {
    guard !runtime.isQuitting, attemptsRemaining > 0 else { return }
    guard !runtime.releasePrivateContextID(context) else { return }
    Task { @MainActor in
      do { try await Task.sleep(for: .seconds(1)) } catch { return }
      retryContextRelease(context, runtime: runtime, attemptsRemaining: attemptsRemaining - 1)
    }
  }

  private func releaseContext(_ context: String) {
    if runtime.releasePrivateContextID(context) {
      contextsAwaitingRelease.remove(context)
      contextReleaseAttempts[context] = nil
      if contextsAwaitingRelease.isEmpty {
        contextReleaseRetryTask?.cancel()
        contextReleaseRetryTask = nil
      }
    } else {
      contextsAwaitingRelease.insert(context)
      let attempts = contextReleaseAttempts[context, default: 0] + 1
      contextReleaseAttempts[context] = attempts
      if attempts <= 15 { scheduleContextReleaseRetry() }
    }
  }

  private func scheduleContextReleaseRetry() {
    guard !runtime.isQuitting, !contextsAwaitingRelease.isEmpty,
      contextReleaseRetryTask == nil
    else { return }
    contextReleaseRetryTask = Task { @MainActor in
      do {
        try await Task.sleep(for: .seconds(1))
      } catch {
        return
      }
      self.contextReleaseRetryTask = nil
      self.retryPendingContextReleases()
    }
  }
}
