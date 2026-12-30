// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

#if !SHAAR_APPSTORE
  import ShaarAgentProtocol
#endif

@Suite @MainActor
struct NativeFileTabsTests {
  private func makeTempDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(
      path: "shaar-native-file-tabs-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.resolvingSymlinksInPath().standardizedFileURL
  }

  private func makeFile(
    in dir: URL, name: String, data: Data = Data("fixture".utf8)
  ) throws -> URL {
    let file = dir.appending(path: name)
    try data.write(to: file)
    return file.resolvingSymlinksInPath().standardizedFileURL
  }

  private func makeSparseFile(in dir: URL, name: String, byteCount: Int64) throws -> URL {
    let file = dir.appending(path: name)
    FileManager.default.createFile(atPath: file.path, contents: nil)
    let handle = try FileHandle(forWritingTo: file)
    defer { try? handle.close() }
    try handle.truncate(atOffset: UInt64(byteCount))
    return file.resolvingSymlinksInPath().standardizedFileURL
  }

  private func makeFixture(
    session: BrowserSession = .fresh(),
    isPrivate: Bool = false,
    windowID: String = "native-file-tabs-window",
    runtime: NativeFileTabsSpyRuntime = NativeFileTabsSpyRuntime()
  ) throws -> (store: BrowserStore, engine: BrowserEngine, runtime: NativeFileTabsSpyRuntime) {
    runtime.openWindowIDs.insert(windowID)
    let store =
      isPrivate ? BrowserStore(privateSession: session) : BrowserStore(session: session)
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: windowID, store: store,
      presentsNativePanels: false)
    engine.nativeFileTabs.resolver = { url in
      await FileViewerKind.resolve(
        url, applyTextSizeLimit: false, defaultAppNameProvider: { _ in "Preview" })
    }
    return (store, engine, runtime)
  }

  // MARK: - Routing: NativeFileTabs vs Chromium

  @Test func routesOfficeQuickLookAndDownloadTypesToNativeFileTabsAndChromiumFilesToChromium()
    async throws
  {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let docxURL = try makeFile(in: dir, name: "report.docx")
    let xlsxURL = try makeFile(in: dir, name: "budget.xlsx")
    let heicURL = try makeFile(in: dir, name: "photo.heic")
    let zipURL = try makeFile(in: dir, name: "archive.zip")
    let pdfURL = try makeFile(in: dir, name: "paper.pdf")
    let pngURL = try makeFile(in: dir, name: "image.png")
    let tsURL = try makeFile(in: dir, name: "app.ts", data: Data("export const x = 1;\n".utf8))

    var session = BrowserSession.fresh()
    let spaceID = session.selectedSpaceID
    let rawDocxID = session.open(docxURL)
    let rawXlsxID = session.open(xlsxURL)
    let rawHeicID = session.open(heicURL)
    let rawZipID = session.open(zipURL)
    let rawPdfID = session.open(pdfURL)
    let rawPngID = session.open(pngURL)
    let rawTsID = session.open(tsURL)
    let docxID = try #require(rawDocxID)
    let xlsxID = try #require(rawXlsxID)
    let heicID = try #require(rawHeicID)
    let zipID = try #require(rawZipID)
    let pdfID = try #require(rawPdfID)
    let pngID = try #require(rawPngID)
    let tsID = try #require(rawTsID)

    let (store, engine, runtime) = try makeFixture(session: session)
    defer { engine.suspensionTask?.cancel() }

    for id in [docxID, xlsxID, heicID, zipID, pdfID, pngID, tsID] {
      store.session.selectTab(id, in: spaceID)
      engine.reconcile()
    }

    #expect(
      await eventually {
        engine.nativeFileTabs.ids == Set([docxID, xlsxID, heicID, zipID])
          && engine.liveTabs == Set([pdfID, pngID, tsID])
      })

    #expect(
      await eventually {
        if case .quickLook = engine.nativeFileTabs.page(docxID)?.state,
          case .quickLook = engine.nativeFileTabs.page(xlsxID)?.state,
          case .quickLook = engine.nativeFileTabs.page(heicID)?.state,
          case .message(let zipResolution) = engine.nativeFileTabs.page(zipID)?.state
        {
          return zipResolution.engine == .message(.unsupported)
        }
        return false
      })

    let openedFileTabIDs = Set(runtime.openedFileCalls.map(\.tabID))
    #expect(openedFileTabIDs == Set([pdfID.uuidString, pngID.uuidString, tsID.uuidString]))
    #expect(runtime.openedTabCalls.isEmpty)
    #expect(engine.shownTabs == Set([docxID, xlsxID, heicID, zipID, pdfID, pngID, tsID]))
  }

  @Test func chromiumNativeExtensionsAndExtensionlessFilesStayInChromium() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let chromiumFilenames = [
      // Media & image formats Chromium renders natively
      "photo.avif", "icon.bmp", "favicon.ico", "anim.apng",
      "sound.wav", "clip.ogg", "track.oga", "video.ogv",
      "voice.m4a", "movie.m4v", "lossless.flac", "audio.aac",
      // Markup, web, and text formats
      "page.xhtml", "saved.mhtml", "doc.pdf", "img.png", "pic.jpg",
      "pic.jpeg", "pic.webp", "anim.gif", "vector.svg", "index.html",
      "notes.txt", "guide.md", "data.json", "code.swift", "app.js",
      // Extensionless and unknown text/custom files
      "README", "LICENSE", "Makefile", "Dockerfile", "custom.unknownext",
    ]

    for name in chromiumFilenames {
      let url = dir.appending(path: name)
      #expect(
        !NativeFileTabs.routesToNativeViewer(url),
        "Expected \(name) to stay in Chromium, not route to NativeFileTabs")
    }

    // Only Office, iWork, CSV, HEIC, MOV, and download-triggering archives/installers route natively.
    let nativeQuickLookFilenames = [
      "a.doc", "a.docx", "a.ppt", "a.pptx", "a.xls", "a.xlsx",
      "a.pages", "a.numbers", "a.key", "a.csv", "a.heic", "a.mov",
    ]
    let downloadTriggerFilenames = [
      "a.zip", "a.dmg", "a.pkg", "a.tar", "a.gz",
    ]
    for name in nativeQuickLookFilenames + downloadTriggerFilenames {
      let url = dir.appending(path: name)
      #expect(
        NativeFileTabs.routesToNativeViewer(url),
        "Expected \(name) to route to NativeFileTabs")
    }

    // End-to-end engine check: representative Chromium-native + extensionless files open in Chromium.
    let endToEndNames = ["photo.avif", "sound.wav", "page.xhtml", "README", "LICENSE", "Makefile"]
    var session = BrowserSession.fresh()
    let spaceID = session.selectedSpaceID
    var tabIDs: [UUID] = []
    for name in endToEndNames {
      let fileURL = try makeFile(in: dir, name: name)
      let rawID = session.open(fileURL)
      tabIDs.append(try #require(rawID))
    }

    let (store, engine, runtime) = try makeFixture(session: session)
    defer { engine.suspensionTask?.cancel() }

    for id in tabIDs {
      store.session.selectTab(id, in: spaceID)
      engine.reconcile()
    }

    #expect(
      await eventually {
        engine.liveTabs == Set(tabIDs) && engine.nativeFileTabs.ids.isEmpty
      })
    #expect(Set(runtime.openedFileCalls.map(\.tabID)) == Set(tabIDs.map(\.uuidString)))
  }

  // MARK: - OwnsPage, EngineView, Find (Cmd+F), and CloseWindow

  @Test func ownsPageEngineViewFindNoticeAndCloseWindow() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let docxURL = try makeFile(in: dir, name: "brief.docx")
    let zipURL = try makeFile(in: dir, name: "bundle.zip")

    var session = BrowserSession.fresh()
    let spaceID = session.selectedSpaceID
    let rawDocxID = session.open(docxURL)
    let rawZipID = session.open(zipURL)
    let docxID = try #require(rawDocxID)
    let zipID = try #require(rawZipID)
    session.selectTab(docxID, in: spaceID)

    let (store, engine, _) = try makeFixture(session: session)
    defer { engine.suspensionTask?.cancel() }

    engine.reconcile()
    #expect(
      await eventually {
        if case .quickLook = engine.nativeFileTabs.page(docxID)?.state { return true }
        return false
      })

    let docxPage = try #require(engine.nativeFileTabs.page(docxID))
    #expect(engine.ownsPage(docxID))
    #expect(engine.hasPage(docxID))
    #expect(engine.engineView(of: docxID) === docxPage.view)
    #expect(engine.pageView(for: docxID) === docxPage.view)
    #expect(!engine.selectedPageIsChromium)
    #expect(!ChromiumPageContainerView().usesFallbackMenu(for: docxPage.view, lookup: { _ in nil }))

    // Cmd+F on Quick Look tab shows the unavailable notice without opening PageFindBar.
    #expect(!docxPage.showQuickLookFindNotice)
    store.showPageFind()
    #expect(docxPage.showQuickLookFindNotice)
    #expect(store.pageFind == nil)

    // Direct engine.find(...) also triggers the notice and returns false.
    docxPage.showQuickLookFindNotice = false
    let findRequest = PageFindState(
      profileID: store.session.selectedSpace.profileID, tabID: docxID, pageURL: docxURL)
    #expect(!engine.find(findRequest, forward: true))
    #expect(docxPage.showQuickLookFindNotice)

    // Viewer 3 message tab does not show the Quick Look find notice.
    store.session.selectTab(zipID, in: spaceID)
    engine.reconcile()
    #expect(
      await eventually {
        if case .message = engine.nativeFileTabs.page(zipID)?.state { return true }
        return false
      })
    let zipPage = try #require(engine.nativeFileTabs.page(zipID))
    #expect(!zipPage.handleFindShortcut())
    #expect(!zipPage.showQuickLookFindNotice)

    // Closing the window tears down every native file page.
    engine.events.windowClosed(engine.windowID, quitting: false)
    #expect(engine.nativeFileTabs.ids.isEmpty)
    #expect(docxPage.state == .closed)
    #expect(zipPage.state == .closed)
  }

  // MARK: - No 10 MB Text Cap in Normal Tabs, CSV Banner, Office Cap, and Pre-Show .ts Check

  @Test func noTenMBTextCapInNormalTabsAndPreShowBinaryTSCheck() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let fifteenMB: Int64 = 15 * 1024 * 1024
    let largeCSV = try makeSparseFile(
      in: dir, name: "rows.csv", byteCount: FileViewerKind.csvPartialBannerThresholdBytes + 1024)
    let hugeDocx = try makeSparseFile(
      in: dir, name: "huge.docx", byteCount: FileViewerKind.officeSizeLimitBytes + 1024)
    let hugeLog = try makeSparseFile(in: dir, name: "server.log", byteCount: fifteenMB)
    let hugeHTML = try makeSparseFile(in: dir, name: "dump.html", byteCount: fifteenMB)
    let hugeJSON = try makeSparseFile(in: dir, name: "payload.json", byteCount: fifteenMB)
    let binaryTS = try makeFile(
      in: dir, name: "stream.ts", data: Data([0x47, 0x40, 0x00, 0x10, 0x00, 0xFF]))
    let validTS = try makeFile(
      in: dir, name: "module.ts", data: Data("export const ok = true;\n".utf8))

    var session = BrowserSession.fresh()
    let spaceID = session.selectedSpaceID
    let rawCsvID = session.open(largeCSV)
    let rawDocxID = session.open(hugeDocx)
    let rawLogID = session.open(hugeLog)
    let rawHtmlID = session.open(hugeHTML)
    let rawJsonID = session.open(hugeJSON)
    let rawBinaryTSID = session.open(binaryTS)
    let rawValidTSID = session.open(validTS)
    let csvID = try #require(rawCsvID)
    let docxID = try #require(rawDocxID)
    let logID = try #require(rawLogID)
    let htmlID = try #require(rawHtmlID)
    let jsonID = try #require(rawJsonID)
    let binaryTSID = try #require(rawBinaryTSID)
    let validTSID = try #require(rawValidTSID)

    let (store, engine, runtime) = try makeFixture(session: session)
    defer { engine.suspensionTask?.cancel() }

    for id in [csvID, docxID, logID, htmlID, jsonID, binaryTSID, validTSID] {
      store.session.selectTab(id, in: spaceID)
      engine.reconcile()
    }

    #expect(
      await eventually {
        guard case .quickLook(let csvRes) = engine.nativeFileTabs.page(csvID)?.state,
          case .message(let docxRes) = engine.nativeFileTabs.page(docxID)?.state,
          case .message(let tsRes) = engine.nativeFileTabs.page(binaryTSID)?.state
        else { return false }
        if case .message(.tooLarge) = docxRes.engine,
          tsRes.engine == .message(.unsupported)
        {
          return csvRes.isCSVTruncatedPreview
            && engine.liveTabs == Set([logID, htmlID, jsonID, validTSID])
        }
        return false
      })

    // 15 MB log/html/json stay open in Chromium; binary .ts was NEVER opened in Chromium.
    #expect(!engine.nativeFileTabs.ids.contains(logID))
    #expect(!engine.nativeFileTabs.ids.contains(htmlID))
    #expect(!engine.nativeFileTabs.ids.contains(jsonID))
    #expect(!engine.liveTabs.contains(binaryTSID))
    #expect(!runtime.openedFileCalls.contains { $0.tabID == binaryTSID.uuidString })
    #expect(runtime.openedFileCalls.contains { $0.tabID == validTSID.uuidString })
  }

  // MARK: - Shared Banner / Message Copy

  @Test func sharedMessageCopyDistinguishesTabAndPaneSurfaces() {
    let resolution = FileViewerResolution(
      url: URL(fileURLWithPath: "/tmp/archive.zip"),
      engine: .message(.unsupported),
      byteCount: 1024,
      isCSVTruncatedPreview: false,
      isOfficeOrIWork: false,
      defaultAppName: "Archive Utility"
    )
    let tabCopy = FileViewerStrings.messageDescription(for: resolution, surface: .tab)
    let paneCopy = FileViewerStrings.messageDescription(for: resolution, surface: .pane)
    #expect(tabCopy != paneCopy)
    #expect(!tabCopy.contains("preview pane"))
    #expect(paneCopy.contains("preview pane"))
  }

  @Test func localFileTabUsesSystemFileTypeIconInsteadOfGlobeFallback() throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let docxURL = try makeFile(in: dir, name: "report.docx")
    var session = BrowserSession.fresh()
    let rawDocxID = session.open(docxURL)
    let docxID = try #require(rawDocxID)
    let store = BrowserStore(session: session)
    let profileID = store.session.selectedSpace.profileID
    let tab = try #require(store.session.page(forTabID: docxID)?.tab)

    #expect(store.favicon(for: tab, profileID: profileID) != nil)
    #expect(store.favicon(forPage: docxID) != nil)
  }

  // MARK: - Security-Scoped Bookmark Across Restart + Release on Tab Close

  @Test func securityScopedBookmarkRetainedAcrossRestartAndReleasedOnTabClose() async throws {
    let outsideDir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: outsideDir) }

    let docxURL = try makeFile(in: outsideDir, name: "contract.docx")
    let bookmarkData = Data("outside-downloads-bookmark".utf8)
    let tracker = SecurityScopeTracker()
    let bookmarking = FileBookmarking(
      make: { _ in bookmarkData },
      resolve: { _ in ResolvedFileBookmark(url: docxURL, isStale: false) },
      startAccess: { url in
        tracker.recordStart(url)
        return true
      },
      stopAccess: { url in
        tracker.recordStop(url)
      }
    )

    var session = BrowserSession.fresh()
    let rawTabID = session.open(docxURL, fileBookmark: bookmarkData)
    let tabID = try #require(rawTabID)

    let (store, engine, _) = try makeFixture(session: session)
    defer { engine.suspensionTask?.cancel() }
    store.fileAccess = FileTabAccess(bookmarking: bookmarking)

    engine.reconcile()
    #expect(
      await eventually {
        if case .quickLook(let res) = engine.nativeFileTabs.page(tabID)?.state {
          return res.url == docxURL
        }
        return false
      })
    #expect(store.fileAccess.holdsScope(for: tabID))
    #expect(store.fileAccess.heldScopeCount == 1)
    #expect(store.session.page(forTabID: tabID)?.tab.fileBookmark == bookmarkData)
    #expect(tracker.startedURLs == [docxURL])

    // Simulate app restart via session JSON encode/decode.
    let encoded = try JSONEncoder().encode(store.session)
    let restoredSession = try JSONDecoder().decode(BrowserSession.self, from: encoded)
    #expect(restoredSession.page(forTabID: tabID)?.tab.fileBookmark == bookmarkData)

    let restoredTracker = SecurityScopeTracker()
    let restoredBookmarking = FileBookmarking(
      make: { _ in bookmarkData },
      resolve: { _ in ResolvedFileBookmark(url: docxURL, isStale: false) },
      startAccess: { url in
        restoredTracker.recordStart(url)
        return true
      },
      stopAccess: { url in
        restoredTracker.recordStop(url)
      }
    )

    let (restoredStore, restoredEngine, _) = try makeFixture(
      session: restoredSession, windowID: "restored-bookmark-window")
    defer { restoredEngine.suspensionTask?.cancel() }
    restoredStore.fileAccess = FileTabAccess(bookmarking: restoredBookmarking)

    restoredEngine.reconcile()
    #expect(
      await eventually {
        if case .quickLook(let res) = restoredEngine.nativeFileTabs.page(tabID)?.state {
          return res.url == docxURL
        }
        return false
      })
    #expect(restoredStore.fileAccess.holdsScope(for: tabID))
    #expect(restoredStore.fileAccess.heldScopeCount == 1)
    #expect(restoredStore.session.page(forTabID: tabID)?.tab.fileBookmark == bookmarkData)
    #expect(restoredTracker.startedURLs == [docxURL])
    #expect(restoredTracker.stoppedURLs.isEmpty)

    // Closing the tab releases the security-scoped bookmark immediately.
    restoredStore.closeTab(tabID)
    #expect(
      await eventually {
        restoredEngine.nativeFileTabs.page(tabID) == nil
          && !restoredStore.fileAccess.holdsScope(for: tabID)
          && restoredStore.fileAccess.heldScopeCount == 0
      })
    #expect(restoredTracker.stoppedURLs == [docxURL])
  }

  // MARK: - Split View, Session Restore, and Tab Close Cleanup

  @Test func splitViewSessionRestoreAndTabCloseCleanup() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let docxURL = try makeFile(in: dir, name: "slides.docx")
    let pdfURL = try makeFile(in: dir, name: "notes.pdf")

    var session = BrowserSession.fresh()
    let spaceID = session.selectedSpaceID
    let rawDocxID = session.open(docxURL)
    let rawPdfID = session.open(pdfURL)
    let docxID = try #require(rawDocxID)
    let pdfID = try #require(rawPdfID)
    let splitCreated = session.splitTabs(docxID, pdfID, in: spaceID)
    #expect(splitCreated)
    session.selectTab(docxID, in: spaceID)

    let (store, engine, _) = try makeFixture(session: session)
    defer { engine.suspensionTask?.cancel() }

    engine.reconcile()
    #expect(
      await eventually {
        engine.nativeFileTabs.ids.contains(docxID) && engine.liveTabs.contains(pdfID)
      })
    #expect(engine.shownTabs == Set([docxID, pdfID]))

    // Encode and decode the session to simulate a restart.
    let encoded = try JSONEncoder().encode(store.session)
    let restoredSession = try JSONDecoder().decode(BrowserSession.self, from: encoded)

    // Close tab in the original window and verify cleanup.
    let pageBeforeClose = try #require(engine.nativeFileTabs.page(docxID))
    store.closeTab(docxID)
    #expect(engine.nativeFileTabs.page(docxID) == nil)
    #expect(pageBeforeClose.state == .closed)
    #expect(engine.pages[docxID] == nil)

    // Reopen into a fresh engine from the restored session.
    let (restoredStore, restoredEngine, restoredRuntime) = try makeFixture(
      session: restoredSession, windowID: "restored-window")
    defer { restoredEngine.suspensionTask?.cancel() }

    restoredEngine.reconcile()
    #expect(
      await eventually {
        if case .quickLook(let res) = restoredEngine.nativeFileTabs.page(docxID)?.state {
          return res.url == docxURL && restoredEngine.liveTabs.contains(pdfID)
        }
        return false
      })
    #expect(restoredRuntime.openedFileCalls.map(\.tabID) == [pdfID.uuidString])
    _ = restoredStore
  }

  // MARK: - Private Window Guard

  @Test func privateWindowRefusesNativeFileTabsAndDroppedFiles() throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let docxURL = try makeFile(in: dir, name: "secret.docx")
    let (store, engine, _) = try makeFixture(isPrivate: true)
    defer { engine.suspensionTask?.cancel() }

    let tabID = UUID()
    let profileID = store.session.selectedSpace.profileID
    #expect(!engine.nativeFileTabs.open(tabID, profileID: profileID, url: docxURL))
    #expect(engine.nativeFileTabs.ids.isEmpty)

    let countBefore = store.session.selectedSpace.tabs.count
    NativeBrowserHost.openValidatedDroppedFiles([docxURL], isPrivate: true, in: store)
    #expect(store.session.selectedSpace.tabs.count == countBefore)
  }

  // MARK: - Navigating Away, Back Button, and Reload

  @Test func navigatingNativeFileTabToWebURLHandsOffToChromium() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let docxURL = try makeFile(in: dir, name: "memo.docx")
    let webURL = try #require(URL(string: "https://example.test/docs"))
    var session = BrowserSession.fresh()
    let rawDocxID = session.open(docxURL)
    let docxID = try #require(rawDocxID)

    let (store, engine, runtime) = try makeFixture(session: session)
    defer { engine.suspensionTask?.cancel() }

    engine.reconcile()
    #expect(await eventually { engine.nativeFileTabs.ids == [docxID] })

    #expect(engine.navigateCurrentPage(to: webURL))
    #expect(
      await eventually {
        engine.nativeFileTabs.ids.isEmpty && engine.liveTabs.contains(docxID)
      })
    #expect(runtime.openedTabCalls.last?.url == webURL.absoluteString)
    _ = store
  }

  @Test func navigatingFromWebPageToNativeFileTabAndPressingBackReturnsToWebPage() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let docxURL = try makeFile(in: dir, name: "proposal.docx")
    let webURL = try #require(URL(string: "https://example.test/docs"))
    var session = BrowserSession.fresh()
    let rawTabID = session.open(webURL)
    let tabID = try #require(rawTabID)

    let (store, engine, runtime) = try makeFixture(session: session)
    defer { engine.suspensionTask?.cancel() }

    engine.reconcile()
    #expect(await eventually { engine.liveTabs == [tabID] })

    // Simulate a web page that also had prior Chromium back history before navigating to a file.
    engine.tabEngines[tabID, default: .init()].pageCanGoBack = true

    #expect(engine.navigateCurrentPage(to: docxURL))
    #expect(
      await eventually {
        if case .quickLook(let res) = engine.nativeFileTabs.page(tabID)?.state {
          return res.url == docxURL && !engine.liveTabs.contains(tabID)
        }
        return false
      })
    #expect(engine.pages[tabID]?.canGoBack == true)

    // Pressing Back returns cleanly to the earlier web page in Chromium.
    engine.goBack(tabID)
    #expect(
      await eventually {
        engine.nativeFileTabs.ids.isEmpty && engine.liveTabs.contains(tabID)
          && store.session.page(forTabID: tabID)?.tab.url == webURL
      })
    #expect(runtime.openedTabCalls.last?.url == webURL.absoluteString)
  }

  @Test func reloadReloadsFileChangedOnDisk() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let csvURL = try makeFile(in: dir, name: "metrics.csv", data: Data("a,b\n1,2\n".utf8))
    var session = BrowserSession.fresh()
    let rawCsvID = session.open(csvURL)
    let csvID = try #require(rawCsvID)

    let (store, engine, _) = try makeFixture(session: session)
    defer { engine.suspensionTask?.cancel() }

    engine.reconcile()
    #expect(
      await eventually {
        if case .quickLook(let res) = engine.nativeFileTabs.page(csvID)?.state {
          return res.byteCount == 8 && !res.isCSVTruncatedPreview
        }
        return false
      })

    let page = try #require(engine.nativeFileTabs.page(csvID))
    let initialReloadToken = page.reloadToken

    // Replace the file on disk with a larger CSV exceeding the partial-preview banner threshold.
    let updatedSize = FileViewerKind.csvPartialBannerThresholdBytes + 2048
    let handle = try FileHandle(forWritingTo: csvURL)
    try handle.truncate(atOffset: UInt64(updatedSize))
    try handle.close()

    #expect(store.reloadTab(csvID))
    #expect(
      await eventually {
        if case .quickLook(let res) = page.state {
          return res.byteCount == updatedSize && res.isCSVTruncatedPreview
            && page.reloadToken > initialReloadToken
        }
        return false
      })
  }

  // MARK: - AI Agent Goto & Wake Isolation on Native File Tabs

  #if !SHAAR_APPSTORE
    private func makeAgentHostFixture(
      session: BrowserSession
    ) throws -> (
      host: NativeBrowserHost, runtime: AgentTabsRuntime, tabs: AgentTabs, store: BrowserStore,
      cleanup: () -> Void
    ) {
      let root = try makeTempDirectory()
      let runtime = AgentTabsRuntime()
      let workspace = try BrowserWorkspaceStore(
        file: WorkspaceFile(
          url: root.appending(path: "workspace.json"),
          legacySessionURL: root.appending(path: "session.json")),
        initialSession: session)
      let host = NativeBrowserHost(
        events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
        presentation: .hiddenProbe, usesPrimaryWindow: false,
        keyWindow: { [runtime] in runtime.keyWindow })
      host.webKitStores = { WebKitStores { _ in .nonPersistent() } }
      try host.restore()
      let context = try #require(host.contexts.values.first)
      context.engine.nativeFileTabs.resolver = { url in
        await FileViewerKind.resolve(
          url, applyTextSizeLimit: false, defaultAppNameProvider: { _ in "Preview" })
      }
      let inUse = AgentTabUse()
      let tabs = AgentTabs(browser: host, engine: RecordingAgentEngine(), inUse: inUse)
      let cleanup = {
        inUse.endAll()
        host.detach()
        for window in runtime.windows.values { window.close() }
        try? FileManager.default.removeItem(at: root)
      }
      return (host, runtime, tabs, context.store, cleanup)
    }

    @Test func agentGotoFromNativeFileTabSucceedsWithIsolationIntact() async throws {
      let dir = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: dir) }

      let docxURL = try makeFile(in: dir, name: "brief.docx")
      var session = BrowserSession.fresh()
      let rawDocxID = session.open(docxURL)
      let docxID = try #require(rawDocxID)

      let (_, runtime, tabs, store, cleanup) = try makeAgentHostFixture(session: session)
      defer { cleanup() }
      let engine = try #require(store.engine)

      #expect(
        await eventually {
          if case .quickLook = engine.nativeFileTabs.page(docxID)?.state { return true }
          return false
        })

      _ = try await tabs.answer(
        AgentRequest(.goto, ["tab": .string(docxID.uuidString), "url": "https://example.org/"]))

      #expect(engine.nativeFileTabs.page(docxID) == nil)
      #expect(engine.liveTabs.contains(docxID))
      #expect(engine.tabEngines[docxID]?.refusesLocalNetwork == true)
      #expect(
        runtime.navigation[docxID.uuidString] == [
          .open(""), .refuse(true), .navigate("https://example.org/"),
        ])
    }

    @Test func userAddressBarSucceedsAfterAgentTouchesUnmaterializedNativeFileTab() async throws {
      let dir = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: dir) }

      let webURL = try #require(URL(string: "https://front.example/"))
      let docxURL = try makeFile(in: dir, name: "hidden.docx")
      let nextWebURL = try #require(URL(string: "https://example.test/after-agent"))

      var session = BrowserSession.fresh()
      let spaceID = session.selectedSpaceID
      let rawWebID = session.open(webURL)
      let rawDocxID = session.open(docxURL, foreground: false)
      _ = try #require(rawWebID)
      let docxID = try #require(rawDocxID)

      let (_, runtime, tabs, store, cleanup) = try makeAgentHostFixture(session: session)
      defer { cleanup() }
      let engine = try #require(store.engine)

      #expect(!engine.hasPage(docxID))

      // Agent attempts to read the unmaterialized native file tab -> rejected cleanly without
      // leaving `refusesLocalNetwork` stuck on the tab.
      var caughtCode: AgentErrorCode?
      do {
        _ = try await tabs.use(docxID.uuidString, by: nil) { _ in .null }
      } catch let error as AgentError {
        caughtCode = error.code
      }
      #expect(caughtCode == .unsupported)
      #expect(engine.nativeFileTabs.page(docxID) != nil)
      #expect(engine.tabEngines[docxID]?.refusesLocalNetwork != true)

      // The user selects that tab and types an address in the address bar -> succeeds.
      store.session.selectTab(docxID, in: spaceID)
      engine.reconcile()
      #expect(engine.navigateCurrentPage(to: nextWebURL))
      #expect(
        await eventually {
          engine.nativeFileTabs.page(docxID) == nil && engine.liveTabs.contains(docxID)
            && store.session.page(forTabID: docxID)?.tab.url == nextWebURL
        })
      #expect(
        runtime.navigation[docxID.uuidString]?.contains(.open(nextWebURL.absoluteString)) == true)
    }

    @Test func isolatedChromiumTabOpeningDocxRoutesToNativeViewerAndPreservesBackOnTypedURL()
      async throws
    {
      let dir = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: dir) }

      let frontURL = try #require(URL(string: "https://front.example/"))
      let docxURL = try makeFile(in: dir, name: "report.docx")
      let typedURL = try #require(URL(string: "https://example.test/typed"))

      var session = BrowserSession.fresh()
      let rawFrontID = session.open(frontURL)
      let frontID = try #require(rawFrontID)

      let (_, runtime, tabs, store, cleanup) = try makeAgentHostFixture(session: session)
      defer { cleanup() }
      let engine = try #require(store.engine)

      #expect(await eventually { engine.liveTabs.contains(frontID) })

      // Agent isolates the Chromium tab.
      _ = try await tabs.use(frontID.uuidString, by: nil) { _ in .null }
      #expect(engine.tabEngines[frontID]?.refusesLocalNetwork == true)

      // User opens a .docx in that isolated tab -> routes to NativeFileTabs, not navigateIsolatedPage.
      #expect(engine.navigateCurrentPage(to: docxURL))
      #expect(
        await eventually {
          if case .quickLook(let res) = engine.nativeFileTabs.page(frontID)?.state {
            return res.url == docxURL && !engine.liveTabs.contains(frontID)
          }
          return false
        })
      #expect(engine.tabEngines[frontID]?.refusesLocalNetwork == true)
      #expect(engine.tabEngines[frontID]?.earlier == frontURL)
      #expect(engine.pages[frontID]?.canGoBack == true)

      // User types a new web address in the address bar -> leaves NativeFileTabs with isolation
      // intact AND preserves `earlier` so the Back button still works.
      #expect(engine.navigateCurrentPage(to: typedURL))
      #expect(
        await eventually {
          engine.nativeFileTabs.page(frontID) == nil && engine.liveTabs.contains(frontID)
            && store.session.page(forTabID: frontID)?.tab.url == typedURL
        })
      #expect(engine.tabEngines[frontID]?.refusesLocalNetwork == true)
      #expect(engine.tabEngines[frontID]?.earlier == frontURL)
      #expect(engine.canGoBack(frontID, inPage: false))
      #expect(
        runtime.navigation[frontID.uuidString]?.contains(.navigate(typedURL.absoluteString))
          == true)
    }
  #endif
}

