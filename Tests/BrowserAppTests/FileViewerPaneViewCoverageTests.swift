// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import Foundation
import Observation
import Quartz
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite(.serialized) @MainActor
struct FileViewerPaneViewCoverageTests {
  // MARK: - Fixtures

  private func makeTempDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(
      path: "shaar-file-viewer-view-cov-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.resolvingSymlinksInPath().standardizedFileURL
  }

  private func makeFile(
    in dir: URL, name: String, data: Data = Data("fixture content\n".utf8)
  ) throws -> URL {
    let file = dir.appending(path: name)
    try data.write(to: file)
    return file.resolvingSymlinksInPath().standardizedFileURL
  }

  private func makeMinimalPNGData() -> Data {
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    return rep.representation(using: .png, properties: [:]) ?? Data()
  }

  private func makeFixture(
    session: BrowserSession = .fresh(),
    windowID: String = "file-viewer-view-cov-window",
    runtime: ViewCoverageSpyRuntime = ViewCoverageSpyRuntime()
  ) throws -> (store: BrowserStore, engine: BrowserEngine, runtime: ViewCoverageSpyRuntime) {
    runtime.openWindowIDs.insert(windowID)
    let store = BrowserStore(session: session)
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: windowID, store: store,
      presentsNativePanels: false)
    return (store, engine, runtime)
  }

  private func makeItem(
    id: String = UUID().uuidString,
    url: URL,
    fileSize: Int64? = 4_096,
    date: Date? = Date(timeIntervalSinceNow: -600),
    profileID: UUID
  ) -> FileViewerItem {
    FileViewerItem(
      id: id,
      url: url,
      filename: url.lastPathComponent,
      fileSize: fileSize,
      date: date,
      profileID: profileID,
      downloadsDirectory: url.deletingLastPathComponent()
    )
  }

  private func buttons(in page: UnseenPage, labeled label: String) -> [UnseenPage.Element] {
    page.elements.filter { $0.role == .button && $0.text == label }
  }

  // MARK: - 1. Host & Pane Across Light, Dark, and Hebrew RTL

  @Test func hostAndPaneRenderAcrossLightDarkAndHebrewRTL() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let xmlURL = try makeFile(in: dir, name: "feed.xml", data: Data("<root><item/></root>".utf8))

    let (store, engine, _) = try makeFixture()
    let profileID = store.session.selectedSpace.profileID
    let item = makeItem(id: "xml-1", url: xmlURL, profileID: profileID)
    engine.fileViewerPane.open(item, in: [item])
    #expect(
      await eventually {
        if case .plainText = engine.fileViewerPane.state { return true }
        return false
      })

    let env = PaneEnvironmentBox(
      width: 460, colorScheme: .light, layoutDirection: .leftToRight,
      locale: Locale(identifier: "en_US"))
    let page = UnseenPage(
      DynamicHostWrapper(engine: engine, env: env),
      size: NSSize(width: 460, height: 640),
      appearance: .aqua
    )
    defer { page.close() }

    #expect(engine.fileViewerPane.hostView != nil)
    #expect(engine.fileViewerPane.hostView?.userInterfaceLayoutDirection == .leftToRight)
    #expect(page.host.fittingSize.width > 0)
    #expect(page.host.fittingSize.height > 0)

    // Switch to Dark mode + Hebrew RTL (exercises updateNSView & applyLayoutDirection).
    env.width = 440
    env.colorScheme = .dark
    env.layoutDirection = .rightToLeft
    env.locale = Locale(identifier: "he")
    page.settle()
    #expect(engine.fileViewerPane.hostView?.userInterfaceLayoutDirection == .rightToLeft)

    // Unmount FileViewerPaneHost to exercise dismantleNSView -> container.teardown().
    env.isMounted = false
    page.settle()
    #expect(engine.fileViewerPane.hostView == nil)
  }

  // MARK: - 2. Normal vs Narrow Width Header & Metadata Variants

  @Test func headerAdaptsBetweenNormalAndNarrowWidthsAndMetadataEdgeCases() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let fullURL = try makeFile(
      in: dir, name: "quarterly-report-2026-final.xml", data: Data("<r/>".utf8))
    let noExtURL = try makeFile(in: dir, name: "README", data: Data("hello".utf8))

    let (store, engine, _) = try makeFixture()
    let profileID = store.session.selectedSpace.profileID
    let fullItem = makeItem(
      id: "full", url: fullURL, fileSize: 12_345, date: Date(), profileID: profileID)
    let bareItem = makeItem(
      id: "bare", url: noExtURL, fileSize: nil, date: nil, profileID: profileID)

    engine.fileViewerPane.resolver = { url in
      FileViewerResolution(
        url: url, engine: .plainText, byteCount: url == fullURL ? 12_345 : nil,
        isCSVTruncatedPreview: false, isOfficeOrIWork: false, defaultAppName: "TextEdit")
    }
    engine.fileViewerPane.open(fullItem, in: [fullItem, bareItem])
    #expect(
      await eventually {
        if case .plainText = engine.fileViewerPane.state { return true }
        return false
      })

    // Normal width (>= 420pt): icon tile visible, full metadata fits.
    let env = PaneEnvironmentBox(
      width: 460, colorScheme: .light, layoutDirection: .leftToRight,
      locale: Locale(identifier: "en_US"))
    let page = UnseenPage(
      DynamicPaneWrapper(controller: engine.fileViewerPane, env: env),
      size: NSSize(width: 460, height: 600),
      appearance: .aqua
    )
    defer { page.close() }

    #expect(page.host.fittingSize.width >= 420)
    #expect(page.button("Close preview") != nil)
    #expect(page.button("Show in Finder") != nil)
    #expect(page.button("Share") != nil)
    #expect(page.has("quarterly-report-2026-final.xml"))

    // Narrow width (< 380pt): icon tile hidden, compact subtitle via ViewThatFits.
    env.width = 340
    env.colorScheme = .dark
    page.settle()
    #expect(page.host.fittingSize.width <= 380)
    #expect(page.button("Close preview") != nil)
    #expect(page.has("quarterly-report-2026-final.xml"))

    // Switch to item with no extension, no fileSize, no date (empty metadataSubtitleVariants).
    #expect(engine.fileViewerPane.step(1))
    #expect(await eventually { engine.fileViewerPane.currentItem?.id == "bare" })
    page.settle()
    #expect(page.has("README"))
  }

  // MARK: - 3. Empty (Idle) and Loading States

  @Test func idleAndLoadingStatesRenderProgressAndEmptyHeader() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let fileURL = try makeFile(in: dir, name: "pending.txt", data: Data("pending".utf8))

    let (store, engine, _) = try makeFixture()
    let profileID = store.session.selectedSpace.profileID
    let pane = engine.fileViewerPane

    // 1) Idle state (no current item, empty items list).
    #expect(pane.state == .idle)
    let page = UnseenPage(
      FileViewerPane(controller: pane, paneWidth: 480).frame(width: 480, height: 560),
      size: NSSize(width: 480, height: 560),
      appearance: .aqua
    )
    defer { page.close() }

    #expect(page.button("Close preview") != nil)
    #expect(page.button("Share") == nil)
    #expect(page.button("Previous file")?.isEnabled == false)
    #expect(page.button("Next file")?.isEnabled == false)

    // 2) Loading state (hold resolver open while hosting).
    let (stream, continuation) = AsyncStream.makeStream(of: FileViewerResolution.self)
    pane.resolver = { url in
      for await resolution in stream {
        return resolution
      }
      return FileViewerResolution(
        url: url, engine: .plainText, byteCount: 7,
        isCSVTruncatedPreview: false, isOfficeOrIWork: false, defaultAppName: "TextEdit")
    }
    let item = makeItem(id: "loading-1", url: fileURL, profileID: profileID)
    pane.open(item, in: [item])
    #expect(
      await eventually {
        if case .loading = pane.state { return true }
        return false
      })
    page.settle()
    #expect(page.button("Share") != nil)

    continuation.yield(
      FileViewerResolution(
        url: fileURL, engine: .plainText, byteCount: 7,
        isCSVTruncatedPreview: false, isOfficeOrIWork: false, defaultAppName: "TextEdit"))
    continuation.finish()
    #expect(
      await eventually {
        if case .plainText = pane.state { return true }
        return false
      })
  }

  // MARK: - 4. Plain Text Preview & Find-Unavailable Notice (Fallback Branch)

  @Test func plainTextPreviewAndFindNoticeBannerDismiss() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let xmlURL = try makeFile(
      in: dir, name: "config.xml", data: Data("<config><mode>strict</mode></config>".utf8))
    let zipURL = try makeFile(in: dir, name: "bundle.zip", data: Data("PK".utf8))

    let (store, engine, _) = try makeFixture()
    let profileID = store.session.selectedSpace.profileID
    let pane = engine.fileViewerPane
    var openedApps: [URL] = []
    pane.openInDefaultAppHandler = {
      openedApps.append($0)
      return true
    }

    let xmlItem = makeItem(id: "xml", url: xmlURL, profileID: profileID)
    let zipItem = makeItem(id: "zip", url: zipURL, profileID: profileID)
    pane.open(xmlItem, in: [xmlItem, zipItem])
    #expect(
      await eventually {
        if case .plainText = pane.state { return true }
        return false
      })

    let page = UnseenPage(
      FileViewerPane(controller: pane, paneWidth: 500).frame(width: 500, height: 600),
      size: NSSize(width: 500, height: 600),
      appearance: .aqua
    )
    defer { page.close() }
    #expect(page.has("config.xml"))

    // Switch to unsupported zip (not QuickLook, canOpenCurrentAsTab == false) to exercise
    // the fallback `else if let resolution` find-unavailable banner branch + dismiss.
    #expect(pane.step(1))
    #expect(
      await eventually {
        if case .message = pane.state { return true }
        return false
      })
    pane.showFindUnavailableNotice = true
    page.settle()

    #expect(page.has("Searching and copying are unavailable in this preview."))
    let dismiss = try #require(page.button("Dismiss"))
    page.press(dismiss, until: { !pane.showFindUnavailableNotice })
    #expect(!pane.showFindUnavailableNotice)
    #expect(openedApps.isEmpty)
  }

  // MARK: - 5. Chromium Preview (PDF, Markdown, Image) + Fullscreen & Find Banners

  @Test func chromiumPreviewCoversPDFMarkdownImageFullscreenAndFindBanners() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let pdfURL = try makeFile(in: dir, name: "manual.pdf", data: Data("%PDF-1.4\n%%EOF\n".utf8))
    let mdURL = try makeFile(in: dir, name: "notes.md", data: Data("# Notes\nBody".utf8))
    let pngURL = try makeFile(in: dir, name: "chart.png", data: makeMinimalPNGData())

    let (store, engine, runtime) = try makeFixture()
    let profileID = store.session.selectedSpace.profileID
    let pane = engine.fileViewerPane
    let items = [
      makeItem(id: "pdf", url: pdfURL, profileID: profileID),
      makeItem(id: "md", url: mdURL, profileID: profileID),
      makeItem(id: "png", url: pngURL, profileID: profileID),
    ]

    pane.open(items[0], in: items)
    #expect(
      await eventually {
        if case .chromium = pane.state { return true }
        return false
      })
    let firstTabID = try #require(pane.activePreviewTabID)

    // Activate fullscreen banner and find-unavailable ("Open as tab to search") banner.
    #expect(pane.handleTabFullscreenChanged(tabID: firstTabID, active: true))
    pane.showFindUnavailableNotice = true

    let page = UnseenPage(
      FileViewerPane(controller: pane, paneWidth: 512).frame(width: 512, height: 640),
      size: NSSize(width: 512, height: 640),
      appearance: .aqua
    )
    defer { page.close() }

    #expect(page.has("Preview is in full screen."))
    #expect(page.has("Open as tab to search in this file."))

    // Exit Full Screen banner button.
    let exitFS = try #require(page.button("Exit Full Screen"))
    page.press(exitFS, until: { !pane.isPreviewFullscreen })
    #expect(!pane.isPreviewFullscreen)
    #expect(runtime.exitedFullscreenTabIDs.contains(firstTabID.uuidString))

    // Dismiss find-unavailable banner.
    let dismiss = try #require(page.button("Dismiss"))
    page.press(dismiss, until: { !pane.showFindUnavailableNotice })
    #expect(!pane.showFindUnavailableNotice)

    // Switch to markdown and image previews to exercise FileViewerChromiumView update/dismantle.
    #expect(pane.step(1))
    #expect(await eventually { pane.currentItem?.id == "md" })
    page.settle()
    #expect(page.has("notes.md"))

    #expect(pane.step(1))
    #expect(await eventually { pane.currentItem?.id == "png" })
    page.settle()
    #expect(page.has("chart.png"))

    // Trigger find banner again and click "Open as tab" banner button.
    pane.showFindUnavailableNotice = true
    page.settle()
    let openAsTabButtons = buttons(in: page, labeled: "Open as tab")
    #expect(openAsTabButtons.count >= 2)
    let bannerOpenTab = try #require(openAsTabButtons.last)
    page.press(bannerOpenTab, until: { !pane.isOpen })
    #expect(!pane.isOpen)
    #expect(!runtime.openedFileCalls.isEmpty)
  }

  // MARK: - 6. Quick Look Preview (CSV Truncation, Office Bottom Bar, Find Notice, URL Update)

  @Test func quickLookPreviewCoversCSVBannerOfficeBottomBarFindNoticeAndURLUpdate() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let csvURL = try makeFile(in: dir, name: "sales.csv", data: Data("a,b\n1,2\n".utf8))
    let svgURL = try makeFile(
      in: dir, name: "logo.svg", data: Data("<svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8))

    let (store, engine, _) = try makeFixture()
    let profileID = store.session.selectedSpace.profileID
    let pane = engine.fileViewerPane
    var openedApps: [URL] = []
    pane.openInDefaultAppHandler = {
      openedApps.append($0)
      return true
    }

    pane.resolver = { url in
      if url == csvURL {
        return FileViewerResolution(
          url: url, engine: .quickLook, byteCount: 1_200_000,
          isCSVTruncatedPreview: true, isOfficeOrIWork: true, defaultAppName: "Numbers")
      }
      return FileViewerResolution(
        url: url, engine: .quickLook, byteCount: 512,
        isCSVTruncatedPreview: false, isOfficeOrIWork: false, defaultAppName: nil)
    }

    let csvItem = makeItem(id: "csv", url: csvURL, fileSize: 1_200_000, profileID: profileID)
    let svgItem = makeItem(id: "svg", url: svgURL, fileSize: 512, profileID: profileID)
    pane.open(csvItem, in: [csvItem, svgItem])
    #expect(
      await eventually {
        if case .quickLook = pane.state { return true }
        return false
      })
    pane.showFindUnavailableNotice = true

    let page = UnseenPage(
      FileViewerPane(controller: pane, paneWidth: 520).frame(width: 520, height: 640),
      size: NSSize(width: 520, height: 640),
      appearance: .aqua
    )
    defer { page.close() }

    #expect(page.has("Only the first part is shown"))

    // CSV banner, find-unavailable banner, and Office bottom bar all show "Open in Numbers".
    let openButtons = buttons(in: page, labeled: "Open in Numbers")
    #expect(openButtons.count >= 3)
    for button in openButtons {
      let before = openedApps.count
      page.press(button, until: { openedApps.count > before })
    }
    #expect(openedApps.count >= 3)

    // Dismiss find-unavailable notice.
    let dismiss = try #require(page.button("Dismiss"))
    page.press(dismiss, until: { !pane.showFindUnavailableNotice })
    #expect(!pane.showFindUnavailableNotice)

    // Switch to non-Office Quick Look item (updates QLPreviewView URL, hides Office bottom button).
    #expect(pane.step(1))
    #expect(await eventually { pane.currentItem?.id == "svg" })
    page.settle()
    #expect(buttons(in: page, labeled: "Open in Numbers").isEmpty)
  }

  // MARK: - 7. All Message States (Active HTML, Missing, Unreadable, Too Large, Unsupported)

  @Test func messageViewsRenderEveryReasonAndInvokeActions() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let htmlURL = try makeFile(in: dir, name: "page.html", data: Data("<html></html>".utf8))
    let missingURL = dir.appending(path: "deleted.pdf")
    let unreadableURL = try makeFile(in: dir, name: "locked.txt", data: Data("x".utf8))
    let largeURL = try makeFile(in: dir, name: "huge.json", data: Data("{}".utf8))
    let zipURL = try makeFile(in: dir, name: "archive.zip", data: Data("PK".utf8))

    let (store, engine, _) = try makeFixture()
    let profileID = store.session.selectedSpace.profileID
    let pane = engine.fileViewerPane
    var openedApps: [URL] = []
    var revealedInFinder: [URL] = []
    pane.openInDefaultAppHandler = {
      openedApps.append($0)
      return true
    }
    pane.revealInFinderHandler = { revealedInFinder.append($0) }

    let cases: [(URL, FileViewerMessageReason, String?, String, String)] = [
      (htmlURL, .activeWebDocument, "Safari", "Open in Safari", "Open HTML file as a tab"),
      (missingURL, .missing, nil, "Show in Finder", "File not found"),
      (unreadableURL, .unreadable, nil, "Open in default app", "Cannot read this file"),
      (
        largeURL, .tooLarge(byteCount: 25_000_000, limitBytes: 10_485_760), "TextEdit",
        "Open in TextEdit", "File is too large to preview"
      ),
      (zipURL, .unsupported, "Archive Utility", "Open in Archive Utility", "Preview unavailable"),
    ]

    let page = UnseenPage(
      FileViewerPane(controller: pane, paneWidth: 480)
        .frame(width: 480, height: 600)
        .environment(\.layoutDirection, .rightToLeft)
        .environment(\.colorScheme, .dark),
      size: NSSize(width: 480, height: 600),
      appearance: .darkAqua
    )
    defer { page.close() }

    for (index, entry) in cases.enumerated() {
      let (url, reason, appName, expectedButton, expectedTitle) = entry
      pane.resolver = { resolvedURL in
        FileViewerResolution(
          url: resolvedURL,
          engine: .message(reason),
          byteCount: 1_024,
          isCSVTruncatedPreview: false,
          isOfficeOrIWork: false,
          defaultAppName: appName
        )
      }
      let item = makeItem(id: "msg-\(index)", url: url, profileID: profileID)
      pane.open(item, in: [item])
      #expect(
        await eventually {
          if case .message(_, let res) = pane.state { return res.engine == .message(reason) }
          return false
        })
      page.settle()
      #expect(page.has(expectedTitle))

      let actionButton = try #require(
        buttons(in: page, labeled: expectedButton).last,
        "Expected button \(expectedButton) for reason \(reason)")
      page.press(actionButton)

      if reason == .activeWebDocument {
        // Also press "Open as tab" in message view -> closes pane and opens tab in store.
        let openTab = try #require(buttons(in: page, labeled: "Open as tab").last)
        page.press(openTab, until: { !pane.isOpen })
        #expect(!pane.isOpen)
        #expect(store.session.selectedSpace.tabs.contains { $0.url.standardizedFileURL == htmlURL })
      } else if reason != .missing {
        // Also press "Show in Finder" in message view.
        let finderButtons = buttons(in: page, labeled: "Show in Finder")
        #expect(finderButtons.count >= 2)
        if let bodyFinder = finderButtons.last {
          let before = revealedInFinder.count
          page.press(bodyFinder, until: { revealedInFinder.count > before })
        }
      }
    }

    #expect(openedApps.count >= 4)
    #expect(revealedInFinder.count >= 4)
  }

  // MARK: - 8. Crashed State with Retry and Open-in-App

  @Test func crashedViewTriggersRetryAndOpenInDefaultApp() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let pdfURL = try makeFile(in: dir, name: "report.pdf", data: Data("%PDF-1.4\n%%EOF\n".utf8))

    let (store, engine, _) = try makeFixture()
    let profileID = store.session.selectedSpace.profileID
    let pane = engine.fileViewerPane
    var openedApps: [URL] = []
    pane.openInDefaultAppHandler = {
      openedApps.append($0)
      return true
    }

    let item = makeItem(id: "crash-pdf", url: pdfURL, profileID: profileID)
    pane.open(item, in: [item])
    #expect(
      await eventually {
        if case .chromium = pane.state { return true }
        return false
      })
    let crashedTabID = try #require(pane.activePreviewTabID)
    #expect(pane.handleRendererGone(tabID: crashedTabID, status: "crashed", exitCode: 11))
    guard case .crashed = pane.state else {
      Issue.record("Expected crashed state")
      return
    }

    let page = UnseenPage(
      FileViewerPane(controller: pane, paneWidth: 480).frame(width: 480, height: 600),
      size: NSSize(width: 480, height: 600),
      appearance: .aqua
    )
    defer { page.close() }

    #expect(page.has("Preview stopped unexpectedly"))

    // Press Open in app button inside crashed view.
    let openInApp = try #require(
      page.elements.first { $0.role == .button && $0.text.hasPrefix("Open in ") })
    page.press(openInApp, until: { openedApps == [pdfURL] })
    #expect(openedApps == [pdfURL])

    // Press Retry button inside crashed view.
    let retry = try #require(page.button("Retry"))
    page.press(retry)
    #expect(
      await eventually {
        if case .chromium = pane.state { return true }
        return false
      })
  }

  // MARK: - 9. Header Buttons, Bottom Bar Navigation & Share Anchor

  @Test func headerButtonsBottomBarNavigationAndShareAnchorWork() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let firstURL = try makeFile(in: dir, name: "a.xml", data: Data("<a/>".utf8))
    let secondURL = try makeFile(in: dir, name: "b.xml", data: Data("<b/>".utf8))
    let thirdURL = try makeFile(in: dir, name: "c.xml", data: Data("<c/>".utf8))

    let (store, engine, _) = try makeFixture()
    let profileID = store.session.selectedSpace.profileID
    let pane = engine.fileViewerPane
    var revealed: [URL] = []
    pane.revealInFinderHandler = { revealed.append($0) }

    let items = [
      makeItem(id: "a", url: firstURL, profileID: profileID),
      makeItem(id: "b", url: secondURL, profileID: profileID),
      makeItem(id: "c", url: thirdURL, profileID: profileID),
    ]
    pane.open(items[1], in: items)
    #expect(
      await eventually {
        if case .plainText = pane.state { return true }
        return false
      })

    let page = UnseenPage(
      FileViewerPane(controller: pane, paneWidth: 500).frame(width: 500, height: 600),
      size: NSSize(width: 500, height: 600),
      appearance: .aqua
    )
    defer { page.close() }

    #expect(page.has("2 of 3"))

    // Navigate next then previous via bottom bar buttons.
    let nextBtn = try #require(page.button("Next file"))
    page.press(nextBtn, until: { pane.currentIndex == 2 })
    #expect(pane.currentIndex == 2)
    #expect(page.has("3 of 3"))
    #expect(page.button("Next file")?.isEnabled == false)

    let prevBtn = try #require(page.button("Previous file"))
    page.press(prevBtn, until: { pane.currentIndex == 1 })
    #expect(pane.currentIndex == 1)
    #expect(page.has("2 of 3"))

    // Press Show in Finder header button.
    let finderBtn = try #require(page.button("Show in Finder"))
    page.press(finderBtn, until: { revealed == [secondURL] })
    #expect(revealed == [secondURL])

    // Press Close preview header button.
    let closeBtn = try #require(page.button("Close preview"))
    page.press(closeBtn, until: { !pane.isOpen })
    #expect(!pane.isOpen)

    // Windowless NSHostingView for Share button (view.window == nil so picker never pops on screen).
    pane.open(items[0], in: items)
    #expect(
      await eventually {
        if case .plainText = pane.state { return true }
        return false
      })
    let windowless = NSHostingView(
      rootView: FileViewerPane(controller: pane, paneWidth: 460).frame(width: 460, height: 520))
    windowless.frame = NSRect(x: 0, y: 0, width: 460, height: 520)
    windowless.layoutSubtreeIfNeeded()
    #expect(windowless.fittingSize.width > 0)
  }

  // MARK: - 9b. Banner Bordered Button Contrast Under Lavender Space Tint

  @Test func findBannerOpenAsTabButtonKeepsHighContrastPrimaryTextInLightAndDarkModes() async throws
  {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let pdfURL = try makeFile(in: dir, name: "manual.pdf", data: Data("%PDF-1.4\n%%EOF\n".utf8))

    let (store, engine, _) = try makeFixture()
    let profileID = store.session.selectedSpace.profileID
    let pane = engine.fileViewerPane
    let item = makeItem(id: "pdf-tint", url: pdfURL, profileID: profileID)
    pane.open(item, in: [item])
    #expect(
      await eventually {
        if case .chromium = pane.state { return true }
        return false
      })
    pane.showFindUnavailableNotice = true

    let lavenderTint = Color(red: 168.0 / 255.0, green: 153.0 / 255.0, blue: 212.0 / 255.0)
    let size = NSSize(width: 512, height: 640)

    for (scheme, appearance, expectDarkText) in [
      (ColorScheme.light, NSAppearance.Name.aqua, true),
      (ColorScheme.dark, NSAppearance.Name.darkAqua, false),
    ] {
      let view = FileViewerPane(controller: pane, paneWidth: 512)
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, scheme)
        .tint(lavenderTint)
      let page = UnseenPage(view, size: size, appearance: appearance)
      defer { page.close() }

      let bannerButton = try #require(buttons(in: page, labeled: "Open as tab").last)
      let bitmap = try VisualCapture.bitmap(of: page.host)

      // UnseenPage.Element.frame is in points from lower-left; NSBitmapImageRep y=0 is top.
      let rect = bannerButton.frame
      let minX = max(0, Int(rect.minX.rounded(.up)) + 2)
      let maxX = min(bitmap.pixelsWide - 1, Int(rect.maxX.rounded(.down)) - 2)
      let topY = max(0, Int((size.height - rect.maxY).rounded(.up)) + 2)
      let bottomY = min(bitmap.pixelsHigh - 1, Int((size.height - rect.minY).rounded(.down)) - 2)

      var minLuma = 1.0
      var maxLuma = 0.0
      for y in topY...bottomY {
        for x in minX...maxX {
          guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else {
            continue
          }
          let luma =
            0.2126 * color.redComponent + 0.7152 * color.greenComponent
            + 0.0722 * color.blueComponent
          minLuma = min(minLuma, luma)
          maxLuma = max(maxLuma, luma)
        }
      }
      if expectDarkText {
        #expect(
          minLuma < 0.35,
          "Expected dark primary label in light mode, got minLuma=\(minLuma) (lavender tint is ~0.60)"
        )
      } else {
        #expect(
          maxLuma > 0.65,
          "Expected light primary label in dark mode, got maxLuma=\(maxLuma)")
      }
    }
  }

  // MARK: - 10. BrowserWindow, BrowserLibraryDrawer, and LibraryDownloadsView Integration

  @Test func browserWindowLibraryDrawerAndDownloadsViewWireFileViewerPaneOffscreen() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let pdfURL = try makeFile(in: dir, name: "doc.pdf", data: Data("%PDF-1.4\n%%EOF\n".utf8))
    let pngURL = try makeFile(in: dir, name: "photo.png", data: makeMinimalPNGData())

    let (store, engine, _) = try makeFixture()
    let profileID = store.session.selectedSpace.profileID
    #expect(store.showLibraryDrawer(.downloads))

    let pdfItem = makeItem(id: "dl-pdf", url: pdfURL, profileID: profileID)
    engine.fileViewerPane.open(pdfItem, in: [pdfItem])
    #expect(
      await eventually {
        if case .chromium = engine.fileViewerPane.state { return true }
        return false
      })

    // 1) BrowserWindow at wide size -> mounts FileViewerPaneHost and sets canFitInWindow = true.
    let sizeBox = WindowSizeBox(width: 1400, height: 860)
    let windowPage = UnseenPage(
      DynamicBrowserWindowWrapper(store: store, box: sizeBox),
      size: NSSize(width: 1400, height: 860),
      appearance: .aqua
    )
    #expect(engine.fileViewerPane.canFitInWindow)
    #expect(engine.fileViewerPane.hostView != nil)

    // Resize narrow so fileViewerCanFit flips to false -> exercises onChange(of: fileViewerCanFit).
    sizeBox.width = 680
    windowPage.settle()
    #expect(!engine.fileViewerPane.canFitInWindow)
    windowPage.close()

    // 2) BrowserLibraryDrawer onDisappear closes fileViewerPane.
    engine.fileViewerPane.updateHostVisibility(canFit: true, isVisible: true)
    engine.fileViewerPane.open(pdfItem, in: [pdfItem])
    #expect(await eventually { engine.fileViewerPane.isOpen })
    let drawerEnv = PaneEnvironmentBox(
      width: 340, colorScheme: .dark, layoutDirection: .leftToRight,
      locale: Locale(identifier: "en_US"))
    let drawerPage = UnseenPage(
      DynamicDrawerWrapper(store: store, env: drawerEnv),
      size: NSSize(width: 340, height: 700),
      appearance: .darkAqua
    )
    drawerEnv.isMounted = false
    drawerPage.settle()
    #expect(!engine.fileViewerPane.isOpen)
    drawerPage.close()

    // 3) LibraryDownloadsView chronological list & media grid with selected item highlight.
    let downloads = DownloadsModel(profileDirectory: { _ in dir })
    let now = Date().timeIntervalSince1970
    downloads.changed(
      [
        "id": "dl-pdf", "filename": "doc.pdf", "path": pdfURL.path,
        "url": "https://example.test/doc.pdf", "state": DownloadState.finished.rawValue,
        "paused": false, "dangerous": false, "offTheRecord": false,
        "received": 128.0, "total": 128.0, "startTime": now,
      ], profileID: profileID)
    downloads.changed(
      [
        "id": "dl-png", "filename": "photo.png", "path": pngURL.path,
        "url": "https://example.test/photo.png", "state": DownloadState.finished.rawValue,
        "paused": false, "dangerous": false, "offTheRecord": false,
        "received": 256.0, "total": 256.0, "startTime": now,
      ], profileID: profileID)

    engine.fileViewerPane.open(pdfItem, in: [pdfItem])
    #expect(await eventually { engine.fileViewerPane.currentItem?.id == "dl-pdf" })

    let listPage = UnseenPage(
      LibraryDownloadsView(
        store: store, profileID: profileID, mediaOnly: false, downloads: downloads
      )
      .frame(width: 320, height: 640),
      size: NSSize(width: 320, height: 640),
      appearance: .darkAqua
    )
    #expect(listPage.host.fittingSize.height > 0)
    listPage.close()

    let mediaPage = UnseenPage(
      LibraryDownloadsView(
        store: store, profileID: profileID, mediaOnly: true, downloads: downloads
      )
      .frame(width: 320, height: 640),
      size: NSSize(width: 320, height: 640),
      appearance: .aqua
    )
    #expect(mediaPage.host.fittingSize.height > 0)
    mediaPage.close()
  }
}

