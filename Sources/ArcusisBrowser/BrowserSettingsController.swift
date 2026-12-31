// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Observation
import SwiftUI
import os

typealias ProfileDownloadDirectoryApplier = @MainActor (UUID, URL?) async throws -> URL?
typealias ProfileDirectoryRemovalOperation = @Sendable (URL?) async throws -> Void

/// Everything that the pages of Settings show and change. The window, its pages and the search read
/// it directly.
@MainActor @Observable
final class BrowserSettingsState {
  let workspace: BrowserWorkspaceStore
  let preferences: BrowserPreferencesStore
  let runtime: ARCChromiumRuntime?
  let sharedExtensions: SharedExtensionSettingsModel?
  let profileBackend: (any ProfileSettingsBackend)?
  let navigation = SettingsNavigationModel()
  #if !SHAAR_APPSTORE
    let agentControl = AgentControl.shared
    /// Nil in a copy without an update feed, such as a development build.
    @ObservationIgnored var updater: () -> AppUpdater? = { nil }
    // Made when the page opens for the first time, because they look at files of other programs.
    @ObservationIgnored private(set) lazy var shaarCommand = SettingsShaarCommandModel()
    @ObservationIgnored private(set) lazy var aiPrograms = SettingsAIProgramsModel(
      tool: shaarCommand.installer.tool.path)
  #endif
  private(set) var deletingProfileID: UUID?
  /// Said on the page of the profiles when a deletion left files on the Mac.
  private(set) var deletionNotice: String?
  private(set) var installedExtensions: InstalledExtensionsModel?
  private var chosenProfileID: UUID?
  private(set) var downloadDirectoryRevision = 0
  private(set) var downloadDirectoryErrors: [UUID: String] = [:]
  private var downloadDirectoryRequests: [UUID: UUID] = [:]
  let downloadDirectorySettingsEnabled: Bool
  private let applyDownloadDirectoryToEngine: ProfileDownloadDirectoryApplier?
  private let removeProfileDirectory: ProfileDirectoryRemovalOperation
  var onOpenSpace: (UUID) -> Void = { _ in }
  var onConnectAccount: (UUID, AccountSignInOption) -> Void = { _, _ in }
  var onDisconnectAccount: (UUID, AccountProvider) -> Void = { _, _ in }
  var onAddProfile: () -> Void = {}
  var onClosePrivateWindowsForProfile: (UUID) async throws -> Void = { _ in }
  var onPrepareProfileDeletion: (UUID) async throws -> Void = { _ in }
  var onFinishProfileDeletion: (UUID, Bool) -> Void = { _, _ in }
  var onRestart: (() -> String?)?
  var onClearHistory: (UUID) -> Void = { _ in }
  var isSettingsWindowKey: (NSWindow?) -> Bool = { _ in false }
  var onUnpackedExtensionLoad: (Bool) -> Void = { _ in }

  init(
    workspace: BrowserWorkspaceStore, preferences: BrowserPreferencesStore,
    runtime: ARCChromiumRuntime? = nil, profileBackend: (any ProfileSettingsBackend)? = nil,
    sharedExtensions: SharedExtensionSettingsModel? = nil,
    downloadDirectorySettingsEnabled: Bool = false,
    applyDownloadDirectory: ProfileDownloadDirectoryApplier? = nil,
    removeProfileDirectory: @escaping ProfileDirectoryRemovalOperation = { directory in
      try await ProfileDataDirectoryRemoval.removeIfPresent(at: directory)
      ProfileDataDirectoryRemoval.watchForRecreation(at: directory)
    }
  ) {
    self.workspace = workspace
    self.preferences = preferences
    self.runtime = runtime
    self.sharedExtensions = sharedExtensions
    self.profileBackend =
      profileBackend
      ?? runtime.map { engine in
        EngineProfileSettings(
          runtime: engine,
          httpsOnlyMode: { preferences.httpsOnlyChoice(for: $0) })
      }
    applyDownloadDirectoryToEngine = applyDownloadDirectory
    self.removeProfileDirectory = removeProfileDirectory
    self.downloadDirectorySettingsEnabled =
      downloadDirectorySettingsEnabled && applyDownloadDirectory != nil
  }

