// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import CoreSpotlight
import SwiftUI
import os

@MainActor
final class NativeBrowserMenu: NSMenu {
  @preconcurrency override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
    if event.type == .keyDown {
      let keys = KeyboardLayoutKey.candidateKeys(for: event)
      let directKey: String? =
        if keys.contains("n"),
          modifiers == .command || modifiers == [.command, .shift]
            || modifiers == [.command, .option]
        {
          "n"
        } else if keys.contains("w"), modifiers == [.command, .shift] {
          // Dispatch Shift-Command-W without the ~200 ms menu-bar highlight flash so
          // closing a window with hundreds of tabs leaves the screen within 500 ms.
          "w"
        } else {
          nil
        }
      if let directKey {
        for section in items.compactMap(\.submenu) {
          section.update()
          guard
            let index = section.items.firstIndex(where: {
              $0.keyEquivalent.lowercased() == directKey
                && $0.keyEquivalentModifierMask.intersection([.command, .option, .control, .shift])
                  == modifiers
            }), section.items[index].isEnabled
          else { continue }
          section.performActionForItem(at: index)
          return true
        }
        return false
      }
    }
    return super.performKeyEquivalent(with: event)
  }
}

enum BrowserMenuCommand: String, CaseIterable {
  case newWindow, newPrivateWindow, newMiniWindow, newTab, search, newSpace, editSpace, closeTab,
    sharePage,
    print, savePage, closeWindow, addFavorite
  case openFile
  case reopenClosed, reopenClosedWindow, restorePreviousSession, recentlyClosed, bookmarkPage,
    bookmarks, exportBookmarks, importFromBrowser, history,
    clearHistory, downloads, pasteAndGo
  case back, forward, find, findNext, findPrevious, sidebar, nextSpace, previousSpace, reload,
    hardReload, stopLoading, developerTools, chromiumDeveloperTools, zoomIn, zoomOut, actualSize
  case nextWindow, previousWindow
  case splitView
  case extensions, help, minimizeWindow, zoomWindow, bringAllToFront, fullScreen, settings, quit,
    createFolder
  case checkForUpdates, inspector, inspectorCopy, inspectorSource, inspectorAgentCopy

  static var showAllHistoryTitle: String { ShellL10n.string("Show All History") }
}

enum PageZoomMenuRouter {
  static func route(
    _ command: BrowserMenuCommand, focusedTabID: UUID?,
    perform: (String, UUID) -> Bool
  ) -> Bool {
    guard let focusedTabID else { return false }
    let action: String
    switch command {
    case .zoomIn: action = "in"
    case .zoomOut: action = "out"
    case .actualSize: action = "reset"
    default: return false
    }
    return perform(action, focusedTabID)
  }
}

/// Reuse a single timer through a burst of move or programmatic resize notifications.
/// AppKit sends a definitive end notification for interactive resizing.
@MainActor
final class WindowGeometryCoalescer {
  private(set) var timer: Timer?
  var save: (() -> Void)?

  func changed(inLiveResize: Bool) {
    if inLiveResize {
      cancel()
      return
    }
    if let timer {
      timer.fireDate = Date(timeIntervalSinceNow: 0.25)
      return
    }
    timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated { self?.flush() }
    }
  }

  func flush() {
    cancel()
    save?()
  }

  func cancel() {
    timer?.invalidate()
    timer = nil
  }

  isolated deinit { timer?.invalidate() }
}

@MainActor
final class NativeBrowserContext {
  let id: UUID
  let nativeID: String
  let window: NSWindow
  let store: BrowserStore
  let engine: BrowserEngine
  let hosting: NSHostingView<BrowserWindow?>
  let contentView: NSView
  var htmlFullscreen: any HTMLFullscreenPresenting = HTMLFullscreenPresentation()
  let pageWindows: FullscreenPageWindows
  var observers: [NSObjectProtocol] = []
  var windowPresenceObservers: WindowPresenceObservers?
  let handoff = BrowserHandoff.Publisher()
  let geometry = WindowGeometryCoalescer()
  /// False for a window that a page opened without a user gesture, until the user goes there.
  var mayTakeKeyboard = true
  /// The window that was in use when a page opened this one.
  var openedOver: UUID?
  /// True for a window that a page opened for an agent, until the user goes there.
  var staysBehind = false
  /// True for a window that comes behind only when the user has left fullscreen.
  var waitsForFullscreen = false

  init(
    id: UUID, nativeID: String, window: NSWindow, store: BrowserStore, engine: BrowserEngine,
    hosting: NSHostingView<BrowserWindow?>, contentView: NSView
  ) {
    self.id = id
    self.nativeID = nativeID
    self.window = window
    self.store = store
    self.engine = engine
    self.hosting = hosting
    self.contentView = contentView
    pageWindows = FullscreenPageWindows(store: store, engine: engine)
  }
}

