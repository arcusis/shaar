// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import Observation
import os

struct ManagedSessionSaveResult {
  let session: BrowserSession
  let notice: String?
}

struct SpaceRemovalImpact {
  let tabs: Int
  let windows: Int
  var favoritePages: Int = 0
  var tabDescription: String { ShellL10n.plural("%d tabs", count: tabs) }

  private var favoriteImpact: String {
    guard favoritePages > 0 else { return "" }
    return ShellL10n.format(
      " and %@",
      arguments: [.string(ShellL10n.plural("%d Favorite pages", count: favoritePages))])
  }

  var message: String {
    windows > 1
      ? ShellL10n.format(
        "This space will be deleted from all %@, closing %@%@. Its profile is kept.",
        arguments: [
          .string(ShellL10n.plural("%d windows", count: windows)), .string(tabDescription),
          .string(favoriteImpact),
        ])
      : ShellL10n.format(
        "Tabs in this space will close%@. Its profile is kept.",
        arguments: [.string(favoriteImpact)])
  }
}

@MainActor @Observable
final class BrowserStore {
  var session: BrowserSession {
    didSet {
      if managedSave != nil {
        pendingManagedSelectionChange = pendingManagedSelectionChange ?? oldValue
      } else {
        dismissSavePromptIfSelectionLeft(oldValue)
      }
      updateHistoryPage(after: oldValue)
    }
  }
  private(set) var isPrivate = false
  /// A private window ends with all its pages, so it has no pinned tabs and no Favorites.
  var keepsPages: Bool { !isPrivate }
  /// The History page of this window. It keeps its row in the sidebar until it is closed.
  var historyPage: HistoryPageModel?
  /// Whether the History page is in front of the tabs.
  var showsHistoryPage = false
  @ObservationIgnored var historyCommands: HistoryCommands?
  var permissionFrames: [UUID: String] = [:]
  /// Tabs Chromium has discarded. Frozen tabs still hold memory, so they are not listed here.
  /// Not saved with the session.
  private(set) var sleepingTabIDs: Set<UUID> = []
  var permissionFrameOrigins: [UUID: URL] = [:]
  var privatePage: PrivatePageSession?
  var splitTabRecency: [UUID] = []
  /// The last press on a Split View pane, which may still wait to select it. A new one replaces it.
  @ObservationIgnored weak var splitPanePress: MouseReleaseWait? {
    didSet { if oldValue !== splitPanePress { oldValue?.cancel() } }
  }
  var pendingSplitPlacement: SplitPlacement?
  var sidebarDrag: SidebarTransfer?
  var tabDrag: TabDrag?
  @ObservationIgnored var sidebarDragCleanupTask: Task<Void, Never>?
  @ObservationIgnored var tabDragCleanupTask: Task<Void, Never>?
  /// Grace after the mouse button comes up before a drag is cleared.
  /// Tests replace this; the production default stays 300 milliseconds.
  @ObservationIgnored var dragCleanupDelay: Duration = .milliseconds(300)
  let dragSessionID = UUID()
  let library = BrowserLibraryModel()
  private(set) var sidebarNotice: String?
  private(set) var toast: String?
  @ObservationIgnored private var toastGeneration = 0
  @ObservationIgnored private(set) var toastTask: Task<Void, Never>?
  /// Auto-dismiss delay for transient window toasts; tests may shorten this.
  @ObservationIgnored var toastDuration: Duration = .milliseconds(1800)

  func showToast(_ message: String) {
    toastGeneration += 1
    let generation = toastGeneration
    toastTask?.cancel()
    toast = message
    let duration = toastDuration
    toastTask = Task { [weak self] in
      do { try await Task.sleep(for: duration) } catch { return }
      guard !Task.isCancelled, let self, self.toastGeneration == generation else { return }
      self.toast = nil
      self.toastTask = nil
    }
  }

  func dismissToast() {
    toastGeneration += 1
    toastTask?.cancel()
    toastTask = nil
    toast = nil
  }
  var commandIsOpen = false {
    didSet {
      if commandIsOpen && !oldValue {
        commandFocusRequest = UUID()
        if !isPrivate {
          library.refreshIfDirty(session.selectedSpace.profileID, section: .history)
        }
      }
    }
  }
  private(set) var commandFocusRequest = UUID() {
    didSet { earlyKeys.start(for: .commandPanel) }
  }
  @ObservationIgnored let earlyKeys = EarlyKeys()

  /// A tab was chosen while another Space was in front. Each time counts, also for a tab that was
  /// the selected one of its Space already.
  struct TabArrival: Equatable {
    let spaceID: UUID
    private let id = UUID()
  }
  private(set) var tabArrival: TabArrival?

  var commandQuery = "" {
    didSet {
      if let keyword = commandProviderKeyword,
        !commandQuery.lowercased().hasPrefix(keyword + " ")
      {
        commandProviderKeyword = nil
      }
      resetCommandSelection()
    }
  }
  private(set) var commandProviderKeyword: String?
  var commandEditsCurrentURL = false
  private(set) var commandSelectedRow = CommandSelection()
  var commandFilter: CommandFilter? {
    didSet {
      if commandFilter != .actions { commandProviderKeyword = nil }
      resetCommandSelection()
    }
  }
  var sidebarIsVisible = true
  @ObservationIgnored private var htmlFullscreenTabs: Set<UUID> = []
  @ObservationIgnored var onHTMLFullscreenChanged: ((Bool) -> Void)?
  private(set) var htmlFullscreenTabID: UUID?
  private(set) var htmlFullscreenPresented = false
  var isHTMLFullscreen: Bool { htmlFullscreenTabID != nil }
  /// The page in fullscreen covers this window, so its sidebar and toolbar are hidden.
  private(set) var htmlFullscreenFillsWindow = false
  /// The tab whose page is in a fullscreen window of its own.
  private(set) var pageWindowTabID: UUID?
  @ObservationIgnored private weak var fullscreenPresentation: (any HTMLFullscreenPresenting)?
  /// The window that shows the page while it is not in this one.
  var fullscreenPageWindow: NSWindow? { fullscreenPresentation?.pageWindow }
  /// macOS is animating this window into or out of native fullscreen.
  var isFullscreenTransitioning: Bool { fullscreenPresentation?.transitioning ?? false }

  func bindHTMLFullscreen(_ presentation: any HTMLFullscreenPresenting) {
    onHTMLFullscreenChanged = { [weak presentation] in presentation?.request($0) }
    presentation.onDismiss = { [weak self] in self?.exitHTMLFullscreen() }
    presentation.onPresented = { [weak self] in self?.htmlFullscreenPresented = true }
    presentation.onPlacementChanged = { [weak self] in self?.updateFullscreenPlacement() }
    presentation.onLeft = { [weak self] in self?.engine?.handOffPictureInPicture() }
    fullscreenPresentation = presentation
    presentation.onTransitionEnded = { [weak self] in
      self?.engine?.fullscreenTransitionEnded()
    }
  }

  private func updateFullscreenPlacement() {
    htmlFullscreenFillsWindow =
      isHTMLFullscreen && fullscreenPresentation?.fillsBrowserWindow != false
    pageWindowTabID = fullscreenPresentation?.pageWindowTabID
  }

  func receiveHTMLFullscreen(_ id: UUID, active: Bool) {
    if active {
      if session.selectedPage?.tab.id != id {
        // A page can ask on mouse down. The click selects its pane only when the button is up.
        guard !isHTMLFullscreen, selectedSplit?.tabIDs.contains(id) == true else { return }
        focusSplitTab(id)
      }
      htmlFullscreenTabs.insert(id)
    } else {
      guard htmlFullscreenTabs.remove(id) != nil else { return }
    }
    syncHTMLFullscreen()
  }

  func syncHTMLFullscreen() {
    let selected = session.selectedPage?.tab.id
    let current = selected.flatMap { htmlFullscreenTabs.contains($0) ? $0 : nil }
    guard current != htmlFullscreenTabID else { return }
    htmlFullscreenTabID = current
    htmlFullscreenPresented = false
    updateFullscreenPlacement()
    onHTMLFullscreenChanged?(current != nil)
  }

  /// Restore trusted chrome immediately, even if the document ignores the exit request.
  func exitHTMLFullscreen() {
    guard let id = htmlFullscreenTabID else { return }
    let wasSelected = session.selectedPage?.tab.id == id
    let profileID = session.profileID(forTabID: id)
    let page = privatePage
    let owner = engine
    receiveHTMLFullscreen(id, active: false)
    // Restoring chrome can synchronously change selection or tear down the owner.
    guard wasSelected, session.selectedPage?.tab.id == id, !isHTMLFullscreen, let profileID,
      session.profileID(forTabID: id) == profileID
    else { return }
    if isPrivate {
      guard let page, privatePage === page, page.store === self,
        page.ownsLiveTab(id, profileID: profileID)
      else { return }
      _ = page.runtime.exitFullscreen(
        forPrivateTabID: id.uuidString, windowID: page.windowID, contextID: page.contextID)
    } else if let owner, engine === owner, owner.store === self, !owner.isClosed,
      owner.liveTabs.contains(id), !owner.events.router.isWindowClosing(owner.windowID),
      owner.runtime.windowID(forTabID: id.uuidString) == owner.windowID,
      owner.runtime.profileID(forTabID: id.uuidString).flatMap(UUID.init(uuidString:)) == profileID
    {
      _ = owner.runtime.exitFullscreen(
        forTabID: id.uuidString, windowID: owner.windowID, profileID: profileID.uuidString)
    }
  }

