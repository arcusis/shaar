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
    let trackedModel = SharePanelModel(rawURL: tracked, title: "Typography Guide")
    #expect(trackedModel.wasCleaned)
    #expect(
      trackedModel.cleanedURL.absoluteString
        == "https://northwind.example/handbook/typography?page=2")
    #expect(trackedModel.displayURL == "northwind.example/handbook/typography?page=2")

    let clean = try #require(URL(string: "https://northwind.example/handbook/typography?page=2"))
    let cleanModel = SharePanelModel(rawURL: clean, title: "Typography Guide")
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

    let model = SharePanelModel(rawURL: raw, title: "Example Post")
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
    let model = SharePanelModel(rawURL: url, title: "מדריך")
    var moreTriggered = false
    let actions = SharePanelActions(
      copyLink: {},
      performTarget: { _ in },
      showMore: { moreTriggered = true },
      close: {},
      resolveService: { _, _ in nil }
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

  private func noopActions() -> SharePanelActions {
    SharePanelActions(
      copyLink: {},
      performTarget: { _ in },
      showMore: {},
      close: {},
      resolveService: { _, _ in nil }
    )
  }
}