// MARK: - Dynamic SwiftUI Wrappers

@MainActor @Observable
private final class PaneEnvironmentBox {
  var width: CGFloat
  var colorScheme: ColorScheme
  var layoutDirection: LayoutDirection
  var locale: Locale
  var isMounted: Bool = true

  init(
    width: CGFloat, colorScheme: ColorScheme, layoutDirection: LayoutDirection, locale: Locale
  ) {
    self.width = width
    self.colorScheme = colorScheme
    self.layoutDirection = layoutDirection
    self.locale = locale
  }
}

private struct DynamicHostWrapper: View {
  let engine: BrowserEngine
  let env: PaneEnvironmentBox

  var body: some View {
    Group {
      if env.isMounted {
        FileViewerPaneHost(engine: engine, width: env.width)
          .frame(width: env.width, height: 640)
          .environment(\.colorScheme, env.colorScheme)
          .environment(\.layoutDirection, env.layoutDirection)
          .environment(\.locale, env.locale)
      } else {
        Color.clear.frame(width: env.width, height: 640)
      }
    }
  }
}

private struct DynamicPaneWrapper: View {
  let controller: FileViewerPaneController
  let env: PaneEnvironmentBox

  var body: some View {
    FileViewerPane(controller: controller, paneWidth: env.width)
      .frame(width: env.width, height: 600)
      .environment(\.colorScheme, env.colorScheme)
      .environment(\.layoutDirection, env.layoutDirection)
      .environment(\.locale, env.locale)
  }
}