  private(set) var pageFind: PageFindState?
  private(set) var rendererFailures: [UUID: RendererFailure] = [:]
  @ObservationIgnored var requestedTabCloses: Set<UUID> = []
  @ObservationIgnored private var isClosingTabGroup = false
  @ObservationIgnored private var tabGroupNeedsSave = false
  var sheet: BrowserSheet? {
    didSet {
      if sheet != nil { closeLibraryDrawer() }
    }
  }
  private(set) var libraryDrawerSection: LibraryDrawerSection?
  private(set) var libraryDrawerProfileID: UUID?
  var spaceEditorFocus: SpaceEditorFocus = .name
  /// Space a menu asked to delete; the window shows the confirmation.
  var spacePendingDeletion: UUID?
  /// Space a menu asked to give a new profile; the window shows the name prompt.
  var spaceEditor: SpaceEditorRoute? {
    get {
      if case .space(let route) = sheet { return route }
      return nil
    }
    set {
      if sheet?.isConsent == true { return }
      if newValue != nil {
        dismissCommand()
        dismissPageFind()
      }
      sheet = newValue.map(BrowserSheet.space)
    }
  }
  var consentRequests: [BrowserSheet] = []
  var desktopCaptureSources: [String: Set<String>] = [:]
  private(set) var storageNotice: String?
  var sessionRecoveryBackup: WorkspaceFile.SessionBackup?
  @ObservationIgnored var onRestoreSessionBackup: ((WorkspaceFile.SessionBackup) -> Void)?
  @ObservationIgnored var onDismissSessionRecovery: (() -> Void)?

  @ObservationIgnored private let sessionFile: SessionFile?
  /// Nil in private windows and while the saved windows could not be read.
  @ObservationIgnored var closedTabArchive: ClosedTabArchive?
  @ObservationIgnored var preferences = BrowserPreferencesStore()
  /// The Control-Tab panel of this window and the order its tabs were last used in.
  @ObservationIgnored let tabSwitcher = TabSwitcherController()
  /// Global extensions and their browser-wide pins; nil where the engine has no extension catalog.
  @ObservationIgnored var sharedExtensions: SharedExtensionSettingsModel?
  /// Cameras and microphones for the device pickers. Unavailable until the window's engine
  /// can apply a device choice.
  @ObservationIgnored var mediaDevices = MediaDeviceCatalog.unavailable
  /// Private windows keep a site's device choice for the visit only, keyed by tab and origin.
  @ObservationIgnored var visitMediaDeviceChoices: [VisitMediaDeviceKey: MediaDeviceChoice] = [:]
  @ObservationIgnored private var managedSave: ((BrowserSession, Bool) -> ManagedSessionSaveResult)?
  @ObservationIgnored private var pendingManagedSelectionChange: BrowserSession?
  @ObservationIgnored private let snapshotScheduler = SnapshotSaveScheduler()
  @ObservationIgnored private let switchLog = OSLog(
    subsystem: "com.arcusis.browser", category: "SpaceSwitch")
  @ObservationIgnored private var maySave = true
  /// Bookmarks and access scopes for local-file tabs. Private windows never mint bookmarks.
  @ObservationIgnored var fileAccess = FileTabAccess()
  @ObservationIgnored var engine: BrowserEngine?
  @ObservationIgnored var faviconCache: FaviconCache?
  /// Maps a window-local pinned tab to the shared pin definition every window restores.
  @ObservationIgnored var sharedPinID: ((UUID) -> UUID?)?
  @ObservationIgnored var onSessionChanged: (() -> Void)?
  @ObservationIgnored var onTransferTabFromAnotherWindow:
    ((UUID, UUID, UUID, UUID, UUID?, Bool?, UUID?) -> Bool)?
  @ObservationIgnored var onCloseTab: ((UUID) -> Void)?
  @ObservationIgnored var onShowExtensionSettings: (() -> Void)?
  @ObservationIgnored var onPageStays: ((UUID) -> Void)?
  @ObservationIgnored var onLeaveQuestionShown: ((UUID) -> Void)?
  /// The host's menu commands for the launcher's Actions; nil hides Actions.
  @ObservationIgnored var launcherActions: LauncherActions?
  @ObservationIgnored private var commandSectionsCache: CommandSectionsCache?
  @ObservationIgnored var onInstallDecision: ((String, Bool) -> Void)?
  @ObservationIgnored
  var onWebsitePermissionDecision: ((String, WebsitePermissionDecision) -> Void)?
  /// The source and whether its sound is shared; without a source the person said no.
  @ObservationIgnored var onDesktopCaptureDecision: ((String, String?, Bool) -> Void)?
  /// A small window can share the tabs of the window it belongs to.
  @ObservationIgnored var storeWithMoreTabs: (() -> BrowserStore?)?
  @ObservationIgnored var onWebShareDecision: ((String, WebShareOutcome) -> Void)?
  @ObservationIgnored var onPrintDecision: ((String, Bool) -> Void)?
  @ObservationIgnored var onExternalAppDecision: ((String, Bool) -> Void)?
  @ObservationIgnored var onDeviceChooserDecision: ((DeviceChooserRequest, String?) -> Void)?
  @ObservationIgnored var onHTTPAuthDecision: ((HTTPAuthRequest, String?, String?) -> Void)?
  @ObservationIgnored var onJavaScriptDialogDecision: ((String, Bool, String?) -> Void)?
  /// Install and Relaunch in the update sheet. True when the engine quits answering every
  /// beforeunload prompt itself; false on an engine before ABI 1.23, which takes the plain answer.
  @ObservationIgnored var onInstallUpdateAnyway: (() -> Bool)?
  /// The Chromium save offer currently shown for this window. Only one is offered at a time.
  var savePrompt: SavePromptRequest?
  @ObservationIgnored var savePromptPageURL: URL?
  @ObservationIgnored var dismissingSavePrompt = false
  @ObservationIgnored var onSavePromptDecision: ((String, SavePromptRequest.Decision) -> Void)?
  @ObservationIgnored var onFindRequest: ((PageFindState, Bool) -> Bool)?
  @ObservationIgnored var onStopFinding: ((UUID) -> Void)?
  @ObservationIgnored var onNavigatePage: ((UUID, UUID, URL) -> Bool)?
  @ObservationIgnored var onReloadPage: ((UUID, UUID, PageReloadMode) -> Bool)?
  @ObservationIgnored var onStopPage: ((UUID, UUID) -> Bool)?
  /// Sends a media command to a live tab; false when the engine cannot deliver it.
  @ObservationIgnored var onMediaCommand: ((UUID, MediaCommand) -> Bool)?
  /// A site's automatic picture-in-picture setting changed for a profile.
  @ObservationIgnored var onAutomaticPictureInPictureChanged: ((String, UUID) -> Void)?
  /// Media playing in this window's tabs.
  let media = MediaPlaybackModel()
  @ObservationIgnored var onSetSpaceProfile: ((UUID, UUID) -> Bool)?
  /// Opens New Profile onboarding for a Space; nil when no host can present it.
  @ObservationIgnored var onNewProfile: ((UUID) -> Void)?
  /// Asks where to save the bookmarks of the current profile; nil when no host can ask.
  @ObservationIgnored var onExportBookmarks: (() -> Void)?
  /// What the import from another browser needs; nil when no host can do it.
  @ObservationIgnored var importGateActions: ImportGateActions?
  /// The import from another browser, while it covers the window.
  private(set) var importGate: ImportGateModel?
  @ObservationIgnored var onSpaceRemovalImpact: ((UUID) -> SpaceRemovalImpact)?
  @ObservationIgnored var presentedConsentID: String?
  @ObservationIgnored var consentShownAt: ContinuousClock.Instant?
  @ObservationIgnored var now: () -> ContinuousClock.Instant = { .now }

  /// The browsers that come through the gate. Without a way for bookmarks and history, the others
  /// would arrive with their tabs only.
  var importGateSources: [BrowserImportSource] {
    guard let importGateActions else { return [] }
    return importGateActions.makeLibrary == nil ? [.arc] : ImportGateModel.allSources
  }

  /// `source` is the browser when the person has already chosen it.
  func openImportGate(from source: BrowserImportSource? = nil) {
    guard importGate == nil, let importGateActions else { return }
    var actions = importGateActions
    actions.tell = { [weak self] in self?.showToast($0) }
    importGate = ImportGateModel(
      actions: actions, frontProfileID: session.selectedSpace.profileID,
      sources: importGateSources, firstChoice: source)
  }

  func closeImportGate() {
    importGate?.isClosed = true
    importGate = nil
  }

  isolated deinit {
    sidebarDragCleanupTask?.cancel()
    tabDragCleanupTask?.cancel()
    toastTask?.cancel()
  }

  init(sessionFile: SessionFile? = nil, session: BrowserSession = .fresh()) {
    self.sessionFile = sessionFile
    self.session = session
    let restored: BrowserSession?
    do {
      restored = try sessionFile?.load()
    } catch {
      maySave = false
      storageNotice =
        ShellL10n.string(
          "Saved session could not be restored. The original file is preserved; changes in this window will not be saved."
        )
      return
    }
    if let restored {
      self.session = restored
    } else {
      writeLaunchSnapshot()
    }
  }

  init(privateSession: BrowserSession) {
    sessionFile = nil
    session = privateSession
    isPrivate = true
  }

  /// The first snapshot is a launch checkpoint, written before any change is scheduled.
  private func writeLaunchSnapshot() {
    guard let sessionFile else { return }
    do {
      try sessionFile.save(session)
    } catch {
      storageNotice = Self.saveNotice(failure: error.localizedDescription)
    }
  }