  /// The windows first drop the visits that still wait to be saved.
  func clearHistory(
    runtime: ARCChromiumRuntime, profileID: UUID, range: HistoryRange = .everything
  ) async throws {
    let start = range.start()
    onClearHistory(profileID)
    try await SettingsHistory.clear(runtime: runtime, profileID: profileID, since: start)
    if let start {
      try await workspace.clearClosedTabs(ofProfile: profileID, since: start)
    } else {
      try await workspace.clearClosedTabs(ofProfile: profileID)
    }
  }

  /// Nothing is deleted before the choice is saved.
  func setHistoryKeepTime(runtime: ARCChromiumRuntime, _ time: HistoryKeepTime) async throws {
    try preferences.setHistoryKeepTime(time)
    try await HistoryKeepTime.apply(from: preferences, runtime: runtime, workspace: workspace)
  }

  var profiles: [BrowserSettingsProfile] {
    _ = downloadDirectoryRevision
    return workspace.workspace.catalog.profiles.map { profile in
      let spaces = workspace.workspace.catalog.spaces.filter { $0.profileID == profile.id }
      return BrowserSettingsProfile(
        id: profile.id, name: profile.name, color: ProfileColorChoice(profile: profile),
        symbol: profile.displaySymbol,
        spaces: spaces.map { BrowserSettingsSpace(id: $0.id, name: $0.name, symbol: $0.symbol) },
        accounts: preferences.accounts(for: profile.id),
        downloadDirectory: preferences.downloadDirectory(for: profile.id),
        defaultDownloadDirectory: runtime?.downloadsDirectory(forProfileID: profile.id.uuidString),
        canChooseDownloadDirectory: downloadDirectorySettingsEnabled)
    }
  }

  /// The profile that the pages show. The first one stands in while none is chosen, as when Settings
  /// opens from a private window, and when the chosen one is gone.
  var selectedProfileID: UUID? {
    if let chosenProfileID, hasProfile(chosenProfileID) { return chosenProfileID }
    return workspace.workspace.catalog.profiles.first?.id
  }

  var selectedProfile: BrowserSettingsProfile? {
    let id = selectedProfileID
    return profiles.first { $0.id == id }
  }

  private func hasProfile(_ id: UUID) -> Bool {
    workspace.workspace.catalog.profiles.contains { $0.id == id }
  }