private final class SecurityScopeTracker: @unchecked Sendable {
  private let lock = NSLock()
  private var _startedURLs: [URL] = []
  private var _stoppedURLs: [URL] = []

  var startedURLs: [URL] {
    lock.lock()
    defer { lock.unlock() }
    return _startedURLs
  }

  var stoppedURLs: [URL] {
    lock.lock()
    defer { lock.unlock() }
    return _stoppedURLs
  }

  func recordStart(_ url: URL) {
    lock.lock()
    _startedURLs.append(url)
    lock.unlock()
  }

  func recordStop(_ url: URL) {
    lock.lock()
    _stoppedURLs.append(url)
    lock.unlock()
  }
}

private final class NativeFileTabsSpyRuntime: PageRuntimeStandIn {
  struct OpenCall: Equatable {
    let tabID: String
    let profileID: String
    let windowID: String
    let url: String
  }

  var openWindowIDs: Set<String> = []
  var openedTabCalls: [OpenCall] = []
  var openedFileCalls: [OpenCall] = []

  override func isWindowOpenID(_ windowID: String) -> Bool {
    openWindowIDs.contains(windowID)
  }

  override func openTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) throws {
    openedTabCalls.append(
      OpenCall(tabID: tabID, profileID: profileID, windowID: windowID, url: url))
    tabOwners[tabID] = (windowID, profileID)
  }

  override func openFileTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) throws {
    openedFileCalls.append(
      OpenCall(tabID: tabID, profileID: profileID, windowID: windowID, url: url))
    tabOwners[tabID] = (windowID, profileID)
  }

  override func closeTabID(_ tabID: String) {
    let owner = tabOwners.removeValue(forKey: tabID)
    if let windowID = owner?.windowID {
      onTabClosed?(tabID, windowID)
    }
  }

  override func discardTabID(_ tabID: String) {
    let owner = tabOwners.removeValue(forKey: tabID)
    if let windowID = owner?.windowID {
      onTabClosed?(tabID, windowID)
    }
  }
}
