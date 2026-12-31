// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation
import Observation

struct FileViewerItem: Identifiable, Equatable, Sendable {
  let id: String
  let url: URL
  let filename: String
  let fileSize: Int64?
  let date: Date?
  let profileID: UUID
  let downloadsDirectory: URL?
  let securityScopedBookmark: Data?

  init(
    id: String,
    url: URL,
    filename: String? = nil,
    fileSize: Int64? = nil,
    date: Date? = nil,
    profileID: UUID,
    downloadsDirectory: URL? = nil,
    securityScopedBookmark: Data? = nil
  ) {
    self.id = id
    self.url = url.standardizedFileURL
    self.filename = filename ?? url.lastPathComponent
    self.fileSize = fileSize
    self.date = date
    self.profileID = profileID
    self.downloadsDirectory = downloadsDirectory?.standardizedFileURL
    self.securityScopedBookmark = securityScopedBookmark
  }
}

enum FileViewerPaneState: Equatable {
  case idle
  case loading(FileViewerItem)
  case chromium(item: FileViewerItem, tabID: UUID, resolution: FileViewerResolution)
  case quickLook(item: FileViewerItem, resolution: FileViewerResolution)
  case plainText(item: FileViewerItem, text: String, resolution: FileViewerResolution)
  case staticImage(item: FileViewerItem, image: NSImage, resolution: FileViewerResolution)
  case message(item: FileViewerItem, resolution: FileViewerResolution)
  case crashed(
    item: FileViewerItem, resolution: FileViewerResolution, status: String, exitCode: Int)

  var item: FileViewerItem? {
    switch self {
    case .idle: nil
    case .loading(let item): item
    case .chromium(let item, _, _): item
    case .quickLook(let item, _): item
    case .plainText(let item, _, _): item
    case .staticImage(let item, _, _): item
    case .message(let item, _): item
    case .crashed(let item, _, _, _): item
    }
  }

  var resolution: FileViewerResolution? {
    switch self {
    case .idle, .loading: nil
    case .chromium(_, _, let resolution): resolution
    case .quickLook(_, let resolution): resolution
    case .plainText(_, _, let resolution): resolution
    case .staticImage(_, _, let resolution): resolution
    case .message(_, let resolution): resolution
    case .crashed(_, let resolution, _, _): resolution
    }
  }
}

enum FileViewerPaneLayout {
  static let defaultWidth: CGFloat = 512
  static let minWidth: CGFloat = 320
  static let maxWidth: CGFloat = 960
  static let minPageWidth: CGFloat = 320

  static func paneWidth(
    windowWidth: CGFloat, leadingWidth: CGFloat, trailingWidth: CGFloat, preferredWidth: CGFloat
  ) -> CGFloat {
    let available = max(0, windowWidth - leadingWidth - trailingWidth)
    guard available > minPageWidth + 160 else { return 0 }
    let maxAllowed = min(maxWidth, max(0, available - minPageWidth))
    return min(maxAllowed, max(minWidth, preferredWidth))
  }
}

/// Owns the ephemeral Library file viewer pane and its runtime-only Chromium preview tab.
/// The preview tab is never added to `BrowserStore.session` or `BrowserEngine.liveTabs` and is
/// never selected in Chromium's tab strip.
@MainActor @Observable
final class FileViewerPaneController {
  private(set) var isOpen = false
  private(set) var items: [FileViewerItem] = []
  private(set) var currentIndex = 0
  private(set) var state: FileViewerPaneState = .idle
  private(set) var activePreviewTabID: UUID?
  private(set) var activeProfileID: UUID?
  private(set) var isPreviewFullscreen = false
  private(set) var isPictureInPictureActive = false
  private(set) var canFitInWindow = true
  private(set) var focusRequestCount: UInt64 = 0
  private(set) var closingPreviewTabIDs: Set<UUID> = []
  var showFindUnavailableNotice = false
  var preferredWidth: CGFloat = FileViewerPaneLayout.defaultWidth

  @ObservationIgnored private weak var engine: BrowserEngine?
  @ObservationIgnored weak var hostView: NSView?
  @ObservationIgnored private let bookmarking: FileBookmarking
  @ObservationIgnored private var resolutionTask: Task<Void, Never>?
  @ObservationIgnored private var generation: UInt64 = 0
  @ObservationIgnored private var heldSecurityScopes: [UUID: URL] = [:]
  @ObservationIgnored private var currentScopeToken: UUID?