  func extensionManager(for profileID: UUID) -> ExtensionManagerModel? {
    guard let runtime, hasProfile(profileID) else { return nil }
    return ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: profileID,
      globalExtensions: sharedExtensions)
  }

  func reloadInstalledExtensions() -> InstalledExtensionsModel {
    let model = InstalledExtensionsModel(
      profiles: profiles.map { ($0.id, $0.name) }, manager: extensionManager,
      shared: sharedExtensions)
    installedExtensions = model
    return model
  }

  func openExtensions(for profileID: UUID) {
    browserStore(showing: profileID)?.perform(.open(BrowserExtension.storeCatalogURL))
  }

  /// The Library imports into the profile of the Space in front.
  func openImport(for profileID: UUID) {
    guard let store = browserStore(showing: profileID) else { return }
    onOpenSpace(store.session.selectedSpaceID)
    store.showLibrary(.bookmarks)
  }

  /// A browser window with a Space of this profile in front, the focused window if it has one.
  private func browserStore(showing profileID: UUID) -> BrowserStore? {
    let focused = workspace.workspace.focusedWindowID.flatMap { workspace.stores[$0] }
    let stores = [focused].compactMap(\.self) + workspace.stores.values
    guard
      let store = stores.first(where: { store in
        store.session.spaces.contains { $0.profileID == profileID }
      }),
      let space = store.session.spaces.first(where: { $0.profileID == profileID })
    else { return nil }
    if store.session.selectedSpace.profileID != profileID { store.perform(.space(space.id)) }
    return store
  }

  func selectedTabID(for profileID: UUID) -> UUID? {
    browserStoreForSiteAccess(profileID: profileID, keyWindow: NSApp.keyWindow)?.session
      .selectedPage?.tab.id
  }

  func pageOrigin(for profileID: UUID) -> String? {
    guard
      let url = browserStoreForSiteAccess(profileID: profileID, keyWindow: NSApp.keyWindow)?
        .session.selectedPage?.tab.url
    else { return nil }
    return ExtensionPageOrigin.string(from: url)
  }

  /// The browser window the user is looking at. Settings is often key, so the focused
  /// browser window is the next choice. Another window is not a guess.
  func browserStoreForSiteAccess(profileID: UUID, keyWindow: NSWindow?) -> BrowserStore? {
    if let keyWindow, let store = store(for: keyWindow),
      store.session.selectedSpace.profileID == profileID
    {
      return store
    }
    if let focusedID = workspace.workspace.focusedWindowID,
      let focused = workspace.stores[focusedID],
      focused.session.selectedSpace.profileID == profileID
    {
      return focused
    }
    return nil
  }

  private func store(for window: NSWindow) -> BrowserStore? {
    guard let runtime else { return nil }
    for (id, store) in workspace.stores {
      if runtime.window(forID: id.uuidString) === window { return store }
    }
    return nil
  }

  func chooseUnpackedExtension(
    for profileID: UUID,
    keyWindow: () -> NSWindow? = { NSApp?.keyWindow },
    isAppActive: () -> Bool = { NSApp?.isActive == true }
  ) {
    let hadKeyboardFocus = isAppActive() && isSettingsWindowKey(keyWindow())
    guard extensionManager(for: profileID) != nil,
      let url = SettingsFolderPanel.choose(
        message: SettingsL10n.string("Choose an unpacked extension folder."))
    else { return }
    onUnpackedExtensionLoad(hadKeyboardFocus && isAppActive())
    extensionManager(for: profileID)?.loadUnpacked(at: url, tabID: selectedTabID(for: profileID))
  }

  func reloadUnpackedExtension(
    _ extensionID: String, for profileID: UUID,
    keyWindow: () -> NSWindow? = { NSApp?.keyWindow },
    isAppActive: () -> Bool = { NSApp?.isActive == true }
  ) {
    let hadKeyboardFocus = isAppActive() && isSettingsWindowKey(keyWindow())
    onUnpackedExtensionLoad(hadKeyboardFocus)
    extensionManager(for: profileID)?.reloadUnpacked(
      extensionID, tabID: selectedTabID(for: profileID))
  }

  /// The websites whose links always open in the Space that the user moved them to.
  var miniWindowSites: [MiniWindowSite] {
    let catalog = workspace.workspace.catalog
    return preferences.rememberedMiniLinkRoutes().sorted { $0.key < $1.key }.map { host, spaceID in
      MiniWindowSite(host: host, spaceName: catalog.spaces.first { $0.id == spaceID }?.name)
    }
  }

  func httpsOnlyModeEnabled(for profileID: UUID) -> Bool {
    preferences.httpsOnlyModeEnabled(for: profileID)
  }

  /// False if the profile takes the choice only when it opens the next time.
  func setHttpsOnlyMode(_ enabled: Bool, for profileID: UUID) -> Bool {
    preferences.setHttpsOnlyMode(enabled, for: profileID)
    guard let runtime = runtime as? ARCShaarRuntime else { return false }
    return runtime.setHttpsOnlyModeEnabled(enabled, forProfileID: profileID.uuidString)
  }

  /// Rows that this copy of Shaar, its engine or its data does not have. The pages leave them out,
  /// and so the search does not lead there.
  var missingRows: Set<SettingsRow> {
    var rows: Set<SettingsRow> = []
    if !downloadDirectorySettingsEnabled { rows.insert(.downloadFolder) }
    if runtime?.keepsHistoryForChosenTime != true { rows.insert(.historyKeepTime) }
    if profileBackend == nil {
      rows.formUnion([.websiteData, .thirdPartyCookies, .sitePermissions])
    }
    if runtime == nil { rows.insert(.unpackedExtensions) }
    if preferences.rememberedMiniLinkRoutes().isEmpty { rows.insert(.miniWindowSites) }
    if workspace.stores.isEmpty { rows.insert(.importData) }
    #if !SHAAR_APPSTORE
      if updater()?.isAvailable != true { rows.insert(.softwareUpdates) }
    #endif
    return rows
  }

  var sidebarInitiallyVisible: Bool { preferences.sidebarInitiallyVisible }
  var storageNotice: String? { workspace.storageNotice ?? preferences.storageNotice }

  @discardableResult
  func selectProfile(_ id: UUID?) -> Bool {
    guard let id, hasProfile(id) else { return false }
    chosenProfileID = id
    return true
  }

  @discardableResult
  func selectSearchEngine(_ rawValue: String, for profileID: UUID? = nil) -> Bool {
    guard let profileID = profileID ?? selectedProfileID, hasProfile(profileID),
      let engine = BrowserSearchEngine(rawValue: rawValue)
    else { return false }
    preferences.setSearchEngine(engine, for: profileID)
    return true
  }

  func setSidebarInitiallyVisible(_ value: Bool) {
    preferences.setSidebarInitiallyVisible(value)
  }

  func chooseDownloadDirectory(for profileID: UUID) {
    guard downloadDirectorySettingsEnabled, hasProfile(profileID),
      let url = SettingsFolderPanel.choose(
        message: SettingsL10n.string("Choose a download folder for this profile."))
    else { return }
    Task { _ = await applyDownloadDirectory(url, for: profileID) }
  }

  func resetDownloadDirectory(for profileID: UUID) {
    guard downloadDirectorySettingsEnabled, hasProfile(profileID) else { return }
    Task { _ = await applyDownloadDirectory(nil, for: profileID) }
  }

  @discardableResult
  func applyDownloadDirectory(_ directory: URL?, for profileID: UUID) async -> Bool {
    guard !Task.isCancelled, downloadDirectorySettingsEnabled, hasProfile(profileID),
      let applyDownloadDirectoryToEngine
    else { return false }
    let request = UUID()
    downloadDirectoryRequests[profileID] = request
    if let directory, !DownloadDirectoryPolicy.validate(directory, bundleURL: Bundle.main.bundleURL)
    {
      downloadDirectoryErrors[profileID] = SettingsL10n.string(
        "The download folder could not be changed. Try again.")
      downloadDirectoryRequests[profileID] = nil
      return false
    }
    do {
      let acknowledged = try await applyDownloadDirectoryToEngine(profileID, directory)
      guard !Task.isCancelled else {
        if downloadDirectoryRequests[profileID] == request {
          downloadDirectoryRequests[profileID] = nil
        }
        return false
      }
      guard downloadDirectoryRequests[profileID] == request else { return false }
      guard hasProfile(profileID) else {
        downloadDirectoryRequests[profileID] = nil
        return false
      }
      if directory != nil && acknowledged == nil {
        downloadDirectoryErrors[profileID] = SettingsL10n.string(
          "The download folder could not be changed. Try again.")
        downloadDirectoryRequests[profileID] = nil
        return false
      }
      preferences.setDownloadDirectory(directory == nil ? nil : acknowledged, for: profileID)
      downloadDirectoryErrors[profileID] = nil
      downloadDirectoryRevision &+= 1
      downloadDirectoryRequests[profileID] = nil
      return true
    } catch is CancellationError {
      if downloadDirectoryRequests[profileID] == request {
        downloadDirectoryRequests[profileID] = nil
      }
      return false
    } catch {
      guard downloadDirectoryRequests[profileID] == request else { return false }
      downloadDirectoryErrors[profileID] = SettingsL10n.string(
        "The download folder could not be changed. Try again.")
      downloadDirectoryRequests[profileID] = nil
      return false
    }
  }

  @discardableResult
  func createProfile(name: String) -> UUID? {
    do {
      let id = try workspace.createProfile(name: name)
      chosenProfileID = id
      return id
    } catch { return nil }
  }

  @discardableResult
  func renameProfile(_ id: UUID, name: String) -> Bool {
    do {
      try workspace.renameProfile(id, name: name)
      return true
    } catch { return false }
  }

  @discardableResult
  func setProfileColor(_ id: UUID, to color: ProfileColorChoice) -> Bool {
    do {
      try workspace.setProfileColor(id, tint: color.tint, customRGB: color.customRGB)
      return true
    } catch { return false }
  }

  @discardableResult
  func setProfileSymbol(_ id: UUID, to symbol: String) -> Bool {
    do {
      try workspace.setProfileSymbol(id, symbol: symbol)
      return true
    } catch { return false }
  }

  func deleteProfile(_ id: UUID, movingSpacesTo destinationID: UUID?) async throws {
    guard deletingProfileID == nil, let profileBackend else {
      throw CocoaError(.featureUnsupported)
    }
    deletingProfileID = id
    deletionNotice = nil
    defer { deletingProfileID = nil }
    // Validate before touching engine data; revalidate after loading an unused profile.
    var draft = workspace.workspace
    try draft.deleteProfile(id, movingSpacesTo: destinationID)
    try preferences.validateProfileRemoval()
    try await profileBackend.loadProfile(id)
    let profileDirectory = runtime?.profileDataDirectory(forProfileID: id.uuidString)
    if runtime != nil && profileDirectory == nil {
      throw CocoaError(.fileNoSuchFile)
    }
    draft = workspace.workspace
    try draft.deleteProfile(id, movingSpacesTo: destinationID)
    try workspace.validateWritableSnapshot()
    try await onClosePrivateWindowsForProfile(id)
    try await onPrepareProfileDeletion(id)
    var engineDeleted = false
    var finished = false
    defer {
      if !finished { onFinishProfileDeletion(id, engineDeleted) }
    }
    try await profileBackend.deleteProfile(id)
    engineDeleted = true
    // Engine data is gone, so the profile folder must go too even when saving fails.
    var persistenceError: Error?
    do {
      let destinationID = try removeFromWorkspace(id, movingSpacesTo: destinationID)
      finished = true
      onFinishProfileDeletion(id, true)
      if chosenProfileID == id { chosenProfileID = destinationID }
      try preferences.removeProfile(id)
      try workspace.flushSaves()
    } catch {
      persistenceError = error
    }
    // A profile that is still in the workspace keeps its older copies too.
    if finished {
      do { try await LocalhostPersonaStore.shared.removeProfile(id) } catch {
        persistenceError = persistenceError ?? error
      }
      do { try await workspace.forgetDeletedProfile(id) } catch {
        persistenceError = persistenceError ?? error
      }
    }
    await removeDeletedProfileDirectory(profileDirectory)
    if let persistenceError { throw persistenceError }
  }

  /// The engine has deleted the data, so the profile must not stay in the list without it. If the
  /// profile that was to get the Spaces is gone meanwhile, the first other one gets them.
  private func removeFromWorkspace(_ id: UUID, movingSpacesTo destinationID: UUID?) throws -> UUID?
  {
    let others = workspace.workspace.catalog.profiles.map(\.id).filter { $0 != id }
    guard !others.isEmpty else { throw LastProfileError() }
    let destination = destinationID.flatMap { others.contains($0) ? $0 : others.first }
    try workspace.deleteProfile(id, movingSpacesTo: destination)
    return destination
  }

  private func removeDeletedProfileDirectory(_ directory: URL?) async {
    do {
      try await removeProfileDirectory(directory)
    } catch {
      deletionNotice = SettingsL10n.string(
        "The profile was deleted, but some of its files could not be removed from this Mac.")
      let message = error.localizedDescription
      Logger(subsystem: "com.arcusis.browser", category: "profiles").error(
        "Deleted profile data could not be removed: \(message, privacy: .private)")
    }
  }
}

