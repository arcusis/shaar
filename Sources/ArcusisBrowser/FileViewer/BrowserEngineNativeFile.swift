// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Foundation

/// Connects `NativeFileTabs` to `BrowserEngine` along the same seams as `WebKitTabs`.
extension BrowserEngine {
  func connectNativeFileTabs() {
    nativeFileTabs.engine = self
  }

  /// Opens a saved, restored, or newly dropped local file tab in `NativeFileTabs` when normal-tab
  /// routing assigns it to Quick Look or the fallback message viewer, or defers `.ts` files for
  /// pre-show UTF-8 vs MPEG-TS inspection before Chromium opens them.
  func openInNativeFileTabsIfNeeded(_ tab: BrowserTab, profileID: UUID) -> Bool {
    if nativeFileTabs.page(tab.id) != nil { return true }
    guard !isClosed, let store, !store.isPrivate, NavigationInput.isLocalFileURL(tab.url) else {
      return false
    }

    // `.ts` is checked off-main-thread before showing a Chromium page so binary MPEG-TS never
    // flashes in Chromium and valid UTF-8 TypeScript opens in Chromium with no size cap.
    if tab.url.pathExtension.lowercased() == "ts" {
      guard let targetURL = store.launchURL(for: tab) else { return false }
      if nativeFileTabs.consumeApprovedChromiumTS(tab.id, url: targetURL) {
        return false
      }
      if !nativeFileTabs.isCheckingTS(tab.id, url: targetURL) {
        nativeFileTabs.beginPreShowTSCheck(tabID: tab.id, profileID: profileID, url: targetURL)
      }
      return true
    }

    guard NativeFileTabs.routesToNativeViewer(tab.url) else { return false }

    let targetURL: URL
    if let resolved = store.launchURL(for: tab) {
      targetURL = resolved
    } else if tab.fileBookmark == nil, isReadableOfficeOrIWorkPackage(tab.url) {
      targetURL = tab.url.standardizedFileURL
    } else {
      // Missing or revoked file: let `openAndBindTab` record it in `inaccessibleFiles` so the
      // standard recovery notice and reload retry work uniformly.
      return false
    }

    guard nativeFileTabs.open(tab.id, profileID: profileID, url: targetURL) else {
      store.fileAccess.release(tab.id)
      return false
    }
    tabEngines[tab.id]?.pageCanGoBack = false
    inaccessibleFiles.remove(tab.id)
    tabsRestartingRenderer.remove(tab.id)
    clearTabNotice(for: tab.id)
    return true
  }

  /// Opens a pre-resolved native file tab (for example after the pre-show `.ts` check detects
  /// binary MPEG-TS) without ever opening a Chromium page for it.
  func openPreResolvedNativeFileTab(
    _ tabID: UUID, profileID: UUID, url: URL, expectedURL: URL, resolution: FileViewerResolution
  ) {
    guard !isClosed, let store, !store.isPrivate, !liveTabs.contains(tabID),
      let tab = store.session.page(forTabID: tabID)?.tab,
      tab.url.standardizedFileURL == expectedURL
    else { return }
    guard nativeFileTabs.open(tabID, profileID: profileID, url: url, preResolved: resolution)
    else {
      store.fileAccess.release(tabID)
      return
    }
    tabEngines[tabID]?.pageCanGoBack = false
    inaccessibleFiles.remove(tabID)
    tabsRestartingRenderer.remove(tabID)
    clearTabNotice(for: tabID)
  }

  /// Navigation can leave a native file tab without giving the agent access to its document,
  /// while keeping local-network isolation intact on the replacement Chromium tab.
  func navigateFromNativeFileForAgent(
    _ id: UUID, to address: URL, preservingEarlier: Bool = false
  ) -> Bool {
    guard !isClosed, let page = nativeFileTabs.page(id),
      store?.session.profileID(forTabID: id) == page.profileID
    else { return false }
    let earlier = preservingEarlier ? tabEngines[id]?.earlier : nil
    nativeFileTabs.close(id)
    store?.forgetPageFailure(id)
    tabEngines[id] = TabEngineState(earlier: earlier, refusesLocalNetwork: true)
    rememberLocalPage(id, url: address)
    store?.nativeTabChanged(id, url: address, title: "")
    tabsToOpenBehind.insert(id)
    reconcile()
    return !failedTabs.contains(id)
  }

  /// Handles `Cmd+F` when the selected tab is a Quick Look native file tab.
  func handleNativeFileFindShortcut(_ tabID: UUID) -> Bool {
    guard let page = nativeFileTabs.page(tabID) else { return false }
    return page.handleFindShortcut()
  }

  func nativeFilePageResolved(_ page: NativeFilePage, resolution: FileViewerResolution) {
    // If a binary `.ts` file was replaced on disk with valid UTF-8 and reloaded, hand it back
    // to Chromium cleanly.
    if resolution.engine == .chromium, page.url.pathExtension.lowercased() == "ts",
      nativeFileTabs.page(page.tabID) === page
    {
      let id = page.tabID
      let url = page.url
      nativeFileTabs.close(id)
      nativeFileTabs.approveChromiumTS(id, url: url)
      tabsToOpenBehind.insert(id)
      reconcile()
      return
    }
    nativeFilePageChanged(page)
  }

  func nativeFilePageChanged(_ page: NativeFilePage) {
    let id = page.tabID
    let loading: Bool
    if case .loading = page.state { loading = true } else { loading = false }
    setPage(
      PageState(
        loading: loading, canGoBack: canGoBack(id, inPage: false),
        canGoForward: false,
        documentID: pages[id]?.documentID ?? UUID()),
      for: id)
    store?.nativePageLoading(id, loading: loading)
    store?.nativeTabChanged(id, url: page.url, title: page.url.lastPathComponent)
  }

  func nativeFilePageClosed(_ page: NativeFilePage) {
    let id = page.tabID
    setPage(nil, for: id)
    setMediaAccess(nil, for: id)
    store?.fileAccess.release(id)
    Task { [weak self] in
      guard let self, !isClosed else { return }
      events.onTabClosed?(id.uuidString, windowID)
    }
  }

  private func isReadableOfficeOrIWorkPackage(_ url: URL) -> Bool {
    let standardized = url.standardizedFileURL
    guard FileViewerKind.officeAndIWorkExtensions.contains(standardized.pathExtension.lowercased()),
      let values = try? standardized.resourceValues(forKeys: [.isPackageKey, .isReadableKey])
    else { return false }
    return values.isPackage == true && values.isReadable == true
  }
}