  /// Test hook: resolves a file off the main actor. Defaults to `FileViewerKind.resolve`.
  @ObservationIgnored var resolver: @Sendable (URL) async -> FileViewerResolution = {
    await FileViewerKind.resolve($0)
  }

  /// Test hook: opens a file in its default macOS app. Defaults to `NSWorkspace.shared.open`.
  @ObservationIgnored var openInDefaultAppHandler: (URL) -> Bool = {
    NSWorkspace.shared.open($0)
  }

  /// Test hook: reveals a file in Finder. Defaults to `NSWorkspace.shared.activateFileViewerSelecting`.
  @ObservationIgnored var revealInFinderHandler: (URL) -> Void = {
    NSWorkspace.shared.activateFileViewerSelecting([$0])
  }

  /// Counts of handled preview events for unit tests.
  @ObservationIgnored private(set) var handledPreviewEventCount = 0

  init(engine: BrowserEngine? = nil, bookmarking: FileBookmarking = .system) {
    self.engine = engine
    self.bookmarking = bookmarking
  }

  isolated deinit {
    resolutionTask?.cancel()
    for url in heldSecurityScopes.values {
      bookmarking.stopAccess(url)
    }
    heldSecurityScopes.removeAll()
  }

  func attach(to engine: BrowserEngine) {
    self.engine = engine
  }

  var currentItem: FileViewerItem? {
    guard isOpen, items.indices.contains(currentIndex) else { return nil }
    return items[currentIndex]
  }

  var canGoPrevious: Bool { isOpen && currentIndex > 0 }
  var canGoNext: Bool { isOpen && currentIndex + 1 < items.count }
  var heldSecurityScopeCount: Int { heldSecurityScopes.count }

  /// `#4601`: Hide "Open as tab" for Viewer 2 (`QLPreviewView`) and unsupported formats until
  /// `#4602`/`#4617` adds native file tabs, so clicking it never feeds Chromium a file it would
  /// download again.
  var canOpenCurrentAsTab: Bool {
    guard isOpen, let item = currentItem, let store = engine?.store, !store.isPrivate else {
      return false
    }
    if case .quickLook = state { return false }
    if let resolution = state.resolution {
      if case .quickLook = resolution.engine { return false }
      if case .message(.missing) = resolution.engine { return false }
      if case .message(.unsupported) = resolution.engine { return false }
    }
    let url = state.resolution?.url ?? item.url
    guard NavigationInput.isLocalFileURL(url) else { return false }
    return FileViewerKind.canOpenAsTab(forExtension: url.pathExtension)
  }

  /// Called by `BrowserWindow` whenever layout, Library visibility, or fullscreen changes.
  /// If the pane cannot be displayed, close any active preview immediately so media cannot run
  /// unseen.
  func updateHostVisibility(canFit: Bool, isVisible: Bool) {
    canFitInWindow = canFit
    if !isVisible, isOpen {
      close()
    }
  }

  /// Opens a file from Library Downloads or Media in the viewer pane.
  /// Private windows never open a pane for `file:` pages.
  /// When the window is too narrow for the pane, a single click opens tab-eligible files as a tab,
  /// opens Quick Look types in their default app, and reveals everything else in Finder (never
  /// executing downloaded scripts, packages, or archives).
  func open(_ item: FileViewerItem, in list: [FileViewerItem]) {
    guard let engine, !engine.isClosed, let store = engine.store, !store.isPrivate else { return }
    if !canFitInWindow {
      if isOpen { close() }
      guard NavigationInput.isLocalFileURL(item.url) else { return }
      switch FileViewerKind.narrowWindowAction(forExtension: item.url.pathExtension) {
      case .openAsTab:
        _ = store.openTab(item.url, in: store.session.selectedSpaceID, isSelected: true)
      case .openInDefaultApp:
        _ = openInDefaultAppHandler(item.url)
      case .revealInFinder:
        revealInFinderHandler(item.url)
      }
      return
    }
    let resolvedList = list.isEmpty ? [item] : list
    let index = resolvedList.firstIndex(where: { $0.id == item.id }) ?? 0
    items = resolvedList
    currentIndex = index
    isOpen = true
    showFindUnavailableNotice = false
    focusRequestCount &+= 1
    loadCurrentItem()
  }

