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
  @ObservationIgnored private var sessionRevision: UInt64 = 0
  var session: BrowserSession {
    didSet {
      sessionRevision &+= 1
      if managedSave != nil {
        pendingManagedSelectionChange = pendingManagedSelectionChange ?? oldValue
      } else {
        dismissSavePromptIfSelectionLeft(oldValue)
      }
      updateHistoryPage(after: oldValue)
    }
  }
  private(set) var isPrivate = false
  let pageShareAnchor = WebShareAnchor()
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
  var sidebarNotice: String?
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

  var localhostRadar = LocalhostPortRadar()
  var commandIsOpen = false {
    didSet {
      if !commandIsOpen { localhostRadar.cancel() }
      if commandIsOpen && !oldValue {
        commandFocusRequest = UUID()
        if !isPrivate {
          library.refreshIfDirty(session.selectedSpace.profileID, section: .history)
        }
      }
    }
  }
  private(set) var commandFocusRequest = UUID() {
    didSet { earlyKeys.start(for: .commandPanel, preservingPendingKeys: commandResumesTyping) }
  }
  private(set) var commandResumesTyping = false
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
      guard commandQuery != oldValue else { return }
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
      guard commandFilter != oldValue else { return }
      if commandFilter != .actions { commandProviderKeyword = nil }
      resetCommandSelection()
    }
  }
  var sidebarIsVisible = true
  @ObservationIgnored private var htmlFullscreenTabs: Set<UUID> = []
  @ObservationIgnored var onHTMLFullscreenChanged: ((Bool) -> Void)?
  private(set) var htmlFullscreenTabID: UUID?
  private(set) var htmlFullscreenPresented = false
  var showsSecondEscapeHint = false
  var isHTMLFullscreen: Bool { htmlFullscreenTabID != nil }
  /// The page in fullscreen covers this window, so its sidebar and toolbar are hidden.
  private(set) var htmlFullscreenFillsWindow = false
  /// The tab whose page is in a fullscreen window of its own.
  private(set) var pageWindowTabID: UUID?
  @ObservationIgnored private weak var fullscreenPresentation: (any HTMLFullscreenPresenting)?
  var separateFullscreen: HTMLFullscreenWindowController? {
    fullscreenPresentation as? HTMLFullscreenWindowController
  }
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
    if htmlFullscreenFillsWindow || isHTMLFullscreen {
      engine?.fileViewerPane.close()
    }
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

  var pageFind: PageFindState?
  private(set) var rendererFailures: [UUID: RendererFailure] = [:]
  @ObservationIgnored var requestedTabCloses: Set<UUID> = []
  @ObservationIgnored private var isClosingTabGroup = false
  @ObservationIgnored private var tabGroupNeedsSave = false
  var sheet: BrowserSheet? {
    didSet {
      if sheet != nil { closeLibraryDrawer() }
      if case .browserImport(let closed) = oldValue, sheet?.id != oldValue?.id {
        closed.isClosed = true
      }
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
  /// Brings the page to the front. False when its question has to wait.
  @ObservationIgnored var mayShowLeaveQuestion: (UUID) -> Bool = { _ in true }
  /// The host's menu commands for the launcher's Actions; nil hides Actions.
  @ObservationIgnored var launcherActions: LauncherActions?
  @ObservationIgnored private var commandSectionsCache: CommandSectionsCache?
  @ObservationIgnored var onInstallDecision: ((String, Bool) -> Void)?
  @ObservationIgnored var onExtensionInstallSheetPresented: (() -> Void)?
  @ObservationIgnored var onExtensionInstallSheetDismissed: (() -> Void)?
  @ObservationIgnored var presentedSheetWasExtensionInstall = false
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
  @ObservationIgnored var importActions: BrowserImportActions?
  @ObservationIgnored var onSpaceRemovalImpact: ((UUID) -> SpaceRemovalImpact)?
  @ObservationIgnored var presentedConsentID: String?
  @ObservationIgnored var isCheckingLeaveQuestion = false
  @ObservationIgnored var consentShownAt: ContinuousClock.Instant?
  @ObservationIgnored var now: () -> ContinuousClock.Instant = { .now }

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
      for: key.query, filter: key.filter, in: session, sources: key.sources)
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
      }, localServers: commandIsOpen ? localhostRadar.servers : [])
    return CommandSectionsKey(
      query: commandQuery, filter: commandFilter, sessionRevision: sessionRevision, sources: sources
    )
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
    let history = isPrivate ? [] : library.history[session.selectedSpace.profileID] ?? []
    localhostRadar.refresh(session: session, history: history)
    commandResumesTyping = false
    commandEditsCurrentURL = false
    commandQuery = ""
    commandProviderKeyword = nil
    commandFilter = nil
    resetCommandSelection()
    pendingSplitPlacement = nil
    if commandIsOpen {
      commandFocusRequest = UUID()
    } else {
      commandIsOpen = true
    }
  }

  /// Buffer keys until AppKit has restored the insertion point after leaving a filter.
  func resumeCommandTyping() {
    commandResumesTyping = true
    commandFocusRequest = UUID()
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
    engine?.dismissExtensionList()
    libraryDrawerSection = section
    libraryDrawerProfileID = section == .spaces ? nil : session.selectedSpace.profileID
    if section != .spaces {
      library.refreshIfDirty(session.selectedSpace.profileID, section: .history)
    } else {
      engine?.fileViewerPane.close()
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
    } else {
      engine?.fileViewerPane.close()
    }
    return true
  }

  func closeLibraryDrawer() {
    if libraryDrawerSection != nil { libraryDrawerSection = nil }
    if libraryDrawerProfileID != nil { libraryDrawerProfileID = nil }
    engine?.fileViewerPane.close()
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
    engine?.dismissExtensionList()
    sheet = .downloads(profileID: session.selectedSpace.profileID)
    engine?.runtime.refreshDownloads(forProfileID: session.selectedSpace.profileID.uuidString)
  }

  func moveCommandSelection(by amount: Int) {
    let results = results
    guard !results.isEmpty else { return }
    let index = commandSelectedRow.index(in: results) + amount
    commandSelectedRow = CommandSelection(index: index, in: results)
  }

  /// Follow the top result as localhost discovery updates it until the user chooses a row.
  private func resetCommandSelection() {
    commandSelectedRow = CommandSelection()
  }

  var submitsTypedAddress: Bool {
    commandEditsCurrentURL && commandFilter == nil && commandSelectedRow.id == nil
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
    return commandSelectedRow.selectedIndex(in: results).map { results[$0] }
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
        let id = openDocumentOrPage(url, foreground: true)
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

  func noteTabSleeping(_ id: UUID) {
    guard session.page(forTabID: id) != nil else { return }
    dismissPageFind(for: id)
    sleepingTabIDs.insert(id)
  }

  func noteTabAwake(_ id: UUID) {
    // Also a change that removes nothing would build the sidebar again.
    guard sleepingTabIDs.contains(id) else { return }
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
    separateFullscreen?.cancelPictureInPicture(for: id)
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

  func closeCurrentPage() {
    guard sheet == nil, !commandIsOpen, let page = session.selectedPage else { return }
    closeTab(page.tab.id)
  }

  func nativeRendererGone(_ id: UUID, profileID: UUID, status: String, exitCode: Int) {
    guard status != "normal", session.profileID(forTabID: id) == profileID,
      let tab = session.page(forTabID: id)?.tab
    else { return }
    requestedTabCloses.remove(id)
    rendererFailures[id] = RendererFailure(
      profileID: profileID, tabID: id, pageURL: tab.url, status: status, exitCode: exitCode)
    dismissPageFind(for: id)
    for request in consentRequests where request.tabID == id {
      resolveConsent(request.id, accepted: false)
    }
  }

  func nativeDocumentCommitted(_ id: UUID, profileID: UUID, sameDocument: Bool = false) {
    guard session.profileID(forTabID: id) == profileID else { return }
    if !sameDocument { dismissPageFind(for: id) }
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
    engine?.dismissExtensionList()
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

  func nativeTabChanged(
    _ id: UUID, url: URL, title: String, allowLocalFileTransition: Bool = false
  ) {
    let existingPage = session.page(forTabID: id)
    if existingPage?.tab.url != url {
      if permissionFrames[id] != nil { permissionFrames[id] = nil }
      if permissionFrameOrigins[id] != nil { permissionFrameOrigins[id] = nil }
    }
    if case .favorite = existingPage,
      let profileID = session.profileID(forTabID: id)
    {
      nativeFavoritePageChanged(id, profileID: profileID, url: url, title: title)
    } else if case .tab(let existingTab) = existingPage {
      let effectiveTitle =
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ? BrowserTab.fallbackTitle(for: url) : title
      let updated: Bool
      if existingTab.url == url && existingTab.title == effectiveTitle {
        updated = false
      } else {
        updated = session.updateTab(
          id, url: url, title: title, allowLocalFileTransition: allowLocalFileTransition)
      }
      let rebookmarked =
        updated
        ? (NavigationInput.isLocalFileURL(url) ? refreshFileBookmark(id) : false)
        : refreshFileBookmark(id, tab: existingTab)
      if updated && existingTab.url != url { fileAccess.release(id) }
      if updated || rebookmarked { save(deferred: true) }
    }
    dismissSavePromptIfPageChanged(id)
  }

  /// Bookmark the original selection before deriving the canonical address that Chromium reports.
  private func openDocumentOrPage(_ url: URL, foreground: Bool) -> UUID? {
    guard url.isFileURL else { return session.open(url, foreground: foreground) }
    guard NavigationInput.isLocalFileURL(url) else { return nil }
    let bookmark = isPrivate ? nil : fileAccess.bookmark(for: url)
    return session.open(
      url.resolvingSymlinksInPath().standardizedFileURL, fileBookmark: bookmark,
      foreground: foreground)
  }

  /// Bookmark a new destination while the previous scope is still held.
  private func refreshFileBookmark(_ id: UUID, tab existingTab: BrowserTab? = nil) -> Bool {
    guard !isPrivate, let tab = existingTab ?? session.page(forTabID: id)?.tab,
      NavigationInput.isLocalFileURL(tab.url),
      tab.fileBookmark == nil,
      let bookmark = fileAccess.bookmark(for: tab.url)
    else { return false }
    return session.setFileBookmark(bookmark, for: id)
  }

  /// Commit the resolved location and bookmark together, even if Chromium never changes the title.
  func launchURL(for tab: BrowserTab) -> URL? {
    guard !isPrivate, NavigationInput.isLocalFileURL(tab.url) else { return tab.url }
    guard let launch = fileAccess.prepare(tab) else { return nil }
    if launch.url != tab.url || launch.bookmark != tab.fileBookmark {
      if launch.url != tab.url {
        let title =
          tab.title == BrowserTab.fallbackTitle(for: tab.url)
          ? BrowserTab.fallbackTitle(for: launch.url) : tab.title
        session.updateTab(tab.id, url: launch.url, title: title)
      }
      session.setFileBookmark(launch.bookmark, for: tab.id)
      save()
    }
    return launch.url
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
  func openValidatedLocalFile(_ fileURL: URL, foreground: Bool = true) -> Bool {
    guard !isPrivate, NavigationInput.isLocalFileURL(fileURL) else { return false }
    if foreground {
      perform(.open(fileURL))
      return true
    }
    guard openDocumentOrPage(fileURL, foreground: false) != nil else { return false }
    save()
    return true
  }

  /// Opens a tab in any space, and shows it only if it is selected.
  func openTab(_ url: URL, in spaceID: UUID, fileBookmark: Data? = nil, isSelected: Bool) -> UUID? {
    guard
      let tab = session.open(url, in: spaceID, fileBookmark: fileBookmark, foreground: isSelected)
    else { return nil }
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

  /// Disconnects a retired window even if AppKit still holds its view hierarchy.
  func detachWindow() {
    engine = nil
    managedSave = nil
    visitMediaDeviceChoices.removeAll()
    sharedPinID = nil
    storeWithMoreTabs = nil
    historyCommands = nil
    launcherActions = nil
    importActions = nil
    mediaDevices = .unavailable
    library.onLoad = nil
    library.onMutation = nil
    library.historySearch.onSearch = nil
    onSessionChanged = nil
    onRestoreSessionBackup = nil
    onDismissSessionRecovery = nil
    onHTMLFullscreenChanged = nil
    onTransferTabFromAnotherWindow = nil
    onCloseTab = nil
    onShowExtensionSettings = nil
    onPageStays = nil
    mayShowLeaveQuestion = { _ in true }
    onInstallDecision = nil
    onExtensionInstallSheetPresented = nil
    onExtensionInstallSheetDismissed = nil
    presentedSheetWasExtensionInstall = false
    onWebsitePermissionDecision = nil
    onDesktopCaptureDecision = nil
    onWebShareDecision = nil
    onPrintDecision = nil
    onExternalAppDecision = nil
    onDeviceChooserDecision = nil
    onHTTPAuthDecision = nil
    onJavaScriptDialogDecision = nil
    onInstallUpdateAnyway = nil
    onSavePromptDecision = nil
    onFindRequest = nil
    onStopFinding = nil
    onNavigatePage = nil
    onReloadPage = nil
    onStopPage = nil
    onMediaCommand = nil
    onAutomaticPictureInPictureChanged = nil
    onSetSpaceProfile = nil
    onNewProfile = nil
    onExportBookmarks = nil
    onSpaceRemovalImpact = nil
  }

  private func reconcileTransientState() {
    let needsLiveTabIDs =
      !splitTabRecency.isEmpty || !sleepingTabIDs.isEmpty || !permissionFrames.isEmpty
      || !permissionFrameOrigins.isEmpty || !requestedTabCloses.isEmpty
      || fileAccess.heldScopeCount > 0 || tabDrag != nil || sidebarDrag != nil
      || pendingSplitPlacement != nil || !visitMediaDeviceChoices.isEmpty
    if needsLiveTabIDs {
      var liveTabIDs = Set<UUID>()
      let tabCount = session.spaces.reduce(session.favoritePages.count) { $0 + $1.tabs.count }
      liveTabIDs.reserveCapacity(tabCount)
      for space in session.spaces {
        for tab in space.tabs { liveTabIDs.insert(tab.id) }
      }
      for page in session.favoritePages {
        liveTabIDs.insert(page.tab.id)
      }
      if splitTabRecency.contains(where: { !liveTabIDs.contains($0) }) {
        splitTabRecency.removeAll { !liveTabIDs.contains($0) }
      }
      if !sleepingTabIDs.isSubset(of: liveTabIDs) {
        sleepingTabIDs.formIntersection(liveTabIDs)
      }
      fileAccess.release(keeping: liveTabIDs)
      if !requestedTabCloses.isEmpty {
        requestedTabCloses.formIntersection(liveTabIDs)
      }
      if let tabDrag, !liveTabIDs.contains(tabDrag.tabID) { self.tabDrag = nil }
      if case .tab(_, _, let tabID) = sidebarDrag, !liveTabIDs.contains(tabID) {
        sidebarDrag = nil
      }
      if let pendingSplitPlacement, !liveTabIDs.contains(pendingSplitPlacement.target) {
        dismissCommand()
      }
      if visitMediaDeviceChoices.keys.contains(where: { !liveTabIDs.contains($0.tabID) }) {
        visitMediaDeviceChoices = visitMediaDeviceChoices.filter {
          liveTabIDs.contains($0.key.tabID)
        }
      }
      if permissionFrames.keys.contains(where: { !liveTabIDs.contains($0) }) {
        permissionFrames = permissionFrames.filter { liveTabIDs.contains($0.key) }
      }
      if permissionFrameOrigins.keys.contains(where: { !liveTabIDs.contains($0) }) {
        permissionFrameOrigins = permissionFrameOrigins.filter { liveTabIDs.contains($0.key) }
      }
    }
    if rendererFailures.values.contains(where: { !$0.belongs(to: session) }) {
      rendererFailures = rendererFailures.filter { $0.value.belongs(to: session) }
    }
    if !canUseLibraryDrawer {
      closeLibraryDrawer()
    } else if libraryDrawerSection == .spaces {
      if libraryDrawerProfileID != nil { libraryDrawerProfileID = nil }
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