/// The data of the profile is deleted, but every other profile is gone too, and Shaar needs one.
struct LastProfileError: Error {}

enum ProfileDataDirectoryRemoval {
  /// Chromium's profile services can finish starting after the profile is deleted and
  /// recreate empty stores in its folder. Watch briefly and remove the folder again.
  static func watchForRecreation(at directory: URL?) {
    guard let directory else { return }
    Task.detached(priority: .utility) { await removeIfRecreated(at: directory) }
  }

  static func removeIfRecreated(
    at directory: URL, checks: Int = 40, interval: Duration = .milliseconds(250),
    fileExists: @escaping @Sendable (URL) -> Bool = {
      FileManager.default.fileExists(atPath: $0.path)
    },
    removeItem: @escaping @Sendable (URL) throws -> Void = {
      try FileManager.default.removeItem(at: $0)
    }
  ) async {
    for _ in 0..<checks {
      do { try await Task.sleep(for: interval) } catch { return }
      if fileExists(directory) { try? removeItem(directory) }
    }
  }

  static func removeIfPresent(
    at directory: URL?,
    fileExists: @escaping @Sendable (URL) -> Bool = {
      FileManager.default.fileExists(atPath: $0.path)
    },
    removeItem: @escaping @Sendable (URL) throws -> Void = {
      try FileManager.default.removeItem(at: $0)
    }
  ) async throws {
    guard let directory else { return }
    try await Task.detached(priority: .utility) {
      for attempt in 0..<50 {
        do {
          guard fileExists(directory) else { return }
          try removeItem(directory)
          return
        } catch {
          guard fileExists(directory) else { return }
          guard attempt < 49 else { throw error }
          try await Task.sleep(for: .milliseconds(100))
        }
      }
    }.value
  }
}

