// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Foundation
import Observation
import SwiftUI

enum NativeFilePageState: Equatable {
  case loading(URL)
  case quickLook(FileViewerResolution)
  case message(FileViewerResolution)
  case closed

  var resolution: FileViewerResolution? {
    switch self {
    case .loading, .closed: nil
    case .quickLook(let resolution), .message(let resolution): resolution
    }
  }
}

/// Hosts the SwiftUI native file viewer inside `ChromiumPageContainerView`, allowing container
/// checks to distinguish native file pages from Chromium pages without touching WebKit.
final class NativeFilePageHostView: NSView {
  private var hostingView: NSView?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func mount(_ content: NSView) {
    teardown()
    content.translatesAutoresizingMaskIntoConstraints = true
    content.autoresizingMask = [.width, .height]
    content.frame = bounds
    addSubview(content)
    hostingView = content
  }

  func teardown() {
    hostingView?.removeFromSuperview()
    hostingView = nil
  }

  override func layout() {
    super.layout()
    hostingView?.frame = bounds
  }
}

/// One tab rendered by Shaar's native file viewer (Viewer 2 Quick Look or Viewer 3 message view).
@MainActor @Observable
final class NativeFilePage {
  let tabID: UUID
  let profileID: UUID
  private(set) var url: URL
  private(set) var state: NativeFilePageState
  private(set) var reloadToken: UInt64 = 0
  var showQuickLookFindNotice = false

  @ObservationIgnored let view: NativeFilePageHostView
  @ObservationIgnored private let resolver: @Sendable (URL) async -> FileViewerResolution
  @ObservationIgnored private var resolutionTask: Task<Void, Never>?
  @ObservationIgnored private var generation: UInt64 = 0
  @ObservationIgnored var onOpenInDefaultApp: (URL) -> Void = { _ = NSWorkspace.shared.open($0) }
  @ObservationIgnored var onShowInFinder: (URL) -> Void = {
    NSWorkspace.shared.activateFileViewerSelecting([$0])
  }
  @ObservationIgnored var onResolved: ((NativeFilePage, FileViewerResolution) -> Void)?

  init(
    tabID: UUID,
    profileID: UUID,
    url: URL,
    preResolved: FileViewerResolution? = nil,
    resolver: @escaping @Sendable (URL) async -> FileViewerResolution = {
      await FileViewerKind.resolve($0, applyTextSizeLimit: false)
    }
  ) {
    self.tabID = tabID
    self.profileID = profileID
    self.url = url
    self.resolver = resolver
    if let preResolved {
      switch preResolved.engine {
      case .quickLook:
        self.state = .quickLook(preResolved)
      case .message, .chromium, .plainText, .staticImage:
        self.state = .message(preResolved)
      }
    } else {
      self.state = .loading(url)
    }
    self.view = NativeFilePageHostView(frame: .zero)
    let hosting = NSHostingView(rootView: NativeFileTabView(page: self))
    self.view.mount(hosting)
    if preResolved == nil {
      load(url)
    }
  }

  isolated deinit {
    resolutionTask?.cancel()
  }

  func load(_ targetURL: URL) {
    generation &+= 1
    reloadToken &+= 1
    let requestGeneration = generation
    resolutionTask?.cancel()
    resolutionTask = nil

    url = targetURL
    showQuickLookFindNotice = false
    state = .loading(targetURL)

    let resolve = resolver
    resolutionTask = Task { @MainActor [weak self] in
      let resolution = await resolve(targetURL)
      guard let self, !Task.isCancelled, self.generation == requestGeneration,
        self.state != .closed
      else { return }
      self.resolutionTask = nil
      switch resolution.engine {
      case .quickLook:
        self.state = .quickLook(resolution)
      case .message, .chromium, .plainText, .staticImage:
        self.state = .message(resolution)
      }
      self.onResolved?(self, resolution)
    }
  }

  func reload() {
    load(url)
  }

  /// Shows the Quick Look search/copy unavailable notice when `Cmd+F` is pressed on a Quick Look
  /// file tab. Returns `true` when the tab handled the shortcut.
  @discardableResult
  func handleFindShortcut() -> Bool {
    guard case .quickLook = state else { return false }
    showQuickLookFindNotice = true
    return true
  }

  func openInDefaultApp() {
    onOpenInDefaultApp(state.resolution?.url ?? url)
  }

  func showInFinder() {
    onShowInFinder(state.resolution?.url ?? url)
  }

  func close() {
    generation &+= 1
    resolutionTask?.cancel()
    resolutionTask = nil
    showQuickLookFindNotice = false
    state = .closed
    view.teardown()
  }
}

/// The native file viewer pages of one window (sibling of `WebKitTabs`). Their tabs never count
/// as live Chromium tabs, so Chromium-only features stay off while tabs, splits, Spaces, folders,
/// pinning, and session restore work normally.
@MainActor @Observable
final class NativeFileTabs {
  @ObservationIgnored weak var engine: BrowserEngine?
  private var pages: [UUID: NativeFilePage] = [:]
  @ObservationIgnored private var pendingTSChecks: [UUID: (url: URL, task: Task<Void, Never>)] = [:]
  @ObservationIgnored private var approvedChromiumTS: [UUID: URL] = [:]