private struct DynamicDrawerWrapper: View {
  let store: BrowserStore
  let env: PaneEnvironmentBox

  var body: some View {
    Group {
      if env.isMounted {
        BrowserLibraryDrawer(store: store).frame(width: env.width, height: 700)
      } else {
        Color.clear.frame(width: env.width, height: 700)
      }
    }
  }
}

@MainActor @Observable
private final class WindowSizeBox {
  var width: CGFloat
  var height: CGFloat

  init(width: CGFloat, height: CGFloat) {
    self.width = width
    self.height = height
  }
}

private struct DynamicBrowserWindowWrapper: View {
  let store: BrowserStore
  let box: WindowSizeBox

  var body: some View {
    BrowserWindow(store: store)
      .frame(width: box.width, height: box.height)
      .transaction { $0.disablesAnimations = true }
  }
}

// MARK: - Spy Runtime

private final class ViewCoverageSpyRuntime: PageRuntimeStandIn {
  struct OpenCall: Equatable {
    let tabID: String
    let profileID: String
    let windowID: String
    let url: String
  }

  var openWindowIDs: Set<String> = []
  var trackedTabOwners: [String: (windowID: String, profileID: String)] = [:]
  var openedTabCalls: [OpenCall] = []
  var openedFileCalls: [OpenCall] = []
  var exitedFullscreenTabIDs: [String] = []