enum DownloadDirectoryPolicy {
  static func validate(_ candidate: URL, bundleURL: URL, fileManager: FileManager = .default)
    -> Bool
  {
    guard candidate.isFileURL else { return false }
    let directory = candidate.standardizedFileURL.resolvingSymlinksInPath()
    let bundle = bundleURL.standardizedFileURL.resolvingSymlinksInPath()
    guard directory.path != bundle.path,
      !directory.path.hasPrefix(bundle.path.hasSuffix("/") ? bundle.path : bundle.path + "/"),
      fileManager.isWritableFile(atPath: directory.path)
    else { return false }
    var isDirectory: ObjCBool = false
    return fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory)
      && isDirectory.boolValue
  }
}

@MainActor
private final class BrowserSettingsWindowDelegate: NSObject, NSWindowDelegate {
  weak var controller: BrowserSettingsController?

  init(controller: BrowserSettingsController) {
    self.controller = controller
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    controller?.close()
    return false
  }
}

@MainActor
final class BrowserSettingsController: NSObject {
  enum Presentation { case visible, hiddenProbe }

  let state: BrowserSettingsState
  let presentation: Presentation
  private var windowDelegate: BrowserSettingsWindowDelegate?
  private(set) var window: NSWindow?

  init(
    workspace: BrowserWorkspaceStore, preferences: BrowserPreferencesStore,
    runtime: ARCChromiumRuntime? = nil,
    sharedExtensions: SharedExtensionSettingsModel? = nil,
    downloadDirectoryApplier: ProfileDownloadDirectoryApplier? = nil,
    presentation: Presentation = .visible
  ) {
    state = BrowserSettingsState(
      workspace: workspace, preferences: preferences, runtime: runtime,
      sharedExtensions: sharedExtensions,
      downloadDirectorySettingsEnabled: downloadDirectoryApplier != nil,
      applyDownloadDirectory: downloadDirectoryApplier)
    self.presentation = presentation
    super.init()
    state.isSettingsWindowKey = { [weak self] keyWindow in
      guard let settingsWindow = self?.window else { return false }
      return keyWindow === settingsWindow
    }
    state.onUnpackedExtensionLoad = { [weak self] hadKeyboardFocus in
      self?.focusIfVisible(wasKeyWindow: hadKeyboardFocus)
    }
  }