  init(
    managedSession: BrowserSession, notice: String?,
    save: @escaping (BrowserSession, Bool) -> ManagedSessionSaveResult
  ) {
    sessionFile = nil
    session = managedSession
    storageNotice = notice
    managedSave = save
  }

  /// Workspace projections refresh the view/engine without starting another persistence transaction.
  func applyManagedSession(_ value: BrowserSession, notice: String?) {
    guard managedSave != nil else { return }
    let changed = session != value
    if changed {
      discardReassignedSpacePages(from: session, to: value)
      session = value
    }
    if storageNotice != notice { storageNotice = notice }
    if changed {
      reconcileTransientState()
      onSessionChanged?()
    }
  }

  /// Computed once per change of query, filter, session or library, not on every read.
  var commandSections: [CommandSection] {
    let key = commandSectionsKey()
    if let cache = commandSectionsCache, cache.key == key { return cache.sections }
    let sections = CommandLauncher.sections(
      for: key.query, filter: key.filter, in: key.session, sources: key.sources)
    commandSectionsCache = CommandSectionsCache(key: key, sections: sections)
    return sections
  }

  private func commandSectionsKey() -> CommandSectionsKey {
    let profile = session.selectedSpace.profileID
    let sources = CommandSources(
      bookmarks: library.bookmarks[profile]?.items ?? [], history: library.history[profile] ?? [],
      commands: launcherActions?.available() ?? [],
      searchEngine: preferences.searchEngine(for: profile),
      providerSearch: commandProviderKeyword.flatMap { keyword in
        commandSearchProviders.first {
          CommandProviderSearch.supports(keyword: keyword, provider: $0)
        }
      })
    return CommandSectionsKey(
      query: commandQuery, filter: commandFilter, session: session, sources: sources)
  }

  var results: [CommandResult] { commandSections.results }

  /// Index of the selected row in the current results, following the row if it moved.
  var commandSelection: Int { commandSelectedRow.index(in: results) }
  func usePreferences(_ value: BrowserPreferencesStore) {
    preferences = value
    sidebarIsVisible = value.sidebarInitiallyVisible
  }

  var profileName: String {
    session.profiles.first { $0.id == session.selectedSpace.profileID }?.name ?? ""
  }

  func showCommand() {
    closeLibraryDrawer()
    dismissPageFind()
    commandEditsCurrentURL = false
    commandQuery = ""
    commandProviderKeyword = nil
    commandFilter = nil
    pendingSplitPlacement = nil
    if commandIsOpen {
      commandFocusRequest = UUID()
    } else {
      commandIsOpen = true
    }
  }

  func showAddressEditor(tabID: UUID? = nil) {
    showCommand()
    guard
      let url = tabID.flatMap({ session.page(forTabID: $0)?.tab.url })
        ?? session.selectedPage?.tab.url
    else { return }
    commandEditsCurrentURL = true
    // The start page of a private window has an address only for the engine.
    commandQuery = showsStartPage ? "" : url.absoluteString
  }

  func dismissCommand() {
    commandIsOpen = false
    earlyKeys.fieldClosed()
    pendingSplitPlacement = nil
  }

  var isHistorySurfaceOpen: Bool {
    if commandIsOpen || libraryDrawerSection != nil { return true }
    if case .library(_, .history) = sheet { return true }
    return false
  }

  var canUseLibraryDrawer: Bool {
    sheet == nil && !commandIsOpen && !consentRequests.contains { $0.matches(session) }
  }

  @discardableResult
  func toggleLibraryDrawer() -> Bool {
    guard canUseLibraryDrawer else { return false }
    if libraryDrawerSection != nil {
      closeLibraryDrawer()
      return true
    }
    return showLibraryDrawer(isPrivate ? .spaces : .downloads)
  }

  @discardableResult
  func showLibraryDrawer(_ section: LibraryDrawerSection) -> Bool {
    if isPrivate && section != .spaces { return false }
    guard canUseLibraryDrawer else { return false }
    dismissPageFind()
    engine?.extensionPanel = nil
    libraryDrawerSection = section
    libraryDrawerProfileID = section == .spaces ? nil : session.selectedSpace.profileID
    if section != .spaces {
      library.refreshIfDirty(session.selectedSpace.profileID, section: .history)
    }
    return true
  }

  @discardableResult
  func selectLibraryDrawerSection(_ section: LibraryDrawerSection) -> Bool {
    if isPrivate && section != .spaces { return false }
    guard libraryDrawerSection != nil, canUseLibraryDrawer else { return false }
    libraryDrawerSection = section
    libraryDrawerProfileID = section == .spaces ? nil : session.selectedSpace.profileID
    if section != .spaces {
      library.refreshIfDirty(session.selectedSpace.profileID, section: .history)
      engine?.runtime.refreshDownloads(forProfileID: session.selectedSpace.profileID.uuidString)
    }
    return true
  }

  func closeLibraryDrawer() {
    libraryDrawerSection = nil
    libraryDrawerProfileID = nil
  }

  @discardableResult
  func selectLibrarySpace(_ spaceID: UUID, expectedProfileID: UUID) -> Bool {
    guard canUseLibraryDrawer, libraryDrawerSection == .spaces,
      LibrarySpacesOverviewModel.canSelectSpace(
        spaceID: spaceID, profileID: expectedProfileID, in: session)
    else { return false }
    closeLibraryDrawer()
    measureSpaceSwitch {
      session.selectSpace(spaceID)
      save(deferred: true)
    }
    return true
  }

  @discardableResult
  func selectLibraryTab(
    _ tabID: UUID, in spaceID: UUID, expectedProfileID: UUID
  ) -> Bool {
    guard canUseLibraryDrawer, libraryDrawerSection == .spaces,
      LibrarySpacesOverviewModel.canSelectTab(
        spaceID: spaceID, profileID: expectedProfileID, tabID: tabID, in: session)
    else { return false }
    closeLibraryDrawer()
    showTab(tabID, in: spaceID)
    save(deferred: true)
    return true
  }

  @discardableResult
  func editLibrarySpace(_ spaceID: UUID, expectedProfileID: UUID) -> Bool {
    guard canUseLibraryDrawer, libraryDrawerSection == .spaces,
      LibrarySpacesOverviewModel.canEdit(
        spaceID: spaceID, profileID: expectedProfileID, in: session)
    else { return false }
    closeLibraryDrawer()
    spaceEditor = .edit(spaceID)
    return true
  }

  @discardableResult
  func createLibrarySpace() -> Bool {
    guard canUseLibraryDrawer, libraryDrawerSection == .spaces else { return false }
    closeLibraryDrawer()
    spaceEditor = .create
    return true
  }

  func showDownloads() {
    guard !isPrivate else { return }
    guard sheet == nil else { return }
    dismissCommand()
    dismissPageFind()
    engine?.extensionPanel = nil
    sheet = .downloads(profileID: session.selectedSpace.profileID)
    engine?.runtime.refreshDownloads(forProfileID: session.selectedSpace.profileID.uuidString)
  }

  var canFindCurrentPage: Bool {
    sheet == nil && !showsHistoryPage
      && session.selectedPage.map { rendererFailures[$0.tab.id] == nil } == true
  }

  func showPageFind() {
    guard canFindCurrentPage, let tab = session.selectedPage?.tab else { return }
    closeLibraryDrawer()
    dismissCommand()
    engine?.extensionPanel = nil
    if var current = pageFind, current.matches(session) {
      current.focusRequest = UUID()
      pageFind = current
    } else {
      dismissPageFind()
      pageFind = PageFindState(
        profileID: session.selectedSpace.profileID, tabID: tab.id, pageURL: tab.url)
    }
    earlyKeys.start(for: .findField)
  }

  func updatePageFindQuery(_ query: String) {
    guard var current = pageFind, current.matches(session), current.query != query else { return }
    if !current.unavailable,
      current.query.compare(query, options: .caseInsensitive) == .orderedSame
    {
      current.query = query
      pageFind = current
      return
    }
    current.query = query
    current.matchCount = nil
    current.activeMatch = 0
    current.unavailable = false
    issueFind(current, forward: true)
  }

  func movePageFind(forward: Bool) {
    guard let current = pageFind, current.matches(session), current.canMove else { return }
    issueFind(current, forward: forward)
  }

  private func issueFind(_ value: PageFindState, forward: Bool) {
    var current = value
    current.requestID = UUID()
    current.searching = !current.query.isEmpty
    pageFind = current
    if current.query.isEmpty {
      onStopFinding?(current.tabID)
    } else if onFindRequest?(current, forward) != true {
      current.searching = false
      current.unavailable = true
      pageFind = current
    }
  }

  func receiveFindResult(tabID: UUID, requestID: UUID, count: Int, active: Int, final: Bool) {
    guard var current = pageFind, current.matches(session), current.tabID == tabID,
      current.requestID == requestID, !current.query.isEmpty
    else { return }
    if count >= 0 { current.matchCount = count }
    if active >= 0 { current.activeMatch = active }
    if let count = current.matchCount { current.activeMatch = min(current.activeMatch, count) }
    current.searching = !final
    pageFind = current
  }

  /// For a page that reports whether a match exists, but not how many there are.
  func receiveFindMatch(tabID: UUID, requestID: UUID, found: Bool) {
    guard pageFind?.requestID == requestID else { return }
    pageFind?.countsMatches = false
    receiveFindResult(
      tabID: tabID, requestID: requestID, count: found ? 1 : 0, active: 0, final: true)
  }

  func dismissPageFind() {
    guard let current = pageFind else { return }
    pageFind = nil
    earlyKeys.fieldClosed()
    onStopFinding?(current.tabID)
  }