  /// Updates the Library list while the pane is open (for example when search/filter changes).
  /// When the open file drops out of the filtered list, close the pane rather than auto-loading
  /// a neighbor file.
  func updateItems(_ updated: [FileViewerItem]) {
    guard isOpen else { return }
    guard let currentID = currentItem?.id,
      let newIndex = updated.firstIndex(where: { $0.id == currentID })
    else {
      close()
      return
    }
    items = updated
    currentIndex = newIndex
  }

  /// Navigates to the previous (`delta = -1`) or next (`delta = +1`) file in the Library list.
  @discardableResult
  func step(_ delta: Int) -> Bool {
    guard isOpen, !items.isEmpty else { return false }
    let target = currentIndex + delta
    guard items.indices.contains(target) else { return false }
    currentIndex = target
    showFindUnavailableNotice = false
    focusRequestCount &+= 1
    loadCurrentItem()
    return true
  }

  /// Closes the pane, immediately tears down any Chromium preview tab, and releases bookmarks.
  func close() {
    generation &+= 1
    resolutionTask?.cancel()
    resolutionTask = nil
    teardownActivePreviewTab(discardInRuntime: true)
    releaseCurrentSecurityScope()
    isOpen = false
    items = []
    currentIndex = 0
    activeProfileID = nil
    showFindUnavailableNotice = false
    state = .idle
  }

  /// Re-opens the current file (used after a renderer crash).
  func retryCurrentFile() {
    guard isOpen, currentItem != nil else { return }
    focusRequestCount &+= 1
    loadCurrentItem()
  }

  /// Opens the current file as a regular `file://` tab in the selected Space and closes the pane.
  @discardableResult
  func openCurrentAsTab() -> UUID? {
    guard canOpenCurrentAsTab, let item = currentItem, let store = engine?.store else {
      return nil
    }
    let url = state.resolution?.url ?? item.url
    guard NavigationInput.isLocalFileURL(url) else { return nil }
    let bookmark = item.securityScopedBookmark ?? store.fileAccess.bookmark(for: url)
    let spaceID = store.session.selectedSpaceID
    close()
    return store.openTab(url, in: spaceID, fileBookmark: bookmark, isSelected: true)
  }

  /// Reveals the current file in Finder.
  func showCurrentInFinder() {
    guard let url = state.resolution?.url ?? currentItem?.url else { return }
    revealInFinderHandler(url)
  }

  /// Opens the current file in its default macOS app.
  func openCurrentInDefaultApp() {
    guard let url = state.resolution?.url ?? currentItem?.url else { return }
    _ = openInDefaultAppHandler(url)
  }

  /// True when the active window's `firstResponder` lives inside the file viewer pane's host
  /// `NSView` (including embedded Chromium PDF/text views and `QLPreviewView`).
  func hasKeyboardFocus(responder: NSResponder? = nil) -> Bool {
    guard isOpen, let hostView else { return false }
    let activeResponder =
      responder ?? hostView.window?.firstResponder ?? NSApp?.keyWindow?.firstResponder
    return ResponderContainment.contains(activeResponder, in: hostView)
  }

  /// Handles `Cmd+F` when keyboard focus is inside the file viewer pane.
  /// Keeps the pane open and displays a notice banner so the open file is never closed.
  @discardableResult
  func handleFindShortcut(responder: NSResponder? = nil) -> Bool {
    guard hasKeyboardFocus(responder: responder) else { return false }
    showFindUnavailableNotice = true
    return true
  }

  /// Exits HTML fullscreen for the active preview tab if it is currently fullscreen.
  func exitPreviewFullscreen() {
    guard isPreviewFullscreen, let tabID = activePreviewTabID, let profileID = activeProfileID,
      let engine, !engine.isClosed
    else {
      isPreviewFullscreen = false
      return
    }
    isPreviewFullscreen = false
    _ = engine.runtime.exitFullscreen(
      forTabID: tabID.uuidString, windowID: engine.windowID, profileID: profileID.uuidString)
  }