  var profiles: [BrowserSettingsProfile] { state.profiles }
  var selectedProfileID: UUID? { state.selectedProfileID }
  var sidebarInitiallyVisible: Bool { state.sidebarInitiallyVisible }

  func setOpenSpaceHandler(_ handler: @escaping (UUID) -> Void) {
    state.onOpenSpace = handler
  }

  func setAccountHandlers(
    connect: @escaping (UUID, AccountSignInOption) -> Void,
    disconnect: @escaping (UUID, AccountProvider) -> Void
  ) {
    state.onConnectAccount = connect
    state.onDisconnectAccount = disconnect
  }

  func setAddProfileHandler(_ handler: @escaping () -> Void) {
    state.onAddProfile = handler
  }

  func setRestartHandler(_ handler: @escaping () -> String?) {
    state.onRestart = handler
  }

  func setClearHistoryHandler(_ handler: @escaping (UUID) -> Void) {
    state.onClearHistory = handler
  }

  func setClosePrivateWindowsHandler(_ handler: @escaping (UUID) async throws -> Void) {
    state.onClosePrivateWindowsForProfile = handler
  }

  func setProfileDeletionLifecycleHandlers(
    prepare: @escaping (UUID) async throws -> Void,
    finish: @escaping (UUID, Bool) -> Void
  ) {
    state.onPrepareProfileDeletion = prepare
    state.onFinishProfileDeletion = finish
  }

