// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge

extension NativeBrowserHost {
  static func makeDownloadDirectoryApplier(runtime: ARCShaarRuntime)
    -> ProfileDownloadDirectoryApplier
  {
    { profileID, directory in
      let gate = CancellableContinuation<URL?, any Error>()
      let acknowledged = try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          gate.install(continuation)
          guard !Task.isCancelled else {
            gate.resume(throwing: CancellationError())
            return
          }
          runtime.configureDownloadDirectory(directory, profileID: profileID.uuidString) {
            acknowledged, error in
            if let error {
              gate.resume(throwing: error)
            } else if let acknowledged {
              gate.resume(returning: acknowledged)
            } else {
              gate.resume(throwing: CocoaError(.fileWriteUnknown))
            }
          }
        }
      } onCancel: {
        gate.resume(throwing: CancellationError())
      }
      return acknowledged
    }
  }

  static func copyURLMenuAvailable(in store: BrowserStore?, menusEnabled: Bool) -> Bool {
    guard menusEnabled, let store, store.sheet == nil, !store.commandIsOpen,
      let url = store.session.selectedPage?.tab.url
    else { return false }
    return BrowserStore.canCopyURL(url)
  }

  @discardableResult
  static func copyCurrentURL(
    in store: BrowserStore?, menusEnabled: Bool, to pasteboard: NSPasteboard = .general
  ) -> Bool {
    guard copyURLMenuAvailable(in: store, menusEnabled: menusEnabled),
      let store,
      let url = store.session.selectedPage?.tab.url
    else {
      return false
    }
    return store.copyURL(url, to: pasteboard)
  }

  static func routeBack(tabID: UUID?, canGoBack: Bool, goBack: (String) -> Void) -> Bool {
    guard canGoBack, let tabID else { return false }
    goBack(tabID.uuidString)
    return true
  }

  static func routeForward(tabID: UUID?, canGoForward: Bool, goForward: (String) -> Void) -> Bool {
    guard canGoForward, let tabID else { return false }
    goForward(tabID.uuidString)
    return true
  }

  static func printCommandIsAvailable(
    hasSelectedPage: Bool, commandIsOpen: Bool, hasNativePrint: Bool
  ) -> Bool {
    hasSelectedPage && !commandIsOpen && hasNativePrint
  }

  static func shouldPresentNativePrint(presentation: Presentation) -> Bool {
    switch presentation {
    case .visible: true
    case .hiddenProbe: false
    }
  }

  static func routeNativePrint(presentation: Presentation, print: () -> Void) {
    guard shouldPresentNativePrint(presentation: presentation) else { return }
    print()
  }

  static func settingsSpaceSelectionShouldPresentWindow(in presentation: Presentation) -> Bool {
    presentation == .visible
  }

  static func reopenClosedShortcutCommand(
    canReopenTab: Bool, hasClosedWindow: Bool
  ) -> BrowserMenuCommand? {
    if canReopenTab { return .reopenClosed }
    return hasClosedWindow ? .reopenClosedWindow : nil
  }

  static func cycledWindow(
    from current: NSWindow?, among windows: [NSWindow], backwards: Bool,
    activate: ((NSWindow) -> Void)? = nil
  ) -> NSWindow? {
    let candidates = windows.filter(\.canBecomeKey)
    guard candidates.count > 1, let current,
      let index = candidates.firstIndex(where: { $0 === current })
    else { return nil }
    let direction = backwards ? -1 : 1
    let next = (index + direction + candidates.count) % candidates.count
    let target = candidates[next]
    activate?(target)
    return target
  }

  static func bringAllWindowsToFront(
    _ windows: [NSWindow], keyWindow: NSWindow?,
    orderFront: (NSWindow) -> Void, makeKey: (NSWindow) -> Void
  ) {
    windows.forEach(orderFront)
    if let keyWindow, windows.contains(where: { $0 === keyWindow }) { makeKey(keyWindow) }
  }

  /// Orders restored browser windows behind any Mini windows opened during launch.
  static func revealLaunchWindows(
    backgroundBrowserWindows: [NSWindow],
    focusedBrowserWindow: NSWindow?,
    miniWindows: [NSWindow],
    orderFront: (NSWindow) -> Void,
    makeKeyAndOrderFront: (NSWindow) -> Void
  ) {
    for window in backgroundBrowserWindows { orderFront(window) }
    if let keyMini = miniWindows.last {
      if let focusedBrowserWindow { orderFront(focusedBrowserWindow) }
      for window in miniWindows.dropLast() { orderFront(window) }
      makeKeyAndOrderFront(keyMini)
    } else if let focusedBrowserWindow {
      makeKeyAndOrderFront(focusedBrowserWindow)
    }
  }

  /// Close Tab closes the window when no page is selected, and says so.
  static func closeTabTitle(for store: BrowserStore) -> String {
    ShellL10n.string(store.session.selectedPage == nil ? "Close window" : "Close tab")
  }

  static func shareURL(for store: BrowserStore?) -> URL? {
    store?.pageShare()?.url
  }

  static func pasteAndGoDestination(for store: BrowserStore) -> URL? {
    PasteAndGoCommand.destination(
      in: NSPasteboard.general,
      searchEngine: store.preferences.searchEngine(for: store.session.selectedSpace.profileID))
  }

  static func showAllHistory(in store: BrowserStore) {
    store.showHistory()
  }

  static func bookmarkCurrentPage(in store: BrowserStore) {
    store.bookmarkCurrentPage()
  }

  static func showBookmarks(in store: BrowserStore) {
    store.showLibrary(.bookmarks)
  }

  static func presentWindowForReopen(
    _ window: NSWindow, presentation: Presentation,
    deminiaturize: (NSWindow) -> Void = { $0.deminiaturize(nil) },
    makeKeyAndOrderFront: (NSWindow) -> Void = { $0.makeKeyAndOrderFront(nil) }
  ) {
    guard presentation == .visible else { return }
    if window.isMiniaturized { deminiaturize(window) }
    makeKeyAndOrderFront(window)
  }

  static func shouldRestoreSettingsFocusAfterExtensionInstall(
    settingsWindow: NSWindow?, isSettingsVisible: Bool? = nil, keyWindow: NSWindow?,
    isAppActive: Bool? = nil
  ) -> Bool {
    guard isAppActive ?? (NSApp?.isActive == true), let settingsWindow else { return false }
    let visible = isSettingsVisible ?? settingsWindow.isVisible
    return visible && keyWindow === settingsWindow
  }

  static func routeOpenFileSelection(_ urls: [URL], open: (URL) -> Void) {
    for url in urls {
      guard let fileURL = IncomingFileOpenPolicy.readableFileURL(url) else { continue }
      open(fileURL)
    }
  }

  static func openValidatedDroppedFiles(
    _ fileURLs: [URL], isPrivate: Bool, foreground: Bool = true, in store: BrowserStore
  ) {
    guard !isPrivate, !store.isPrivate else { return }
    for fileURL in fileURLs.prefix(IncomingFileOpenPolicy.maximumFiles) {
      _ = store.openValidatedLocalFile(fileURL, foreground: foreground)
    }
  }

  static func openFilePanelCopy(
    language: BrowserLanguage = .currentLaunchLanguage
  ) -> (title: String, prompt: String) {
    (
      BrowserLocalization.string("Open File", table: "Shell", language: language),
      BrowserLocalization.string("Open", table: "Shell", language: language)
    )
  }

  static func configureOpenFilePanel(
    _ panel: NSOpenPanel, language: BrowserLanguage = .currentLaunchLanguage
  ) {
    let copy = openFilePanelCopy(language: language)
    panel.title = copy.title
    panel.prompt = copy.prompt
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = true
  }

  static func openerSpaceID(
    in session: BrowserSession, openerID: UUID, profileID: UUID
  ) -> UUID? {
    guard session.profileID(forTabID: openerID) == profileID else { return nil }
    if let ordinarySpace = session.spaces.first(where: {
      $0.profileID == profileID && $0.tabs.contains { $0.id == openerID }
    }) {
      return ordinarySpace.id
    }
    guard
      let favoriteID = session.favoritePages.first(where: {
        $0.tab.id == openerID
      })?.favoriteID
    else { return nil }
    return session.spaces.first(where: {
      $0.id == session.selectedSpaceID && $0.profileID == profileID
    })?.id ?? session.spaces.first(where: {
      $0.profileID == profileID && $0.selectedFavoriteID == favoriteID
    })?.id ?? session.spaces.first(where: { $0.profileID == profileID })?.id
  }

  /// Popups and windows without ordinary tabs (0 ordinary tabs / pinned tabs only) must not be
  /// recorded or replace saved windows.
  static func shouldRecordClosedWindow(_ window: WorkspaceWindow?, isPopup: Bool) -> Bool {
    guard !isPopup, let window else { return false }
    return !window.tabsOfItsOwn.isEmpty
  }

  static func localizedFailureNotice(for _: Error) -> String {
    return ShellL10n.string("Could not complete the browser window action. Try again.")
  }

  static func fullScreenTitle(isFullScreen: Bool) -> String {
    isFullScreen ? "Exit Full Screen" : "Enter Full Screen"
  }
}
