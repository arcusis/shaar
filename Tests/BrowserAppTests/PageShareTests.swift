// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct PageShareTests {
  @Test func onlyWebAndLocalFilePagesCanBeShared() throws {
    for address in [
      "about:blank", "shaar://history", "chrome://newtab", "file:///",
      "file://remote.example/tmp/page.html",
      "blob:https://example.test/id", "data:text/plain,hello", "javascript:void(0)",
      "https://user:pass@example.test/", "https://example.test:0", "https:///path",
    ] {
      let url = try #require(URL(string: address))
      #expect(PageShare(BrowserTab(url: url)) == nil)
    }
    for scheme in ["http", "https"] {
      let url = try #require(URL(string: "\(scheme)://example.test/p?utm_source=x&keep=1"))
      let share = try #require(PageShare(BrowserTab(url: url, title: "  שלום  ")))
      #expect(share.url.absoluteString == "\(scheme)://example.test/p?keep=1")
      #expect(share.title == "שלום")
      #expect(PageShare(BrowserTab(url: url, title: url.absoluteString))?.title == nil)
      #expect(PageShare(BrowserTab(url: url, title: "one\r\ntwo"))?.title == nil)
    }
  }

  @Test func emptyPrivateAndCoveredPagesHaveNoShareItem() throws {
    let store = BrowserStore()
    #expect(store.pageShare() == nil)
    let url = try #require(URL(string: "https://example.test/page"))
    store.perform(.open(url))
    #expect(store.pageShare()?.url == url)
    #expect(BrowserStore(privateSession: store.session).pageShare() == nil)
    store.showsHistoryPage = true
    #expect(store.pageShare() == nil)
    store.showsHistoryPage = false
    store.commandIsOpen = true
    #expect(store.pageShare() == nil)
  }

  @Test func addressMenuSharesOnlyItsOwnSplitPane() throws {
    var session = BrowserSession.fresh()
    let first = session.open(URL(string: "https://a.example")!)
    let second = session.open(URL(string: "https://b.example")!)
    let a = try #require(first)
    let b = try #require(second)
    let split = session.splitTabs(a, b, in: session.selectedSpaceID)
    #expect(split)
    let store = BrowserStore(session: session)
    #expect(store.pageShare(tabID: a)?.url.host() == "a.example")
    #expect(store.pageShare(tabID: b)?.url.host() == "b.example")
    #expect(store.pageShare(tabID: UUID()) == nil)
  }

  @Test func toolbarAnchorTracksTheShareControl() throws {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://example.test/")!))
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: PageWindowRuntime()), windowID: "window", store: store)
    let page = UnseenPage(
      BrowserChromeSurface(store: store, engine: engine),
      size: NSSize(width: 900, height: BrowserChromeLayout.toolbarRowHeight))
    defer {
      page.close()
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
    }
    let button = try #require(page.element("browser.chrome.share"))
    #expect(button.isEnabled)
    let anchor = try #require(store.pageShareAnchor.view)
    let placement = try #require(PageShare.placement(at: anchor, menuWindow: nil))
    let frame = anchor.convert(placement.rect, to: nil)
    #expect(!frame.isEmpty)
    #expect(button.frame.contains(NSPoint(x: frame.midX, y: frame.midY)))
    store.showsHistoryPage = true
    page.settle()
    #expect(page.element("browser.chrome.share")?.isEnabled == false)
  }

  @Test func detachedAndHiddenAnchorsNeverPresent() throws {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://example.test/page")!))
    let view = NSView(frame: NSRect(x: 20, y: 20, width: 28, height: 28))
    store.pageShareAnchor.view = view
    store.sharePage()
    #expect(store.pageShareAnchor.picker == nil)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
      styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView?.addSubview(view)
    let toolbar = try #require(PageShare.placement(at: view, menuWindow: window))
    #expect(toolbar.view === view)
    #expect(toolbar.rect == view.bounds)
    let other = NSWindow(
      contentRect: NSRect(x: 600, y: 0, width: 300, height: 200),
      styleMask: .borderless, backing: .buffered, defer: true)
    other.isReleasedWhenClosed = false
    defer { other.close() }
    let fallback = try #require(PageShare.placement(at: view, menuWindow: other))
    #expect(fallback.view === other.contentView)
    #expect(fallback.rect.minX == 150)
    #expect(!fallback.rect.isEmpty)
    store.sharePage(in: window)
    #expect(store.pageShareAnchor.picker == nil)
    #expect(!window.isVisible)
  }

  @Test func localFileTabsShareStandardizedFileURLAndFilename() throws {
    let docx = try #require(URL(string: "file:///tmp/Q4%20Report.docx"))
    let share = try #require(PageShare(BrowserTab(url: docx, title: "Q4 Report.docx")))
    #expect(share.url == docx.standardizedFileURL)
    #expect(share.url.isFileURL)
    #expect(share.title == "Q4 Report.docx")

    // Empty or raw-URL title falls back to decoded filename.
    let pdf = try #require(URL(string: "file:///tmp/Brief%20Notes.pdf"))
    let fallback = try #require(PageShare(BrowserTab(url: pdf, title: pdf.absoluteString)))
    #expect(fallback.title == "Brief Notes.pdf")

    // Private windows never share local files.
    let store = BrowserStore()
    store.perform(.open(docx))
    #expect(store.pageShare()?.url == docx.standardizedFileURL)
    #expect(BrowserStore(privateSession: store.session).pageShare() == nil)
  }

  @Test func missingOrInaccessibleLocalFileTabCannotBeShared() throws {
    let store = BrowserStore()
    let docx = try #require(URL(string: "file:///tmp/Missing%20Doc.docx"))
    store.perform(.open(docx))
    let tabID = try #require(store.session.selectedPage?.tab.id)
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: PageWindowRuntime()), windowID: "window", store: store)
    defer {
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
    }

    // Readable local file tab is shareable and enables the toolbar Share button.
    #expect(store.pageShare()?.url == docx.standardizedFileURL)

    // Marked inaccessible -> not shareable.
    engine.inaccessibleFiles.insert(tabID)
    #expect(store.pageShare() == nil)
    engine.inaccessibleFiles.remove(tabID)

    // Native file page in `.missing` message state -> not shareable.
    let missingResolution = FileViewerResolution(
      url: docx.standardizedFileURL, engine: .message(.missing), byteCount: nil,
      isCSVTruncatedPreview: false, isOfficeOrIWork: true, defaultAppName: nil)
    #expect(
      engine.nativeFileTabs.open(
        tabID, profileID: store.session.selectedSpace.profileID,
        url: docx.standardizedFileURL, preResolved: missingResolution))
    #expect(store.pageShare() == nil)
  }
}