  func moveCommandSelection(by amount: Int) {
    let results = results
    guard !results.isEmpty else { return }
    let index = commandSelectedRow.index(in: results) + amount
    commandSelectedRow = CommandSelection(index: index, in: results)
  }

  /// Selects the default row: the first row of the current results.
  private func resetCommandSelection() {
    commandSelectedRow = CommandSelection(index: 0, in: results)
  }

  func cycleCommandFilter(by offset: Int) {
    commandFilter = CommandFilter.cycled(from: commandFilter, by: offset)
  }

  private var commandSearchProviders: [CommandSearchProvider] {
    guard !isPrivate else { return [] }
    return preferences.accounts(for: session.selectedSpace.profileID).compactMap { account in
      switch account.provider {
      case .google: .google
      case .microsoft: .microsoft
      case .apple: nil
      }
    }
  }

  @discardableResult
  func activateCommandProviderKeyword() -> Bool {
    let keyword = commandQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard
      commandSearchProviders.contains(where: {
        CommandProviderSearch.supports(keyword: keyword, provider: $0)
      })
    else { return false }
    commandProviderKeyword = keyword
    commandFilter = .actions
    commandQuery = keyword + " "
    return true
  }

  func acceptCommand() {
    guard let result = selectedCommandResult else { return }
    perform(result.action)
  }

  var selectedCommandResult: CommandResult? {
    let results = results
    let index = commandSelectedRow.index(in: results)
    return results.indices.contains(index) ? results[index] : nil
  }

  /// A private window never opens local files or DevTools pages.
  private func windowMayOpen(_ url: URL) -> Bool {
    privatePage == nil || !(url.isFileURL || url.scheme?.lowercased() == "devtools")
  }

  func perform(_ action: CommandAction) {
    sidebarNotice = nil
    switch action {
    case .open(let url), .providerSearch(let url):
      if windowMayOpen(url),
        let id = session.open(url, fileBookmark: persistentFileBookmark(for: url))
      {
        placePendingSplitPane(id)
      }
    case .space(let id):
      closeLibraryDrawer()
      measureSpaceSwitch {
        session.selectSpace(id)
        dismissCommand()
        save(deferred: true)
      }
      return
    case .folder(let space, let folder): session.selectFolder(folder, in: space)
    case .favorite(let profile, let id):
      guard commandIsOpen, sheet == nil, session.selectedSpace.profileID == profile,
        session.favorites.contains(where: { $0.id == id && $0.profileID == profile })
      else { return }
      dismissCommand()
      _ = selectFavorite(id)
      return
    case .tab(let space, let tab):
      closeLibraryDrawer()
      if session.spaces.first(where: { $0.id == space })?.tabs.contains(where: { $0.id == tab })
        == true
      {
        showTab(tab, in: space)
      } else if let selected = session.page(forTabID: tab),
        case .favorite(let page) = selected,
        session.spaces.first(where: { $0.id == space })?.profileID
          == session.profileID(forTabID: tab),
        session.selectFavorite(page.favoriteID, in: space)
      {
        // Favorite page identity stays window-local; selection only changes this Space.
      }
      dismissCommand()
      save(deferred: true)
      return
    case .reopen(let space, let tab):
      reopenClosedTab(tab, in: space)
      return
    case .bookmark(let profile, let id):
      openBookmark(id, profileID: profile)
      return
    case .history(let profile, let address):
      openHistoryEntry(address, profileID: profile)
      return
    case .command(let name):
      dismissCommand()
      launcherActions?.run(name)
      return
    }
    dismissCommand()
    save()
  }

  private func showTab(_ tabID: UUID, in spaceID: UUID) {
    showsHistoryPage = false
    if session.selectedSpaceID != spaceID { tabArrival = TabArrival(spaceID: spaceID) }
    session.selectTab(tabID, in: spaceID)
  }

  var canCycleSpace: Bool { session.spaces.count > 1 }

  func cycleSpace(by offset: Int) {
    guard canCycleSpace else { return }
    measureSpaceSwitch {
      sidebarNotice = nil
      pendingSplitPlacement = nil
      session.cycleSpace(by: offset)
      save(deferred: true)
    }
  }

  /// Brackets a Space switch with a signpost so Instruments can time it.
  private func measureSpaceSwitch(_ change: () -> Void) {
    let signpost = OSSignpostID(log: switchLog)
    os_signpost(.begin, log: switchLog, name: "SpaceSwitch", signpostID: signpost)
    defer { os_signpost(.end, log: switchLog, name: "SpaceSwitch", signpostID: signpost) }
    change()
  }

  func closeTab(_ id: UUID) {
    guard session.page(forTabID: id) != nil else { return }
    #if !SHAAR_APPSTORE
      engine?.showHiddenDialog(in: id)
    #endif
    guard requestedTabCloses.insert(id).inserted else { return }
    if let onCloseTab {
      onCloseTab(id)
      return
    }
    nativeTabClosed(id)
  }

  func clearTodayTabs(in spaceID: UUID) {
    guard session.selectedSpaceID == spaceID,
      let space = session.spaces.first(where: { $0.id == spaceID })
    else { return }
    closeTabs(space.tabs.filter { !$0.isPinned })
  }

  /// Closes a group of tabs with one save. A save after each would also open the next selected
  /// page, only for the group to close it again.
  func closeTabs(_ tabs: [BrowserTab]) {
    isClosingTabGroup = true
    for tab in tabs { closeTab(tab.id) }
    isClosingTabGroup = false
    guard tabGroupNeedsSave else { return }
    tabGroupNeedsSave = false
    save()
  }

  func canDuplicateTabURL(_ url: URL) -> Bool {
    NavigationInput.isWebURL(url) || (!isPrivate && NavigationInput.isLocalFileURL(url))
  }

  @discardableResult
  func duplicateTab(_ id: UUID, in spaceID: UUID) -> UUID? {
    guard let space = session.spaces.first(where: { $0.id == spaceID }),
      let tab = space.tabs.first(where: { $0.id == id }),
      canDuplicateTabURL(tab.url)
    else { return nil }
    if session.selectedSpaceID != spaceID {
      session.selectSpace(spaceID)
    }
    guard let duplicatedID = session.open(tab.url, fileBookmark: tab.fileBookmark) else {
      return nil
    }
    save()
    return duplicatedID
  }

  func canCloseOtherTabs(keeping tabID: UUID, in spaceID: UUID) -> Bool {
    guard let space = session.spaces.first(where: { $0.id == spaceID }),
      space.tabs.contains(where: { $0.id == tabID })
    else { return false }
    return space.tabs.contains { !$0.isPinned && $0.id != tabID }
  }

  @discardableResult
  func closeOtherTabs(keeping tabID: UUID, in spaceID: UUID) -> Int {
    guard let space = session.spaces.first(where: { $0.id == spaceID }),
      space.tabs.contains(where: { $0.id == tabID })
    else { return 0 }
    let targets = space.tabs.filter { !$0.isPinned && $0.id != tabID }
    closeTabs(targets)
    return targets.count
  }