  override func isWindowOpenID(_ windowID: String) -> Bool {
    openWindowIDs.contains(windowID)
  }

  override func downloadsDirectory(forProfileID profileID: String) -> URL? { nil }

  override func extensionsDirectory(forProfileID profileID: String) -> URL? { nil }

  override func manageExtensions(
    forProfileID profileID: String, operation: ARCExtensionManagementOperation,
    extensionID: String?, enabled: Bool, completion: @escaping (String?) -> Void
  ) {
    completion("[]")
  }

  override func openTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) throws {
    openedTabCalls.append(
      OpenCall(tabID: tabID, profileID: profileID, windowID: windowID, url: url))
    trackedTabOwners[tabID] = (windowID, profileID)
  }

  override func openFileTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) throws {
    openedFileCalls.append(
      OpenCall(tabID: tabID, profileID: profileID, windowID: windowID, url: url))
    trackedTabOwners[tabID] = (windowID, profileID)
  }

  override func closeTabID(_ tabID: String) {
    let owner = trackedTabOwners.removeValue(forKey: tabID)
    if let windowID = owner?.windowID {
      onTabClosed?(tabID, windowID)
    }
  }

  override func discardTabID(_ tabID: String) {
    let owner = trackedTabOwners.removeValue(forKey: tabID)
    if let windowID = owner?.windowID {
      onTabClosed?(tabID, windowID)
    }
  }

  override func exitFullscreen(forTabID tabID: String, windowID: String, profileID: String) -> Bool
  {
    exitedFullscreenTabIDs.append(tabID)
    return true
  }

  override func stopFinding(inTabID tabID: String) {}
}