  @discardableResult
  func selectProfile(_ id: UUID?) -> Bool { state.selectProfile(id) }

  @discardableResult
  func selectSearchEngine(_ rawValue: String, for profileID: UUID? = nil) -> Bool {
    state.selectSearchEngine(rawValue, for: profileID)
  }

  func setSidebarInitiallyVisible(_ value: Bool) { state.setSidebarInitiallyVisible(value) }

  @discardableResult
  func createProfile(name: String) -> UUID? { state.createProfile(name: name) }

  @discardableResult
  func renameProfile(_ id: UUID, name: String) -> Bool { state.renameProfile(id, name: name) }

  @discardableResult
  func setProfileColor(_ id: UUID, to color: ProfileColorChoice) -> Bool {
    state.setProfileColor(id, to: color)
  }

  @discardableResult
  func setProfileSymbol(_ id: UUID, to symbol: String) -> Bool {
    state.setProfileSymbol(id, to: symbol)
  }

  #if !SHAAR_APPSTORE
    func setUpdater(_ updater: @escaping () -> AppUpdater?) {
      state.updater = updater
    }
  #endif

  /// Without a section Settings opens where it was left. Pressing Command-Comma while it has the
  /// keyboard changes nothing.
  func show(
    for profileID: UUID? = nil, section: BrowserSettingsSection? = nil,
    asksToClearHistory: Bool = false
  ) {
    let settingsWindow = makeWindowIfNeeded()
    if section != nil || !settingsWindow.isKeyWindow { state.selectProfile(profileID) }
    state.navigation.windowOpens(at: section)
    if asksToClearHistory { state.navigation.asksToClearHistory = true }
    if presentation == .visible {
      settingsWindow.makeKeyAndOrderFront(nil)
    } else {
      settingsWindow.orderOut(nil)
    }
  }

  func showHistorySettings(for profileID: UUID?) {
    show(for: profileID, section: .privacy)
  }

  func showClearHistory(for profileID: UUID?) {
    show(for: profileID, section: .privacy, asksToClearHistory: true)
  }

  func focusIfVisible(
    wasKeyWindow: Bool = true,
    isAppActive: Bool? = nil,
    isWindowVisible: ((NSWindow) -> Bool)? = nil,
    makeKeyAndOrderFront: (NSWindow) -> Void = { $0.makeKeyAndOrderFront(nil) }
  ) {
    guard wasKeyWindow, isAppActive ?? (NSApp?.isActive == true), let settingsWindow = window
    else { return }
    let visible =
      isWindowVisible?(settingsWindow) ?? (presentation == .visible && settingsWindow.isVisible)
    guard visible else { return }
    makeKeyAndOrderFront(settingsWindow)
  }

  func close() {
    window?.orderOut(nil)
    state.navigation.windowClosed()
  }

  /// The views are made once. Later calls of `show` only move them to another page.
  private func makeWindowIfNeeded() -> NSWindow {
    if let window { return window }
    let settingsWindow = NSWindow(
      contentRect: NSRect(origin: .zero, size: SettingsWindowShell.size),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    NativeWindowPlacement.configure(settingsWindow, as: .auxiliary)
    settingsWindow.title = SettingsL10n.string("Settings")
    settingsWindow.titleVisibility = .hidden
    settingsWindow.titlebarAppearsTransparent = true
    settingsWindow.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: BrowserSettingsView(state: state).settingsLocalization())
    // The window has a size and a title of its own, whatever the page in it.
    host.sizingOptions = []
    host.sceneBridgingOptions = []
    settingsWindow.contentView = host
    settingsWindow.minSize = SettingsWindowShell.minimumSize
    settingsWindow.setContentSize(SettingsWindowShell.size)
    settingsWindow.center()
    let delegate = BrowserSettingsWindowDelegate(controller: self)
    windowDelegate = delegate
    settingsWindow.delegate = delegate
    window = settingsWindow
    return settingsWindow
  }
}