  func applyTidyGroups(_ groups: [SidebarTidyGroup], in spaceID: UUID) {
    guard session.selectedSpaceID == spaceID, sheet == nil,
      let space = session.spaces.first(where: { $0.id == spaceID })
    else { return }
    var todayIDs: Set<UUID> = []
    for tab in space.tabs where !tab.isPinned { todayIDs.insert(tab.id) }
    let byTopic = Dictionary(grouping: groups) {
      $0.topic.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let combined = byTopic.map {
      SidebarTidyGroup(topic: $0.key, tabIDs: $0.value.flatMap(\.tabIDs))
    }.sorted { $0.topic.localizedStandardCompare($1.topic) == .orderedAscending }
    let tabsByID = Dictionary(uniqueKeysWithValues: space.tabs.map { ($0.id, $0) })
    let foldersByID = Dictionary(uniqueKeysWithValues: space.folders.map { ($0.id, $0) })
    var tabIDsByFolderID: [UUID: Set<UUID>] = [:]
    for tab in space.tabs {
      if let folderID = tab.folderID { tabIDsByFolderID[folderID, default: []].insert(tab.id) }
    }
    var handled: Set<UUID> = []
    for group in combined where group.tabIDs.count > 1 {
      let ids = Set(group.tabIDs)
      guard ids.isSubset(of: todayIDs), ids.isDisjoint(with: handled) else { continue }
      if tidyGroupIsCurrent(
        group, ids: ids, tabsByID: tabsByID, foldersByID: foldersByID,
        tabIDsByFolderID: tabIDsByFolderID)
      {
        handled.formUnion(ids)
        continue
      }
      guard let folder = createFolder(name: group.topic, in: spaceID, section: .today) else {
        continue
      }
      for id in group.tabIDs {
        _ = moveTab(id, from: spaceID, to: spaceID, folderID: folder)
      }
      handled.formUnion(ids)
    }
  }

  private func tidyGroupIsCurrent(
    _ group: SidebarTidyGroup, ids: Set<UUID>, tabsByID: [UUID: BrowserTab],
    foldersByID: [UUID: BrowserFolder], tabIDsByFolderID: [UUID: Set<UUID>]
  ) -> Bool {
    guard let first = group.tabIDs.first,
      let folderID = tabsByID[first]?.folderID,
      let folder = foldersByID[folderID], !folder.isPinned,
      folder.name == group.topic.trimmingCharacters(in: .whitespacesAndNewlines)
    else { return false }
    return tabIDsByFolderID[folderID] == ids
  }

  func noteTabSleeping(_ id: UUID) {
    guard session.page(forTabID: id) != nil else { return }
    sleepingTabIDs.insert(id)
  }

  func noteTabAwake(_ id: UUID) {
    sleepingTabIDs.remove(id)
  }

  /// A successful wake, a wake of the tab on screen, or a wake of a closed tab
  /// drops the sleeping mark. A failed wake of a background tab keeps it.
  func resolveWake(_ id: UUID, accepted: Bool) {
    let onScreen = session.selectedPage?.tab.id == id || visiblePageIDs.contains(id)
    if accepted || onScreen || session.page(forTabID: id) == nil {
      noteTabAwake(id)
    }
  }

  func nativeTabClosed(_ id: UUID) {
    sleepingTabIDs.remove(id)
    let requested = requestedTabCloses.remove(id) != nil
    permissionFrames[id] = nil
    permissionFrameOrigins[id] = nil
    cancelDesktopCaptures(for: id)
    let page = session.page(forTabID: id)
    // WebContents destruction also reports "closed". Losing a native document
    // is not permission to delete a saved pin.
    rendererFailures[id] = nil
    if pendingSplitPlacement?.target == id { dismissCommand() }
    guard let page else { return }
    guard requested || page.tab.isPinned != true else { return }
    if let favoritePage = session.favoritePages.first(where: { $0.tab.id == id }) {
      _ = session.closeFavoritePage(favoritePage.favoriteID)
      save()
      return
    }
    session.closeTab(id)
    archiveClosedTab(id)
    save()
  }

  var profileFavorites: [BrowserFavorite] {
    session.favorites(for: session.selectedSpace.profileID)
  }

  var canFavoriteCurrentPage: Bool { !commandIsOpen && currentPageAllowsFavorite }

  /// Also while the panel is open: the menu of a tab closes it first.
  func canAddTabToFavorites(_ tabID: UUID, in spaceID: UUID) -> Bool {
    guard keepsPages, sheet == nil, session.selectedSpaceID == spaceID,
      let tab = session.selectedSpace.tabs.first(where: { $0.id == tabID })
    else { return false }
    return NavigationInput.isWebURL(tab.url)
  }

  /// Whether the page could become a Favorite, ignoring the open launcher.
  var currentPageAllowsFavorite: Bool {
    guard keepsPages, sheet == nil, let page = session.selectedPage, case .tab(let tab) = page
    else { return false }
    return NavigationInput.isWebURL(tab.url)
  }

  @discardableResult
  func addCurrentPageAsFavorite() -> Bool {
    guard canFavoriteCurrentPage, case .tab(let tab) = session.selectedPage else { return false }
    let tabID = tab.id
    let icon = favicon(forPage: tabID)
    guard profileFavorites.count < BrowserSession.maximumFavoritesPerProfile else {
      sidebarNotice = ShellL10n.string("Favorites are full (12). Remove one to add another.")
      return false
    }
    guard session.promoteTabToFavorite(tabID, in: session.selectedSpaceID) != nil else {
      return false
    }
    save()
    carryFavicon(icon, toTab: tabID)
    return true
  }

  @discardableResult
  func selectFavorite(_ id: UUID) -> Bool {
    guard sheet == nil, !commandIsOpen,
      session.favorites.contains(where: {
        $0.id == id && $0.profileID == session.selectedSpace.profileID
      }), session.selectFavorite(id, in: session.selectedSpaceID)
    else { return false }
    showsHistoryPage = false
    dismissPageFind()
    engine?.extensionPanel = nil
    save(deferred: true)
    return true
  }

  @discardableResult
  func removeFavorite(_ id: UUID) -> Bool {
    let pageID = session.favoritePages.first { $0.favoriteID == id }?.tab.id
    let icon = pageID.flatMap { favicon(forPage: $0) }
    guard sheet == nil, !commandIsOpen,
      session.favorites.contains(where: {
        $0.id == id && $0.profileID == session.selectedSpace.profileID
      }), session.removeFavorite(id, disposition: .preserveAsTab)
    else { return false }
    save()
    if let pageID { carryFavicon(icon, toTab: pageID) }
    return true
  }

  @discardableResult
  func restoreFavoriteAsTab(
    _ id: UUID, in spaceID: UUID, before tabID: UUID? = nil,
    pinned: Bool, folderID: UUID? = nil
  ) -> Bool {
    guard sheet == nil, !commandIsOpen,
      let space = session.spaces.first(where: { $0.id == spaceID }),
      session.favorites.contains(where: { $0.id == id && $0.profileID == space.profileID }),
      let pageID = session.favoritePages.first(where: { $0.favoriteID == id })?.tab.id
    else { return false }
    let icon = favicon(forPage: pageID)
    var draft = session
    let selectedSpaceID = draft.selectedSpaceID
    guard draft.selectFavorite(id, in: spaceID),
      draft.removeFavorite(id, disposition: .preserveAsTab)
    else { return false }
    if tabID != nil || folderID != nil || pinned {
      guard
        draft.moveTab(
          pageID, from: spaceID, to: spaceID, before: tabID, pinned: pinned, folderID: folderID)
      else { return false }
    }
    draft.selectSpace(selectedSpaceID)
    session = draft
    save()
    carryFavicon(icon, toTab: pageID)
    return true
  }

  @discardableResult
  func resetFavorite(_ id: UUID) -> Bool {
    guard sheet == nil, !commandIsOpen,
      let favorite = session.favorites.first(where: {
        $0.id == id && $0.profileID == session.selectedSpace.profileID
      }), session.selectedSpace.profileID == favorite.profileID
    else { return false }
    let pageExisted = session.favoritePages.contains { $0.favoriteID == id }
    let wasSelected = session.selectedSpace.selectedFavoriteID == id
    guard session.selectFavorite(id, in: session.selectedSpaceID) else { return false }
    dismissPageFind()
    engine?.extensionPanel = nil
    if !pageExisted || !wasSelected { save(deferred: true) }
    guard let page = session.favoritePages.first(where: { $0.favoriteID == id }) else {
      return false
    }
    return onNavigatePage?(page.tab.id, favorite.profileID, favorite.originalURL) == true
  }

  @discardableResult
  func moveFavorite(_ id: UUID, before targetID: UUID?) -> Bool {
    guard sheet == nil, !commandIsOpen,
      session.moveFavorite(id, in: session.selectedSpace.profileID, before: targetID)
    else { return false }
    save()
    return true
  }

  func closeCurrentPage() {
    guard sheet == nil, !commandIsOpen, let page = session.selectedPage else { return }
    closeTab(page.tab.id)
  }

  func nativeFavoriteActivated(_ id: UUID, profileID: UUID) -> Bool {
    guard session.selectedSpace.profileID == profileID,
      let page = session.favoritePages.first(where: { $0.tab.id == id }),
      session.profileID(forTabID: id) == profileID,
      session.selectFavorite(page.favoriteID, in: session.selectedSpaceID)
    else { return false }
    save(deferred: true)
    return true
  }

  func nativeRendererGone(_ id: UUID, profileID: UUID, status: String, exitCode: Int) {
    guard status != "normal", session.profileID(forTabID: id) == profileID,
      let tab = session.page(forTabID: id)?.tab
    else { return }
    requestedTabCloses.remove(id)
    rendererFailures[id] = RendererFailure(
      profileID: profileID, tabID: id, pageURL: tab.url, status: status, exitCode: exitCode)
    if pageFind?.tabID == id { dismissPageFind() }
    for request in consentRequests where request.tabID == id {
      resolveConsent(request.id, accepted: false)
    }
  }

  func nativeDocumentCommitted(_ id: UUID, profileID: UUID) {
    guard session.profileID(forTabID: id) == profileID else { return }
    requestedTabCloses.remove(id)
    permissionFrames[id] = nil
    permissionFrameOrigins[id] = nil
    cancelWebSharesInvalidatedByFrame(for: id)
    cancelPrintsInvalidatedByFrame(for: id)
    guard rendererFailures[id]?.profileID == profileID else { return }
    rendererFailures[id] = nil
  }

  /// The page that failed is gone, and the other engine opens the next one.
  func forgetPageFailure(_ id: UUID) { rendererFailures[id] = nil }

  func nativePageLoading(_ id: UUID, loading: Bool) {
    guard var failure = rendererFailures[id], failure.reloading else { return }
    if loading { failure.loadingStarted = true }
    if !loading && failure.loadingStarted {
      // A stopped or failed navigation can finish without committing a replacement document.
      failure.reloading = false
      failure.loadingStarted = false
    }
    rendererFailures[id] = failure
  }

  var canReloadCurrentPage: Bool {
    !commandIsOpen && session.selectedPage.map { canReloadPage($0.tab.id) } == true
  }

  /// Whether the page could reload, ignoring the open launcher.
  var currentPageAllowsReload: Bool {
    guard sheet == nil, let tab = session.selectedPage?.tab else { return false }
    return canReloadPage(tab.id)
  }

  func canReloadPage(_ id: UUID) -> Bool {
    guard sheet == nil, session.profileID(forTabID: id) != nil else { return false }
    guard rendererFailures[id]?.reloading != true, onReloadPage != nil else { return false }
    if let engine { return engine.canReloadTab(id) }
    if let privatePage { return privatePage.canReloadTab(id) }
    return true
  }

  func canReloadTab(_ id: UUID) -> Bool {
    !commandIsOpen && canReloadPage(id)
  }

  func canReloadFailure(_ id: UUID) -> Bool {
    guard let tab = session.selectedPage?.tab,
      let failure = rendererFailures[tab.id], failure.id == id,
      failure.profileID == session.selectedSpace.profileID
    else { return false }
    return canReloadCurrentPage
  }

  @discardableResult
  func reloadFailedPage(_ id: UUID) -> Bool {
    guard canReloadFailure(id) else { return false }
    return reloadCurrentPage()
  }

  /// Counts what the user asked for, not a page that reloads itself.
  private(set) var reloadCount = 0

  @discardableResult
  func reloadCurrentPage(_ mode: PageReloadMode = .normal) -> Bool {
    guard canReloadCurrentPage, let tab = session.selectedPage?.tab else { return false }
    dismissPageFind()
    engine?.extensionPanel = nil
    reloadCount += 1
    return reloadPage(tab.id, mode: mode)
  }

  /// Asks the page to load again, whatever the window shows above it.
  func reloadPage(_ id: UUID, mode: PageReloadMode) -> Bool {
    guard let profileID = session.profileID(forTabID: id) else { return false }
    let previous = rendererFailures[id]
    if var failure = previous {
      failure.reloading = true
      failure.loadingStarted = false
      rendererFailures[id] = failure
    }
    guard onReloadPage?(id, profileID, mode) == true else {
      if rendererFailures[id]?.id == previous?.id { rendererFailures[id] = previous }
      return false
    }
    return true
  }

  @discardableResult
  func reloadTab(_ id: UUID, mode: PageReloadMode = .normal) -> Bool {
    guard canReloadTab(id) else { return false }
    if sleepingTabIDs.contains(id) {
      engine?.wakeIfSleeping(id)
      privatePage?.wakeIfSleeping(id)
    }
    if session.selectedPage?.tab.id == id {
      return reloadCurrentPage(mode)
    }
    return reloadPage(id, mode: mode)
  }

  @discardableResult
  func stopCurrentPage() -> Bool {
    guard let tab = session.selectedPage?.tab, canStopCurrentPage else { return false }
    return onStopPage?(tab.id, session.selectedSpace.profileID) == true
  }

  var canStopCurrentPage: Bool {
    guard let id = session.selectedPage?.tab.id else { return false }
    return engine?.pages[id]?.loading == true || privatePage?.pages[id]?.loading == true
  }

  func nativeTabChanged(_ id: UUID, url: URL, title: String) {
    if session.page(forTabID: id)?.tab.url != url {
      permissionFrames[id] = nil
      permissionFrameOrigins[id] = nil
    }
    if session.favoritePages.contains(where: { $0.tab.id == id }),
      let profileID = session.profileID(forTabID: id)
    {
      nativeFavoritePageChanged(id, profileID: profileID, url: url, title: title)
    } else {
      let updated = session.updateTab(id, url: url, title: title)
      let rebookmarked = refreshFileBookmark(id)
      if updated || rebookmarked { save(deferred: true) }
    }
    dismissSavePromptIfPageChanged(id)
  }

  /// Local files persist through a bookmark; a private window keeps nothing across relaunch.
  private func persistentFileBookmark(for url: URL) -> Data? {
    isPrivate ? nil : fileAccess.bookmark(for: url)
  }

  /// Re-creates a bookmark that navigation dropped or the system reported as stale.
  private func refreshFileBookmark(_ id: UUID) -> Bool {
    guard !isPrivate, let tab = session.page(forTabID: id)?.tab,
      tab.fileBookmark == nil || fileAccess.takeStale(id),
      let bookmark = fileAccess.bookmark(for: tab.url)
    else { return false }
    return session.setFileBookmark(bookmark, for: id)
  }

  /// The address the engine loads for a tab; a restored local file resolves its bookmark first.
  func launchURL(for tab: BrowserTab) -> URL {
    fileAccess.launchURL(for: tab)
  }

  func nativeFavoritePageChanged(_ id: UUID, profileID: UUID, url: URL, title: String) {
    guard let page = session.favoritePages.first(where: { $0.tab.id == id }),
      session.profileID(forTabID: id) == profileID,
      session.updateFavoritePage(page.favoriteID, url: url, title: title)
    else { return }
    save(deferred: true)
  }

  /// Engine activation can reveal another Space using this profile, never another account.
  @discardableResult
  func nativeTabActivated(_ id: UUID, profileID: UUID) -> Bool {
    guard session.selectedSpace.profileID == profileID,
      let owner = session.spaces.first(where: {
        $0.profileID == profileID && $0.tabs.contains { $0.id == id }
      })
    else { return false }
    guard
      session.selectedSpaceID != owner.id || owner.selectedTabID != id
        || owner.selectedFavoriteID != nil
    else { return true }
    showTab(id, in: owner.id)
    save(deferred: true)
    return true
  }

  @discardableResult
  func selectTabByShortcutIndex(_ index: Int) -> Bool {
    let tabs = session.selectedSpace.tabs
    guard tabs.indices.contains(index) else { return false }
    closeLibraryDrawer()
    session.selectTab(tabs[index].id, in: session.selectedSpaceID)
    save(deferred: true)
    return true
  }

  @discardableResult
  func selectNumberedPage(_ number: Int) -> Bool {
    let space = session.selectedSpace
    let tabs = space.tabs
    let favorites = session.favorites(for: space.profileID)
    let pageIDs = selectedSpacePageIDs
    let index = number == 9 ? pageIDs.count - 1 : number - 1
    guard pageIDs.indices.contains(index) else { return false }
    let pageID = pageIDs[index]
    if let tabIndex = tabs.firstIndex(where: { $0.id == pageID }) {
      return selectTabByShortcutIndex(tabIndex)
    }
    guard
      let favorite = favorites.first(where: {
        session.favoritePage(for: $0.id)?.tab.id == pageID
      }), session.selectFavorite(favorite.id, in: space.id)
    else { return false }
    closeLibraryDrawer()
    dismissPageFind()
    engine?.extensionPanel = nil
    save(deferred: true)
    return true
  }

  /// Open pages of the selected Space in sidebar order: its tabs, then its open Favorites.
  var selectedSpacePageIDs: [UUID] {
    let space = session.selectedSpace
    let favoriteIDs = session.favorites(for: space.profileID).compactMap { favorite in
      session.favoritePage(for: favorite.id)?.tab.id
    }
    return space.orderedTabs.map(\.id) + favoriteIDs
  }

  @discardableResult
  func selectAdjacentTab(by offset: Int) -> Bool {
    let space = session.selectedSpace
    let pageIDs = selectedSpacePageIDs
    guard pageIDs.count > 1, let selectedID = session.selectedPage?.tab.id,
      let index = pageIDs.firstIndex(of: selectedID)
    else { return false }
    let nextID = pageIDs[(index + offset % pageIDs.count + pageIDs.count) % pageIDs.count]
    if let tabIndex = space.tabs.firstIndex(where: { $0.id == nextID }) {
      return selectTabByShortcutIndex(tabIndex)
    }
    guard
      let favorite = session.favorites(for: space.profileID).first(where: { favorite in
        session.favoritePage(for: favorite.id)?.tab.id == nextID
      }), session.selectFavorite(favorite.id, in: space.id)
    else { return false }
    closeLibraryDrawer()
    dismissPageFind()
    engine?.extensionPanel = nil
    save(deferred: true)
    return true
  }

  @discardableResult
  func openValidatedLocalFile(_ fileURL: URL, foreground: Bool = true) -> Bool {
    guard !isPrivate, NavigationInput.isLocalFileURL(fileURL) else { return false }
    if foreground {
      perform(.open(fileURL))
      return true
    }
    guard
      session.open(fileURL, fileBookmark: persistentFileBookmark(for: fileURL), foreground: false)
        != nil
    else { return false }
    save()
    return true
  }

  /// Opens a tab in any space, and shows it only if it is selected.
  func openTab(_ url: URL, in spaceID: UUID, isSelected: Bool) -> UUID? {
    guard let tab = session.open(url, in: spaceID, foreground: isSelected) else { return nil }
    if isSelected { session.selectTab(tab, in: spaceID) }
    save()
    return tab
  }

  func nativeTabOpened(_ tab: BrowserTab, profileID: UUID, openerID: UUID?, foreground: Bool)
    -> Bool
  {
    guard
      NavigationInput.isWebURL(tab.url) || NavigationInput.isTemporaryPageURL(tab.url)
        || tab.url.absoluteString == "about:blank"
    else { return false }
    let previousSpaceID = session.selectedSpaceID
    let mayForeground = foreground && session.selectedSpace.profileID == profileID
    let favoriteOpenerSpace: UUID? = openerID.flatMap { opener -> UUID? in
      guard session.profileID(forTabID: opener) == profileID,
        let favoritePage = session.favoritePages.first(where: { $0.tab.id == opener })
      else { return nil }
      return session.spaces.first(where: {
        $0.id == session.selectedSpaceID && $0.profileID == profileID
      })?.id ?? session.spaces.first(where: {
        $0.profileID == profileID && $0.selectedFavoriteID == favoritePage.favoriteID
      })?.id ?? session.spaces.first { $0.profileID == profileID }?.id
    }
    if let favoriteOpenerSpace { session.selectSpace(favoriteOpenerSpace) }
    guard
      session.insertNativeTab(
        tab, profileID: profileID,
        openerID: favoriteOpenerSpace == nil ? openerID : nil, foreground: mayForeground)
        != nil
    else {
      if !mayForeground { session.selectSpace(previousSpaceID) }
      return false
    }
    if !mayForeground { session.selectSpace(previousSpaceID) }
    save()
    return true
  }

  @discardableResult
  func openDevToolsRequestedTab(_ url: URL, sourceTabID: UUID, profileID: UUID) -> Bool {
    guard windowMayOpen(url), session.profileID(forTabID: sourceTabID) == profileID,
      NavigationInput.isWebURL(url) || NavigationInput.isDevToolsFrontendURL(url),
      session.insertNativeTab(
        BrowserTab(url: url), profileID: profileID, openerID: sourceTabID, foreground: true) != nil
    else { return false }
    save()
    return true
  }

  func togglePin(_ id: UUID) {
    guard keepsPages else { return }
    let icon = favicon(forPage: id)
    session.togglePin(id)
    save()
    carryFavicon(icon, toTab: id)
  }

  func renameTab(_ id: UUID, to name: String) {
    if session.renameTab(id, to: name) { save() }
  }

  func setKeepAlive(_ enabled: Bool, for id: UUID) {
    guard session.setKeepAlive(enabled, for: id) else { return }
    save()
  }

  func setSoundNeedsPress(_ needed: Bool, for id: UUID) {
    if session.setSoundNeedsPress(needed, for: id) { save(deferred: true) }
  }

  @discardableResult
  func moveSpace(_ id: UUID, before target: UUID?) -> Bool {
    guard sheet == nil, session.moveSpace(id, before: target) else { return false }
    sidebarNotice = nil
    save()
    return true
  }

  @discardableResult
  func moveTab(
    _ id: UUID, from source: UUID, to destination: UUID, before target: UUID? = nil,
    pinned: Bool? = nil, folderID: UUID? = nil
  ) -> Bool {
    guard sheet == nil, keepsPages || pinned != true else { return false }
    if let origin = session.spaces.first(where: { $0.id == source }),
      let targetSpace = session.spaces.first(where: { $0.id == destination }),
      origin.profileID != targetSpace.profileID
    {
      sidebarNotice = ShellL10n.string("Tabs can move only between spaces sharing a profile.")
      return false
    }
    let icon = favicon(forPage: id)
    guard
      session.moveTab(
        id, from: source, to: destination, before: target, pinned: pinned, folderID: folderID)
    else {
      return false
    }
    sidebarNotice = nil
    save()
    carryFavicon(icon, toTab: id)
    return true
  }

  @discardableResult
  func moveTabOutsideFolder(_ id: UUID, in spaceID: UUID) -> Bool {
    guard let space = session.spaces.first(where: { $0.id == spaceID }),
      let tab = space.tabs.first(where: { $0.id == id }), tab.folderID != nil
    else { return false }
    return moveTab(id, from: spaceID, to: spaceID, pinned: tab.isPinned)
  }

  func setSidebarNotice(_ notice: String?) {
    sidebarNotice = notice
  }

  @discardableResult
  func moveSplitMemberToFolder(_ id: UUID, in space: UUID, folderID: UUID) -> Bool {
    guard
      let tab = session.spaces.first(where: { $0.id == space })?
        .tabs.first(where: { $0.id == id }),
      tab.folderID != folderID
    else { return false }
    return moveTab(id, from: space, to: space, folderID: folderID)
  }

  @discardableResult
  func acceptSidebarDrop(
    _ item: SidebarTransfer, into space: UUID, before targetTab: UUID? = nil,
    pinned: Bool? = nil, beforeSpace: UUID? = nil, folderID: UUID? = nil, beforeFolder: UUID? = nil
  ) -> Bool {
    guard sheet == nil, !commandIsOpen, keepsPages || pinned != true,
      session.spaces.contains(where: { $0.id == space })
    else { return false }
    switch item {
    case .tab(let sessionID, let source, let tab):
      if sessionID != dragSessionID {
        if isPrivate {
          sidebarNotice = ShellL10n.string("Tabs cannot move to or from a private window.")
          return false
        }
        guard
          onTransferTabFromAnotherWindow?(
            sessionID, tab, source, space, targetTab, pinned, folderID) == true
        else { return false }
        tabDrag = nil
        return true
      }
      guard
        moveTab(
          tab, from: source, to: space, before: targetTab, pinned: pinned, folderID: folderID)
      else { return false }
      tabDrag = nil
      return true
    case .split(let sessionID, let source, let split):
      guard sessionID == dragSessionID else { return false }
      if let origin = session.spaces.first(where: { $0.id == source }),
        let target = session.spaces.first(where: { $0.id == space }),
        origin.profileID != target.profileID
      {
        sidebarNotice = ShellL10n.string(
          "Split stacks can move only between spaces sharing a profile.")
        return false
      }
      guard
        session.moveSplit(
          split, from: source, to: space, before: targetTab, pinned: pinned, folderID: folderID)
      else { return false }
      sidebarNotice = nil
      tabDrag = nil
      save()
      return true
    case .favorite(let payload):
      if acceptsFavoriteDrag(payload, in: session.selectedSpaceID),
        let target = session.spaces.first(where: { $0.id == space }),
        target.profileID != payload.profileID
      {
        sidebarNotice = ShellL10n.string(
          "Favorites can move only between spaces sharing a profile.")
        return false
      }
      guard acceptsFavoriteDrag(payload, in: space, requiresSelectedSpace: false) else {
        return false
      }
      guard
        restoreFavoriteAsTab(
          payload.favoriteID, in: space, before: targetTab, pinned: pinned ?? false,
          folderID: folderID)
      else { return false }
      sidebarNotice = nil
      return true
    case .url(let url):
      guard NavigationInput.isWebURL(url) else { return false }
      var draft = session
      let selectedSpaceID = draft.selectedSpaceID
      draft.selectSpace(space)
      guard let tab = draft.open(url) else { return false }
      let moved = draft.moveTab(
        tab, from: space, to: space, before: targetTab, pinned: pinned, folderID: folderID)
      guard moved || (targetTab == nil && folderID == nil && pinned != true) else { return false }
      draft.selectSpace(selectedSpaceID)
      session = draft
      save()
      return true
    case .space(let sessionID, let id):
      guard sessionID == dragSessionID, targetTab == nil, pinned == nil, folderID == nil,
        beforeFolder == nil
      else { return false }
      return moveSpace(id, before: beforeSpace)
    case .folder(let sessionID, let source, let folder):
      guard sessionID == dragSessionID, targetTab == nil else { return false }
      return moveFolder(
        folder, from: source, to: space, parentID: folderID, before: beforeFolder, pinned: pinned)
    }
  }

  func acceptsFavoriteDrag(
    _ payload: ProfileFavoriteDrag, in spaceID: UUID, requiresSelectedSpace: Bool = true
  ) -> Bool {
    guard let space = session.spaces.first(where: { $0.id == spaceID }) else { return false }
    return payload.dragSessionID == dragSessionID && payload.profileID == space.profileID
      && payload.favoriteIDs == profileFavorites.map(\.id)
      && payload.favoriteIDs.contains(payload.favoriteID)
      && (!requiresSelectedSpace || session.selectedSpaceID == spaceID)
  }

  @discardableResult
  func acceptFavoritesDrop(_ item: SidebarTransfer, before target: UUID? = nil) -> Bool {
    guard keepsPages, sheet == nil, !commandIsOpen else { return false }
    let profile = session.selectedSpace.profileID
    guard target == nil || profileFavorites.contains(where: { $0.id == target }) else {
      return false
    }
    if let refusal = favoritesDropRefusal(for: item) {
      sidebarNotice = refusal
      return false
    }
    sidebarNotice = nil
    switch item {
    case .tab(let token, let source, let tab):
      let icon = favicon(forPage: tab)
      guard token == dragSessionID, source == session.selectedSpaceID,
        let page = session.selectedSpace.tabs.first(where: { $0.id == tab }),
        NavigationInput.isWebURL(page.url),
        let favorite = session.promoteTabToFavorite(tab, in: source)
      else { return false }
      if let target { _ = session.moveFavorite(favorite, in: profile, before: target) }
      tabDrag = nil
      save()
      carryFavicon(icon, toTab: tab)
      return true
    case .favorite(let payload):
      guard acceptsFavoriteDrag(payload, in: session.selectedSpaceID) else { return false }
      return moveFavorite(payload.favoriteID, before: target)
    case .url(let url):
      guard NavigationInput.isWebURL(url),
        profileFavorites.count < BrowserSession.maximumFavoritesPerProfile
      else { return false }
      perform(.open(url))
      guard addCurrentPageAsFavorite() else { return false }
      if let favorite = session.selectedSpace.selectedFavoriteID, let target {
        _ = session.moveFavorite(favorite, in: profile, before: target)
      }
    case .split, .folder, .space:
      return false
    }
    tabDrag = nil
    save()
    return true
  }

  /// Where a new folder goes when nothing else says so.
  var newFolderSection: SidebarSection { keepsPages ? .pinned : .today }

  /// Whether another tab that is held over this one makes a folder of both.
  func makesFolder(from tab: BrowserTab) -> Bool { tab.isPinned || !keepsPages }

  @discardableResult
  func createFolderFromDrop(_ item: SidebarTransfer, onto target: UUID, name: String) -> UUID? {
    guard sheet == nil, !commandIsOpen,
      case .tab(let token, let source, let tab) = item, token == dragSessionID,
      source == session.selectedSpaceID, tab != target,
      let first = session.selectedSpace.tabs.first(where: { $0.id == target }),
      makesFolder(from: first),
      session.selectedSpace.tabs.contains(where: { $0.id == tab }),
      !session.selectedSpace.splits.contains(where: { $0.tabIDs.contains(target) })
    else { return nil }
    var draft = session
    guard
      let folder = draft.addFolder(
        name: name, in: source, section: newFolderSection, parentID: first.folderID),
      draft.moveTab(target, from: source, to: source, folderID: folder),
      draft.moveTab(tab, from: source, to: source, folderID: folder)
    else { return nil }
    session = draft
    tabDrag = nil
    save()
    return folder
  }

  func showFolderEditor(_ route: FolderEditorRoute) {
    guard sheet == nil, route.matches(session) else { return }
    dismissCommand()
    dismissPageFind()
    engine?.extensionPanel = nil
    sheet = .folder(route)
  }

  private func mayEditFolders(in space: UUID) -> Bool {
    guard session.selectedSpaceID == space else { return false }
    if case .folder(let route) = sheet { return route.spaceID == space && route.matches(session) }
    return sheet == nil
  }

  @discardableResult
  func createFolder(
    name: String, in space: UUID, section: SidebarSection? = nil, parentID: UUID? = nil
  ) -> UUID? {
    let section = section ?? newFolderSection
    guard keepsPages || !section.isPinned, mayEditFolders(in: space),
      let id = session.addFolder(name: name, in: space, section: section, parentID: parentID)
    else { return nil }
    save()
    return id
  }

  @discardableResult
  func renameFolder(_ id: UUID, in space: UUID, name: String) -> Bool {
    guard mayEditFolders(in: space), session.renameFolder(id, in: space, name: name) else {
      return false
    }
    save()
    return true
  }

  @discardableResult
  func removeFolder(_ id: UUID, in space: UUID) -> Bool {
    guard mayEditFolders(in: space), session.removeFolder(id, in: space) else { return false }
    save()
    return true
  }

  func toggleFolder(_ id: UUID, in space: UUID) {
    guard sheet == nil, session.selectedSpaceID == space, session.toggleFolder(id, in: space) else {
      return
    }
    save()
  }

  @discardableResult
  func moveFolder(
    _ id: UUID, from source: UUID, to destination: UUID, parentID: UUID? = nil,
    before target: UUID? = nil, pinned: Bool? = nil
  ) -> Bool {
    guard sheet == nil, keepsPages || pinned != true else { return false }
    sidebarNotice = nil
    if let origin = session.spaces.first(where: { $0.id == source }),
      let targetSpace = session.spaces.first(where: { $0.id == destination })
    {
      if origin.profileID != targetSpace.profileID {
        sidebarNotice = ShellL10n.string("Folders can move only between spaces sharing a profile.")
        return false
      }
      if source == destination,
        targetSpace.folderPath(to: parentID).contains(where: { $0.id == id })
      {
        sidebarNotice = ShellL10n.string("A folder cannot be moved inside itself.")
        return false
      }
    }
    guard
      session.moveFolder(
        id, from: source, to: destination, parentID: parentID, before: target, pinned: pinned)
    else { return false }
    save()
    return true
  }

  @discardableResult
  func createSpace(
    name: String, sharingProfile profileID: UUID?, tint: SpaceTint,
    customRGB: SpaceRGBColor? = nil, symbol: String? = nil
  ) -> Bool {
    if isPrivate && profileID != session.selectedSpace.profileID { return false }
    guard
      let id = session.addSpace(
        name: name, sharingProfile: profileID, tint: tint, customRGB: customRGB)
    else {
      return false
    }
    if let symbol { _ = session.updateSpaceSymbol(id, symbol: symbol) }
    save()
    return true
  }

  @discardableResult
  func updateSpace(
    _ id: UUID, name: String, tint: SpaceTint, customRGB: SpaceRGBColor? = nil,
    symbol: String? = nil
  ) -> Bool {
    guard session.updateSpace(id, name: name, tint: tint, customRGB: customRGB) else {
      return false
    }
    if let symbol { _ = session.updateSpaceSymbol(id, symbol: symbol) }
    save()
    return true
  }

  @discardableResult
  func setSpaceProfile(_ spaceID: UUID, to profileID: UUID) -> Bool {
    if isPrivate { return false }
    if let onSetSpaceProfile { return onSetSpaceProfile(spaceID, profileID) }
    var updated = session
    guard updated.setSpaceProfile(spaceID, to: profileID) else { return false }
    discardReassignedSpacePages(from: session, to: updated)
    session = updated
    save()
    return true
  }

  private func discardReassignedSpacePages(from old: BrowserSession, to new: BrowserSession) {
    for space in old.spaces {
      guard let replacement = new.spaces.first(where: { $0.id == space.id }),
        replacement.profileID != space.profileID
      else { continue }
      engine?.discardReassignedTabs(Set(space.tabs.map(\.id)))
    }
  }

  @discardableResult
  func removeSpace(_ id: UUID) -> Bool {
    guard session.removeSpace(id, favoriteDisposition: .closePage) else { return false }
    save()
    return true
  }

  func spaceRemovalImpact(_ id: UUID) -> SpaceRemovalImpact {
    onSpaceRemovalImpact?(id)
      ?? {
        guard let space = session.spaces.first(where: { $0.id == id }) else {
          return SpaceRemovalImpact(tabs: 0, windows: 1)
        }
        let lastProfileSpace = session.spaces.filter { $0.profileID == space.profileID }.count == 1
        let favorites =
          lastProfileSpace
          ? session.favoritePages.filter {
            session.profileID(forTabID: $0.tab.id) == space.profileID
          }.count
          : 0
        return SpaceRemovalImpact(tabs: space.tabs.count, windows: 1, favoritePages: favorites)
      }()
  }

  func updateMiniSession(_ update: (inout BrowserSession) -> Bool) -> Bool {
    guard update(&session) else { return false }
    save()
    return true
  }

  func save(deferred: Bool = false) {
    guard !isClosingTabGroup else {
      tabGroupNeedsSave = true
      return
    }
    recordSplitTabSelection()
    reconcileTransientState()
    defer { onSessionChanged?() }
    if let managedSave {
      let submittedSession = session
      let previousSession = pendingManagedSelectionChange
      let result = managedSave(submittedSession, deferred)
      let sessionAdjusted = result.session != session
      if sessionAdjusted {
        session = result.session
      }
      if let previousSession {
        dismissSavePromptIfSelectionLeft(previousSession)
      }
      pendingManagedSelectionChange = nil
      if storageNotice != result.notice {
        storageNotice = result.notice
      }
      if sessionAdjusted {
        reconcileTransientState()
      }
      return
    }
    guard maySave, let sessionFile else { return }
    let snapshot = session
    snapshotScheduler.schedule(
      deferred: deferred, { try sessionFile.save(snapshot) },
      completion: { [weak self] failure in
        self?.storageNotice = Self.saveNotice(failure: failure)
      })
  }

  /// Waits until the latest change is on disk. Ordinary saves return before the disk flush.
  func flushSaves() throws {
    do {
      try snapshotScheduler.flush()
    } catch {
      storageNotice = Self.saveNotice(failure: error.localizedDescription)
      throw error
    }
  }

  private static func saveNotice(failure: String?) -> String? {
    failure.map { _ in ShellL10n.string("Changes could not be saved. Try again.") }
  }

  private func reconcileTransientState() {
    let liveTabIDs = Set(
      session.spaces.flatMap(\.tabs).map(\.id) + session.favoritePages.map { $0.tab.id })
    splitTabRecency.removeAll { !liveTabIDs.contains($0) }
    sleepingTabIDs.formIntersection(liveTabIDs)
    fileAccess.release(keeping: liveTabIDs)
    requestedTabCloses.formIntersection(liveTabIDs)
    if let tabDrag, !liveTabIDs.contains(tabDrag.tabID) { self.tabDrag = nil }
    if case .tab(_, _, let tabID) = sidebarDrag, !liveTabIDs.contains(tabID) {
      sidebarDrag = nil
    }
    if let pendingSplitPlacement, !liveTabIDs.contains(pendingSplitPlacement.target) {
      dismissCommand()
    }
    permissionFrames = permissionFrames.filter { liveTabIDs.contains($0.key) }
    permissionFrameOrigins = permissionFrameOrigins.filter { liveTabIDs.contains($0.key) }
    rendererFailures = rendererFailures.filter { $0.value.belongs(to: session) }
    if !canUseLibraryDrawer {
      closeLibraryDrawer()
    } else if libraryDrawerSection == .spaces {
      libraryDrawerProfileID = nil
    } else if libraryDrawerSection != nil,
      libraryDrawerProfileID != session.selectedSpace.profileID
    {
      closeLibraryDrawer()
    }
    if case .library(let profile, _) = sheet, profile != session.selectedSpace.profileID {
      sheet = nil
    }
    if case .bookmarkEditor(let route) = sheet, !route.matches(self) { sheet = nil }
    if case .recentlyClosed(let space) = sheet, space != session.selectedSpaceID { sheet = nil }
    if case .folder(let route) = sheet, !route.matches(session) { sheet = nil }
    if case .downloads(let profile) = sheet, profile != session.selectedSpace.profileID {
      sheet = nil
    }
    if let current = pageFind, !current.matches(session) { dismissPageFind() }
    for request in consentRequests where !request.stays(in: session) {
      resolveConsent(request.id, accepted: false)
    }
    showConsentOfTabInFront()
  }

  static func preview(showCommand: Bool) -> BrowserStore {
    var session = BrowserSession.fresh()
    for address in ["https://github.com", "https://linear.app", "https://developer.apple.com"] {
      if let url = URL(string: address), let id = session.open(url) { session.togglePin(id) }
    }
    if let url = URL(string: "https://github.com/arcusis/shaar") { session.open(url) }
    let store = BrowserStore(session: session)
    store.commandIsOpen = showCommand
    return store
  }
}