  /// Test hook: resolves a file off the main actor. Defaults to `FileViewerKind.resolve` without
  /// the Library preview pane's 10 MB text cap.
  @ObservationIgnored var resolver: @Sendable (URL) async -> FileViewerResolution = {
    await FileViewerKind.resolve($0, applyTextSizeLimit: false)
  }
  @ObservationIgnored var onOpenInDefaultApp: (URL) -> Void = { _ = NSWorkspace.shared.open($0) }
  @ObservationIgnored var onShowInFinder: (URL) -> Void = {
    NSWorkspace.shared.activateFileViewerSelecting([$0])
  }

  isolated deinit {
    for entry in pendingTSChecks.values { entry.task.cancel() }
    pendingTSChecks.removeAll()
    approvedChromiumTS.removeAll()
  }

  var ids: Set<UUID> { Set(pages.keys) }
  var openPages: [NativeFilePage] { Array(pages.values) }

  func page(_ id: UUID?) -> NativeFilePage? { id.flatMap { pages[$0] } }

  /// Whether a local file URL routes directly to the native file viewer in a normal tab.
  /// Only Quick Look formats (Office, iWork, CSV, HEIC, MOV) and known download-triggering
  /// archives/installers/binaries route here; everything else stays in Chromium.
  static func routesToNativeViewer(_ url: URL) -> Bool {
    guard NavigationInput.isLocalFileURL(url) else { return false }
    switch FileViewerKind.tabBaseEngine(forExtension: url.pathExtension) {
    case .quickLook, .message:
      return true
    case .chromium, .plainText, .staticImage:
      return false
    }
  }

  /// Opens a local file tab in the native file viewer. Refuses in private windows and while
  /// Chromium already owns the tab.
  @discardableResult
  func open(
    _ id: UUID, profileID: UUID, url: URL, preResolved: FileViewerResolution? = nil
  ) -> Bool {
    guard let engine, !engine.isClosed, engine.store?.isPrivate == false,
      pages[id] == nil, !engine.liveTabs.contains(id),
      NavigationInput.isLocalFileURL(url)
    else { return false }
    cancelTSCheck(for: id)
    let page = NativeFilePage(
      tabID: id, profileID: profileID, url: url, preResolved: preResolved, resolver: resolver)
    page.onOpenInDefaultApp = onOpenInDefaultApp
    page.onShowInFinder = onShowInFinder
    page.onResolved = { [weak self] resolvedPage, resolution in
      self?.engine?.nativeFilePageResolved(resolvedPage, resolution: resolution)
    }
    pages[id] = page
    engine.nativeFilePageChanged(page)
    return true
  }

  // MARK: - Pre-Show `.ts` Check (UTF-8 TypeScript vs Binary MPEG-TS)

  func isCheckingTS(_ id: UUID, url: URL) -> Bool {
    pendingTSChecks[id]?.url.standardizedFileURL == url.standardizedFileURL
  }

  func consumeApprovedChromiumTS(_ id: UUID, url: URL) -> Bool {
    guard approvedChromiumTS[id]?.standardizedFileURL == url.standardizedFileURL else {
      return false
    }
    approvedChromiumTS.removeValue(forKey: id)
    return true
  }

  func approveChromiumTS(_ id: UUID, url: URL) {
    cancelTSCheck(for: id)
    approvedChromiumTS[id] = url
  }

  /// Inspects a local `.ts` file off the main thread before opening it in Chromium so binary
  /// MPEG-TS routes straight to the native message view without ever showing or yanking a page.
  func beginPreShowTSCheck(tabID: UUID, profileID: UUID, url: URL) {
    cancelTSCheck(for: tabID)
    let expected = url.standardizedFileURL
    let resolve = resolver
    let task = Task { @MainActor [weak self] in
      let resolution = await resolve(url)
      guard let self, !Task.isCancelled else { return }
      self.pendingTSChecks.removeValue(forKey: tabID)
      guard let engine = self.engine, !engine.isClosed else { return }
      if case .message = resolution.engine {
        engine.openPreResolvedNativeFileTab(
          tabID, profileID: profileID, url: url, expectedURL: expected, resolution: resolution)
      } else {
        self.approvedChromiumTS[tabID] = url
        engine.reconcile()
      }
    }
    pendingTSChecks[tabID] = (url: url, task: task)
  }

  func cancelTSCheck(for id: UUID) {
    pendingTSChecks.removeValue(forKey: id)?.task.cancel()
    approvedChromiumTS.removeValue(forKey: id)
  }

  /// Returns whether the tab had a native file page.
  @discardableResult
  func close(_ id: UUID) -> Bool {
    cancelTSCheck(for: id)
    guard let page = pages.removeValue(forKey: id) else { return false }
    page.close()
    engine?.nativeFilePageClosed(page)
    return true
  }

  func closeAll(except kept: Set<UUID> = []) {
    for id in Set(pendingTSChecks.keys).subtracting(kept) {
      cancelTSCheck(for: id)
    }
    for id in Set(approvedChromiumTS.keys).subtracting(kept) {
      approvedChromiumTS.removeValue(forKey: id)
    }
    for id in ids.subtracting(kept) { close(id) }
  }

  func closeWindow() {
    closeAll()
  }

  func endProfile(_ profileID: UUID) {
    for page in pages.values where page.profileID == profileID { close(page.tabID) }
  }
}