  /// Closes the preview pane if it belongs to a profile being deleted and returns any preview
  /// tab IDs belonging to that profile that the caller must wait on before deleting the profile.
  func closeForProfileDeletion(_ profileID: UUID) -> Set<UUID> {
    var tabsToAwait = Set<UUID>()
    if let engine {
      for tabID in closingPreviewTabIDs
      where engine.runtime.profileID(forTabID: tabID.uuidString)?.caseInsensitiveCompare(
        profileID.uuidString) == .orderedSame
      {
        tabsToAwait.insert(tabID)
      }
    }
    let ownsActivePreview =
      activeProfileID == profileID || currentItem?.profileID == profileID
    if ownsActivePreview {
      if let previewID = activePreviewTabID {
        tabsToAwait.insert(previewID)
      }
      close()
    }
    return tabsToAwait
  }

  /// Closes the preview pane if the last normal tab of the preview's profile has closed, so
  /// the ephemeral preview tab never becomes the selected tab of Chromium's tab strip.
  func closeIfProfileHasNoNormalTabs(profileID: UUID) {
    guard isOpen, activeProfileID == profileID, let engine, let store = engine.store else { return }
    let hasNormalTabs =
      store.session.spaces.contains { $0.profileID == profileID && !$0.tabs.isEmpty }
      || store.session.favoritePages.contains {
        store.session.profileID(forTabID: $0.tab.id) == profileID
      }
    if !hasNormalTabs {
      close()
    }
  }

  /// Returns the live NSView for the current Chromium preview tab, if any.
  func chromiumPreviewView(for tabID: UUID) -> NSView? {
    guard activePreviewTabID == tabID, let engine, !engine.isClosed else { return nil }
    return engine.runtime.view(forTabID: tabID.uuidString)
  }

  // MARK: - Loading & Rapid-Switch Cancellation

  private func loadCurrentItem() {
    guard let item = currentItem, let engine, !engine.isClosed, let store = engine.store,
      !store.isPrivate
    else {
      close()
      return
    }

    // Cancel any in-flight resolution and tear down the previous preview immediately so
    // sound stops at once and at most one preview handle exists per window.
    generation &+= 1
    let requestGeneration = generation
    resolutionTask?.cancel()
    resolutionTask = nil
    teardownActivePreviewTab(discardInRuntime: true)
    releaseCurrentSecurityScope()

    activeProfileID = item.profileID
    state = .loading(item)

    let targetURL = acquireSecurityScopeIfNeeded(for: item)
    let resolve = resolver

    resolutionTask = Task { @MainActor [weak self] in
      let resolution = await resolve(targetURL)
      guard let self, !Task.isCancelled, self.generation == requestGeneration, self.isOpen else {
        return
      }
      var plainTextContent: String?
      var staticImageContent: NSImage?
      if resolution.engine == .plainText {
        plainTextContent = await FileViewerPaneController.readPlainText(at: resolution.url)
        guard !Task.isCancelled, self.generation == requestGeneration, self.isOpen else {
          return
        }
      } else if resolution.engine == .staticImage {
        staticImageContent = await FileViewerPaneController.readStaticImage(at: resolution.url)
        guard !Task.isCancelled, self.generation == requestGeneration, self.isOpen else {
          return
        }
      }
      self.resolutionTask = nil
      self.applyResolution(
        resolution, plainText: plainTextContent, staticImage: staticImageContent, for: item)
    }
  }

