// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct SharePanelTests {
  @Test func cleanBadgeAppearsOnlyWhenTrackingWasRemoved() throws {
    let tracked = try #require(
      URL(string: "https://northwind.example/handbook/typography?utm_source=feed&fbclid=abc&page=2")
    )
    let trackedModel = try #require(
      SharePanelModel(tab: BrowserTab(url: tracked, title: "Typography Guide")))
    #expect(trackedModel.wasCleaned)
    #expect(
      trackedModel.cleanedURL.absoluteString
        == "https://northwind.example/handbook/typography?page=2")
    #expect(trackedModel.displayURL == "northwind.example/handbook/typography?page=2")

    let clean = try #require(URL(string: "https://northwind.example/handbook/typography?page=2"))
    let cleanModel = try #require(
      SharePanelModel(tab: BrowserTab(url: clean, title: "Typography Guide")))
    #expect(!cleanModel.wasCleaned)
    #expect(cleanModel.cleanedURL == clean)
    #expect(cleanModel.displayURL == "northwind.example/handbook/typography?page=2")

    let trackedPage = UnseenPage(
      SharePanel(model: trackedModel, actions: noopActions()),
      size: NSSize(width: SharePanel.width, height: 320))
    defer { trackedPage.close() }
    let trackedCopyButton = try #require(trackedPage.element("share-panel-copy-link"))
    #expect(trackedCopyButton.text.contains(ShellL10n.string("Clean")))
    #expect(
      trackedCopyButton.value as? String == ShellL10n.string("Tracking parameters removed"))

    let cleanPage = UnseenPage(
      SharePanel(model: cleanModel, actions: noopActions()),
      size: NSSize(width: SharePanel.width, height: 320))
    defer { cleanPage.close() }
    let cleanCopyButton = try #require(cleanPage.element("share-panel-copy-link"))
    #expect(!cleanCopyButton.text.contains(ShellL10n.string("Clean")))
    #expect((cleanCopyButton.value as? String ?? "").isEmpty)
  }

  @Test func copyLinkCopiesCleanedURLToPasteboard() throws {
    let store = BrowserStore()
    let raw = try #require(URL(string: "https://example.test/post?utm_medium=email&id=9"))
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }

    let model = try #require(SharePanelModel(tab: BrowserTab(url: raw, title: "Example Post")))
    var copied = false
    let actions = SharePanelActions(
      copyLink: {
        copied = store.copyURL(model.rawURL, to: pasteboard)
      },
      performTarget: { _ in },
      showMore: {},
      close: {},
      resolveService: { _, _ in nil }
    )
    let page = UnseenPage(
      SharePanel(model: model, actions: actions),
      size: NSSize(width: SharePanel.width, height: 320))
    defer { page.close() }

    let button = try #require(page.element("share-panel-copy-link"))
    page.press(button)
    #expect(copied)
    #expect(pasteboard.string(forType: .string) == "https://example.test/post?id=9")
  }

  @Test func quickTargetsAndMoreRowArePresentAndLocalizedInRTL() throws {
    #expect(ShareQuickTarget.allCases == [.airDrop, .mail, .messages, .notes])

    let url = try #require(URL(string: "https://northwind.example/guide?utm_source=x"))
    let model = try #require(SharePanelModel(tab: BrowserTab(url: url, title: "מדריך")))
    var moreTriggered = false
    let actions = SharePanelActions(
      copyLink: {},
      performTarget: { _ in },
      showMore: { moreTriggered = true },
      close: {},
      resolveService: { target, _ in Self.stubService(for: target) }
    )

    let ltrPage = UnseenPage(
      SharePanel(model: model, actions: actions)
        .environment(\.layoutDirection, .leftToRight),
      size: NSSize(width: SharePanel.width, height: 320))
    defer { ltrPage.close() }

    let airDropLTR = try #require(ltrPage.element("share-panel-target-airdrop"))
    let notesLTR = try #require(ltrPage.element("share-panel-target-notes"))
    #expect(airDropLTR.frame.minX < notesLTR.frame.minX)

    let moreButton = try #require(ltrPage.element("share-panel-more"))
    ltrPage.press(moreButton)
    #expect(moreTriggered)

    let rtlPage = UnseenPage(
      SharePanel(model: model, actions: actions)
        .environment(\.layoutDirection, .rightToLeft),
      size: NSSize(width: SharePanel.width, height: 320))
    defer { rtlPage.close() }

    let airDropRTL = try #require(rtlPage.element("share-panel-target-airdrop"))
    let notesRTL = try #require(rtlPage.element("share-panel-target-notes"))
    #expect(airDropRTL.frame.minX > notesRTL.frame.minX)

    for key in [
      "Copy Link", "Clean", "Share via", "AirDrop", "Mail", "Messages", "Notes", "More…",
      "Other apps and sharing extensions", "Tracking parameters removed",
    ] {
      let hebrew = BrowserLocalization.string(key, table: "Shell", language: .hebrew)
      #expect(!hebrew.isEmpty)
      if key != "AirDrop" {
        #expect(hebrew != key)
      }
    }
  }

  @Test func unavailableQuickTargetsAreOmittedCleanly() throws {
    let url = try #require(URL(string: "https://northwind.example/guide"))
    let model = try #require(SharePanelModel(tab: BrowserTab(url: url, title: "Guide")))

    let partialActions = SharePanelActions(
      copyLink: {},
      performTarget: { _ in },
      showMore: {},
      close: {},
      resolveService: { target, _ in
        (target == .mail || target == .messages) ? Self.stubService(for: target) : nil
      }
    )
    let partialPage = UnseenPage(
      SharePanel(model: model, actions: partialActions),
      size: NSSize(width: SharePanel.width, height: 320))
    defer { partialPage.close() }

    #expect(partialPage.element("share-panel-target-airdrop") == nil)
    #expect(partialPage.element("share-panel-target-mail") != nil)
    #expect(partialPage.element("share-panel-target-messages") != nil)
    #expect(partialPage.element("share-panel-target-notes") == nil)
    #expect(partialPage.element("share-panel-more") != nil)

    let emptyPage = UnseenPage(
      SharePanel(model: model, actions: noopActions()),
      size: NSSize(width: SharePanel.width, height: 320))
    defer { emptyPage.close() }

    for target in ShareQuickTarget.allCases {
      #expect(emptyPage.element(target.accessibilityIdentifier) == nil)
    }
    #expect(emptyPage.element("share-panel-copy-link") != nil)
    #expect(emptyPage.element("share-panel-more") != nil)
  }

  @Test func sharePageMenuRoutesToSharePanelOnlyForSelectedTabWithVisibleButton() throws {
    let store = BrowserStore()
    let firstURL = try #require(URL(string: "https://first.example/page"))
    let secondURL = try #require(URL(string: "https://second.example/page"))
    store.perform(.open(firstURL))
    let firstID = try #require(store.session.selectedPage?.tab.id)
    store.perform(.open(secondURL))
    let secondID = try #require(store.session.selectedPage?.tab.id)

    let window = VisibleShareTestWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 240),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }

    let buttonView = NSView(frame: NSRect(x: 20, y: 20, width: 28, height: 28))
    window.contentView?.addSubview(buttonView)
    store.pageShareAnchor.view = buttonView

    // Selected tab + visible Share button in this window -> routes to Share panel.
    #expect(
      PageShare.shouldOpenSharePanel(
        tabID: nil, selectedTabID: secondID, control: buttonView, menuWindow: window))
    #expect(
      PageShare.shouldOpenSharePanel(
        tabID: secondID, selectedTabID: secondID, control: buttonView, menuWindow: window))

    // Another tab (sidebar / non-selected split pane) -> keeps Apple menu.
    #expect(
      !PageShare.shouldOpenSharePanel(
        tabID: firstID, selectedTabID: secondID, control: buttonView, menuWindow: window))

    // Compact window (no Share button mounted) or hidden Share button -> keeps Apple menu.
    #expect(
      !PageShare.shouldOpenSharePanel(
        tabID: nil, selectedTabID: secondID, control: nil, menuWindow: window))
    buttonView.isHidden = true
    #expect(
      !PageShare.shouldOpenSharePanel(
        tabID: nil, selectedTabID: secondID, control: buttonView, menuWindow: window))
    buttonView.isHidden = false

    // Different window -> keeps Apple menu.
    let otherWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
      styleMask: .borderless, backing: .buffered, defer: true)
    otherWindow.isReleasedWhenClosed = false
    defer { otherWindow.close() }
    #expect(
      !PageShare.shouldOpenSharePanel(
        tabID: nil, selectedTabID: secondID, control: buttonView, menuWindow: otherWindow))

    // End-to-end: store.sharePage(in:) invokes openPanel instead of system picker.
    var openedPanelCount = 0
    store.pageShareAnchor.openPanel = { openedPanelCount += 1 }
    store.sharePage(in: window)
    #expect(openedPanelCount == 1)
    #expect(store.pageShareAnchor.picker == nil)
  }

  @Test func sharePanelClosesOnNavigationTabCloseAndHistory() throws {
    let store = BrowserStore()
    let firstURL = try #require(URL(string: "https://example.test/one"))
    let secondURL = try #require(URL(string: "https://example.test/two"))
    let thirdURL = try #require(URL(string: "https://example.test/three"))
    store.perform(.open(firstURL))
    store.perform(.open(secondURL))
    let secondID = try #require(store.session.selectedPage?.tab.id)

    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: PageWindowRuntime()), windowID: "window",
      store: store, presentsNativePanels: false)
    let page = UnseenPage(
      ShareToolbarButton(store: store, engine: engine),
      size: NSSize(width: 120, height: BrowserChromeLayout.toolbarRowHeight))
    defer {
      page.close()
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
    }

    func escapeMonitor() -> EscapeMonitorView? {
      Self.findEscapeMonitor(in: page.host)
    }

    func openSharePanel() throws {
      let button = try #require(page.element("browser.chrome.share"))
      page.press(button) { escapeMonitor()?.isActive == true }
      #expect(escapeMonitor()?.isActive == true)
    }

    // 1. Navigating the current tab to another URL closes the Share panel.
    try openSharePanel()
    _ = store.session.updateTab(secondID, url: thirdURL, title: "Three")
    page.settle()
    #expect(escapeMonitor()?.isActive == false)

    // 2. Closing the current tab (switching to the remaining tab) closes the Share panel.
    try openSharePanel()
    store.closeTab(secondID)
    page.settle()
    #expect(escapeMonitor()?.isActive == false)

    // 3. Opening History closes the Share panel.
    try openSharePanel()
    store.showsHistoryPage = true
    page.settle()
    #expect(escapeMonitor()?.isActive == false)

    // 4. Closing the last tab closes the Share panel.
    store.showsHistoryPage = false
    page.settle()
    let remainingID = try #require(store.session.selectedPage?.tab.id)
    try openSharePanel()
    store.closeTab(remainingID)
    page.settle()
    #expect(escapeMonitor()?.isActive == false)
  }

  @Test func modelFormattingIconsDarkModeAndPerformCoverAllBranches() throws {
    // Non-web URL returns nil.
    let blank = try #require(URL(string: "about:blank"))
    #expect(SharePanelModel(tab: BrowserTab(url: blank)) == nil)

    // Root https URL strips scheme and trailing slash; URL-as-title falls back to host.
    let rootHTTPS = try #require(URL(string: "https://northwind.example/"))
    let rootModel = try #require(
      SharePanelModel(tab: BrowserTab(url: rootHTTPS, title: rootHTTPS.absoluteString)))
    #expect(rootModel.displayURL == "northwind.example")
    #expect(rootModel.title == "northwind.example")
    #expect(rootModel.subject == nil)

    // http:// URL strips scheme and keeps path.
    let httpURL = try #require(URL(string: "http://northwind.example/guide?utm_source=x"))
    let favicon = NSImage(size: NSSize(width: 16, height: 16))
    let httpModel = try #require(
      SharePanelModel(tab: BrowserTab(url: httpURL, title: "HTTP Guide"), favicon: favicon))
    #expect(httpModel.displayURL == "northwind.example/guide")
    #expect(httpModel.wasCleaned)

    // Exercise all ShareQuickTarget properties and resolveService (read-only).
    for target in ShareQuickTarget.allCases {
      #expect(!target.serviceName.rawValue.isEmpty)
      #expect(!target.fallbackSymbol.isEmpty)
      _ = target.fallbackTint
      _ = SharePanel.resolveService(for: target, items: httpModel.sharingItems)
    }

    // perform returns false when service is unavailable, and true + sets subject when available.
    let missingResult = SharePanel.perform(.mail, model: httpModel, resolver: { _, _ in nil })
    #expect(!missingResult)
    var performedSubject: String?
    var didPerform = false
    let stub = NSSharingService(
      title: "Mail", image: NSImage(size: .zero), alternateImage: nil
    ) {
      didPerform = true
    }
    let ok = SharePanel.perform(
      .mail, model: httpModel,
      resolver: { _, _ in stub })
    performedSubject = stub.subject
    #expect(ok)
    #expect(didPerform)
    #expect(performedSubject == "HTTP Guide")

    // Render dark mode with favicon and zero-size service images (exercises fallback icon branch
    // for all 4 targets including Notes) and press a target tile.
    var clickedTarget: ShareQuickTarget?
    let fallbackActions = SharePanelActions(
      copyLink: {},
      performTarget: { clickedTarget = $0 },
      showMore: {},
      close: {},
      resolveService: { target, _ in
        NSSharingService(
          title: target.localizedTitle, image: NSImage(size: .zero), alternateImage: nil
        ) {}
      }
    )
    let darkPage = UnseenPage(
      SharePanel(model: httpModel, actions: fallbackActions)
        .environment(\.colorScheme, .dark),
      size: NSSize(width: SharePanel.width, height: 320))
    defer { darkPage.close() }

    let notesTile = try #require(darkPage.element("share-panel-target-notes"))
    darkPage.press(notesTile)
    #expect(clickedTarget == .notes)
  }

  @Test func shareButtonSitsInRightGroupBesideSiteControlsNotAddress() throws {
    let store = BrowserStore()
    store.perform(.open(try #require(URL(string: "https://example.test/article"))))
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: PageWindowRuntime()), windowID: "window", store: store)
    let page = UnseenPage(
      BrowserChromeSurface(store: store, engine: engine),
      size: NSSize(width: 960, height: BrowserChromeLayout.toolbarRowHeight))
    defer {
      page.close()
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
    }

    let address = try #require(page.element("browser.chrome.address"))
    let share = try #require(page.element("browser.chrome.share"))
    let siteControls = try #require(
      page.button(ShellL10n.string("Show site controls for this page")))

    // Share sits in the trailing page-actions group immediately to the left of Site Controls,
    // separated from the centered address field by the flexible drag region.
    #expect(share.frame.minX > address.frame.maxX)
    #expect(share.frame.maxX <= siteControls.frame.minX + 1)
    #expect(siteControls.frame.minX - share.frame.maxX <= 12)
    #expect(share.frame.minX - address.frame.maxX > siteControls.frame.minX - share.frame.maxX)
  }

  @Test func localFileTabModelShowsFilenamePathAndSharesFileURL() throws {
    let fileURL = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Downloads/Q4 Report.docx")
    let model = try #require(
      SharePanelModel(tab: BrowserTab(url: fileURL, title: "Q4 Report.docx")))
    #expect(!model.wasCleaned)
    #expect(model.cleanedURL == fileURL.standardizedFileURL)
    #expect(model.title == "Q4 Report.docx")
    #expect(model.subject == "Q4 Report.docx")
    #expect(model.displayURL == "~/Downloads/Q4 Report.docx")
    let sharedURL = try #require(model.sharingItems.first as? NSURL)
    #expect(sharedURL.isFileURL)
    #expect(sharedURL as URL == fileURL.standardizedFileURL)
  }

  private func noopActions() -> SharePanelActions {
    SharePanelActions(
      copyLink: {},
      performTarget: { _ in },
      showMore: {},
      close: {},
      resolveService: { _, _ in nil }
    )
  }

  private static func stubService(for target: ShareQuickTarget) -> NSSharingService {
    NSSharingService(
      title: target.localizedTitle,
      image: NSImage(size: NSSize(width: 16, height: 16)),
      alternateImage: nil
    ) {}
  }

  private static func findEscapeMonitor(in view: NSView) -> EscapeMonitorView? {
    view as? EscapeMonitorView ?? view.subviews.lazy.compactMap(findEscapeMonitor(in:)).first
  }
}

private final class VisibleShareTestWindow: NSWindow {
  override var isVisible: Bool { true }
}