/// The same host manages production windows and hidden disposable test windows.
@MainActor
final class NativeBrowserHost:
  NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate
{
  enum Presentation { case visible, hiddenProbe }

  let events: BrowserRuntimeEvents
  let workspace: BrowserWorkspaceStore
  private(set) var contexts: [UUID: NativeBrowserContext] = [:]
  private var appClosingWindows: Set<UUID> = []
  /// Windows opened by AI agents; they must not consume or overwrite the user's closed windows.
  private var agentOpenedWindows: Set<UUID> = []
  /// Closing windows whose tabs were already restored synchronously because `canComeBack` was
  /// already false when the user reopened Shaar.
  private var alreadyRestoredClosingWindows: Set<UUID> = []
  private(set) var menu: NSMenu?
  private lazy var aboutWindow = AboutWindow()

  @objc private func showAbout(_ sender: NSMenuItem) {
    aboutWindow.makeKeyAndOrderFront(sender)
  }

  private var activeAboutWindow: NSWindow? {
    guard let window = keyWindow(), window is AboutWindow || window is AcknowledgementsWindow else {
      return nil
    }
    return window
  }

  private(set) var lastError: String?
  var lastClosedWindowSnapshot: WorkspaceWindow? { workspace.lastClosedWindow }
  private let presentation: Presentation
  private let usesPrimaryWindow: Bool
  let keyWindow: () -> NSWindow?
  var isAppActive: () -> Bool = { NSApp?.isActive == true }
  private var appIsActive: Bool {
    isAppActive() || contexts.values.contains { $0.window.isKeyWindow }
  }
  private var fullscreenEnd: FullscreenEndObserver?
  private let floatingPages = FloatingPageWindows()
  private let locationQuestion = LocationQuestion()
  /// Nil for a hidden host, which must not open a panel.
  var bookmarkExport: BookmarkExportCommand?
  private let screens: () -> [NSRect]
  private let runOpenFilePanel: (NSOpenPanel) -> NSApplication.ModalResponse
  /// Shows the restored windows. Tests hold them back, so that nothing comes on the screen.
  private let revealWindows: (@escaping () -> Void) -> Void
  private let presentFirstRunSetup: (FirstRunSetupWindow) -> Void
  /// Save offers that browser and mini windows show; follows the Settings switch.
  private let savePromptKinds: SavePromptKindsProvider
  let preferences: BrowserPreferencesStore
  /// Tests put stores here that leave nothing on disk.
  var webKitStores: () -> WebKitStores = { WebKitStores() }
  var textInputSessionGuard: TextInputSessionGuard = .shared
  #if !SHAAR_APPSTORE
    /// Tests override this so `zermCurrentPage()` can be exercised without activating NSApp.
    var zermAppIsActive: () -> Bool = { NSApp?.isActive == true }
  #endif
  private let downloadDirectoryApplier: ProfileDownloadDirectoryApplier?
  let sharedExtensions: SharedExtensionSettingsModel?
  private(set) var settingsController: BrowserSettingsController?
  private var restoreSettingsFocusAfterInstallSheet = false
  private var privateHost: PrivateBrowserHost?
  /// How the page of a new private window goes fullscreen. A probe simulates its windows.
  lazy var privateFullscreen: (FullscreenPageWindows) -> any HTMLFullscreenPresenting = {
    [runtime = events.runtime] in
    guard FullscreenPageWindows.areEnabled(for: runtime) else {
      return HTMLFullscreenPresentation()
    }
    return HTMLFullscreenWindowController(host: $0.host)
  }
  var privateWindowOwners: [PrivateBrowserHost.Owner] { privateHost?.ownedWindows ?? [] }
  private(set) var miniWindows: [String: MiniBrowserController] = [:]
  private var miniWindowOrder: [String] = []
  private(set) var accountSignIns: [String: ProfileAccountSignIn] = [:]
  private(set) var profileOnboarding: ProfileOnboardingWindow?
  /// Nil until the engine runs.
  private(set) var unsavedProfiles: UnsavedProfileData?
  var firstRunSetup: FirstRunSetupWindow?
  private let firstRunMarker: URL?
  private var awaitingWorkspaceReveal = false
  /// The user works in another program and did not ask for Shaar.
  private let startsBehind: Bool
  private(set) var pendingURLs: [URL] = []
  private var pendingHandoffURLs: [URL] = []
  private(set) var pendingFileURLs: [URL] = []
  private var pendingSpotlight: SpotlightDestination?
  private var pendingServices: [BrowserServiceRequest] = []
  private var previousServicesProvider: Any?
  private lazy var servicesProvider = BrowserServicesProvider { [weak self] request in
    self?.receiveService(request) ?? false
  }
  private var claimedPrimary = false
  private var applicationDelegateInstalled = false
  private weak var installedApplication: NSApplication?
  private weak var previousApplicationDelegate: (any NSApplicationDelegate)?
  private var handledEvents: [AEEventID] = []
  private var storeRemoval: Task<Void, Never>?
  private var extensionReconciliation: Task<Void, Never>?
  private var started = false
  var startupFailed = false
  private(set) var restartRequested = false
  /// Set from Sparkle's Install and Relaunch until its quit is cancelled or the update cycle ends.
  private(set) var updateRelaunchPending = false
  private var shortcutMonitor: Any?
  private var personInputMonitor: Any?
  private var previousMenu: NSMenu?
  private var previousServicesMenu: NSMenu?
  private var previousWindowsMenu: NSMenu?
  private var previousHelpMenu: NSMenu?
  private var engineRequestedWindows: Set<String> = []
  private var authoredPopupWindows: Set<String> = []
  /// Requested window type (`"normal"`, `"popup"`, or `"app"`) keyed by native window ID.
  var requestedWindowTypes: [String: String] = [:]
  var quitQuestion = QuitQuestion()
  var terminate: () -> Void = { NSApp.terminate(nil) }
  /// Set only by the production entry point; probes and tests never check for updates.
  #if !SHAAR_APPSTORE
    var updater: AppUpdater?
  #endif
  var onClosed: ((UUID, Bool) -> Void)?

  init(
    events: BrowserRuntimeEvents, workspace: BrowserWorkspaceStore,
    preferences: BrowserPreferencesStore = BrowserPreferencesStore(),
    sharedExtensions: SharedExtensionSettingsModel? = nil,
    presentation: Presentation = .visible, usesPrimaryWindow: Bool = true,
    firstRunMarker: URL? = nil,
    keyWindow: @escaping () -> NSWindow? = { NSApp?.keyWindow ?? NSApp?.mainWindow },
    screens: @escaping () -> [NSRect] = { NativeWindowPlacement.visibleFrames() },
    runOpenFilePanel: @escaping (NSOpenPanel) -> NSApplication.ModalResponse = { $0.runModal() },
    savePromptKinds: @escaping SavePromptKindsProvider = {
      SavePromptPreferences.browserWindowKinds()
    },
    revealWindows: @escaping (@escaping () -> Void) -> Void = { $0() },
    presentFirstRunSetup: @escaping (FirstRunSetupWindow) -> Void = { $0.show() },
    startsBehind: Bool = BackgroundStart.isThisOne
  ) {
    self.events = events
    self.savePromptKinds = savePromptKinds
    self.workspace = workspace
    self.preferences = preferences
    self.sharedExtensions = sharedExtensions
    self.firstRunMarker = firstRunMarker
    if let shaar = events.runtime as? ARCShaarRuntime {
      downloadDirectoryApplier = Self.makeDownloadDirectoryApplier(runtime: shaar)
    } else {
      downloadDirectoryApplier = nil
    }
    self.presentation = presentation
    bookmarkExport = presentation == .visible ? BookmarkExportCommand() : nil
    self.usesPrimaryWindow = usesPrimaryWindow
    self.keyWindow = keyWindow
    self.screens = screens
    self.runOpenFilePanel = runOpenFilePanel
    self.revealWindows = revealWindows
    self.presentFirstRunSetup = presentFirstRunSetup
    self.startsBehind = startsBehind
    super.init()
    floatingPages.owners = { [weak self] in self?.floatingPageOwners ?? [] }
    workspace.onRestoreSessionBackup = { [weak self] backup in
      self?.restoreSessionBackup(backup)
    }
    events.onQuitRequested = { [weak self] in self?.quitRequested() }
    events.onQuitCancelled = { [weak self] in self?.quitCancelled() }
    events.isUpdateRelaunchPending = { [weak self] in self?.updateRelaunchPending == true }
  }

  isolated deinit {
    detach()
  }

  /// The window that browser commands act on: the key window, or the browser window behind a key
  /// picture-in-picture window or a page's own fullscreen window.
  private var commandWindow: NSWindow? {
    let key = keyWindow()
    if let context = contexts.values.first(where: {
      $0.engine.webKitTabs.fullscreenPage(withKeyboardIn: key, of: $0.window) != nil
    }) {
      return context.window
    }
    guard let window = floatingPages.commandWindow(for: key) else { return nil }
    let owner =
      contexts.values.first { $0.htmlFullscreen.pageWindow === window }?.window
      ?? miniWindows.values.first { $0.htmlFullscreen.pageWindow === window }?.window
    return owner ?? window
  }

  private var floatingPageOwners: [FloatingPageWindows.Owner] {
    func owner(_ window: NSWindow, _ store: BrowserStore, _ engine: BrowserEngine?)
      -> FloatingPageWindows.Owner
    {
      // Key-window notifications only need identity. Walk titles lazily for
      // floating documents that Chromium cannot match to a video window.
      .init(
        window: window,
        hasPageTitle: { title in
          store.session.spaces.contains { space in space.tabs.contains { $0.title == title } }
            || store.session.favoritePages.contains { $0.tab.title == title }
        },
        video: engine?.pictureInPictureControls.videoWindow)
    }
    return openContexts.map { owner($0.window, $0.store, $0.engine) }
      + miniWindows.values.map { owner($0.window, $0.store, $0.engine) }
      + privateWindowOwners.map { owner($0.window, $0.store, nil) }
  }

  /// A routed command moves the keyboard too, so what it opens can be typed into. A click on a
  /// floating video leaves the other app active, so Shaar has to come forward as well.
  private func bringFloatingOwnerForward() {
    guard presentation == .visible, let floating = floatingPages.floatingWindow(for: keyWindow())
    else { return }
    floatingPages.owner(of: floating)?.bringForward()
  }

  /// The close shortcuts close the floating window itself, never the tab or window behind it.
  private func floatingWindow(closedBy command: BrowserMenuCommand) -> NSWindow? {
    guard command == .closeTab || command == .closeWindow else { return nil }
    return floatingPages.floatingWindow(for: keyWindow())
  }

  private func closeFloatingWindow(_ window: NSWindow) {
    let controls = (contexts.values.map(\.engine) + miniWindows.values.map(\.engine))
      .map(\.pictureInPictureControls).first { $0.videoWindow === window }
    if let controls { controls.close() } else { window.close() }
  }

  /// The windows without those that are closing and off the screen already.
  private var openContexts: [NativeBrowserContext] {
    contexts.values.filter { !$0.engine.hasLeftScreen }
  }

  /// A window is a popup only when requested with type `"popup"` or `"app"` and holding at most 1
  /// ordinary tab. Type `"normal"` is a regular window, and a popup with multiple ordinary tabs
  /// becomes a regular window too.
  func isPopup(_ context: NativeBrowserContext, snapshot: WorkspaceWindow? = nil) -> Bool {
    guard let type = requestedWindowTypes[context.nativeID], type == "popup" || type == "app"
    else { return false }
    let ordinaryCount: Int
    if let snapshot {
      ordinaryCount = snapshot.tabsOfItsOwn.count
    } else if let window = workspace.workspace.window(context.id)?.withoutTemporaryTabs() {
      ordinaryCount = window.tabsOfItsOwn.count
    } else {
      ordinaryCount = context.store.session.spaces.reduce(0) { total, space in
        total + space.tabs.filter { !$0.isPinned }.count
      }
    }
    return ordinaryCount <= 1
  }

  /// Regular windows opened by the user (excluding background agent windows and popups).
  private var humanOpenContexts: [NativeBrowserContext] {
    openContexts.filter { !agentOpenedWindows.contains($0.id) && !isPopup($0) }
  }

  /// The window in use, or the one used last.
  private var currentContext: NativeBrowserContext? { activeContext ?? lastContext }

  private var lastContext: NativeBrowserContext? {
    openContexts.first { $0.id == workspace.workspace.focusedWindowID } ?? openContexts.first
  }

  /// Whether a closing context is a regular user window with ordinary tabs (excluding agent
  /// windows, engine-requested/authored popups, and empty/pinned-only windows).
  private func isRecoverableClosingRegularWindow(_ context: NativeBrowserContext) -> Bool {
    guard !agentOpenedWindows.contains(context.id) else { return false }
    let snapshot = workspace.workspace.window(context.id)?.withoutTemporaryTabs()
    return Self.shouldRecordClosedWindow(snapshot, isPopup: isPopup(context, snapshot: snapshot))
  }

  /// The window that is closing and off the screen already. Reopening brings it back, unless
  /// another one was closed after it.
  private var leavingContext: NativeBrowserContext? {
    recoverableLeavingContext(onlyRegularWithTabs: false)
  }

  private func recoverableLeavingContext(onlyRegularWithTabs: Bool) -> NativeBrowserContext? {
    let leaving = contexts.values.filter { context in
      context.engine.canComeBack
        && (!onlyRegularWithTabs || isRecoverableClosingRegularWindow(context))
    }.compactMap { context in
      context.engine.offScreen.since.map { (context: context, since: $0) }
    }
    guard let last = leaving.max(by: { $0.since < $1.since }) else { return nil }
    if let closed = workspace.lastClosedAt, closed > last.since { return nil }
    return last.context
  }

  /// A regular user window with ordinary tabs that has already left the screen and whose last page
  /// is finishing close (`canComeBack == false`), so it cannot come back live but still holds its
  /// tabs in the workspace until `closed(_:quitting:)` runs.
  private var finishingClosingContext: NativeBrowserContext? {
    let finishing = contexts.values.filter {
      $0.engine.hasLeftScreen && !$0.engine.canComeBack && isRecoverableClosingRegularWindow($0)
    }.compactMap { context in
      context.engine.offScreen.since.map { (context: context, since: $0) }
    }
    return finishing.max(by: { $0.since < $1.since })?.context
  }

  private var canReopenWindow: Bool { leavingContext != nil || lastClosedWindowSnapshot != nil }

  /// The close shortcuts close the window for connecting an account, which has no tabs to close.
  private func accountSignIn(closedBy command: BrowserMenuCommand) -> ProfileAccountSignIn? {
    guard command == .closeTab || command == .closeWindow, let window = keyWindow() else {
      return nil
    }
    return accountSignIns.values.first { $0.owns(window) }
  }

  /// The close shortcuts close setup and New Profile, which have no tabs to close either.
  private func setupWindow(closedBy command: BrowserMenuCommand) -> NSWindow? {
    guard command == .closeTab || command == .closeWindow, let window = keyWindow() else {
      return nil
    }
    return [firstRunSetup?.window, profileOnboarding?.window].first { $0 === window } ?? nil
  }

  var activeContext: NativeBrowserContext? {
    let window = commandWindow
    if let owned = contexts.values.first(where: {
      $0.window === window && !$0.engine.isClosed && !$0.engine.hasLeftScreen
        && events.runtime.window(forID: $0.nativeID) != nil
    }) {
      return owned
    }
    if presentation == .hiddenProbe && keyWindow() == nil,
      let focusedID = workspace.workspace.focusedWindowID,
      let focused = contexts[focusedID], !focused.engine.isClosed, !focused.engine.hasLeftScreen,
      events.runtime.window(forID: focused.nativeID) != nil
    {
      return focused
    }
    return contexts.values.first {
      guard !$0.engine.isClosed, !$0.engine.hasLeftScreen,
        case .popup(let popup) = $0.engine.extensionPanel
      else {
        return false
      }
      return events.runtime.view(forExtensionPopupID: popup.id)?.window === window && window != nil
    }
  }

  var activeMiniWindow: MiniBrowserController? {
    let window = commandWindow
    return miniWindows.values.first { !$0.engine.isClosed && $0.window === window }
  }

  private var activeBrowser: (store: BrowserStore, window: NSWindow)? {
    privateHost?.activeOwner.map { ($0.store, $0.window) }
      ?? activeContext.map { ($0.store, $0.window) }
  }

  private var activeBrowserStore: BrowserStore? { activeBrowser?.store }

  private var copyURLTarget: (store: BrowserStore?, menusEnabled: Bool) {
    guard !events.runtime.isQuitting else { return (nil, false) }
    if let mini = activeMiniWindow {
      return (mini.store, mini.window.attachedSheet == nil)
    }
    if let owner = privateHost?.activeOwner {
      return (owner.store, owner.window.attachedSheet == nil)
    }
    guard let context = activeContext else { return (nil, false) }
    return (context.store, context.window.attachedSheet == nil)
  }

  private func removeWebKitStore(ofDeletedProfile profileID: UUID) {
    preferences.updateWebKit { $0.storesToRemove.insert(profileID) }
    removeWebKitStoresLeftBehind(after: .zero)
  }

  /// WebKit lets go of a store a moment after its last page. What cannot be removed now is tried
  /// again after the next start.
  private func removeWebKitStoresLeftBehind(after delay: Duration) {
    guard !preferences.webKit.storesToRemove.isEmpty else { return }
    storeRemoval?.cancel()
    storeRemoval = Task(priority: .utility) { [weak self] in
      for attempt in 0..<20 {
        let wait: Duration = attempt == 0 ? delay : .milliseconds(250)
        do { try await Task.sleep(for: wait, tolerance: wait / 10) } catch { return }
        guard !Task.isCancelled, let self, !self.preferences.webKit.storesToRemove.isEmpty
        else { return }
        await WebKitProfileData().removeDeletedStores(noting: self.preferences) { id in
          self.workspace.workspace.catalog.profiles.contains { $0.id == id }
        }
        if self.preferences.webKit.storesToRemove.isEmpty { return }
      }
    }
  }

  func restore() throws {
    guard !started else { throw WorkspaceError.invalidState }
    started = true
    let startsFresh =
      presentation == .visible
      && BrowserRestart.startsFresh(arguments: ProcessInfo.processInfo.arguments)
    if startsFresh {
      let oldWindows = workspace.workspace.windows.map(\.id)
      _ = try workspace.newWindow(from: workspace.workspace.focusedWindowID)
      for id in oldWindows { try workspace.removeWindow(id) }
    }
    if workspace.workspace.windows.isEmpty {
      if !startsFresh, let lastClosed = workspace.lastClosedRegularWindowForAutoRestore {
        _ = try workspace.restoreWindow(lastClosed, removeFromArchive: false)
        workspace.finishRestoringLastClosedWindow(lastClosed)
        workspace.reconcileRecoveryBannerAfterLaunch()
      } else {
        try workspace.newWindow()
      }
    }
    workspace.persistSnapshot()
    let focused = workspace.workspace.focusedWindowID
    for record in workspace.workspace.windows { try attach(record.id, source: nil) }
    let privateHost = PrivateBrowserHost(
      runtime: events.runtime, presentsWindows: presentation == .visible,
      keyWindow: { [weak self] in self?.commandWindow },
      isUpdateRelaunchPending: { [weak self] in self?.updateRelaunchPending == true },
      preferences: preferences,
      fullscreen: { [weak self] in
        self?.privateFullscreen($0) ?? HTMLFullscreenPresentation()
      },
      showSettings: { [weak self] in
        // No profile: Settings receives nothing from the private window.
        self?.settingsController?.show(for: nil)
      },
      sourceProfileID: { [weak self] in
        self?.privateWindowSourceProfileID()
      })
    self.privateHost = privateHost
    privateHost.installCallbacks()
    events.onWindowRequest = { [weak self] profile, type, userGesture, bounds in
      self?.requestedWindow(
        profile: profile, type: type, userGesture: userGesture, bounds: bounds)
    }
    events.onTabClosed = { [weak self] _, windowID in
      self?.closeEmptyAuthoredPopup(windowID: windowID)
    }
    events.onWindowShowRequest = { [weak self] window, active in
      self?.showRequestedWindow(window, active: active)
    }
    events.onDevToolsOpenURLRequest = { [weak self] payload in
      self?.openDevToolsRequestedURL(payload)
    }
    events.onNewTabWillAdopt = { [weak self] tab, profile, opener in
      self?.prepareNewTab(tab, profile: profile, opener: opener)
    }
    settingsController = BrowserSettingsController(
      workspace: workspace, preferences: preferences, runtime: events.runtime,
      sharedExtensions: sharedExtensions,
      downloadDirectoryApplier: downloadDirectoryApplier,
      presentation: presentation == .visible ? .visible : .hiddenProbe)
    unsavedProfiles = settingsController?.state.profileBackend.map { backend in
      UnsavedProfileData(
        backend: backend,
        directory: { [events] in
          events.runtime.profileDataDirectory(forProfileID: $0.uuidString)
        }, defaults: presentation == .visible ? .standard : nil)
    }
    if presentation == .visible, let sharedExtensions {
      extensionReconciliation = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(2), tolerance: .milliseconds(200)) } catch {
          return
        }
        guard let self else { return }
        let activeProfileIDs = Set(
          self.contexts.values.map(\.store.session.selectedSpace.profileID))
        await sharedExtensions.reconcileLoadedProfiles(activeProfileIDs)
      }
    }
    settingsController?.setClosePrivateWindowsHandler { [weak self] profileID in
      guard let self else { throw CocoaError(.userCancelled) }
      try await self.privateHost?.closeWindows(sourceProfileID: profileID.uuidString)
    }
    settingsController?.setProfileDeletionLifecycleHandlers(
      prepare: { [weak self] profileID in
        guard let self else { throw CocoaError(.userCancelled) }
        // A sign-in window would go on writing into the profile while the engine deletes it.
        self.cancelAccountSignIns(for: profileID)
        for context in Array(self.contexts.values) {
          await context.engine.prepareForProfileDeletion(profileID)
        }
        await self.closeMiniWindows(ofProfile: profileID)
      },
      finish: { [weak self] profileID, deleted in
        guard let self else { return }
        for context in Array(self.contexts.values) {
          context.engine.finishProfileDeletion(profileID, deleted: deleted)
        }
        if deleted { self.removeWebKitStore(ofDeletedProfile: profileID) }
      })
    settingsController?.setClearHistoryHandler { [weak self] in
      self?.events.historyClearing(profileID: $0)
    }
    settingsController?.setOpenSpaceHandler { [weak self] in self?.openSpaceFromSettings($0) }
    settingsController?.setAccountHandlers(
      connect: { [weak self] profile, option in
        self?.runSavedProfileSignIn(
          profile, provider: option.provider, purpose: .signIn, option: option)
      },
      disconnect: { [weak self] profile, provider in
        self?.runSavedProfileSignIn(profile, provider: provider, purpose: .signOut)
      })
    settingsController?.setAddProfileHandler { [weak self] in self?.presentNewProfile() }
    #if !SHAAR_APPSTORE
      settingsController?.setUpdater { [weak self] in self?.updater }
    #endif
    settingsController?.setRestartHandler { [weak self] in
      self?.restartForLanguageChange()
    }
    #if !SHAAR_APPSTORE
      if presentation == .visible { AgentControl.shared.start(in: self) }
    #endif
    installMenus()
    removeWebKitStoresLeftBehind(after: .seconds(20))
    if presentation == .visible { deleteUnsavedProfilesLeftBehind(after: .seconds(20)) }
    awaitingWorkspaceReveal = presentation == .visible
    // First what other apps asked for, so that a link that started Shaar opens in front at once.
    for url in pendingURLs { openExternalURL(url) }
    pendingURLs.removeAll()
    for url in pendingFileURLs { openFileURL(url) }
    pendingFileURLs.removeAll()
    for request in pendingServices { _ = receiveService(request) }
    pendingServices.removeAll()
    if presentation == .visible {
      floatingPages.start()
      locationQuestion.start()
      let showBrowserWindows = { [weak self] in
        guard let self, !self.events.runtime.isQuitting, !self.events.router.isQuitting else {
          return
        }
        self.awaitingWorkspaceReveal = false
        let focusedWindow = (focused.flatMap { self.contexts[$0] } ?? self.contexts.values.first)?
          .window
        let backgroundBrowserWindows = self.contexts.values
          .filter { $0.window !== focusedWindow }
          .map(\.window)
        let openMiniWindows = self.miniWindowOrder.compactMap { id -> NSWindow? in
          guard let mini = self.miniWindows[id], !mini.engine.isClosed else { return nil }
          return mini.window
        }
        if self.startsBehind {
          self.revealBehind([focusedWindow].compactMap(\.self) + backgroundBrowserWindows)
        } else {
          Self.revealLaunchWindows(
            backgroundBrowserWindows: backgroundBrowserWindows,
            focusedBrowserWindow: focusedWindow,
            miniWindows: openMiniWindows,
            orderFront: { $0.orderFront(nil) },
            makeKeyAndOrderFront: { $0.makeKeyAndOrderFront(nil) })
        }
        if self.workspace.historyImportWasInterrupted,
          let context = self.contexts.values.first(where: { $0.window === focusedWindow })
        {
          context.store.offerHistoryImportRecovery(in: context.window)
        }
        self.resumePendingHandoffs()
        #if !SHAAR_APPSTORE
          self.notifyUpdaterBrowserWindowVisible()
        #endif
        self.continuePendingSpotlight()
      }
      let revealWorkspace = { [weak self] in
        guard let self, !self.events.runtime.isQuitting, !self.events.router.isQuitting else {
          return
        }
        // The setup waits for a start by the user.
        if !self.startsBehind, let firstRunMarker = self.firstRunMarker,
          let context = focused.flatMap({ self.contexts[$0] }) ?? self.contexts.values.first
        {
          let setup = FirstRunSetupWindow(
            model: FirstRunSetupModel(
              store: context.store, workspace: self.workspace,
              location: FirstRunLocation(application: Bundle.main.bundleURL),
              browserImport: context.store.makeBrowserImport()),
            marker: firstRunMarker)
          setup.onClose = { [weak self] in
            self?.firstRunSetup = nil
            showBrowserWindows()
          }
          self.firstRunSetup = setup
          self.presentFirstRunSetup(setup)
        } else {
          showBrowserWindows()
        }
      }
      revealWindows(revealWorkspace)
    }
    if !awaitingWorkspaceReveal { continuePendingSpotlight() }
    if presentation == .hiddenProbe { resumePendingHandoffs() }
  }

  @discardableResult
  func newWindow(from sourceID: UUID? = nil) throws -> UUID {
    guard started, !events.runtime.isQuitting else { throw WorkspaceError.invalidState }
    let source = sourceID.flatMap { contexts[$0]?.window.frame }
    let id = try workspace.newWindow(from: sourceID)
    try attachNewWindow(id, source: source)
    if presentation == .visible { contexts[id]?.window.makeKeyAndOrderFront(nil) }
    return id
  }

  private func attachNewWindow(_ id: UUID, source: NSRect?) throws {
    do { try attach(id, source: source) } catch {
      try? workspace.removeWindow(id)
      if events.runtime.window(forID: id.uuidString) != nil {
        events.runtime.closeWindowID(id.uuidString)
      }
      throw error
    }
  }

  /// Opens a window behind the one the user works in and leaves the keyboard there.
  func openWindowBehind(showing spaceID: UUID) throws -> NativeBrowserContext {
    let front = workspace.workspace.focusedWindowID.flatMap { contexts[$0] }
    let id = try createWorkspaceWindowForSettingsSpace(spaceID)
    try attachNewWindow(id, source: front?.window.frame)
    guard let context = contexts[id] else { throw WorkspaceError.invalidState }
    agentOpenedWindows.insert(id)
    context.mayTakeKeyboard = false
    if let front { try workspace.focusWindow(front.id) }
    if presentation == .visible { placeBehind(context) }
    return context
  }

  func placeBehind(_ context: NativeBrowserContext) {
    let front = workspace.workspace.focusedWindowID.flatMap { contexts[$0] }
    context.waitsForFullscreen = isInFullscreen(front)
    guard !context.waitsForFullscreen else { return watchFullscreen() }
    if let front, front !== context, front.window.isVisible {
      context.window.order(.below, relativeTo: front.window.windowNumber)
    } else {
      context.window.orderBack(nil)
    }
  }

  /// During fullscreen macOS gives each window that comes on the screen a space of its own and goes
  /// there, also when it comes behind another one.
  private func isInFullscreen(_ front: NativeBrowserContext?) -> Bool {
    if front?.htmlFullscreen.transitioning == true { return true }
    return [front?.window, keyWindow()].contains { $0?.styleMask.contains(.fullScreen) == true }
  }

  private func watchFullscreen() {
    guard fullscreenEnd == nil else { return }
    fullscreenEnd = FullscreenEndObserver { [weak self] in self?.showWaitingWindows() }
  }

  private func showWaitingWindows() {
    guard !events.runtime.isQuitting else { return }
    for context in contexts.values where context.waitsForFullscreen { placeBehind(context) }
    if !contexts.values.contains(where: \.waitsForFullscreen) { fullscreenEnd = nil }
  }

  private func showForPage(_ context: NativeBrowserContext, givingKeyboard: Bool) {
    guard !context.staysBehind else { return placeBehind(context) }
    context.window.showForPage(givingKeyboard: givingKeyboard)
  }

  func bringForward(_ context: NativeBrowserContext) {
    guard presentation == .visible else { return }
    context.waitsForFullscreen = false
    if context.window.isMiniaturized { context.window.deminiaturize(nil) }
    NSApp.activate()
    context.window.makeKeyAndOrderFront(nil)
  }

  /// Creates a saved browser window on the requested Space when Settings has no native window.
  @discardableResult
  func createWorkspaceWindowForSettingsSpace(_ spaceID: UUID) throws -> UUID {
    guard workspace.workspace.catalog.spaces.contains(where: { $0.id == spaceID }) else {
      throw WorkspaceError.invalidState
    }
    let id = try workspace.newWindow(from: workspace.workspace.focusedWindowID)
    guard let store = workspace.stores[id] else {
      try? workspace.removeWindow(id)
      throw WorkspaceError.invalidState
    }
    store.perform(.space(spaceID))
    return id
  }

  func openSpaceFromSettings(_ spaceID: UUID) {
    let context: NativeBrowserContext
    if let existing = openContexts.first(where: {
      $0.store.session.spaces.contains { $0.id == spaceID }
    }) {
      context = existing
    } else {
      do {
        let id = try createWorkspaceWindowForSettingsSpace(spaceID)
        try attachNewWindow(id, source: nil)
        guard let created = contexts[id] else { throw WorkspaceError.invalidState }
        context = created
      } catch {
        report(error)
        return
      }
    }
    context.store.perform(.space(spaceID))
    if Self.settingsSpaceSelectionShouldPresentWindow(in: presentation) {
      context.window.makeKeyAndOrderFront(nil)
    }
  }

  private var cyclingWindows: [NSWindow] {
    NSApp.windows.filter {
      $0.isVisible && $0.isOnActiveSpace && $0.level == .normal
        && !$0.isMiniaturized && !$0.collectionBehavior.contains(.ignoresCycle)
    }
  }

  func canPerform(_ command: BrowserMenuCommand) -> Bool {
    guard !events.runtime.isQuitting else { return false }
    if command == .quit || floatingWindow(closedBy: command) != nil
      || accountSignIn(closedBy: command) != nil || setupWindow(closedBy: command) != nil
    {
      return true
    }
    if activeAboutWindow != nil && (command == .closeTab || command == .closeWindow) { return true }
    if command == .reopenClosedWindow { return canReopenWindow }
    if command == .restorePreviousSession { return workspace.previousSessionBackup != nil }
    if command == .bringAllToFront || command == .help { return true }
    if command == .openFile { return true }
    if command == .newWindow { return true }
    if command == .newMiniWindow {
      return privateHost?.hasActiveWindow != true && currentContext != nil
    }
    if activeMiniWindow?.fullscreenExit(for: command) != nil { return true }
    if command == .fullScreen, activeMiniWindow != nil { return false }
    if command == .nextWindow || command == .previousWindow {
      return Self.cycledWindow(
        from: keyWindow(), among: cyclingWindows,
        backwards: command == .previousWindow) != nil
    }
    if command == .checkForUpdates { return canCheckForUpdates }
    if command == .newPrivateWindow {
      return privateWindowSourceProfileID() != nil
    }
    if privateHost?.hasActiveWindow == true {
      if command == .reopenClosed {
        let owner = privateHost?.activeOwner
        let canReopenWindow =
          self.canReopenWindow
          && owner?.store.sheet == nil && owner?.window.attachedSheet == nil
        return Self.reopenClosedShortcutCommand(
          canReopenTab: privateHost?.canPerform(.reopenClosed) == true,
          hasClosedWindow: canReopenWindow) != nil
      }
      return privateHost?.canPerform(command) == true
    }
    if command == .settings {
      guard let context = activeContext else { return true }
      return context.store.sheet == nil && context.window.attachedSheet == nil
    }
    if let settingsWindow = settingsController?.window, keyWindow() === settingsWindow {
      return command == .closeTab || command == .closeWindow
    }
    guard let context = activeContext else {
      if command == .reopenClosed {
        return Self.reopenClosedShortcutCommand(
          canReopenTab: false, hasClosedWindow: canReopenWindow) != nil
      }
      return false
    }
    if command == .reopenClosed {
      let canReopenWindow =
        self.canReopenWindow
        && context.store.sheet == nil && context.window.attachedSheet == nil
      return Self.reopenClosedShortcutCommand(
        canReopenTab: windowCanPerform(command, in: context, afterLauncher: false),
        hasClosedWindow: canReopenWindow) != nil
    }
    return windowCanPerform(command, in: context, afterLauncher: false)
  }

  func privateWindowSourceProfileID() -> String? {
    if let active = privateHost?.activeOwner?.sourceProfileID { return active }
    if let active = activeContext?.store.session.selectedSpace.profileID {
      return active.uuidString
    }
    let saved = workspace.workspace.focusedWindowID.flatMap { workspace.workspace.window($0) }
    return
      (saved?.session.selectedSpace.profileID
      ?? workspace.workspace.catalog.spaces.first?.profileID)?.uuidString
  }

  /// Enablement inside one browser window. `afterLauncher` asks whether a launcher Action may
  /// run once the launcher closes, so the open launcher itself does not disable it.
  private func windowCanPerform(
    _ command: BrowserMenuCommand, in context: NativeBrowserContext, afterLauncher: Bool
  ) -> Bool {
    let store = context.store
    guard store.sheet == nil, context.window.attachedSheet == nil else { return false }
    if store.showsHistoryPage, let answer = store.historyPageCanPerform(command) { return answer }
    switch command {
    case .back:
      guard let id = store.session.selectedPage?.tab.id else { return false }
      return context.engine.pages[id]?.canGoBack == true
    case .forward:
      guard let id = store.session.selectedPage?.tab.id else { return false }
      return context.engine.pages[id]?.canGoForward == true
    case .closeTab:
      return !store.commandIsOpen || store.session.selectedPage == nil
    case .find: return store.canFindCurrentPage
    case .findNext, .findPrevious: return store.pageFind?.canMove == true
    case .reload, .hardReload:
      return afterLauncher ? store.currentPageAllowsReload : store.canReloadCurrentPage
    case .stopLoading:
      return store.canStopCurrentPage
    case .zoomIn, .zoomOut, .actualSize:
      return store.session.selectedPage != nil
    case .developerTools, .chromiumDeveloperTools:
      return context.engine.siteControlTarget != nil && (afterLauncher || !store.commandIsOpen)
    case .inspector:
      return context.engine.siteControlTarget != nil && (afterLauncher || !store.commandIsOpen)
    case .inspectorCopy:
      guard let target = context.engine.siteControlTarget else { return false }
      return context.engine.inspectors[target.tabID]?.aiCopy.canCopy == true
    case .inspectorSource, .inspectorAgentCopy:
      guard let target = context.engine.siteControlTarget else { return false }
      guard let inspector = context.engine.inspectors[target.tabID] else { return false }
      return inspector.aiCopy.canCopy && !inspector.sourceActions.busy
    case .splitView: return store.canSplitSelectedTab
    case .nextSpace, .previousSpace: return store.canCycleSpace
    case .reopenClosed: return store.canReopenClosedTab
    case .bookmarkPage: return store.canBookmarkCurrentPage
    case .sharePage: return Self.shareURL(for: store) != nil
    case .pasteAndGo:
      return Self.pasteAndGoDestination(for: store) != nil
    case .print:
      return Self.printCommandIsAvailable(
        hasSelectedPage: context.engine.selectedPageIsChromium,
        commandIsOpen: store.commandIsOpen,
        hasNativePrint: (context.engine.runtime as? ARCShaarRuntime)?.supportsNativePrint() == true
      )
    case .savePage:
      return context.engine.selectedPageIsChromium
        && SavePageCommand.isAvailable(
          pageURL: store.session.selectedPage?.tab.url, commandIsOpen: store.commandIsOpen,
          engineSupportsSavePage: (context.engine.runtime as? ARCShaarRuntime)?.supportsSavePage()
            == true)
    case .addFavorite:
      return afterLauncher ? store.currentPageAllowsFavorite : store.canFavoriteCurrentPage
    default: return true
    }
  }

  /// Commands that act on the app rather than one window and need no window to be enabled.
  private static let appCommands: Set<BrowserMenuCommand> = [
    .openFile, .newWindow, .newPrivateWindow, .newMiniWindow, .reopenClosedWindow,
    .restorePreviousSession, .bringAllToFront, .help,
    .nextWindow, .previousWindow, .quit,
  ]

  func perform(_ command: BrowserMenuCommand) {
    if let active = activeContext { agentOpenedWindows.remove(active.id) }
    guard canPerform(command) else { return }
    if let window = activeAboutWindow, command == .closeTab || command == .closeWindow {
      window.close()
      return
    }
    if let floating = floatingWindow(closedBy: command) {
      closeFloatingWindow(floating)
      return
    }
    if let window = keyWindow(), let signIn = accountSignIn(closedBy: command) {
      signIn.close(window)
      return
    }
    if let setup = setupWindow(closedBy: command) { return setup.performClose(nil) }
    if command == .reopenClosed, activeBrowserStore?.canReopenClosedTab != true {
      _ = performAppCommand(.reopenClosedWindow)
      return
    }
    if performAppCommand(command) { return }
    bringFloatingOwnerForward()
    if let context = activeContext,
      leavePageFullscreen(for: command, in: context)
        || leaveWebKitFullscreen(for: command, in: context)
    {
      return
    }
    if let exit = activeMiniWindow?.fullscreenExit(for: command) { return exit() }
    if privateHost?.hasActiveWindow == true {
      privateHost?.perform(command)
      return
    }
    if command == .settings {
      settingsController?.show(for: activeContext?.store.session.selectedSpace.profileID)
      return
    }
    if command == .clearHistory {
      let profileID =
        activeContext?.store.session.selectedSpace.profileID
        ?? privateWindowSourceProfileID().flatMap(UUID.init(uuidString:))
      settingsController?.showClearHistory(
        for: profileID)
      return
    }
    if let settingsWindow = settingsController?.window, keyWindow() === settingsWindow {
      settingsController?.close()
      return
    }
    guard let context = activeContext else { return }
    perform(command, in: context)
  }

  private func leavePageFullscreen(
    for command: BrowserMenuCommand, in context: NativeBrowserContext
  ) -> Bool {
    context.htmlFullscreen.endsFullscreen(
      of: context.store, for: command, beforeExit: { keepKeys(for: command, in: context) },
      thenRun: { [weak self, weak context] in
        self?.perform(command)
        if command.opensField { context?.store.earlyKeys.fullscreenEnded() }
      })
  }

  /// What is typed from now on is for the field that the command opens after fullscreen.
  private func keepKeys(for command: BrowserMenuCommand, in context: NativeBrowserContext) {
    guard command.opensField else { return }
    context.store.earlyKeys.startAtFullscreenEnd(in: context.window, from: keyWindow())
  }

  /// The same for a page that WebKit shows in a window of its own. Close Tab closes that page, also
  /// when another tab came to the front behind it.
  private func leaveWebKitFullscreen(
    for command: BrowserMenuCommand, in context: NativeBrowserContext
  ) -> Bool {
    let tabs = context.engine.webKitTabs
    // A second press belongs to the tab that is still closing, not to the next one.
    if command == .closeTab, tabs.isLeavingFullscreen { return true }
    guard let page = tabs.fullscreenPage(withKeyboardIn: keyWindow(), of: context.window),
      command == .fullScreen || !BrowserMenuCommand.fullscreenPageCommands.contains(command)
    else { return false }
    if command == .closeTab {
      context.store.closeTab(page.tabID)
      return true
    }
    // This takes the place of a command that waited before, with its keys.
    context.store.earlyKeys.stop()
    keepKeys(for: command, in: context)
    page.leaveFullscreen { [weak self, weak context, weak page] in
      defer { context?.store.earlyKeys.fullscreenEnded() }
      // WebKit gives the keyboard back only after it has said that fullscreen ended.
      context?.window.makeKeyAndOrderFront(nil)
      // A page that is still there after the limit would only start this again.
      guard command != .fullScreen, page?.view.isInFullscreen != true else { return }
      self?.perform(command)
    }
    return true
  }

  /// Runs app-wide commands; returns false for commands that belong to a window.
  private func performAppCommand(_ command: BrowserMenuCommand) -> Bool {
    switch command {
    case .quit: quit()
    case .newWindow:
      do {
        if humanOpenContexts.isEmpty,
          try restoreLastClosedRegularWindow(onlyIfWasLastRegularWindow: true) != nil
        {
          return true
        }
        _ = try newWindow(from: activeContext?.id ?? workspace.workspace.focusedWindowID)
      } catch { report(error) }
    case .reopenClosedWindow:
      do {
        _ = try restoreLastClosedRegularWindow(onlyIfWasLastRegularWindow: false)
      } catch { report(error) }
    case .restorePreviousSession:
      if let backup = workspace.previousSessionBackup { restoreSessionBackup(backup) }
    case .bringAllToFront: NSApp.arrangeInFront(nil)
    case .help:
      if let url = URL(string: "https://github.com/arcusis/shaar") {
        if let owner = privateHost?.activeOwner {
          owner.store.perform(.open(url))
        } else {
          openInRegularWindow(url)
        }
      }
    case .openFile:
      let panel = NSOpenPanel()
      Self.configureOpenFilePanel(panel)
      guard runOpenFilePanel(panel) == .OK else { break }
      Self.routeOpenFileSelection(panel.urls, open: openReadableFileURL)
    case .newMiniWindow: openMiniWindow(url: nil)
    case .newPrivateWindow:
      do { try privateHost?.openWindow() } catch { report(error) }
    case .nextWindow, .previousWindow:
      if let target = Self.cycledWindow(
        from: keyWindow(), among: cyclingWindows,
        backwards: command == .previousWindow)
      {
        target.makeKeyAndOrderFront(nil)
      }
    case .checkForUpdates: checkForUpdates()
    default: return false
    }
    return true
  }

  /// Shows the restored windows behind those of the other programs, the first one in front of the
  /// rest. None gets the keyboard.
  private func revealBehind(_ windows: [NSWindow]) {
    for context in contexts.values { context.mayTakeKeyboard = false }
    for window in windows { window.orderBack(nil) }
  }

  private func restoreWindow(
    _ closedWindow: WorkspaceWindow, removeFromArchive: Bool = true
  ) throws -> UUID {
    guard started, !events.runtime.isQuitting else { throw WorkspaceError.invalidState }
    let source = activeContext
    let id = try workspace.restoreWindow(
      closedWindow, from: source?.id, removeFromArchive: removeFromArchive)
    do {
      try attach(id, source: source?.window.frame)
    } catch {
      try? workspace.removeWindow(id)
      if events.runtime.window(forID: id.uuidString) != nil {
        events.runtime.closeWindowID(id.uuidString)
      }
      throw error
    }
    if presentation == .visible { contexts[id]?.window.makeKeyAndOrderFront(nil) }
    return id
  }

  /// Restores the newest closed regular window (or brings back a window that is still closing)
  /// using crash-safe ordering: flush workspace.json -> pop last-closed-window -> clean archive.
  @discardableResult
  private func restoreLastClosedRegularWindow(onlyIfWasLastRegularWindow: Bool) throws -> UUID? {
    if let leaving = recoverableLeavingContext(onlyRegularWithTabs: onlyIfWasLastRegularWindow) {
      leaving.engine.bringWindowBack()
      return leaving.id
    }
    if let closing = finishingClosingContext,
      let snapshot = workspace.workspace.window(closing.id)?.withoutTemporaryTabs(),
      !snapshot.tabsOfItsOwn.isEmpty
    {
      try workspace.removeWindow(closing.id)
      do {
        let id = try restoreWindow(snapshot, removeFromArchive: false)
        alreadyRestoredClosingWindows.insert(closing.id)
        _ = workspace.persistSnapshot()
        return id
      } catch {
        alreadyRestoredClosingWindows.insert(closing.id)
        workspace.recordClosedWindow(
          snapshot,
          wasLastRegularWindow: true,
          closedAt: closing.engine.offScreen.since ?? .now)
        throw error
      }
    }
    let candidate =
      onlyIfWasLastRegularWindow
      ? workspace.lastClosedRegularWindowForAutoRestore : lastClosedWindowSnapshot
    guard let closedWindow = candidate else { return nil }
    let id = try restoreWindow(closedWindow, removeFromArchive: false)
    workspace.finishRestoringLastClosedWindow(closedWindow)
    return id
  }

  /// Restores open windows from a saved rolling session backup and dismisses the recovery banner.
  func restoreSessionBackup(_ backup: WorkspaceFile.SessionBackup) {
    do {
      try workspace.restoreSession(from: backup) { _ = try restoreWindow($0) }
    } catch {
      report(error)
    }
  }

  /// Development bundles carry no update feed, so their updater never exists. The App Store
  /// build has no updater type at all.
  private var canCheckForUpdates: Bool {
    #if SHAAR_APPSTORE
      false
    #else
      updater?.canCheckForUpdates == true
    #endif
  }

  private func checkForUpdates() {
    #if !SHAAR_APPSTORE
      updater?.checkForUpdates()
    #endif
  }

  private func quit() {
    askBeforeQuitting(always: UserDefaults.standard.bool(forKey: "settingsWarnBeforeQuit")) {
      [events] in events.quit()
    }
  }

  private func askBeforeQuitting(always: Bool, _ quit: @escaping () -> Void) {
    guard presentation == .visible, !events.runtime.isQuitting else { return quit() }
    quitQuestion.whenUserAgrees(always: always, count: countDownloads, quit: quit)
  }

  private func countDownloads(_ answer: @escaping (Int) -> Void) {
    let engines = contexts.values.map(\.engine) + miniWindows.values.map(\.engine)
    let profiles = workspace.workspace.catalog.profiles.map(\.id)
    let ordinary =
      events.runningDownloads.count(in: profiles)
      + engines.reduce(0) { $0 + $1.webKitTabs.downloads.runningCount }
    guard let privateHost else { return answer(ordinary) }
    privateHost.countDownloads { answer(ordinary + $0) }
  }

  func restartForLanguageChange() -> String? {
    do {
      try BrowserRestart.prepare(workspace: workspace, flushGeometry: flushGeometry)
      restartRequested = true
      events.quit()
      return nil
    } catch {
      return SettingsL10n.string("Your tabs could not be saved. Shaar has not restarted.")
    }
  }

  // MARK: Launcher Actions

  /// Launcher Actions the window can run now, titled as its menu would show them.
  func launcherCommands(inWindow id: UUID) -> [LauncherCommand] {
    guard let context = contexts[id] else { return [] }
    return LauncherCommands.catalog.compactMap { item in
      guard let command = BrowserMenuCommand(rawValue: item.id),
        canPerformLauncherCommand(command, in: context)
      else { return nil }
      guard command == .closeTab else { return item }
      return item.retitled(Self.closeTabTitle(for: context.store))
    }
  }

  /// Runs a launcher Action in the window that owns the launcher, whichever window is key now.
  func performLauncherCommand(_ name: String, inWindow id: UUID) {
    guard let command = BrowserMenuCommand(rawValue: name), let context = contexts[id],
      canPerformLauncherCommand(command, in: context)
    else { return }
    if performAppCommand(command) { return }
    if command == .settings {
      settingsController?.show(for: context.store.session.selectedSpace.profileID)
      return
    }
    perform(command, in: context)
  }

  private func canPerformLauncherCommand(
    _ command: BrowserMenuCommand, in context: NativeBrowserContext
  ) -> Bool {
    guard !events.runtime.isQuitting, !context.engine.isClosed else { return false }
    if Self.appCommands.contains(command) { return true }
    if command == .checkForUpdates { return canCheckForUpdates }
    return windowCanPerform(command, in: context, afterLauncher: true)
  }

  /// While Close Tab closes the window, the menu shows that once. The shortcut of the hidden item
  /// still works.
  private static func retitleCloseTab(_ item: NSMenuItem, to title: String) {
    item.title = title
    let closeWindow = item.menu?.items.first {
      $0.representedObject as? String == BrowserMenuCommand.closeWindow.rawValue
    }
    closeWindow?.allowsKeyEquivalentWhenHidden = true
    closeWindow?.isHidden = closeWindow?.title == title
  }

  func perform(_ command: BrowserMenuCommand, in context: NativeBrowserContext) {
    let store = context.store
    if store.showsHistoryPage, store.performOnHistoryPage(command) { return }
    switch command {
    case .newTab:
      store.showCommand()
      store.commandEditsCurrentURL = false
    case .search:
      store.showCommand()
      store.commandEditsCurrentURL = true
      store.commandQuery = store.session.selectedPage?.tab.url.absoluteString ?? ""
    case .newSpace: store.spaceEditor = .create
    case .editSpace: store.spaceEditor = .edit(store.session.selectedSpaceID)
    case .createFolder:
      store.showFolderEditor(.create(spaceID: store.session.selectedSpaceID, parentID: nil))
    case .closeTab:
      if store.session.selectedPage != nil {
        store.closeCurrentPage()
      } else {
        requestCloseWindow(context)
      }
    case .back:
      let id = store.session.selectedPage?.tab.id
      _ = Self.routeBack(
        tabID: id, canGoBack: id.flatMap { context.engine.pages[$0]?.canGoBack } == true
      ) { _ in if let id { context.engine.goBack(id) } }
    case .forward:
      let id = store.session.selectedPage?.tab.id
      _ = Self.routeForward(
        tabID: id, canGoForward: id.flatMap { context.engine.pages[$0]?.canGoForward } == true
      ) { _ in if let id { context.engine.goForward(id) } }
    case .addFavorite: _ = store.addCurrentPageAsFavorite()
    case .closeWindow: requestCloseWindow(context)
    case .reopenClosed: store.reopenLastClosedTab()
    case .recentlyClosed: store.showRecentlyClosed()
    case .bookmarkPage: Self.bookmarkCurrentPage(in: store)
    case .bookmarks: Self.showBookmarks(in: store)
    case .exportBookmarks: exportBookmarks(in: context)
    case .importFromBrowser: store.showBrowserImport()
    case .history: Self.showAllHistory(in: store)
    case .clearHistory: break  // Routed through the settings controller above.
    case .downloads: store.showDownloads()
    case .sharePage:
      store.sharePage(in: context.window)
    case .pasteAndGo:
      _ = PasteAndGoCommand.route(
        in: NSPasteboard.general, store: store,
        searchEngine: store.preferences.searchEngine(for: store.session.selectedSpace.profileID),
        navigate: context.engine.navigateCurrentPage(to:))
    case .print:
      Self.routeNativePrint(presentation: presentation) {
        guard let page = store.session.selectedPage,
          let runtime = context.engine.runtime as? ARCShaarRuntime,
          runtime.printTabID(
            page.tab.id.uuidString, windowID: context.nativeID,
            profileID: store.session.selectedSpace.profileID.uuidString)
        else {
          report(
            NSError(
              domain: "com.arcusis.browser.print", code: 1,
              userInfo: [NSLocalizedDescriptionKey: ShellL10n.string("Could not open print panel")])
          )
          return
        }
      }
    case .savePage: savePage(in: context)
    case .find: store.showPageFind()
    case .findNext: store.movePageFind(forward: true)
    case .findPrevious: store.movePageFind(forward: false)
    case .sidebar: store.sidebarIsVisible.toggle()
    case .nextSpace: store.cycleSpace(by: 1)
    case .previousSpace: store.cycleSpace(by: -1)
    case .reload: store.reloadCurrentPage()
    case .hardReload: store.reloadCurrentPage(.bypassingCache)
    case .stopLoading: store.stopCurrentPage()
    case .zoomIn, .zoomOut, .actualSize:
      _ = PageZoomMenuRouter.route(command, focusedTabID: store.session.selectedPage?.tab.id) {
        action, tabID in context.engine.performPageZoomAction(action, tabID: tabID)
      }
    case .developerTools: context.engine.toggleChromiumDeveloperTools()
    case .chromiumDeveloperTools: context.engine.toggleChromiumDeveloperTools()
    case .inspector: context.engine.toggleInspector()
    case .inspectorCopy:
      if let target = context.engine.siteControlTarget,
        let inspector = context.engine.inspectors[target.tabID]
      {
        Task { await inspector.aiCopy.copyElement() }
      }
    case .inspectorSource:
      if let target = context.engine.siteControlTarget,
        let inspector = context.engine.inspectors[target.tabID]
      {
        Task { await inspector.sourceActions.open() }
      }
    case .inspectorAgentCopy:
      if let target = context.engine.siteControlTarget,
        let inspector = context.engine.inspectors[target.tabID]
      {
        Task { await inspector.sourceActions.copyForAgent() }
      }
    case .splitView: store.splitSelectedTab()
    case .extensions: context.engine.showExtensionList()
    case .minimizeWindow: context.window.performMiniaturize(nil)
    case .zoomWindow: context.window.zoom(nil)
    case .help, .bringAllToFront, .newWindow, .newPrivateWindow, .newMiniWindow,
      .reopenClosedWindow,
      .restorePreviousSession, .nextWindow,
      .previousWindow,
      .openFile, .settings, .quit, .checkForUpdates:
      break
    case .fullScreen:
      if context.store.isHTMLFullscreen {
        context.store.exitHTMLFullscreen()
      } else {
        context.window.toggleFullScreen(nil)
      }
    }
  }

  func flushGeometry() {
    for context in contexts.values { saveGeometry(context) }
  }

  /// Quit and update relaunch share this. It must run before `detach()` stops observing windows.
  func persistQuitSnapshot() {
    flushGeometry()
    workspace.capturePreCloseBackup()
    workspace.persistSnapshot()
    try? workspace.flushSaves()
    preferences.flush()
  }

  /// Sparkle's Install and Relaunch, before Sparkle sends its quit event. The host stays attached,
  /// so that quit takes the normal quit path and marks the session clean after the run loop.
  func prepareForUpdateRelaunch() {
    updateRelaunchPending = true
    persistQuitSnapshot()
  }

  /// Sparkle aborted or finished the update cycle, so no relaunch quit is coming.
  func updateCycleEnded() {
    updateRelaunchPending = false
  }

  #if !SHAAR_APPSTORE
    func installMainBundleUpdater() {
      updater = AppUpdater.forMainBundle(
        willRelaunch: { [weak self] in
          self?.prepareForUpdateRelaunch()
        },
        updateCycleEnded: { [weak self] in
          self?.updateCycleEnded()
        },
        isQuitting: { [weak self] in
          guard let self else { return true }
          return self.events.runtime.isQuitting || self.events.router.isQuitting
        })
    }

    func notifyUpdaterBrowserWindowVisible() {
      guard !events.runtime.isQuitting else { return }
      updater?.markBrowserWindowVisible()
    }
  #endif

  private func quitRequested() {
    #if !SHAAR_APPSTORE
      for context in contexts.values { context.engine.showHiddenDialogs() }
    #endif
    persistQuitSnapshot()
    // Sparkle's quit event reaches the engine directly. The runtime's quit adds the fail-safe
    // exit that Cmd-Q has, for a Chromium shutdown that stalls.
    if updateRelaunchPending { events.quit() }
  }

  private func quitCancelled() {
    restartRequested = false
    // A page cancelled the quit, or the user chose Not Now in the update sheet. Sparkle's
    // installer keeps waiting and installs the update when the app next quits; until then, quits
    // are ordinary again.
    updateRelaunchPending = false
    for engine in contexts.values.map(\.engine) + miniWindows.values.map(\.engine) {
      engine.quitCancelled()
    }
    privateHost?.quitCancelled()
  }

  func detach() {
    storeRemoval?.cancel()
    extensionReconciliation?.cancel()
    pendingHandoffURLs.removeAll()
    #if !SHAAR_APPSTORE
      if presentation == .visible {
        AgentControl.shared.end(updating: updateRelaunchPending, restarting: restartRequested)
        ZermLinkControl.shared.stop()
      }
    #endif
    if applicationDelegateInstalled {
      if installedApplication?.servicesProvider as AnyObject? === servicesProvider {
        installedApplication?.servicesProvider = previousServicesProvider
      }
      previousServicesProvider = nil
      if installedApplication?.delegate === self {
        installedApplication?.delegate = previousApplicationDelegate
      }
      installedApplication = nil
      previousApplicationDelegate = nil
      applicationDelegateInstalled = false
    }
    for event in handledEvents {
      NSAppleEventManager.shared().removeEventHandler(
        forEventClass: AEEventClass(kCoreEventClass), andEventID: event)
    }
    handledEvents = []
    events.onQuitRequested = nil
    events.onQuitCancelled = nil
    if let shortcutMonitor { NSEvent.removeMonitor(shortcutMonitor) }
    shortcutMonitor = nil
    if let personInputMonitor { NSEvent.removeMonitor(personInputMonitor) }
    personInputMonitor = nil
    floatingPages.stop()
    locationQuestion.stop()
    privateHost?.detach()
    privateHost = nil
    profileOnboarding?.model.cancel()
    for flow in Array(accountSignIns.values) { flow.cancel() }
    profileOnboarding?.close()
    profileOnboarding = nil
    firstRunSetup?.endWithApp()
    firstRunSetup = nil
    events.onWindowRequest = nil
    events.onWindowShowRequest = nil
    events.onDevToolsOpenURLRequest = nil
    events.onTabClosed = nil
    events.onNewTabWillAdopt = nil
    for context in contexts.values {
      stopObserving(context)
      context.engine.onClosed = nil
    }
    guard let menu, let application = NSApp else { return }
    if application.mainMenu === menu { application.mainMenu = previousMenu }
    if application.servicesMenu
      === menu.items.first?.submenu?.items.first(where: {
        $0.submenu?.identifier?.rawValue == "Services"
          || $0.submenu?.title == ShellL10n.string("Services")
      })?.submenu
    {
      application.servicesMenu = previousServicesMenu
    }
    if application.windowsMenu
      === menu.items.first(where: {
        $0.submenu?.identifier?.rawValue == "Window"
          || $0.submenu?.title == ShellL10n.string("Window")
      })?.submenu
    {
      application.windowsMenu = previousWindowsMenu
    }
    if application.helpMenu
      === menu.items.first(where: {
        $0.submenu?.identifier?.rawValue == "Help"
          || $0.submenu?.title == ShellL10n.string("Help")
      })?.submenu
    {
      application.helpMenu = previousHelpMenu
    }
  }

  /// Connect or disconnect a provider account of a saved profile from Settings.
  private func runSavedProfileSignIn(
    _ profileID: UUID, provider: AccountProvider, purpose: ProfileAccountSignIn.Purpose,
    option: AccountSignInOption? = nil
  ) {
    guard
      let profile = workspace.workspace.catalog.profiles.first(where: { $0.id == profileID })
    else { return }
    // Apple offers no public web logout URL. Disconnect the Apple account; iCloud retains its
    // own Sign Out control rather than pretending a visit to its home page clears cookies.
    if purpose == .signOut, provider == .apple {
      preferences.removeAccount(provider, for: profileID)
      return
    }
    runAccountSignIn(profile, provider: provider, purpose: purpose, option: option) {
      [weak self] account in
      guard let self else { return }
      switch (purpose, account) {
      case (.signIn, let account?): self.preferences.setAccount(account, for: profileID)
      case (.signOut, _): self.preferences.removeAccount(provider, for: profileID)
      default: break
      }
    }
  }

  /// Runs sign-in or sign-out inside the profile's own engine storage. The profile need not be
  /// saved yet, so onboarding can connect accounts before it creates the profile.
  private func runAccountSignIn(
    _ profile: BrowserProfile, provider: AccountProvider, purpose: ProfileAccountSignIn.Purpose,
    option: AccountSignInOption? = nil,
    completion: @escaping (ConnectedAccount?) -> Void
  ) {
    do {
      let flow = try ProfileAccountSignIn(
        events: events, profile: profile, provider: provider, purpose: purpose,
        visible: presentation == .visible, option: option)
      let id = flow.engine.windowID
      accountSignIns[id] = flow
      flow.onFinished = { [weak self] account in
        self?.accountSignIns[id] = nil
        completion(account)
      }
    } catch {
      report(error)
      completion(nil)
    }
  }

  /// The single entry point for New Profile, from Settings or from a Space's profile menu. A
  /// Space that asks gets the new profile once it is created.
  func presentNewProfile(assigningSpace spaceID: UUID? = nil) {
    if let profileOnboarding {
      if presentation == .visible { profileOnboarding.show() }
      return
    }
    let model = ProfileOnboardingModel(spaceID: spaceID, actions: profileOnboardingActions())
    let onboarding = ProfileOnboardingWindow(model: model)
    profileOnboarding = onboarding
    if presentation == .visible { onboarding.show() }
  }

  private func profileOnboardingActions() -> ProfileOnboardingActions {
    ProfileOnboardingActions(
      connect: { [weak self] profile, option, completion in
        self?.unsavedProfiles?.note(profile.id)
        self?.runAccountSignIn(
          profile, provider: option.provider, purpose: .signIn, option: option,
          completion: completion)
      },
      stopConnecting: { [weak self] in
        guard let profileID = self?.profileOnboarding?.model.profileID else { return }
        self?.cancelAccountSignIns(for: profileID)
      },
      create: { [workspace, preferences] draft in
        try draft.create(in: workspace, preferences: preferences)
      },
      close: { [weak self] outcome in self?.profileOnboardingClosed(outcome) })
  }

  private func deleteUnsavedProfilesLeftBehind(after delay: Duration) {
    guard unsavedProfiles?.noted.isEmpty == false else { return }
    Task(priority: .utility) { [weak self] in
      try? await Task.sleep(for: delay)
      guard let self, !self.events.runtime.isQuitting else { return }
      await self.unsavedProfiles?.deleteLeftBehind(
        savedProfiles: Set(self.workspace.workspace.catalog.profiles.map(\.id)))
    }
  }

  /// The accounts that were connected before Cancel stay on the disk otherwise.
  private func deleteData(ofUnsavedProfile id: UUID) {
    guard !events.runtime.isQuitting else { return }
    Task { [weak self] in
      await self?.unsavedProfiles?.delete(id)
      self?.removeWebKitStore(ofDeletedProfile: id)
    }
  }

  private func cancelAccountSignIns(for profileID: UUID) {
    for flow in Array(accountSignIns.values) where flow.profileID == profileID { flow.cancel() }
  }

  private func profileOnboardingClosed(_ outcome: ProfileOnboardingModel.Outcome) {
    let unsavedID = profileOnboarding?.model.profileID
    profileOnboarding?.close()
    profileOnboarding = nil
    switch outcome {
    case .created(let id):
      unsavedProfiles?.forget(id)
      settingsController?.selectProfile(id)
      if let sharedExtensions {
        Task { @MainActor in
          await sharedExtensions.reconcile(profileID: id)
        }
      }
    case .cancelled(let leavesData):
      if leavesData, let unsavedID { deleteData(ofUnsavedProfile: unsavedID) }
    }
  }

  /// Claim `NSApp.delegate` after Chromium creates `NSApp` and before `finishLaunching` installs
  /// AppKit's core Apple-event handler, so `kAEOpenDocuments` routes here instead of
  /// `NSDocumentController`.
  func installApplicationDelegate(on application: NSApplication? = NSApp) {
    guard let application else { return }
    if !applicationDelegateInstalled {
      previousApplicationDelegate = application.delegate
      previousServicesProvider = application.servicesProvider
    }
    application.servicesProvider = servicesProvider
    application.delegate = self
    installedApplication = application
    applicationDelegateInstalled = true
  }

  func handle(_ event: AEEventID, with action: Selector) {
    NSAppleEventManager.shared().setEventHandler(
      self, andSelector: action, forEventClass: AEEventClass(kCoreEventClass), andEventID: event)
    handledEvents.append(event)
  }

  /// Install after Chromium starts so Dock reopen cannot create an unmanaged blank window.
  func installReopenHandler() {
    handle(AEEventID(kAEReopenApplication), with: #selector(handleReopen(_:reply:)))
  }

  /// Quit in the Dock's menu and in other apps. AppKit's own handler goes to the engine at once, and
  /// AppKit installs it just before this call, so the engine's earlier `onReady` is too soon.
  func applicationWillFinishLaunching(_ notification: Notification) {
    handle(AEEventID(kAEQuitApplication), with: #selector(handleQuit(_:reply:)))
    TextInputSessionGuard.shared.installAppLifecycleObservers()
  }

  @objc func handleQuit(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
    // macOS gives a reason when it logs out, restarts or shuts down, and a question would hold it
    // up. Before an update the user has agreed already.
    let isDecided =
      updateRelaunchPending
      || event.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
    guard isDecided else { return askBeforeQuitting(always: false, terminate) }
    quitQuestion.withdraw()
    terminate()
  }

  @objc func handleReopen(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
    reopenApplication()
  }

  func applicationShouldHandleReopen(
    _ sender: NSApplication, hasVisibleWindows flag: Bool
  ) -> Bool {
    if firstRunSetup != nil {
      reopenApplication()
      return false
    }
    guard !flag else { return true }
    reopenApplication()
    return false
  }

  func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
    false
  }

  func application(
    _ application: NSApplication, willContinueUserActivityWithType userActivityType: String
  ) -> Bool {
    guard !startupFailed, !events.runtime.isQuitting, !events.router.isQuitting else {
      return false
    }
    return userActivityType == CSSearchableItemActionType
      || userActivityType == BrowserHandoff.activityType
  }

  // AppKit supplies the progress and error UI. The host restores the tab itself,
  // so there are no responder objects to pass back to the restoration handler.
  func application(
    _ application: NSApplication, continue userActivity: NSUserActivity,
    restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void
  ) -> Bool {
    guard !startupFailed, !events.runtime.isQuitting, !events.router.isQuitting else {
      return false
    }
    if let destination = SpotlightDestination(userActivity) {
      if !started || awaitingWorkspaceReveal {
        guard destination.route(in: workspace.workspace) != nil else { return false }
        pendingSpotlight = destination
        return true
      }
      return openSpotlight(destination)
    }
    guard let url = BrowserHandoff.continuationURL(for: userActivity) else { return false }
    if !started || awaitingWorkspaceReveal {
      pendingHandoffURLs.append(url)
      return true
    }
    return openInRegularWindow(url, activate: true)
  }

  private func resumePendingHandoffs() {
    for url in pendingHandoffURLs { openInRegularWindow(url, activate: true) }
    pendingHandoffURLs.removeAll()
  }

  private func continuePendingSpotlight() {
    guard let pendingSpotlight else { return }
    self.pendingSpotlight = nil
    _ = openSpotlight(pendingSpotlight)
  }

  private func openSpotlight(_ destination: SpotlightDestination) -> Bool {
    guard let route = destination.route(in: workspace.workspace) else { return false }
    do {
      let id = try route.windowID ?? newWindow()
      guard let context = contexts[id], !context.engine.isClosed,
        let window = workspace.workspace.window(id),
        destination.select(in: context.store, spaceID: route.spaceID, pins: window.pins)
      else { return false }
      try workspace.focusWindow(id)
      bringForward(context)
      return true
    } catch {
      report(error)
      return false
    }
  }

  func application(_ application: NSApplication, open urls: [URL]) {
    guard !startupFailed, !events.runtime.isQuitting else { return }
    for url in urls.prefix(IncomingFileOpenPolicy.maximumFiles) {
      if url.isFileURL {
        guard let fileURL = IncomingFileOpenPolicy.readableFileURL(url) else { continue }
        receiveFileURL(fileURL)
      } else if let webURL = IncomingURLPolicy.url(from: url.absoluteString) {
        receiveExternalURL(webURL)
      }
    }
  }

  private func reopenApplication() {
    guard started, !startupFailed, !events.runtime.isQuitting else { return }
    if let firstRunSetup {
      Self.presentWindowForReopen(firstRunSetup.window, presentation: presentation)
      return
    }
    do {
      let context: NativeBrowserContext
      let focusedID = workspace.workspace.focusedWindowID
      if let existing = humanOpenContexts.first(where: { $0.id == focusedID })
        ?? humanOpenContexts.first
      {
        context = existing
      } else if let id = try restoreLastClosedRegularWindow(onlyIfWasLastRegularWindow: true),
        let restored = contexts[id]
      {
        context = restored
        context.store.sidebarIsVisible = true
      } else if let existing = lastContext {
        context = existing
      } else {
        let id = try newWindow()
        guard let created = contexts[id] else { throw WorkspaceError.invalidState }
        context = created
        // Ignore the retired new-window preference when recovering the main window.
        context.store.sidebarIsVisible = true
      }
      Self.presentWindowForReopen(context.window, presentation: presentation)
    } catch { report(error) }
  }

  @objc func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
    guard let text = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
      let url = IncomingURLPolicy.url(from: text)
    else { return }
    receiveExternalURL(url)
  }

  @objc func handleOpenDocuments(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
    for url in IncomingFileOpenPolicy.fileURLs(
      from: event.paramDescriptor(forKeyword: keyDirectObject))
    {
      receiveFileURL(url)
    }
  }

  private func receiveExternalURL(_ url: URL) {
    if !started {
      pendingURLs.append(url)
      return
    }
    openExternalURL(url)
  }

  private func receiveFileURL(_ fileURL: URL) {
    if started {
      openFileURL(fileURL)
    } else {
      pendingFileURLs.append(fileURL)
    }
  }

  private func openFileURL(_ url: URL) {
    Self.routeOpenFileSelection([url], open: openReadableFileURL)
  }

  private func openReadableFileURL(_ fileURL: URL) {
    openInRegularWindow(fileURL)
  }

  private func receiveService(_ request: BrowserServiceRequest) -> Bool {
    guard !startupFailed, !events.runtime.isQuitting else { return false }
    guard started else {
      pendingServices.append(request)
      return true
    }
    guard let context = regularWindowForOpen(), !context.store.isPrivate,
      let url = request.destination(using: context.store.searchEngine)
    else { return false }
    open(url, in: context)
    return true
  }

  /// Private and Mini windows live outside contexts. Never use the key window as a fallback.
  private func regularWindowForOpen() -> NativeBrowserContext? {
    if let existing = activeContext, !existing.engine.isClosed,
      !agentOpenedWindows.contains(existing.id), !isPopup(existing)
    {
      return existing
    }
    let focusedID = workspace.workspace.focusedWindowID
    if let existing = humanOpenContexts.first(where: { $0.id == focusedID })
      ?? humanOpenContexts.first, !existing.engine.isClosed
    {
      return existing
    }
    do {
      if let id = try restoreLastClosedRegularWindow(onlyIfWasLastRegularWindow: true),
        let restored = contexts[id]
      {
        return restored
      }
      if let existing = currentContext, !existing.engine.isClosed {
        return existing
      }
      let id = try newWindow()
      guard let created = contexts[id] else { throw WorkspaceError.invalidState }
      return created
    } catch {
      report(error)
      return nil
    }
  }

  @discardableResult
  private func openInRegularWindow(_ url: URL, activate: Bool = false) -> Bool {
    guard let context = regularWindowForOpen() else { return false }
    return open(url, in: context, activate: activate)
  }

  @discardableResult
  private func open(_ url: URL, in context: NativeBrowserContext, activate: Bool = false) -> Bool {
    context.store.perform(.open(url))
    if presentation == .visible && !awaitingWorkspaceReveal {
      if activate { NSApp.activate() }
      Self.presentWindowForReopen(context.window, presentation: presentation)
    }
    return context.store.session.selectedPage?.tab.url == url
  }

  private func openExternalURL(_ url: URL) {
    guard
      let route = MiniLinkRoute.route(
        url, inMainWindow: UserDefaults.standard.bool(forKey: "externalLinksInMainWindow"))
    else { return }
    guard let context = regularWindowForOpen() else { return }
    let accountsByProfile = Dictionary(
      uniqueKeysWithValues: context.store.session.profiles.map {
        ($0.id, preferences.accounts(for: $0.id))
      })
    let destination = MiniLinkRouter.resolveDestination(
      for: url, session: context.store.session,
      accountsByProfile: accountsByProfile,
      rememberedHosts: preferences.rememberedMiniLinkRoutes())
    switch route {
    case .main(let url):
      if let destination { context.store.perform(.space(destination)) }
      context.store.perform(.open(url))
      if presentation == .visible && !awaitingWorkspaceReveal {
        context.window.makeKeyAndOrderFront(nil)
      }
    case .mini(let url):
      openMiniWindow(url: url, context: context, destination: destination)
    }
  }

  /// A Mini window belongs to one profile, and the engine deletes no profile that has a window.
  private func closeMiniWindows(ofProfile profileID: UUID) async {
    let closing = miniWindows.values.filter { $0.profileID == profileID }
    for mini in closing {
      await mini.engine.prepareForProfileDeletion(profileID)
      // The last page may have closed its window while profile teardown was waiting.
      guard !mini.engine.isClosed, mini.engine.windowClose.close == nil else { continue }
      _ = mini.engine.runtime.closeWindowID(mini.engine.windowID)
    }
    for _ in 0..<80 {
      guard closing.contains(where: { !$0.engine.isClosed }) else { return }
      do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
    }
  }

  @discardableResult
  private func openMiniWindow(
    url: URL?, context: NativeBrowserContext? = nil, destination: UUID? = nil
  ) -> Bool {
    guard let target = context ?? currentContext else { return false }
    let initialHost = url.flatMap { MiniLinkRouter.routingHost(for: $0) }
    do {
      let mini = try MiniBrowserController(
        events: events, target: target.store, targetWindow: target.window, url: url,
        destination: destination, presentsWindow: presentation == .visible,
        showWindowOnInit: !awaitingWorkspaceReveal,
        separatesFullscreenWindow: FullscreenPageWindows.areEnabled(for: events.runtime),
        savePromptKinds: savePromptKinds)
      let id = mini.engine.windowID
      miniWindows[id] = mini
      miniWindowOrder.append(id)
      mini.onClosed = { [weak self] in
        self?.miniWindows[id] = nil
        self?.miniWindowOrder.removeAll { $0 == id }
      }
      mini.onProfileChange = { [weak self, weak mini] destination, currentURL in
        guard let self, let mini,
          let target = self.contexts.values.first(where: { $0.store === mini.target })
        else { return false }
        if let host = currentURL.flatMap({ MiniLinkRouter.routingHost(for: $0) }) ?? initialHost {
          self.preferences.setMiniLinkSpaceID(destination, forHost: host)
        }
        return self.openMiniWindow(url: currentURL, context: target, destination: destination)
      }
      return true
    } catch {
      report(error)
      return false
    }
  }

  private func attach(
    _ id: UUID, source: NSRect?, reconcile: Bool = true, nativeWindowID: String? = nil,
    popupBounds: ARCRequestedWindowBounds? = nil
  ) throws {
    guard let store = workspace.stores[id], let record = workspace.workspace.window(id) else {
      throw WorkspaceError.unknownWindow
    }
    store.usePreferences(preferences)
    // Chromium's popup has an address row and no tab strip; the sidebar is Shaar's tab strip.
    if popupBounds != nil { store.sidebarIsVisible = false }
    store.sharedExtensions = sharedExtensions
    let runtime = events.runtime
    store.mediaDevices = MediaDeviceCatalog.forEngine(runtime)
    let nativeID: String
    var creationGuard: NativeWindowCreationGuard?
    if usesPrimaryWindow && !claimedPrimary && runtime.window != nil {
      claimedPrimary = true
      nativeID = runtime.primaryWindowID
    } else {
      nativeID = nativeWindowID ?? id.uuidString
      try runtime.createWindowID(nativeID)
      creationGuard = NativeWindowCreationGuard { _ = runtime.closeWindowID(nativeID) }
    }
    defer { creationGuard?.closeIfUnowned() }
    guard runtime.isWindowOpenID(nativeID),
      let window = runtime.window(forID: nativeID),
      let content = runtime.hostView(forWindowID: nativeID)
    else {
      throw WorkspaceError.invalidState
    }
    let engine = try BrowserEngine(
      events: events, windowID: nativeID, store: store,
      presentsNativePanels: presentation == .visible,
      lazyPinnedTabs: true, savePromptKinds: savePromptKinds,
      downloadDirectoryApplier: downloadDirectoryApplier,
      webKitTabs: WebKitTabs(isEnabled: true, stores: webKitStores()),
      textInputSessionGuard: textInputSessionGuard)
    let hosting = BrowserWindowHostingView(rootView: BrowserWindow(store: store))
    ARCPrepareClosingWindowOrderDeferral(window)
    NativeWindowPlacement.configure(window, as: .browser)
    window.title = ProductIdentity.name
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.styleMask.insert(.fullSizeContentView)
    window.isMovable = true
    let frame =
      popupBounds.map { popupFrame($0, window: window, source: source) }
      ?? NativeWindowPlacement.frame(saved: record.geometry, source: source, screens: screens())
    window.minSize = NSSize(width: min(760, frame.width), height: min(520, frame.height))
    window.setFrame(frame, display: false)
    hosting.frame = content.bounds
    hosting.autoresizingMask = [.width, .height]
    content.addSubview(hosting)
    let context = NativeBrowserContext(
      id: id, nativeID: nativeID, window: window, store: store, engine: engine, hosting: hosting,
      contentView: content)
    contexts[id] = context
    creationGuard?.transferToOwner()
    store.launcherActions = LauncherActions(
      available: { [weak self] in self?.launcherCommands(inWindow: id) ?? [] },
      run: { [weak self] name in self?.performLauncherCommand(name, inWindow: id) })
    store.onNewProfile = { [weak self] spaceID in self?.presentNewProfile(assigningSpace: spaceID) }
    store.historyCommands = HistoryCommands(
      makeSource: { [events, workspace] in
        EngineHistorySource(events: events, workspace: workspace)
      },
      clear: { [weak self, weak store] in
        self?.settingsController?.showClearHistory(for: store?.historyPage?.filter.profileID)
      },
      showSettings: { [weak self, weak store] in
        self?.settingsController?.showHistorySettings(for: store?.historyPage?.filter.profileID)
      })
    store.onShowExtensionSettings = { [weak self, weak store] in
      self?.settingsController?.show(
        for: store?.session.selectedSpace.profileID, section: .extensions)
    }
    store.onExtensionInstallSheetPresented = { [weak self] in
      guard let self else { return }
      self.restoreSettingsFocusAfterInstallSheet =
        Self.shouldRestoreSettingsFocusAfterExtensionInstall(
          settingsWindow: self.settingsController?.window, keyWindow: self.keyWindow())
    }
    store.onExtensionInstallSheetDismissed = { [weak self] in
      guard let self, self.restoreSettingsFocusAfterInstallSheet else { return }
      self.restoreSettingsFocusAfterInstallSheet = false
      self.settingsController?.focusIfVisible()
    }
    store.onExportBookmarks = { [weak self, weak context] in
      if let context { self?.exportBookmarks(in: context) }
    }
    store.importActions = BrowserImportActions(workspace: workspace, windowID: id) {
      [weak self] profileID in
      // Without it the profile would stay, and the import has to say so.
      guard let settings = self?.settingsController?.state else {
        throw CocoaError(.featureUnsupported)
      }
      try await settings.deleteProfile(profileID, movingSpacesTo: nil)
    }
    store.importActions?.makeLibrary = { [weak self, library = store.library] in
      EngineBrowserImportLibrary(
        LibraryImport(library: library) { profileID in
          guard let backend = self?.settingsController?.state.profileBackend else {
            throw CocoaError(.featureUnsupported)
          }
          try await backend.loadProfile(profileID)
        })
    }
    engine.onClosed = { [weak self] quitting in self?.closed(id, quitting: quitting) }
    engine.onNativeWindowLost = { [weak self] in self?.recoverLostWindow(id) }
    engine.onQuitPromptPresented = { [weak self, weak window] in
      guard self?.presentation == .visible, let window else { return }
      NSApp.activate()
      window.makeKeyAndOrderFront(nil)
    }
    engine.onProfileLoaded = { [weak self] profileID in
      guard let self, self.presentation == .visible, let sharedExtensions = self.sharedExtensions
      else { return }
      Task { @MainActor in
        await sharedExtensions.reconcile(profileID: profileID)
      }
    }
    context.pageWindows.onKey = { [weak self] in
      guard let self else { return }
      do { try self.workspace.focusWindow(id) } catch { self.report(error) }
    }
    if presentation == .visible {
      if FullscreenPageWindows.areEnabled(for: events.runtime) {
        let controller = HTMLFullscreenWindowController(host: context.pageWindows.host)
        #if !SHAAR_APPSTORE
          controller.agentPointers = .shared
        #endif
        context.htmlFullscreen = controller
      }
      context.htmlFullscreen.attach(to: window)
      context.htmlFullscreen.onCloseRequest = { [weak self, weak context] in
        if let context { self?.requestCloseWindow(context) }
      }
      store.bindHTMLFullscreen(context.htmlFullscreen)
    }
    observe(context)
    if reconcile { engine.reconcile() }
  }

  private func popupFrame(
    _ bounds: ARCRequestedWindowBounds, window: NSWindow, source: NSRect?
  ) -> NSRect {
    let titlebarHeight = window.frame.height - window.contentLayoutRect.height
    return NativeWindowPlacement.popupFrame(
      bounds, chrome: BrowserChromeLayout.popupChromeSize(titlebarHeight: titlebarHeight),
      source: source, screens: screens(),
      primaryDisplayTop: NSScreen.screens.first?.frame.maxY ?? screens().first?.maxY ?? 0)
  }

  private func requestedWindow(
    profile: String, type: String, userGesture: Bool, bounds: ARCRequestedWindowBounds?
  ) -> String? {
    // Allow managed popup windows (for example extension passkey confirmation popups
    // opened by an MV3 service worker) even without a Blink user gesture.
    guard userGesture || type == "popup" else { return nil }
    if let requestedProfileID = UUID(uuidString: profile),
      let flow = accountSignIns.values.first(where: { $0.profileID == requestedProfileID })
    {
      return flow.requestedWindow(type: type, userGesture: userGesture)
    }
    guard started, !events.runtime.isQuitting, ["normal", "popup", "app"].contains(type),
      let profileID = UUID(uuidString: profile),
      let destination = workspace.workspace.catalog.spaces.first(where: {
        $0.profileID == profileID
      })
    else { return nil }
    let source = activeContext.flatMap {
      $0.store.session.selectedSpace.profileID == profileID ? $0 : nil
    }
    var created: UUID?
    do {
      let previousFocus = workspace.workspace.focusedWindowID
      let id = try workspace.newWindow(from: source?.id)
      created = id
      if presentation != .visible || !userGesture || type != "popup", let previousFocus {
        try workspace.focusWindow(previousFocus)
      }
      let spaceID = source?.store.session.selectedSpaceID ?? destination.id
      workspace.stores[id]?.perform(.space(spaceID))
      // Do not prepare/open any profile here: Chromium attaches its new Browser
      // to this empty host only after the synchronous factory returns.
      try attach(id, source: source?.window.frame, reconcile: false, popupBounds: bounds)
      guard let context = contexts[id] else { throw WorkspaceError.invalidState }
      context.mayTakeKeyboard = userGesture
      if userGesture && type == "popup" { context.engine.popupKeyboard = .requested }
      #if !SHAAR_APPSTORE
        if !appIsActive && AgentTabUse.shared.hasActiveAgentTabs {
          context.staysBehind = true
          context.mayTakeKeyboard = false
          context.engine.popupKeyboard = nil
        }
      #endif
      context.openedOver = previousFocus
      engineRequestedWindows.insert(context.nativeID)
      authoredPopupWindows.insert(context.nativeID)
      requestedWindowTypes[context.nativeID] = type
      DispatchQueue.main.async { [weak self, weak context] in
        guard let self, let context, self.contexts[id] === context, !context.engine.isClosed,
          !self.events.runtime.isQuitting
        else {
          return
        }
        context.engine.reconcile()
        if self.presentation == .visible {
          self.showForPage(context, givingKeyboard: context.mayTakeKeyboard)
        }
      }
      return context.nativeID
    } catch {
      if let created {
        try? workspace.removeWindow(created)
        events.runtime.closeWindowID(created.uuidString)
      }
      report(error)
      return nil
    }
  }

  private func openDevToolsRequestedURL(_ payload: [String: Any]) {
    guard started, !events.runtime.isQuitting,
      let request = DevToolsOpenURLRequest(payload)
    else { return }
    if request.contextID != nil {
      privateHost?.openDevToolsRequestedURL(request)
      return
    }
    guard let context = contexts.values.first(where: { $0.nativeID == request.windowID }),
      !context.engine.isClosed, context.engine.liveTabs.contains(request.tabID),
      events.runtime.windowID(forTabID: request.tabID.uuidString) == request.windowID,
      context.store.session.profileID(forTabID: request.tabID) == request.profileID
    else { return }
    if request.opensPrivateWindow {
      do {
        try privateHost?.openWindow(
          from: request.profileID.uuidString, showing: request.url)
      } catch { report(error) }
      return
    }
    _ = context.store.openDevToolsRequestedTab(
      request.url, sourceTabID: request.tabID, profileID: request.profileID)
  }

  private func closeEmptyAuthoredPopup(windowID: String) {
    guard authoredPopupWindows.contains(windowID),
      let context = contexts.values.first(where: { $0.nativeID == windowID }),
      !context.engine.hasOpenPage
    else { return }
    authoredPopupWindows.remove(windowID)
    requestCloseWindow(context)
  }

  private func showRequestedWindow(_ nativeID: String, active: Bool) {
    // The engine can request visibility during insertion. Present only once its
    // notification has unwound and the application has adopted the page.
    DispatchQueue.main.async { [weak self] in
      if let flow = self?.accountSignIns.values.first(where: { $0.ownsWindow(nativeID) }) {
        flow.showWindow(nativeID, active: active)
        return
      }
      guard let self, self.presentation == .visible,
        !self.events.runtime.isQuitting,
        let context = self.contexts.values.first(where: { $0.nativeID == nativeID }),
        !context.engine.isClosed, !context.engine.hasLeftScreen
      else { return }
      self.showForPage(context, givingKeyboard: active && context.mayTakeKeyboard)
    }
  }

  private func prepareNewTab(_ tab: String, profile: String, opener: String?) {
    guard let nativeID = events.runtime.windowID(forTabID: tab),
      engineRequestedWindows.remove(nativeID) != nil
    else { return }
    guard let profileID = UUID(uuidString: profile),
      let opener, let openerID = UUID(uuidString: opener),
      let sourceNativeID = events.runtime.windowID(forTabID: opener),
      let source = contexts.values.first(where: { $0.nativeID == sourceNativeID }),
      source.store.session.profileID(forTabID: openerID) == profileID,
      let destination = contexts.values.first(where: { $0.nativeID == nativeID })
    else { return }
    keepBehind(destination, openedBy: openerID, in: source)
    guard
      let spaceID = Self.openerSpaceID(
        in: source.store.session, openerID: openerID, profileID: profileID)
    else { return }
    destination.store.perform(.space(spaceID))
  }

  static func shouldKeepPageWindowBehind(
    isLastInputByAgent: Bool, isUsedByAgent: Bool, isUsedBehind: Bool,
    isInWindowInUse: Bool, isAppActive: Bool, sourceWindowIsKey: Bool
  ) -> Bool {
    isLastInputByAgent
      || (isUsedByAgent
        && (!isInWindowInUse || isUsedBehind || !isAppActive || !sourceWindowIsKey))
  }

  /// The user does not look at the page that opened the window, only an agent works there.
  private func keepBehind(
    _ context: NativeBrowserContext, openedBy tab: UUID, in source: NativeBrowserContext
  ) {
    let isInWindowInUse = source.id == context.openedOver
    guard
      Self.shouldKeepPageWindowBehind(
        isLastInputByAgent: source.engine.isLastInputByAgent(tab),
        isUsedByAgent: source.engine.isUsedByAgent(tab),
        isUsedBehind: source.engine.isUsedBehind(tab),
        isInWindowInUse: isInWindowInUse,
        isAppActive: appIsActive,
        sourceWindowIsKey: source.window.isKeyWindow)
    else { return }
    context.staysBehind = true
    context.mayTakeKeyboard = false
    context.engine.popupKeyboard = nil
    guard let front = context.openedOver else { return }
    do { try workspace.focusWindow(front) } catch { report(error) }
  }

  private func observe(_ context: NativeBrowserContext) {
    let center = NotificationCenter.default
    context.observers.append(
      center.addObserver(
        forName: NSWindow.willCloseNotification, object: context.window, queue: .main
      ) { [weak self, weak context] _ in
        MainActor.assumeIsolated {
          guard let self, let context else { return }
          context.handoff.stop()
          self.appClosingWindows.insert(context.id)
          self.events.windowClosed(context.nativeID, quitting: false)
        }
      })
    context.observers.append(
      center.addObserver(
        forName: NSWindow.didBecomeKeyNotification, object: context.window, queue: .main
      ) {
        [weak self, weak context] _ in
        MainActor.assumeIsolated {
          guard let self, let context else { return }
          if self.presentation == .visible { context.handoff.start(in: context.store) }
          self.agentOpenedWindows.remove(context.id)
          context.mayTakeKeyboard = true
          context.staysBehind = false
          context.waitsForFullscreen = false
          #if !SHAAR_APPSTORE
            if let selected = context.store.session.selectedPage?.tab.id {
              context.engine.showHiddenDialog(in: selected)
            }
            context.engine.settleHiddenMediaRequests()
          #endif
          do { try self.workspace.focusWindow(context.id) } catch { self.report(error) }
        }
      })
    if presentation == .visible {
      if context.window.isKeyWindow { context.handoff.start(in: context.store) }
      context.observers.append(
        center.addObserver(
          forName: NSWindow.didResignKeyNotification, object: context.window, queue: .main
        ) { [weak context] _ in
          MainActor.assumeIsolated { context?.handoff.stop() }
        })
    }
    context.windowPresenceObservers = WindowPresenceObservers(
      window: context.window, engine: context.engine)
    context.geometry.save = { [weak self, weak context] in
      if let context { self?.saveGeometry(context) }
    }
    for name in [
      NSWindow.didMoveNotification, NSWindow.didResizeNotification,
      NSWindow.didEndLiveResizeNotification,
    ] {
      context.observers.append(
        center.addObserver(forName: name, object: context.window, queue: .main) {
          [weak context] _ in
          MainActor.assumeIsolated {
            guard let context else { return }
            if name == NSWindow.didEndLiveResizeNotification {
              context.geometry.flush()
            } else {
              context.geometry.changed(inLiveResize: context.window.inLiveResize)
            }
          }
        })
    }
  }

  private func saveGeometry(_ context: NativeBrowserContext) {
    context.geometry.cancel()
    guard !context.window.isMiniaturized, !context.window.styleMask.contains(.fullScreen),
      !context.htmlFullscreen.transitioning,
      workspace.workspace.window(context.id) != nil
    else { return }
    let frame = context.htmlFullscreen.restoreFrame ?? context.window.frame
    let geometry = WorkspaceWindowGeometry(
      x: frame.minX, y: frame.minY, width: frame.width, height: frame.height)
    // A popup can be smaller than the smallest window Shaar restores.
    guard geometry.isValid else { return }
    do { try workspace.setGeometry(geometry, for: context.id) } catch { report(error) }
  }

  private func closed(_ id: UUID, quitting: Bool) {
    // A renderer that exits while its window is being closed on purpose is not a
    // lost window; recovering it would bring back a window the user or an
    // extension just closed.
    if !quitting, !appClosingWindows.contains(id),
      let context = contexts[id],
      !events.router.isWindowClosing(context.nativeID),
      let selected = context.store.session.selectedPage?.tab.id,
      context.store.rendererFailures[selected] != nil
    {
      recoverLostWindow(id)
      return
    }
    guard let context = contexts.removeValue(forKey: id) else { return }
    appClosingWindows.remove(id)
    let wasAgentWindow = agentOpenedWindows.remove(id) != nil
    let wasAlreadyRestored = alreadyRestoredClosingWindows.remove(id) != nil
    engineRequestedWindows.remove(context.nativeID)
    authoredPopupWindows.remove(context.nativeID)
    defer { requestedWindowTypes.removeValue(forKey: context.nativeID) }
    stopObserving(context)
    saveGeometry(context)
    // For the user a window that left the screen is closed, also when the app quits before its last
    // page has ended.
    if !wasAlreadyRestored, !quitting || context.engine.hasLeftScreen {
      context.store.save()
      let snapshot = workspace.workspace.window(id)?.withoutTemporaryTabs()
      if let snapshot, !wasAgentWindow,
        Self.shouldRecordClosedWindow(snapshot, isPopup: isPopup(context, snapshot: snapshot))
      {
        let otherPopulatedWindowOpen = humanOpenContexts.contains { other in
          other.store.session.spaces.contains { space in
            space.tabs.contains { !$0.isPinned }
          }
        }
        workspace.recordClosedWindow(
          snapshot,
          wasLastRegularWindow: !otherPopulatedWindowOpen,
          closedAt: context.engine.offScreen.since ?? .now)
      }
      do { try workspace.removeWindow(id) } catch { report(error) }
    }
    if !quitting {
      retargetMiniWindows(closing: context)
    } else {
      workspace.capturePreCloseBackup()
      workspace.persistSnapshot()
    }
    context.store.detachWindow()
    onClosed?(id, quitting)
  }

  private func retargetMiniWindows(closing context: NativeBrowserContext) {
    for mini in Array(miniWindows.values) where mini.target === context.store {
      if let replacement = miniReplacement(for: mini, excluding: context) {
        mini.retarget(to: replacement.store, window: replacement.window)
      } else {
        events.runtime.closeWindowID(mini.engine.windowID)
      }
    }
  }

  private func retargetMiniWindows(
    from old: NativeBrowserContext, to replacement: NativeBrowserContext
  ) {
    for mini in miniWindows.values where mini.target === old.store {
      mini.retarget(to: replacement.store, window: replacement.window)
    }
  }

  private func miniReplacement(
    for mini: MiniBrowserController, excluding closing: NativeBrowserContext
  ) -> NativeBrowserContext? {
    let candidates = [activeContext].compactMap { $0 } + openContexts
    return candidates.first { candidate in
      candidate !== closing && !candidate.engine.isClosed
        && candidate.store.session.spaces.contains { $0.profileID == mini.profileID }
    }
  }

  /// Every page can ask whether to leave it, so the window can still be open when this returns.
  func requestCloseWindow(_ context: NativeBrowserContext) {
    context.engine.closeWindow { [weak self, weak context] in
      guard let self, let context else { return true }
      self.appClosingWindows.insert(context.id)
      if self.events.runtime.closeWindowID(context.nativeID) { return true }
      self.appClosingWindows.remove(context.id)
      return false
    }
  }

  static func shouldKeepRecoveredWindowBehind(
    isAgentOpened: Bool, staysBehind: Bool, isAppActive: Bool
  ) -> Bool {
    isAgentOpened || staysBehind || !isAppActive
  }

  private func recoverLostWindow(_ id: UUID) {
    guard let context = contexts[id], !events.runtime.isQuitting else { return }
    let keepBehind = Self.shouldKeepRecoveredWindowBehind(
      isAgentOpened: agentOpenedWindows.contains(id),
      staysBehind: context.staysBehind,
      isAppActive: isAppActive())
    let frame = context.htmlFullscreen.restoreFrame ?? context.window.frame
    context.engine.onClosed = nil
    stopObserving(context)
    context.window.orderOut(nil)
    events.runtime.retireClosedWindowID(context.nativeID)
    events.windowClosed(context.nativeID, quitting: false)
    contexts[id] = nil
    do {
      try attach(id, source: frame, nativeWindowID: UUID().uuidString)
      if let replacement = contexts[id] { retargetMiniWindows(from: context, to: replacement) }
      if presentation == .visible, let replacement = contexts[id] {
        if keepBehind {
          replacement.staysBehind = true
          replacement.mayTakeKeyboard = false
          placeBehind(replacement)
        } else {
          replacement.window.makeKeyAndOrderFront(nil)
        }
      }
    } catch {
      report(error)
      retargetMiniWindows(closing: context)
    }
  }

  private func stopObserving(_ context: NativeBrowserContext) {
    context.handoff.stop()
    context.htmlFullscreen.detach()
    context.engine.onHTMLFullscreenChanged = nil
    context.geometry.cancel()
    context.engine.windowPresenceRecheck?.cancel()
    context.engine.spaceReturnRecheck?.cancel()
    context.engine.cancelFrontWindowRecheck()
    context.windowPresenceObservers?.stop()
    context.windowPresenceObservers = nil
    context.pageWindows.stop()
    TextInputSessionGuard.shared.endSessionForClosingWindow(
      context.window, reason: "window-close")
    PrivateBrowserHost.retireHostingContent(context.hosting)
    for observer in context.observers { NotificationCenter.default.removeObserver(observer) }
    context.observers.removeAll()
  }

  /// Asks where to save the selected page, then has the engine save that same tab.
  private func savePage(in context: NativeBrowserContext) {
    guard presentation == .visible, let page = context.store.session.selectedPage,
      let runtime = context.engine.runtime as? ARCShaarRuntime
    else { return }
    let tabID = page.tab.id.uuidString
    let profileID = context.store.session.selectedSpace.profileID.uuidString
    SavePageCommand.present(pageTitle: page.tab.title, in: context.window) { url, format in
      runtime.savePage(
        tabID: tabID, windowID: context.nativeID, profileID: profileID, to: url,
        format: format.engineFormat)
    } failed: { [weak context] in
      context?.engine.reportNotice(SavePageCommand.failureMessage)
    }
  }

  /// Exports the bookmarks of the profile in front. The Bookmarks window stays open behind it.
  private func exportBookmarks(in context: NativeBrowserContext) {
    guard let bookmarkExport else { return }
    let store = context.store
    let profileID = store.session.selectedSpace.profileID
    let window = context.window.attachedSheet ?? context.window
    let sidebar = workspace.workspace.catalog.bookmarkFileEntries(for: profileID)
    Task {
      await bookmarkExport.run(
        profileName: store.profileName, sidebar: sidebar, in: window,
        mayAsk: { !context.engine.isClosed && window.attachedSheet == nil },
        read: { try await store.library.currentBookmarks(profileID) })
    }
  }

  func report(_ error: Error) {
    let message = Self.localizedFailureNotice(for: error)
    lastError = message
    activeContext?.engine.reportNotice(message)
  }

  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    if item.action == #selector(showAbout(_:)) { return true }
    if let id = item.representedObject as? UUID {
      guard canPerform(.editSpace), let store = activeBrowserStore else { return false }
      item.state = store.session.selectedSpaceID == id ? .on : .off
      return store.session.spaces.contains { $0.id == id }
    }
    if item.action == #selector(copyCurrentURL(_:)) {
      let target = copyURLTarget
      return Self.copyURLMenuAvailable(in: target.store, menusEnabled: target.menusEnabled)
    }
    guard let raw = item.representedObject as? String,
      let command = BrowserMenuCommand(rawValue: raw)
    else { return false }
    if command == .closeTab {
      let store = floatingWindow(closedBy: command) == nil ? activeBrowserStore : nil
      Self.retitleCloseTab(
        item, to: store.map(Self.closeTabTitle(for:)) ?? ShellL10n.string("Close window"))
    }
    if command == .fullScreen {
      let mini = activeMiniWindow
      if let window = mini?.window ?? privateHost?.activeOwner?.window ?? activeContext?.window {
        item.title = ShellL10n.string(
          Self.fullScreenTitle(
            isFullScreen: (mini?.store ?? activeBrowserStore)?.isHTMLFullscreen == true
              || window.styleMask.contains(.fullScreen)))
      }
    }
    return canPerform(command)
  }

  static func makeMenu(target: AnyObject, channel: DistributionChannel = .current) -> NSMenu {
    let main = NativeBrowserMenu()
    func localizedTitle(_ title: String) -> String {
      if title == "About \(ProductIdentity.name)" {
        return ShellL10n.format("About %@", arguments: [.string(ProductIdentity.name)])
      }
      if title == "Hide \(ProductIdentity.name)" {
        return ShellL10n.format("Hide %@", arguments: [.string(ProductIdentity.name)])
      }
      if title == "Quit \(ProductIdentity.name)" {
        return ShellL10n.format("Quit %@", arguments: [.string(ProductIdentity.name)])
      }
      if title == "\(ProductIdentity.name) Support" {
        return ShellL10n.format("%@ Support", arguments: [.string(ProductIdentity.name)])
      }
      return ShellL10n.string(title)
    }
    func section(_ title: String) -> NSMenu {
      let item = NSMenuItem()
      let result = NSMenu(title: localizedTitle(title))
      result.identifier = NSUserInterfaceItemIdentifier(title)
      item.submenu = result
      main.addItem(item)
      return result
    }
    // Every shortcut comes from ShortcutCatalog so the menus and the Shortcuts pane agree.
    func add(_ command: BrowserMenuCommand, _ title: String, to menu: NSMenu) {
      let shortcut = ShortcutCatalog.shortcut(for: command)
      let item = NSMenuItem(
        title: localizedTitle(title), action: #selector(menuAction(_:)),
        keyEquivalent: shortcut?.key ?? "")
      item.identifier = NSUserInterfaceItemIdentifier(title)
      switch command {
      case .minimizeWindow: item.action = #selector(NSWindow.performMiniaturize(_:))
      case .zoomWindow: item.action = #selector(NSWindow.performZoom(_:))
      case .bringAllToFront: item.action = #selector(NSApplication.arrangeInFront(_:))
      case .fullScreen: item.action = #selector(NSWindow.toggleFullScreen(_:))
      default: item.target = target
      }
      item.representedObject = command.rawValue
      item.keyEquivalentModifierMask = shortcut?.modifiers ?? []
      menu.addItem(item)
    }
    func addStandard(_ title: String, _ action: Selector, to menu: NSMenu) {
      let shortcut = ShortcutCatalog.standardShortcut(for: title)
      let item = NSMenuItem(
        title: localizedTitle(title), action: action, keyEquivalent: shortcut?.key ?? "")
      item.identifier = NSUserInterfaceItemIdentifier(title)
      item.keyEquivalentModifierMask = shortcut?.modifiers ?? []
      menu.addItem(item)
    }
    let app = section(ProductIdentity.name)
    let about = "About \(ProductIdentity.name)"
    let item = NSMenuItem(
      title: localizedTitle(about), action: #selector(showAbout(_:)), keyEquivalent: "")
    item.identifier = NSUserInterfaceItemIdentifier(about)
    item.target = target
    app.addItem(item)
    if channel.includesUpdater {
      add(.checkForUpdates, "Check for Updates…", to: app)
    }
    app.addItem(.separator())
    let services = NSMenu(title: ShellL10n.string("Services"))
    services.identifier = NSUserInterfaceItemIdentifier("Services")
    let servicesItem = NSMenuItem(
      title: ShellL10n.string("Services"), action: nil, keyEquivalent: "")
    servicesItem.submenu = services
    app.addItem(servicesItem)
    app.addItem(.separator())
    add(.settings, "Settings…", to: app)
    addStandard("Hide \(ProductIdentity.name)", #selector(NSApplication.hide(_:)), to: app)
    addStandard("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), to: app)
    addStandard("Show All", #selector(NSApplication.unhideAllApplications(_:)), to: app)
    app.addItem(.separator())
    add(.quit, "Quit \(ProductIdentity.name)", to: app)
    let file = section("File")
    add(.newPrivateWindow, "New Private Window", to: file)
    add(.newMiniWindow, "New Mini Window", to: file)
    add(.newWindow, "New Window", to: file)
    add(.openFile, "Open File…", to: file)
    add(.importFromBrowser, "Import from Another Browser…", to: file)
    add(.newTab, "New tab", to: file)
    add(.search, CommandPanel.searchPrompt, to: file)
    add(.savePage, "Save Page As…", to: file)
    add(.print, "Print…", to: file)
    add(.sharePage, "Share Page…", to: file)
    add(.downloads, "Downloads", to: file)
    add(.closeTab, "Close tab", to: file)
    add(.closeWindow, "Close window", to: file)
    let edit = section("Edit")
    for (title, action) in [
      ("Undo", "undo:"), ("Redo", "redo:"), ("Cut", "cut:"),
      ("Copy", "copy:"), ("Paste", "paste:"), ("Select All", "selectAll:"),
    ] {
      addStandard(title, NSSelectorFromString(action), to: edit)
    }
    addStandard("Paste and Match Style", NSSelectorFromString("pasteAsPlainText:"), to: edit)
    addStandard(
      "Emoji & Symbols", #selector(NSApplication.orderFrontCharacterPalette(_:)), to: edit)
    add(.pasteAndGo, "Paste and Go", to: edit)
    edit.addItem(.separator())
    add(.find, "Find in Page…", to: edit)
    add(.findNext, "Find Next", to: edit)
    add(.findPrevious, "Find Previous", to: edit)
    let view = section("View")
    add(.sidebar, "Toggle sidebar", to: view)
    add(.reload, "Reload", to: view)
    add(.hardReload, "Hard Reload", to: view)
    add(.stopLoading, "Stop Loading", to: view)
    add(.zoomIn, "Zoom In", to: view)
    add(.zoomOut, "Zoom Out", to: view)
    add(.actualSize, "Actual Size", to: view)
    add(.developerTools, "Developer Tools", to: view)
    add(.inspector, "Inspect Element", to: view)
    add(.inspectorSource, "Open source", to: view)
    add(.inspectorAgentCopy, "Copy for agent", to: view)
    add(.inspectorCopy, "Copy for AI", to: view)
    add(.fullScreen, "Enter Full Screen", to: view)
    let spaces = section("Spaces")
    add(.newSpace, "New space…", to: spaces)
    add(.editSpace, "Edit current space…", to: spaces)
    add(.nextSpace, "Next space", to: spaces)
    add(.previousSpace, "Previous space", to: spaces)
    let copyURLShortcut = ShortcutCatalog.standardShortcut(for: "Copy URL")
    let copyURL = NSMenuItem(
      title: ShellL10n.string("Copy URL"), action: #selector(copyCurrentURL(_:)),
      keyEquivalent: copyURLShortcut?.key ?? "")
    copyURL.identifier = NSUserInterfaceItemIdentifier("Copy URL")
    copyURL.target = target
    copyURL.keyEquivalentModifierMask = copyURLShortcut?.modifiers ?? []
    spaces.addItem(copyURL)
    let tabs = section("Tabs")
    add(.splitView, "Split View", to: tabs)
    add(.addFavorite, "Add to Favorites", to: tabs)
    add(.createFolder, "New Folder", to: tabs)
    add(.reopenClosed, "Reopen last closed tab", to: tabs)
    let history = section("History")
    add(.back, "Back", to: history)
    add(.forward, "Forward", to: history)
    add(.recentlyClosed, "Recently closed…", to: history)
    add(.reopenClosedWindow, "Reopen Last Closed Window", to: history)
    add(.restorePreviousSession, "Restore Previous Session", to: history)
    add(.history, "Show All History", to: history)
    add(.clearHistory, "Clear History…", to: history)
    let bookmarks = section("Bookmarks")
    add(.bookmarkPage, "Bookmark this page", to: bookmarks)
    add(.bookmarks, "Bookmarks…", to: bookmarks)
    add(.exportBookmarks, "Export Bookmarks…", to: bookmarks)
    let extensions = section("Extensions")
    add(.extensions, "Manage Extensions…", to: extensions)
    let window = section("Window")
    add(.nextWindow, "Next Window", to: window)
    add(.previousWindow, "Previous Window", to: window)
    add(.minimizeWindow, "Minimize", to: window)
    add(.zoomWindow, "Zoom", to: window)
    add(.bringAllToFront, "Bring All to Front", to: window)
    let help = section("Help")
    add(.help, "\(ProductIdentity.name) Support", to: help)
    return main
  }

  /// F12 and Option-Shift-Command-I open the Chromium DevTools dock.
  @discardableResult
  func performDeveloperToolsKey(_ event: NSEvent) -> Bool {
    guard let command = ShaarDevToolsShortcut.command(for: event), canPerform(command) else {
      return false
    }
    perform(command)
    return true
  }

  @objc private func menuAction(_ sender: NSMenuItem) {
    guard let raw = sender.representedObject as? String,
      let command = BrowserMenuCommand(rawValue: raw)
    else { return }
    (sender.target as? NativeBrowserHost)?.perform(command)
  }

  @objc private func copyCurrentURL(_ sender: NSMenuItem) {
    let target = copyURLTarget
    Self.copyCurrentURL(in: target.store, menusEnabled: target.menusEnabled)
  }

  @objc private func selectMenuSpace(_ sender: NSMenuItem) {
    guard canPerform(.editSpace), let id = sender.representedObject as? UUID,
      let store = activeBrowserStore,
      store.session.spaces.contains(where: { $0.id == id })
    else { return }
    bringFloatingOwnerForward()
    store.perform(.space(id))
  }

  /// Page fullscreen has to unwind through its engine. For ordinary windows
  /// AppKit validates and performs the action on the current responder chain.
  private func updateFullscreenItem(_ item: NSMenuItem) {
    let needsEngine =
      activeMiniWindow != nil || activeBrowserStore?.isHTMLFullscreen == true
      || activeContext?.engine.webKitTabs.hasFullscreenPage == true
    item.target = needsEngine ? self : nil
    item.action = needsEngine ? #selector(menuAction(_:)) : #selector(NSWindow.toggleFullScreen(_:))
    if !needsEngine {
      item.title = ShellL10n.string(
        Self.fullScreenTitle(isFullScreen: keyWindow()?.styleMask.contains(.fullScreen) == true))
    }
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    if menu.identifier?.rawValue == "View" {
      if let item = menu.items.first(where: {
        $0.representedObject as? String == BrowserMenuCommand.fullScreen.rawValue
      }) {
        updateFullscreenItem(item)
      }
      return
    }
    guard
      menu.identifier?.rawValue == "Spaces"
        || menu.title == ShellL10n.string("Spaces")
    else { return }
    while let item = menu.items.first(where: { $0.representedObject is UUID || $0.tag == 91827 }) {
      menu.removeItem(item)
    }
    guard canPerform(.editSpace), let store = activeBrowserStore else { return }
    let separator = NSMenuItem.separator()
    separator.tag = 91827
    menu.addItem(separator)
    for (index, space) in store.session.spaces.enumerated() {
      let key = SpaceShortcut.key(forIndex: index).map(String.init) ?? ""
      let item = NSMenuItem(
        title: space.name, action: #selector(selectMenuSpace(_:)), keyEquivalent: key)
      item.target = self
      item.representedObject = space.id
      item.keyEquivalentModifierMask = .control
      item.state = space.id == store.session.selectedSpaceID ? .on : .off
      menu.addItem(item)
    }
  }

  private func installMenus() {
    previousMenu = NSApp.mainMenu
    previousServicesMenu = NSApp.servicesMenu
    previousWindowsMenu = NSApp.windowsMenu
    previousHelpMenu = NSApp.helpMenu
    let main = Self.makeMenu(target: self)
    menu = main
    main.items.first(where: { $0.submenu?.identifier?.rawValue == "View" })?.submenu?.delegate =
      self
    if let spaces = main.items.first(where: { $0.submenu?.identifier?.rawValue == "Spaces" })?
      .submenu
    {
      spaces.delegate = self
      menuNeedsUpdate(spaces)
    }
    NSApp.servicesMenu =
      main.items.first?.submenu?.items.first(where: {
        $0.submenu?.identifier?.rawValue == "Services"
      })?.submenu
    NSApp.windowsMenu =
      main.items.first(where: { $0.submenu?.identifier?.rawValue == "Window" })?.submenu
    NSApp.helpMenu =
      main.items.first(where: { $0.submenu?.identifier?.rawValue == "Help" })?.submenu
    NSApp.mainMenu = main
    shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) {
      [weak self] event in
      self?.takesKey(event) == true ? nil : event
    }
    personInputMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
    ) { [weak self] event in
      self?.recordPersonInput(in: event.window)
      return event
    }
    Self.keyHost = self
    Self.handleKeysBeforeAppKit
  }

  /// Every tab visible in `window` (including split-view panes, HTML fullscreen page windows,
  /// and Mini windows), so a person's click or key clears agent input before selection updates.
  func visibleTabIDs(in window: NSWindow) -> Set<UUID> {
    if let context = contexts.values.first(where: { $0.window === window }) {
      return context.store.visiblePageIDs
    }
    if let context = contexts.values.first(where: { $0.htmlFullscreen.pageWindow === window }) {
      if let tab = context.htmlFullscreen.pageWindowTabID { return [tab] }
      return context.store.visiblePageIDs
    }
    if let mini = miniWindows.values.first(where: {
      $0.window === window || $0.htmlFullscreen.pageWindow === window
    }) {
      return mini.store.visiblePageIDs
    }
    return []
  }

  /// Clears agent input on every tab visible in `window` and always clears the global activation
  /// guard for any real person click or key in any Shaar window.
  func recordPersonInput(in window: NSWindow?) {
    #if !SHAAR_APPSTORE
      guard let window else { return }
      AgentTabUse.shared.recordPersonInput(in: visibleTabIDs(in: window))
    #endif
  }

  /// The host that gets the keys. The method of the application's class is replaced only once.
  /// `classForCoder` is that class also while something observes the application.
  private static weak var keyHost: NativeBrowserHost?
  private static let handleKeysBeforeAppKit: Void = ARCHandleKeysBeforeAppKit(NSApp.classForCoder) {
    keyHost?.routeFullscreenShortcut($0) == true
  }

  /// While WebKit's window goes into fullscreen, AppKit drops most keys before it asks the monitor.
  /// The tab switcher also needs the release of Control, which could be dropped as well.
  func routeFullscreenShortcut(_ event: NSEvent) -> Bool {
    let isNeeded = contexts.values.contains {
      $0.engine.webKitTabs.hasFullscreenPage || $0.store.earlyKeys.isOnItsWay(event)
    }
    return isNeeded && !ControlTabRouting.matches(event) && takesKey(event)
  }

  func takesKey(_ event: NSEvent) -> Bool {
    event.type == .keyUp ? routeFieldKey(event) : routeShortcut(event)
  }

  /// Keep keys in order until the field has the keyboard. On replay, AppKit's editor can
  /// already take text while SwiftUI still cannot route an exit command to the panel.
  private func routeFieldKey(_ event: NSEvent) -> Bool {
    if keepsKeyOfPageInFullscreen(event) { return true }
    let owner = activeMiniWindow.map { ($0.store, $0.window) } ?? activeBrowser
    // The tab switcher closes when Control is let go, so it cannot open later than the key.
    guard let (store, window) = owner, event.window === window, window.attachedSheet == nil,
      NSApp.modalWindow == nil, !ControlTabRouting.matches(event)
    else { return false }
    // Escape cancels a recovery immediately. On first opening it waits behind earlier keys.
    let escape =
      event.type == .keyDown && event.keyCode == 53
      && event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
      && (window.firstResponder as? NSTextView)?.hasMarkedText() != true
    if escape, store.earlyKeys.recoveringFocus {
      switch store.keyboardHolder {
      case .commandPanel: store.dismissCommand()
      case .findField: store.dismissPageFind()
      default: return false
      }
      return true
    }
    if store.earlyKeys.keep(event, holder: store.keyboardHolder) { return true }
    guard escape, store.keyboardHolder == .commandPanel else { return false }
    store.dismissCommand()
    return true
  }

  /// The page's own window has the keyboard until fullscreen ends, or no window has it. No browser
  /// window is active for a moment, because the page leaves its window before that loses the keyboard.
  private func keepsKeyOfPageInFullscreen(_ event: NSEvent) -> Bool {
    guard
      let context = contexts.values.first(where: { $0.store.earlyKeys.isOnItsWay(event) }),
      context.window.attachedSheet == nil,
      NSApp.modalWindow == nil, !ControlTabRouting.matches(event)
    else { return false }
    return context.store.earlyKeys.keep(event, holder: context.store.keyboardHolder)
  }

  /// Runs the shortcut and returns true when Shaar handles it.
  func routeShortcut(_ event: NSEvent) -> Bool {
    guard let menu, NSApp.mainMenu === menu, NSApp.modalWindow == nil else { return false }
    if routeFieldKey(event) { return true }
    // macOS keeps the mouse-up of a drag, so the pane with the drag is selected a moment after the
    // drop. A shortcut in between is already meant for that pane.
    if let press = activeBrowserStore?.splitPanePress, isBrowserShortcut(event, menu: menu) {
      press.finish()
    }
    if let active = activeBrowser, routeTabSwitch(event, store: active.store, window: active.window)
    {
      bringFloatingOwnerForward()
      return true
    }
    if event.modifierFlags.intersection([.command, .option, .control, .shift]) == [
      .control, .command,
    ],
      let item = ShortcutPageRouting.items(matching: event, in: menu).first(where: {
        $0.representedObject as? String == BrowserMenuCommand.fullScreen.rawValue
      })
    {
      updateFullscreenItem(item)
    }
    return performDeveloperToolsKey(event)
      || ShortcutPageRouting.route(event, menu: menu, responder: event.window?.firstResponder)
  }

  private func routeTabSwitch(_ event: NSEvent, store: BrowserStore, window: NSWindow) -> Bool {
    if TabNumberShortcutRouting.route(event, store: store) { return true }
    return TabSwitching.isAllowed(in: store, window: window)
      && (NextTabShortcutRouting.route(event, store: store)
        || ControlTabRouting.route(event, store: store))
  }

  private func switchesTabs(_ event: NSEvent) -> Bool {
    NextTabShortcutRouting.offset(for: event) != nil
      || ControlTabRouting.matches(event)
      || TabNumberShortcutRouting.number(for: event) != nil
  }

  /// Shaar's own commands act on the selected page. Copy and Paste act on the view that has the
  /// keyboard, which is the pressed page already.
  private func isBrowserShortcut(_ event: NSEvent, menu: NSMenu) -> Bool {
    switchesTabs(event) || ShaarDevToolsShortcut.command(for: event) != nil
      || ShortcutPageRouting.items(matching: event, in: menu).contains { $0.target === self }
  }
}