  @concurrent private static func readPlainText(at url: URL) async -> String? {
    guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return nil }
    return String(data: data, encoding: .utf8)
  }

  @concurrent private static func readStaticImage(at url: URL) async -> NSImage? {
    guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
      let image = NSImage(data: data),
      image.size.width > 0, image.size.height > 0
    else { return nil }
    return image
  }

  private func applyResolution(
    _ resolution: FileViewerResolution, plainText: String?, staticImage: NSImage?,
    for item: FileViewerItem
  ) {
    guard let engine, !engine.isClosed, let store = engine.store, !store.isPrivate else {
      close()
      return
    }

    switch resolution.engine {
    case .chromium:
      openChromiumPreview(item: item, resolution: resolution, in: engine)
    case .quickLook:
      state = .quickLook(item: item, resolution: resolution)
    case .plainText:
      if let plainText {
        state = .plainText(item: item, text: plainText, resolution: resolution)
      } else {
        state = .message(
          item: item,
          resolution: FileViewerResolution(
            url: resolution.url, engine: .message(.unreadable), byteCount: resolution.byteCount,
            isCSVTruncatedPreview: false, isOfficeOrIWork: false,
            defaultAppName: resolution.defaultAppName))
      }
    case .staticImage:
      if let staticImage {
        state = .staticImage(item: item, image: staticImage, resolution: resolution)
      } else {
        state = .message(
          item: item,
          resolution: FileViewerResolution(
            url: resolution.url, engine: .message(.unreadable), byteCount: resolution.byteCount,
            isCSVTruncatedPreview: false, isOfficeOrIWork: false,
            defaultAppName: resolution.defaultAppName))
      }
    case .message:
      state = .message(item: item, resolution: resolution)
    }
  }

  private func openChromiumPreview(
    item: FileViewerItem, resolution: FileViewerResolution, in engine: BrowserEngine
  ) {
    // Guarantee at most 1 active preview tab per window.
    teardownActivePreviewTab(discardInRuntime: true)

    let tabID = UUID()
    let identity = tabID.uuidString
    guard engine.events.router.bindTab(identity, windowID: engine.windowID) else {
      state = .message(
        item: item,
        resolution: FileViewerResolution(
          url: resolution.url, engine: .message(.unreadable), byteCount: resolution.byteCount,
          isCSVTruncatedPreview: false, isOfficeOrIWork: false,
          defaultAppName: resolution.defaultAppName))
      return
    }

    do {
      try engine.runtime.openFileTabID(
        identity, profileID: item.profileID.uuidString, windowID: engine.windowID,
        url: resolution.url.absoluteString)
      activePreviewTabID = tabID
      state = .chromium(item: item, tabID: tabID, resolution: resolution)
      // `openFileTabID` opens with `flags = 0` (background), so the user's selected normal tab
      // stays active without calling `activateTabID` (avoiding `visibilitychange`, Auto-PiP, and
      // keyboard focus disruption on the user's page).
    } catch {
      engine.events.router.forgetTab(identity, windowID: engine.windowID)
      state = .message(
        item: item,
        resolution: FileViewerResolution(
          url: resolution.url, engine: .message(.unreadable), byteCount: resolution.byteCount,
          isCSVTruncatedPreview: false, isOfficeOrIWork: false,
          defaultAppName: resolution.defaultAppName))
    }
  }

  private func teardownActivePreviewTab(discardInRuntime: Bool) {
    guard let tabID = activePreviewTabID else { return }
    activePreviewTabID = nil
    let identity = tabID.uuidString
    let wasPiP = isPictureInPictureActive
    let wasFullscreen = isPreviewFullscreen
    isPictureInPictureActive = false
    isPreviewFullscreen = false

    guard let engine else { return }
    if wasPiP {
      engine.runtime.exitPictureInPicture(inTabID: identity)
    }
    if wasFullscreen, let profileID = activeProfileID {
      _ = engine.runtime.exitFullscreen(
        forTabID: identity, windowID: engine.windowID, profileID: profileID.uuidString)
    }
    if discardInRuntime {
      closingPreviewTabIDs.insert(tabID)
      engine.runtime.discardTabID(identity)
      if engine.runtime.windowID(forTabID: identity) == nil {
        closingPreviewTabIDs.remove(tabID)
        engine.events.router.forgetTab(identity, windowID: engine.windowID)
      }
    } else {
      engine.events.router.forgetTab(identity, windowID: engine.windowID)
    }
  }

  private func restoreSelectedNormalTab(in engine: BrowserEngine) {
    guard let selected = engine.store?.session.selectedPage?.tab.id,
      engine.liveTabs.contains(selected)
    else { return }
    engine.runtime.activateTabID(selected.uuidString)
  }

  // MARK: - Security-Scoped Bookmarks

  private func acquireSecurityScopeIfNeeded(for item: FileViewerItem) -> URL {
    let url = item.url.standardizedFileURL
    if let downloadsDir = item.downloadsDirectory, isContained(url, in: downloadsDir) {
      return url
    }
    // Outside Downloads: resolve provided bookmark (or create one if possible) and start scope.
    let resolvedURL: URL
    if let bookmark = item.securityScopedBookmark,
      let resolved = bookmarking.resolve(bookmark),
      NavigationInput.isLocalFileURL(resolved.url)
    {
      resolvedURL = resolved.url.standardizedFileURL
    } else {
      resolvedURL = url
    }
    if bookmarking.startAccess(resolvedURL) {
      let token = UUID()
      heldSecurityScopes[token] = resolvedURL
      currentScopeToken = token
    }
    return resolvedURL
  }

  private func releaseCurrentSecurityScope() {
    if let token = currentScopeToken, let url = heldSecurityScopes.removeValue(forKey: token) {
      bookmarking.stopAccess(url)
    }
    currentScopeToken = nil
  }

  private func isContained(_ file: URL, in directory: URL) -> Bool {
    let root = directory.resolvingSymlinksInPath().standardizedFileURL.path
    let path = file.resolvingSymlinksInPath().standardizedFileURL.path
    let prefix = root.hasSuffix("/") ? root : root + "/"
    return path != root && path.hasPrefix(prefix)
  }

  // MARK: - Explicit Runtime Event Handling for previewTabID

  private func matchesPreviewTab(_ payload: [String: Any]) -> Bool {
    guard let tabIDString = payload["tabID"] as? String,
      let tabID = UUID(uuidString: tabIDString)
    else {
      return false
    }
    return isPreviewTab(tabID)
  }

  func isPreviewTab(_ tabID: UUID) -> Bool {
    activePreviewTabID == tabID || closingPreviewTabIDs.contains(tabID)
  }

  func isPreviewOpener(_ openerID: UUID?) -> Bool {
    guard let openerID, let active = activePreviewTabID else { return false }
    return openerID == active
  }

  func handleJavaScriptDialogRequest(_ payload: [String: Any]) -> Bool {
    guard matchesPreviewTab(payload), let engine else { return false }
    handledPreviewEventCount += 1
    if let id = payload["id"] as? String {
      engine.events.resolveJavaScriptDialog(
        id, windowID: engine.windowID,
        accepted: JavaScriptDialogRequest.answerWhenUnseen(payload), input: nil)
    }
    return true
  }

  func handleWebsitePermissionRequest(_ payload: [String: Any]) -> Bool {
    guard matchesPreviewTab(payload), let engine else { return false }
    handledPreviewEventCount += 1
    if let id = payload["id"] as? String {
      // Dismiss rather than block so Chromium does not persist a permanent denial.
      engine.events.resolveMedia(
        id, windowID: engine.windowID, decision: .dismiss, devices: MediaDeviceChoice())
    }
    return true
  }

  func handleDesktopCaptureRequest(_ payload: [String: Any]) -> Bool {
    guard matchesPreviewTab(payload), let engine else { return false }
    handledPreviewEventCount += 1
    if let id = payload["id"] as? String {
      engine.events.resolveDesktopCapture(id, windowID: engine.windowID, sourceID: nil)
    }
    return true
  }

  func handleDeviceChooserEvent(_ payload: [String: Any]) -> Bool {
    guard matchesPreviewTab(payload), let engine else { return false }
    handledPreviewEventCount += 1
    if let id = payload["id"] as? String {
      engine.events.resolveDeviceChooser(id, windowID: engine.windowID, optionID: nil)
    }
    return true
  }

  func handleExternalAppRequest(_ payload: [String: Any]) -> Bool {
    guard matchesPreviewTab(payload), let engine else { return false }
    handledPreviewEventCount += 1
    if let id = payload["id"] as? String {
      engine.events.resolveExternalApp(id, windowID: engine.windowID, accepted: false)
    }
    return true
  }

  func handleHTTPAuthRequest(_ payload: [String: Any]) -> Bool {
    guard matchesPreviewTab(payload), let engine else { return false }
    handledPreviewEventCount += 1
    if let id = payload["id"] as? String, let tabID = payload["tabID"] as? String {
      engine.events.rejectHTTPAuth(id, tabID: tabID, windowID: engine.windowID)
    }
    return true
  }

  func handleSavePromptRequest(_ payload: [String: Any]) -> Bool {
    guard matchesPreviewTab(payload), let engine else { return false }
    handledPreviewEventCount += 1
    if let id = payload["id"] as? String {
      engine.events.resolveSavePrompt(
        id, windowID: engine.windowID, decision: SavePromptRequest.Decision.ignore.rawValue)
    }
    return true
  }

  func handleWebShareRequest(_ payload: [String: Any]) -> Bool {
    guard matchesPreviewTab(payload), let engine else { return false }
    handledPreviewEventCount += 1
    if let id = payload["id"] as? String {
      engine.events.resolveWebShare(id, windowID: engine.windowID, outcome: .cancelled)
    }
    return true
  }

  func handlePrintRequest(_ payload: [String: Any]) -> Bool {
    guard matchesPreviewTab(payload), let engine else { return false }
    handledPreviewEventCount += 1
    if let id = payload["id"] as? String {
      // Never auto-accept print silently from an ephemeral preview tab.
      engine.events.resolvePrint(id, windowID: engine.windowID, accepted: false)
    }
    return true
  }

  func handleTabFullscreenChanged(tabID: UUID, active: Bool) -> Bool {
    guard activePreviewTabID == tabID else { return false }
    handledPreviewEventCount += 1
    isPreviewFullscreen = active
    return true
  }

  func handlePictureInPictureChanged(tabID: UUID, active: Bool) -> Bool {
    guard activePreviewTabID == tabID else { return false }
    handledPreviewEventCount += 1
    isPictureInPictureActive = active
    return true
  }

  func handleRendererGone(tabID: UUID, status: String, exitCode: Int) -> Bool {
    guard activePreviewTabID == tabID else { return false }
    handledPreviewEventCount += 1
    let crashedItem = state.item ?? currentItem
    let crashedResolution = state.resolution
    teardownActivePreviewTab(discardInRuntime: true)
    if let crashedItem, let crashedResolution {
      state = .crashed(
        item: crashedItem, resolution: crashedResolution, status: status, exitCode: exitCode)
    } else if let crashedItem {
      state = .crashed(
        item: crashedItem,
        resolution: FileViewerResolution(
          url: crashedItem.url, engine: .chromium, byteCount: crashedItem.fileSize,
          isCSVTruncatedPreview: false, isOfficeOrIWork: false,
          defaultAppName: FileViewerKind.defaultAppName(for: crashedItem.url)),
        status: status, exitCode: exitCode)
    }
    return true
  }

  func handleTabAddressChanged(tabID: UUID, address: String) -> Bool {
    guard activePreviewTabID == tabID else { return false }
    handledPreviewEventCount += 1
    let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let navigatedURL = URL(string: trimmed) else { return true }
    if navigatedURL.scheme?.lowercased() == "about" { return true }
    let openedURL = state.resolution?.url ?? currentItem?.url
    if let openedURL, isSameOpenedFileURL(navigatedURL, as: openedURL) {
      return true
    }
    let store = engine?.store
    close()
    if let store, !store.isPrivate {
      _ = store.openTab(navigatedURL, in: store.session.selectedSpaceID, isSelected: true)
    }
    return true
  }

  private func isSameOpenedFileURL(_ candidate: URL, as openedURL: URL) -> Bool {
    guard candidate.isFileURL, openedURL.isFileURL else { return false }
    let candidatePath = candidate.standardizedFileURL.resolvingSymlinksInPath().path
    let openedPath = openedURL.standardizedFileURL.resolvingSymlinksInPath().path
    return candidatePath == openedPath
  }

  func handleTabClosed(tabID: UUID) -> Bool {
    if closingPreviewTabIDs.remove(tabID) != nil {
      if let engine {
        engine.events.router.forgetTab(tabID.uuidString, windowID: engine.windowID)
      }
      return true
    }
    guard activePreviewTabID == tabID else { return false }
    handledPreviewEventCount += 1
    activePreviewTabID = nil
    isPreviewFullscreen = false
    isPictureInPictureActive = false
    if let engine {
      engine.events.router.forgetTab(tabID.uuidString, windowID: engine.windowID)
    }
    return true
  }

  func handleTabActivated(tabID: UUID) -> Bool {
    guard activePreviewTabID == tabID else { return false }
    handledPreviewEventCount += 1
    if let engine {
      restoreSelectedNormalTab(in: engine)
    }
    focusRequestCount &+= 1
    return true
  }

  func handleWindowClosed() {
    generation &+= 1
    resolutionTask?.cancel()
    resolutionTask = nil
    activePreviewTabID = nil
    closingPreviewTabIDs.removeAll()
    releaseCurrentSecurityScope()
    isOpen = false
    items = []
    currentIndex = 0
    activeProfileID = nil
    isPreviewFullscreen = false
    isPictureInPictureActive = false
    showFindUnavailableNotice = false
    state = .idle
  }
}
