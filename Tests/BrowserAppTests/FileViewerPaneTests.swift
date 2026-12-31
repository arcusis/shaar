// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import Darwin
import Foundation
import Quartz
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct FileViewerPaneTests {
  private func makeTempDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(
      path: "shaar-file-viewer-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.resolvingSymlinksInPath().standardizedFileURL
  }

  private func makeFile(in dir: URL, name: String, data: Data = Data("fixture".utf8)) throws -> URL
  {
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
    windowID: String = "file-viewer-window",
    runtime: FileViewerSpyRuntime = FileViewerSpyRuntime()
  ) throws -> (store: BrowserStore, engine: BrowserEngine, runtime: FileViewerSpyRuntime) {
    runtime.openWindowIDs.insert(windowID)
    let store =
      isPrivate ? BrowserStore(privateSession: session) : BrowserStore(session: session)
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: windowID, store: store,
      presentsNativePanels: false)
    return (store, engine, runtime)
  }

  // MARK: - 1. Shared Viewer Table (Points 1 & 6)

  @Test func sharedViewerTableClassifiesAllViewersAndDropsUnsafeOrNonInlineExtensions() async throws
  {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let chromiumExts = [
      "pdf", "png", "jpg", "jpeg", "webp", "gif",
      "txt", "md", "markdown", "json", "js", "mjs", "css",
      "py", "rb", "php", "pl", "pm",
      "mp4", "mp3", "webm", "mkv", "opus",
    ]
    for ext in chromiumExts {
      let url = try makeFile(in: dir, name: "sample.\(ext)")
      let resolution = await FileViewerKind.resolve(url, defaultAppNameProvider: { _ in "Preview" })
      #expect(resolution.engine == .chromium, "Expected Chromium for .\(ext)")
      #expect(!resolution.isOfficeOrIWork)
    }

    // Active HTML documents NEVER live-preview in Chromium -> message view with Open as tab / Open in app.
    for ext in ["html", "htm"] {
      let url = try makeFile(in: dir, name: "page.\(ext)", data: Data("<h1>Hi</h1>".utf8))
      let resolution = await FileViewerKind.resolve(url, defaultAppNameProvider: { _ in "Safari" })
      #expect(
        resolution.engine == .message(.activeWebDocument), "Expected message view for .\(ext)")
    }

    // XML renders strictly as native plain text, NEVER as a live Chromium page.
    let xmlURL = try makeFile(in: dir, name: "feed.xml", data: Data("<root/>".utf8))
    let xmlRes = await FileViewerKind.resolve(xmlURL, defaultAppNameProvider: { _ in "Xcode" })
    #expect(xmlRes.engine == .plainText)

    // SVG renders via Quick Look, NEVER as a live Chromium page.
    let svgURL = try makeFile(
      in: dir, name: "icon.svg", data: Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8))
    let svgRes = await FileViewerKind.resolve(svgURL, defaultAppNameProvider: { _ in "Preview" })
    #expect(svgRes.engine == .staticImage)
    #expect(!svgRes.isOfficeOrIWork)

    let quickLookOfficeExts = [
      "doc", "docx", "ppt", "pptx", "xls", "xlsx", "pages", "numbers", "key", "csv",
    ]
    for ext in quickLookOfficeExts {
      let url = try makeFile(in: dir, name: "sample.\(ext)")
      let resolution = await FileViewerKind.resolve(url, defaultAppNameProvider: { _ in "Pages" })
      #expect(resolution.engine == .quickLook, "Expected QuickLook for .\(ext)")
      #expect(resolution.isOfficeOrIWork)
    }

    for ext in ["heic", "mov"] {
      let url = try makeFile(in: dir, name: "sample.\(ext)")
      let resolution = await FileViewerKind.resolve(
        url, defaultAppNameProvider: { _ in "QuickTime" })
      #expect(resolution.engine == .quickLook, "Expected QuickLook for .\(ext)")
      #expect(!resolution.isOfficeOrIWork)
    }

    // Non-inline source extensions (Chromium downloads these instead of rendering inline) and
    // unsupported archives must route to message(.unsupported), NEVER Chromium or QuickLook.
    for ext in [
      "ts", "tsx", "toml", "vue", "zig", "env", "yaml", "yml", "swift", "rs", "go", "sh", "sql",
      "zip", "dmg", "bin", "unknownext",
    ] {
      let url = try makeFile(in: dir, name: "sample.\(ext)")
      let resolution = await FileViewerKind.resolve(url, defaultAppNameProvider: { _ in "Archive" })
      #expect(resolution.engine == .message(.unsupported), "Expected message view for .\(ext)")
    }

    let missingURL = dir.appending(path: "does-not-exist.pdf")
    let missing = await FileViewerKind.resolve(missingURL, defaultAppNameProvider: { _ in nil })
    #expect(missing.engine == .message(.missing))
  }

  // MARK: - 2. UTF-8 .ts and Binary MPEG-TS Never Enter Chromium or QuickLook

  @Test func typeScriptAndBinaryTSRouteToMessageNeverQuickLookOrChromiumDownload() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let utf8TS = try makeFile(
      in: dir, name: "index.ts",
      data: Data("export const greeting: string = 'שלום';\n".utf8))
    let utf8Res = await FileViewerKind.resolve(utf8TS, defaultAppNameProvider: { _ in "Xcode" })
    #expect(utf8Res.engine == .message(.unsupported))
    #expect(utf8Res.engine != .quickLook)

    // MPEG-2 transport stream packet (sync byte 0x47 + NUL / invalid UTF-8 bytes)
    var mpegPacket = Data([0x47, 0x40, 0x00, 0x10, 0xFF, 0xFE, 0x00, 0x80])
    mpegPacket.append(Data(repeating: 0x00, count: 180))
    mpegPacket.append(0x47)
    let binaryTS = try makeFile(in: dir, name: "clip.ts", data: mpegPacket)
    let binaryRes = await FileViewerKind.resolve(binaryTS, defaultAppNameProvider: { _ in "VLC" })
    #expect(binaryRes.engine == .message(.unsupported))
    #expect(binaryRes.engine != .quickLook)
  }

  // MARK: - 3. Off-Main-Thread Size Caps & CSV Partial Banner

  @Test func sizeCapsAndCSVBannerEnforcedOffMainThread() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let largeText = try makeSparseFile(
      in: dir, name: "huge.txt", byteCount: FileViewerKind.textSizeLimitBytes + 1)
    let largeTextRes = await FileViewerKind.resolve(largeText, defaultAppNameProvider: { _ in nil })
    #expect(
      largeTextRes.engine
        == .message(
          .tooLarge(
            byteCount: FileViewerKind.textSizeLimitBytes + 1,
            limitBytes: FileViewerKind.textSizeLimitBytes)))

    let largeOffice = try makeSparseFile(
      in: dir, name: "huge.docx", byteCount: FileViewerKind.officeSizeLimitBytes + 1)
    let largeOfficeRes = await FileViewerKind.resolve(
      largeOffice, defaultAppNameProvider: { _ in "Word" })
    #expect(
      largeOfficeRes.engine
        == .message(
          .tooLarge(
            byteCount: FileViewerKind.officeSizeLimitBytes + 1,
            limitBytes: FileViewerKind.officeSizeLimitBytes)))

    let largeCSV = try makeSparseFile(
      in: dir, name: "table.csv", byteCount: FileViewerKind.csvPartialBannerThresholdBytes + 1024)
    let largeCSVRes = await FileViewerKind.resolve(
      largeCSV, defaultAppNameProvider: { _ in "Numbers" })
    #expect(largeCSVRes.engine == .quickLook)
    #expect(largeCSVRes.isCSVTruncatedPreview)

    let smallCSV = try makeFile(in: dir, name: "small.csv", data: Data("a,b\n1,2\n".utf8))
    let smallCSVRes = await FileViewerKind.resolve(
      smallCSV, defaultAppNameProvider: { _ in "Numbers" })
    #expect(smallCSVRes.engine == .quickLook)
    #expect(!smallCSVRes.isCSVTruncatedPreview)
  }

  // MARK: - 4. 30 Rapid Arrow Switches -> Max 1 Preview, 0 Orphans, Never Selected

  @Test func thirtyRapidArrowSwitchesLeaveOnePreviewAndZeroOrphans() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    var session = BrowserSession.fresh()
    let webURL = try #require(URL(string: "https://example.test/page"))
    let rawNormalTabID = session.open(webURL)
    let normalTabID = try #require(rawNormalTabID)
    let profileID = session.selectedSpace.profileID

    let (store, engine, runtime) = try makeFixture(session: session)
    defer {
      engine.fileViewerPane.close()
      engine.suspensionTask?.cancel()
    }

    engine.reconcile()
    #expect(await eventually { engine.liveTabs.contains(normalTabID) })

    var items: [FileViewerItem] = []
    for index in 0...30 {
      let ext = index.isMultiple(of: 2) ? "md" : "txt"
      let file = try makeFile(in: dir, name: "doc-\(index).\(ext)")
      items.append(
        FileViewerItem(
          id: "item-\(index)", url: file, profileID: profileID, downloadsDirectory: dir))
    }

    engine.fileViewerPane.open(items[0], in: items)
    for _ in 0..<30 {
      #expect(engine.fileViewerPane.step(1))
    }

    #expect(
      await eventually {
        if case .chromium(let item, _, _) = engine.fileViewerPane.state {
          return item.id == "item-30"
        }
        return false
      })

    let activeID = try #require(engine.fileViewerPane.activePreviewTabID)
    #expect(engine.fileViewerPane.currentIndex == 30)
    // Only the 1 active preview tab + 1 normal tab should exist in runtime.
    let livePreviewIDs = runtime.openedFileCalls.map(\.tabID).filter {
      runtime.windowID(forTabID: $0) != nil
    }
    #expect(livePreviewIDs == [activeID.uuidString])
    // Preview tab is NEVER in BrowserStore.session or BrowserEngine.liveTabs.
    #expect(!engine.liveTabs.contains(activeID))
    #expect(store.session.page(forTabID: activeID) == nil)
    // Preview tab is NEVER activated in Chromium's tab strip.
    #expect(!runtime.activatedTabIDs.contains(activeID.uuidString))

    // Closing the pane leaves 0 preview handles and empties closingPreviewTabIDs (no leak).
    engine.fileViewerPane.close()
    let remainingPreviews = runtime.openedFileCalls.map(\.tabID).filter {
      runtime.windowID(forTabID: $0) != nil
    }
    #expect(remainingPreviews.isEmpty)
    #expect(engine.fileViewerPane.closingPreviewTabIDs.isEmpty)
  }

  // MARK: - 5. Explicit previewTabID Event Routing

  @Test func previewTabRoutesDialogsPermissionsFullscreenPiPPrintCrashLinksAndLastNormalTab()
    async throws
  {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    var session = BrowserSession.fresh()
    let webURL = try #require(URL(string: "https://example.test/main"))
    let rawNormalTabID = session.open(webURL)
    let normalTabID = try #require(rawNormalTabID)
    let profileID = session.selectedSpace.profileID
    let txtURL = try makeFile(in: dir, name: "preview.txt", data: Data("Hello preview".utf8))

    let (store, engine, runtime) = try makeFixture(session: session)
    defer {
      engine.fileViewerPane.close()
      engine.suspensionTask?.cancel()
    }

    engine.reconcile()
    #expect(await eventually { engine.liveTabs.contains(normalTabID) })

    let item = FileViewerItem(
      id: "preview-1", url: txtURL, profileID: profileID, downloadsDirectory: dir)
    engine.fileViewerPane.open(item, in: [item])
    #expect(await eventually { engine.fileViewerPane.activePreviewTabID != nil })
    let previewID = try #require(engine.fileViewerPane.activePreviewTabID)

    // JS alert -> dismissed (accepted: false), beforeUnload -> allowed (accepted: true)
    // using the real engine `dialogType` payload key.
    runtime.onJavaScriptDialogRequest?([
      "id": "js-alert-1", "windowID": engine.windowID, "tabID": previewID.uuidString,
      "profileID": profileID.uuidString, "dialogType": "alert", "message": "hi",
    ])
    runtime.onJavaScriptDialogRequest?([
      "id": "js-leave-1", "windowID": engine.windowID, "tabID": previewID.uuidString,
      "profileID": profileID.uuidString, "dialogType": "beforeUnload", "message": "",
    ])
    #expect(runtime.resolvedDialogs["js-alert-1"] == false)
    #expect(runtime.resolvedDialogs["js-leave-1"] == true)
    #expect(store.sheet == nil)

    // Website permission -> dismissed (.dismiss, never persisted .block), never queued on store.
    runtime.onWebsiteMediaRequest?([
      "id": "perm-1", "windowID": engine.windowID, "tabID": previewID.uuidString,
      "profileID": profileID.uuidString, "origin": "file://", "kinds": ["camera"],
    ])
    #expect(runtime.resolvedMediaDecisions["perm-1"] == "dismiss")
    #expect(store.websitePermissionRequests.isEmpty)

    // Print -> refused cleanly (never auto-accepted silently).
    runtime.onPrintRequest?([
      "id": "print-1", "windowID": engine.windowID, "tabID": previewID.uuidString,
      "profileID": profileID.uuidString,
    ])
    #expect(runtime.resolvedPrints["print-1"] == false)

    // Fullscreen video -> tracked and exitable.
    runtime.onTabFullscreenChanged?(previewID.uuidString, true)
    #expect(engine.fileViewerPane.isPreviewFullscreen)
    engine.fileViewerPane.exitPreviewFullscreen()
    #expect(!engine.fileViewerPane.isPreviewFullscreen)
    #expect(runtime.exitedFullscreenTabIDs.contains(previewID.uuidString))

    // Floating video (PiP) -> tracked.
    runtime.onPictureInPictureChanged?(previewID.uuidString, true)
    #expect(engine.fileViewerPane.isPictureInPictureActive)

    // Accidental activation of previewTabID -> immediately restores normalTabID.
    runtime.activatedTabIDs.removeAll()
    runtime.onTabActivated?(previewID.uuidString, profileID.uuidString)
    #expect(runtime.activatedTabIDs.last == normalTabID.uuidString)

    // window.open / website link from preview -> opens as a normal tab in store.
    let childID = UUID()
    runtime.tabOwners[childID.uuidString] = (engine.windowID, profileID.uuidString)
    runtime.onNewTab?(
      childID.uuidString, profileID.uuidString, "https://example.test/from-preview",
      previewID.uuidString, true)
    #expect(store.session.page(forTabID: childID) != nil)

    // Renderer crash -> .crashed state, Retry re-opens a fresh preview tab.
    runtime.onRendererGone?(previewID.uuidString, profileID.uuidString, "crashed", 11)
    if case .crashed = engine.fileViewerPane.state {
      // expected
    } else {
      Issue.record("Expected crashed state after onRendererGone")
    }
    engine.fileViewerPane.retryCurrentFile()
    #expect(
      await eventually {
        engine.fileViewerPane.activePreviewTabID != nil
          && engine.fileViewerPane.activePreviewTabID != previewID
      })

    // Closing the last normal tabs of the profile closes the preview pane too.
    store.closeTab(childID)
    store.closeTab(normalTabID)
    engine.reconcile()
    #expect(!engine.fileViewerPane.isOpen)
    #expect(engine.fileViewerPane.activePreviewTabID == nil)
  }

  // MARK: - 6. Private Window Guard

  @Test func privateWindowRefusesFileViewerPane() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let pdfURL = try makeFile(in: dir, name: "secret.pdf")
    let (store, engine, runtime) = try makeFixture(isPrivate: true)
    defer { engine.suspensionTask?.cancel() }

    let item = FileViewerItem(
      id: "priv-1", url: pdfURL, profileID: UUID(), downloadsDirectory: dir)
    engine.fileViewerPane.open(item, in: [item])
    #expect(!engine.fileViewerPane.isOpen)
    #expect(runtime.openedFileCalls.isEmpty)
    _ = store
  }

  // MARK: - 7. Security-Scoped Bookmark Release & Open As Tab

  @Test func securityScopedBookmarkReleasedOnCloseAndOpenAsTab() async throws {
    let downloadsDir = try makeTempDirectory()
    let outsideDir = try makeTempDirectory()
    defer {
      try? FileManager.default.removeItem(at: downloadsDir)
      try? FileManager.default.removeItem(at: outsideDir)
    }

    let outsideFile = try makeFile(in: outsideDir, name: "outside.txt")
    final class ScopeRecorder: @unchecked Sendable {
      private let lock = NSLock()
      private var _started: [URL] = []
      private var _stopped: [URL] = []

      func recordStart(_ url: URL) {
        lock.lock()
        _started.append(url)
        lock.unlock()
      }

      func recordStop(_ url: URL) {
        lock.lock()
        _stopped.append(url)
        lock.unlock()
      }

      var started: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return _started
      }

      var stopped: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return _stopped
      }
    }

    let recorder = ScopeRecorder()
    let bookmarking = FileBookmarking(
      make: { _ in Data("bm".utf8) },
      resolve: { _ in ResolvedFileBookmark(url: outsideFile, isStale: false) },
      startAccess: { url in
        recorder.recordStart(url)
        return true
      },
      stopAccess: { url in
        recorder.recordStop(url)
      })

    var session = BrowserSession.fresh()
    let webURL = try #require(URL(string: "https://example.test/home"))
    _ = session.open(webURL)
    let profileID = session.selectedSpace.profileID
    let (store, engine, _) = try makeFixture(session: session)
    defer { engine.suspensionTask?.cancel() }

    let controller = FileViewerPaneController(engine: engine, bookmarking: bookmarking)
    let item = FileViewerItem(
      id: "outside-1", url: outsideFile, profileID: profileID,
      downloadsDirectory: downloadsDir, securityScopedBookmark: Data("bm".utf8))
    controller.open(item, in: [item])
    #expect(await eventually { controller.activePreviewTabID != nil })
    #expect(controller.heldSecurityScopeCount == 1)
    #expect(recorder.started == [outsideFile])

    // "Open as tab" opens a fresh file:// tab and closes the preview + releases bookmark.
    let openedTabID = controller.openCurrentAsTab()
    #expect(openedTabID != nil)
    #expect(!controller.isOpen)
    #expect(controller.heldSecurityScopeCount == 0)
    #expect(recorder.stopped == [outsideFile])
    #expect(store.session.selectedPage?.tab.id == openedTabID)
    #expect(store.session.selectedPage?.tab.url == outsideFile)
  }

  // MARK: - 8. QuickLook autostarts == false & Unified Cmd+F Routing via window.firstResponder

  @Test func commandFRoutesToPaneOnlyWhenFirstResponderIsInsidePaneAndNeverClosesOpenFile()
    async throws
  {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let pdfURL = try makeFile(in: dir, name: "doc.pdf", data: Data("%PDF-1.4\n%%EOF\n".utf8))
    let txtURL = try makeFile(in: dir, name: "notes.txt", data: Data("hello".utf8))
    let xmlURL = try makeFile(in: dir, name: "feed.xml", data: Data("<root/>".utf8))
    let docxURL = try makeFile(in: dir, name: "report.docx")

    let preview = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
    preview.autostarts = false
    preview.shouldCloseWithWindow = false
    #expect(preview.autostarts == false)

    // Offscreen non-visible window with real NSView hierarchy:
    // - paneHostView containing an embedded focusable viewer NSView (like Chromium PDF / QLPreviewView)
    // - sibling searchField outside paneHostView (like Library search field)
    // - sibling pageView outside paneHostView (like the web page)
    let window = NSWindow(
      contentRect: NSRect(x: -20000, y: -20000, width: 800, height: 600),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    let rootView = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    let paneHostView = NSView(frame: NSRect(x: 200, y: 0, width: 300, height: 600))
    let embeddedViewerView = FocusableTestView(frame: NSRect(x: 0, y: 0, width: 300, height: 500))
    let librarySearchField = NSTextField(frame: NSRect(x: 10, y: 550, width: 180, height: 24))
    let pageView = FocusableTestView(frame: NSRect(x: 500, y: 0, width: 300, height: 600))
    paneHostView.addSubview(embeddedViewerView)
    rootView.addSubview(librarySearchField)
    rootView.addSubview(paneHostView)
    rootView.addSubview(pageView)
    window.contentView = rootView
    defer {
      window.contentView = nil
      window.close()
    }

    var session = BrowserSession.fresh()
    _ = session.open(try #require(URL(string: "https://example.test/")))
    let profileID = session.selectedSpace.profileID
    let (store, engine, _) = try makeFixture(session: session)
    engine.fileViewerPane.hostView = paneHostView
    defer {
      engine.fileViewerPane.hostView = nil
      engine.fileViewerPane.close()
      engine.suspensionTask?.cancel()
    }

    #expect(store.showLibraryDrawer(.downloads))

    // Real embedded NSView inside the pane as firstResponder: Cmd+F stays in pane for PDF, text,
    // xml, and docx and never closes the open file.
    let cases: [(String, URL)] = [
      ("cmdf-pdf", pdfURL),
      ("cmdf-txt", txtURL),
      ("cmdf-xml", xmlURL),
      ("cmdf-docx", docxURL),
    ]
    for (id, url) in cases {
      let item = FileViewerItem(
        id: id, url: url, profileID: profileID, downloadsDirectory: dir)
      engine.fileViewerPane.open(item, in: [item])
      #expect(
        await eventually {
          engine.fileViewerPane.state.item?.id == id
            && {
              if case .loading = engine.fileViewerPane.state { return false }
              return true
            }()
        })
      #expect(window.makeFirstResponder(embeddedViewerView))
      #expect(engine.fileViewerPane.hasKeyboardFocus())
      #expect(!engine.fileViewerPane.showFindUnavailableNotice)
      store.showPageFind()
      #expect(engine.fileViewerPane.isOpen, "Expected pane to stay open on Cmd+F for \(id)")
      #expect(store.pageFind == nil, "Expected pageFind not to open when pane is focused for \(id)")
      #expect(
        engine.fileViewerPane.showFindUnavailableNotice,
        "Expected find notice banner when pane is focused for \(id)")
    }

    // Focus in Library search field (outside paneHostView): pane does not intercept Cmd+F.
    let pdfItem = FileViewerItem(
      id: "cmdf-search-field", url: pdfURL, profileID: profileID, downloadsDirectory: dir)
    engine.fileViewerPane.open(pdfItem, in: [pdfItem])
    #expect(await eventually { engine.fileViewerPane.activePreviewTabID != nil })
    #expect(window.makeFirstResponder(librarySearchField))
    #expect(!engine.fileViewerPane.hasKeyboardFocus())
    store.showPageFind()
    #expect(!engine.fileViewerPane.showFindUnavailableNotice)
    #expect(store.pageFind != nil)

    // Focus in page (outside paneHostView): Cmd+F opens pageFind normally.
    store.dismissPageFind()
    store.closeLibraryDrawer()
    #expect(window.makeFirstResponder(pageView))
    #expect(!engine.fileViewerPane.hasKeyboardFocus())
    store.showPageFind()
    #expect(store.pageFind != nil)
    #expect(!engine.fileViewerPane.showFindUnavailableNotice)
  }

  @Test func cmdFRoutesToInspectorThenFileViewerPaneThenPageFindWhenBothAreOpen() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let pdfURL = dir.appending(path: "notes.pdf")
    try Data("%PDF-1.4\n".utf8).write(to: pdfURL)

    let window = NSWindow(
      contentRect: NSRect(x: -20000, y: -20000, width: 1100, height: 600),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    let rootView = NSView(frame: NSRect(x: 0, y: 0, width: 1100, height: 600))
    let paneHostView = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 600))
    let embeddedViewerView = FocusableTestView(frame: NSRect(x: 0, y: 0, width: 300, height: 500))
    let pageView = FocusableTestView(frame: NSRect(x: 300, y: 0, width: 460, height: 600))
    let inspectorHostView = NSView(frame: NSRect(x: 760, y: 0, width: 340, height: 600))
    let inspectorInnerView = FocusableTestView(frame: NSRect(x: 10, y: 10, width: 200, height: 40))
    paneHostView.addSubview(embeddedViewerView)
    inspectorHostView.addSubview(inspectorInnerView)
    rootView.addSubview(paneHostView)
    rootView.addSubview(pageView)
    rootView.addSubview(inspectorHostView)
    window.contentView = rootView
    defer {
      window.contentView = nil
      window.close()
    }

    var session = BrowserSession.fresh()
    let tabURL = try #require(URL(string: "https://example.test/"))
    let openedTabID = session.open(tabURL)
    let tabID = try #require(openedTabID)
    let profileID = session.selectedSpace.profileID
    let (store, engine, _) = try makeFixture(session: session)
    engine.fileViewerPane.hostView = paneHostView

    let inspector = InspectorModel(
      target: .init(tabID: tabID, profileID: profileID, url: tabURL),
      engine: nil)
    inspector.open()
    inspector.presentation.hostView = inspectorHostView
    engine.inspectors[tabID] = inspector
    defer {
      inspector.presentation.hostView = nil
      inspector.close()
      engine.inspectors.removeValue(forKey: tabID)
      engine.fileViewerPane.hostView = nil
      engine.fileViewerPane.close()
      engine.suspensionTask?.cancel()
    }

    #expect(store.showLibraryDrawer(.downloads))
    let pdfItem = FileViewerItem(
      id: "combined-cmdf-pdf", url: pdfURL, profileID: profileID, downloadsDirectory: dir)
    engine.fileViewerPane.open(pdfItem, in: [pdfItem])
    #expect(await eventually { engine.fileViewerPane.activePreviewTabID != nil })
    #expect(inspector.isOpen)
    #expect(engine.fileViewerPane.isOpen)

    // 1. Focus inside Inspector -> Cmd+F routes to Inspector search first.
    let nonceBefore = inspector.presentation.searchFocusNonce
    #expect(window.makeFirstResponder(inspectorInnerView))
    store.showPageFind()
    #expect(inspector.presentation.searchFocusNonce == nonceBefore + 1)
    #expect(!engine.fileViewerPane.showFindUnavailableNotice)
    #expect(store.pageFind == nil)

    // 2. Focus inside File Viewer Pane -> Cmd+F routes to the pane.
    #expect(window.makeFirstResponder(embeddedViewerView))
    store.showPageFind()
    #expect(engine.fileViewerPane.showFindUnavailableNotice)
    #expect(engine.fileViewerPane.isOpen)
    #expect(inspector.presentation.searchFocusNonce == nonceBefore + 1)
    #expect(store.pageFind == nil)

    // 3. Focus in the web page while BOTH Inspector and File Viewer Pane remain open -> opens Page Find.
    engine.fileViewerPane.showFindUnavailableNotice = false
    #expect(window.makeFirstResponder(pageView))
    store.showPageFind()
    #expect(store.pageFind != nil)
    #expect(inspector.presentation.searchFocusNonce == nonceBefore + 1)
    #expect(!engine.fileViewerPane.showFindUnavailableNotice)
  }

  // MARK: - 9. Zero Network Requests & Zero Script Execution (.html, .svg, .xml, .md, .pdf, .docx)

  @Test func onlyTheExactLocalhostRadarRequestIsExcluded() throws {
    let server = try LocalHTTPRequestCounter()
    defer { server.stop() }
    let radar = "GET / HTTP/1.1\r\nHost: localhost:\(server.port)\r\nConnection: close\r\n\r\n"
    server.record(Data(radar.utf8))
    #expect(server.unexpectedConnections.isEmpty)

    for other in [
      radar.replacingOccurrences(of: "GET / ", with: "GET /html-img "),
      radar.replacingOccurrences(of: "localhost:", with: "127.0.0.1:"),
      radar.replacingOccurrences(of: "\(server.port)", with: "0"),
      radar.replacingOccurrences(of: "Connection:", with: "Accept: */*\r\nConnection:"),
      String(radar.dropLast()), radar + "extra", "",
    ] {
      let before = server.unexpectedConnections.count
      server.record(Data(other.utf8))
      #expect(server.unexpectedConnections.count == before + 1)
    }
    #expect(server.unexpectedConnections.last == .empty)
  }

  @Test func aRequestForAPreviewResourceIsCounted() async throws {
    let server = try LocalHTTPRequestCounter()
    defer { server.stop() }
    let url = try #require(URL(string: "http://127.0.0.1:\(server.port)/html-img"))
    _ = try await URLSession.shared.data(from: url)
    #expect(server.unexpectedConnections == [.request])
  }

  @Test func previewsWithScriptsAndLoopbackLinksMakeZeroNetworkRequests() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let server = try LocalHTTPRequestCounter()
    defer { server.stop() }
    let baseURL = "http://127.0.0.1:\(server.port)"

    let htmlURL = try makeFile(
      in: dir, name: "active.html",
      data: Data(
        """
        <!doctype html><html><body>
        <script>fetch('\(baseURL)/html-script');</script>
        <img src="\(baseURL)/html-img">
        <a href="\(baseURL)/html-link">link</a>
        </body></html>
        """.utf8))

    let svgURL = try makeFile(
      in: dir, name: "vector.svg",
      data: Data(
        """
        <svg xmlns="http://www.w3.org/2000/svg" width="120" height="80">
          <script>fetch('\(baseURL)/svg-script');</script>
          <image href="\(baseURL)/svg-img" width="10" height="10"/>
          <rect width="120" height="80" fill="#336699"/>
        </svg>
        """.utf8))

    let xmlURL = try makeFile(
      in: dir, name: "data.xml",
      data: Data(
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <root xmlns:h="http://www.w3.org/1999/xhtml">
          <h:script>fetch('\(baseURL)/xml-script');</h:script>
          <h:img src="\(baseURL)/xml-img"/>
        </root>
        """.utf8))

    let mdURL = try makeFile(
      in: dir, name: "notes.md",
      data: Data(
        """
        # Notes
        <script>fetch('\(baseURL)/md-script');</script>
        ![img](\(baseURL)/md-img)
        [link](\(baseURL)/md-link)
        """.utf8))

    let pdfURL = try makeMinimalPDFWithScriptAndLink(
      in: dir, scriptURL: "\(baseURL)/pdf-script", linkURL: "\(baseURL)/pdf-link")

    var session = BrowserSession.fresh()
    _ = session.open(try #require(URL(string: "https://example.test/")))
    let profileID = session.selectedSpace.profileID
    let (store, engine, runtime) = try makeFixture(session: session)
    defer {
      engine.fileViewerPane.close()
      engine.suspensionTask?.cancel()
    }

    // 1) .html -> message(.activeWebDocument), NEVER Chromium.
    let htmlItem = FileViewerItem(
      id: "sec-html", url: htmlURL, profileID: profileID, downloadsDirectory: dir)
    engine.fileViewerPane.open(htmlItem, in: [htmlItem])
    #expect(
      await eventually {
        if case .message(_, let res) = engine.fileViewerPane.state {
          return res.engine == .message(.activeWebDocument)
        }
        return false
      })
    #expect(runtime.openedFileCalls.isEmpty)
    #expect(engine.fileViewerPane.canOpenCurrentAsTab)

    // 2) .svg -> offline static NSImage preview (NEVER Chromium or Quick Look).
    let svgItem = FileViewerItem(
      id: "sec-svg", url: svgURL, profileID: profileID, downloadsDirectory: dir)
    engine.fileViewerPane.open(svgItem, in: [svgItem])
    #expect(
      await eventually {
        if case .staticImage(_, let image, _) = engine.fileViewerPane.state {
          return image.size.width > 0 && image.size.height > 0
        }
        return false
      })
    if case .staticImage(_, let image, _) = engine.fileViewerPane.state,
      let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 120, pixelsHigh: 80, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)
    {
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
      image.draw(in: NSRect(x: 0, y: 0, width: 120, height: 80))
      NSGraphicsContext.restoreGraphicsState()
    }
    #expect(runtime.openedFileCalls.isEmpty)

    // 3) .xml -> native plainText, NEVER Chromium.
    let xmlItem = FileViewerItem(
      id: "sec-xml", url: xmlURL, profileID: profileID, downloadsDirectory: dir)
    engine.fileViewerPane.open(xmlItem, in: [xmlItem])
    #expect(
      await eventually {
        if case .plainText(_, let text, _) = engine.fileViewerPane.state {
          return text.contains("xml-script")
        }
        return false
      })
    #expect(runtime.openedFileCalls.isEmpty)

    // 4) .md -> Chromium (served as text/plain) + offscreen QLPreviewView sanity.
    let mdItem = FileViewerItem(
      id: "sec-md", url: mdURL, profileID: profileID, downloadsDirectory: dir)
    engine.fileViewerPane.open(mdItem, in: [mdItem])
    #expect(
      await eventually {
        if case .chromium(let item, _, _) = engine.fileViewerPane.state {
          return item.id == "sec-md"
        }
        return false
      })
    try await renderOffscreenQuickLookAndWaitUntilLoaded(url: mdURL)

    // 5) .pdf -> Chromium (PDFium) + offscreen QLPreviewView sanity.
    let pdfItem = FileViewerItem(
      id: "sec-pdf", url: pdfURL, profileID: profileID, downloadsDirectory: dir)
    engine.fileViewerPane.open(pdfItem, in: [pdfItem])
    #expect(
      await eventually {
        if case .chromium(let item, _, _) = engine.fileViewerPane.state {
          return item.id == "sec-pdf"
        }
        return false
      })
    try await renderOffscreenQuickLookAndWaitUntilLoaded(url: pdfURL)

    #expect(server.unexpectedConnections.isEmpty)
    _ = store
  }

  @Test func docxWithLinkedRemoteImageWaitsForQuickLookLoadAndMakesZeroNetworkRequests()
    async throws
  {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let server = try LocalHTTPRequestCounter()
    defer { server.stop() }

    let docxURL = try makeMinimalDocxWithRemoteImage(
      in: dir, remoteImageURL: "http://127.0.0.1:\(server.port)/linked-image.png")
    let resolution = await FileViewerKind.resolve(docxURL, defaultAppNameProvider: { _ in "Word" })
    #expect(resolution.engine == .quickLook)
    #expect(resolution.isOfficeOrIWork)

    try await renderOffscreenQuickLookAndWaitUntilLoaded(url: docxURL)
    #expect(server.unexpectedConnections.isEmpty)
  }

  // MARK: - 10. Crash & Retry 5 Times Leaves Exact Same Tab Count (Point 2)

  @Test func crashAndRetryFiveTimesNeverLeaksTabsInRuntime() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    var session = BrowserSession.fresh()
    let rawNormalTabID = session.open(try #require(URL(string: "https://example.test/main")))
    let normalTabID = try #require(rawNormalTabID)
    let profileID = session.selectedSpace.profileID
    let pdfURL = try makeFile(in: dir, name: "report.pdf", data: Data("%PDF-1.4\n%%EOF\n".utf8))

    let (store, engine, runtime) = try makeFixture(session: session)
    defer {
      engine.fileViewerPane.close()
      engine.suspensionTask?.cancel()
    }

    engine.reconcile()
    #expect(await eventually { engine.liveTabs.contains(normalTabID) })
    let baselineTabCount = runtime.tabOwners.count
    #expect(baselineTabCount == 1)

    let item = FileViewerItem(
      id: "crash-pdf", url: pdfURL, profileID: profileID, downloadsDirectory: dir)
    engine.fileViewerPane.open(item, in: [item])
    #expect(await eventually { engine.fileViewerPane.activePreviewTabID != nil })
    #expect(runtime.tabOwners.count == baselineTabCount + 1)

    for _ in 0..<5 {
      let crashedTabID = try #require(engine.fileViewerPane.activePreviewTabID)
      runtime.onRendererGone?(crashedTabID.uuidString, profileID.uuidString, "crashed", 11)

      // Crashed tab MUST be discarded immediately so it does not leak in Chromium.
      #expect(runtime.tabOwners[crashedTabID.uuidString] == nil)
      #expect(runtime.tabOwners.count == baselineTabCount)
      if case .crashed = engine.fileViewerPane.state {
        // expected
      } else {
        Issue.record("Expected .crashed state after renderer gone")
      }

      engine.fileViewerPane.retryCurrentFile()
      #expect(
        await eventually {
          engine.fileViewerPane.activePreviewTabID != nil
            && engine.fileViewerPane.activePreviewTabID != crashedTabID
        })
      #expect(runtime.tabOwners.count == baselineTabCount + 1)
    }

    engine.fileViewerPane.close()
    #expect(runtime.tabOwners.count == baselineTabCount)
    _ = store
  }

  // MARK: - 11. Hidden But Running & Narrow Window Opens As Tab (Point 3)

  @Test func hiddenPaneClosesImmediatelyAndNarrowWindowClickOpensAsTab() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    var session = BrowserSession.fresh()
    let rawNormalTabID = session.open(try #require(URL(string: "https://example.test/video")))
    let normalTabID = try #require(rawNormalTabID)
    let profileID = session.selectedSpace.profileID
    let mp4URL = try makeFile(in: dir, name: "clip.mp4")

    let (store, engine, runtime) = try makeFixture(session: session)
    defer {
      engine.fileViewerPane.close()
      engine.suspensionTask?.cancel()
    }

    engine.reconcile()
    #expect(await eventually { engine.liveTabs.contains(normalTabID) })

    let item = FileViewerItem(
      id: "clip-1", url: mp4URL, profileID: profileID, downloadsDirectory: dir)

    // 1) Pane open -> window narrows (paneWidth == 0) -> closes immediately so media stops.
    engine.fileViewerPane.open(item, in: [item])
    #expect(await eventually { engine.fileViewerPane.activePreviewTabID != nil })
    let previewID = try #require(engine.fileViewerPane.activePreviewTabID)
    engine.fileViewerPane.updateHostVisibility(canFit: false, isVisible: false)
    #expect(!engine.fileViewerPane.isOpen)
    #expect(engine.fileViewerPane.activePreviewTabID == nil)
    #expect(runtime.tabOwners[previewID.uuidString] == nil)

    // 2) While narrow (`canFitInWindow == false`):
    // - tab-eligible types (.mp4) open as a tab,
    // - Quick Look types (.docx) open in their default app,
    // - everything else (.command, .sh, .pkg, .zip, extensionless) is revealed in Finder, NEVER
    //   executed via openInDefaultAppHandler!
    var openedInAppURLs: [URL] = []
    var revealedInFinderURLs: [URL] = []
    engine.fileViewerPane.openInDefaultAppHandler = { url in
      openedInAppURLs.append(url)
      return true
    }
    engine.fileViewerPane.revealInFinderHandler = { url in
      revealedInFinderURLs.append(url)
    }

    let tabsBefore = store.session.selectedSpace.tabs.count
    engine.fileViewerPane.open(item, in: [item])
    #expect(!engine.fileViewerPane.isOpen)
    #expect(engine.fileViewerPane.activePreviewTabID == nil)
    #expect(store.session.selectedSpace.tabs.count == tabsBefore + 1)
    #expect(store.session.selectedPage?.tab.url == mp4URL)
    #expect(openedInAppURLs.isEmpty)
    #expect(revealedInFinderURLs.isEmpty)

    let docxURL = try makeFile(in: dir, name: "brief.docx")
    let docxItem = FileViewerItem(
      id: "narrow-docx", url: docxURL, profileID: profileID, downloadsDirectory: dir)
    let tabsAfterMP4 = store.session.selectedSpace.tabs.count
    engine.fileViewerPane.open(docxItem, in: [docxItem])
    #expect(!engine.fileViewerPane.isOpen)
    #expect(store.session.selectedSpace.tabs.count == tabsAfterMP4)
    #expect(openedInAppURLs == [docxURL])
    #expect(revealedInFinderURLs.isEmpty)

    openedInAppURLs.removeAll()
    let revealNames = ["run.command", "install.sh", "setup.pkg", "bundle.zip", "README"]
    var expectedRevealed: [URL] = []
    for name in revealNames {
      let url = try makeFile(in: dir, name: name)
      expectedRevealed.append(url)
      let revealItem = FileViewerItem(
        id: "narrow-\(name)", url: url, profileID: profileID, downloadsDirectory: dir)
      engine.fileViewerPane.open(revealItem, in: [revealItem])
    }
    #expect(!engine.fileViewerPane.isOpen)
    #expect(store.session.selectedSpace.tabs.count == tabsAfterMP4)
    #expect(openedInAppURLs.isEmpty)
    #expect(revealedInFinderURLs == expectedRevealed)

    // 3) Re-enable wide window; entering HTML fullscreen closes the preview immediately.
    engine.fileViewerPane.updateHostVisibility(canFit: true, isVisible: true)
    store.session.selectTab(normalTabID, in: store.session.selectedSpaceID)
    engine.fileViewerPane.open(item, in: [item])
    #expect(await eventually { engine.fileViewerPane.activePreviewTabID != nil })
    store.receiveHTMLFullscreen(normalTabID, active: true)
    #expect(!engine.fileViewerPane.isOpen)
    #expect(engine.fileViewerPane.activePreviewTabID == nil)

    // 4) Library dismissal closes the preview immediately.
    store.receiveHTMLFullscreen(normalTabID, active: false)
    _ = store.showLibraryDrawer(.downloads)
    engine.fileViewerPane.open(item, in: [item])
    #expect(await eventually { engine.fileViewerPane.activePreviewTabID != nil })
    store.closeLibraryDrawer()
    #expect(!engine.fileViewerPane.isOpen)
    #expect(engine.fileViewerPane.activePreviewTabID == nil)
  }

  // MARK: - 12. Hide "Open as tab" for Quick Look Files in #4601 (Point 4)

  @Test func openAsTabIsHiddenForQuickLookFilesAndEnabledForChromiumAndHTML() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    var session = BrowserSession.fresh()
    _ = session.open(try #require(URL(string: "https://example.test/")))
    let profileID = session.selectedSpace.profileID
    let (store, engine, _) = try makeFixture(session: session)
    defer {
      engine.fileViewerPane.close()
      engine.suspensionTask?.cancel()
    }

    for ext in ["docx", "pages", "csv", "heic", "mov"] {
      let url = try makeFile(in: dir, name: "file.\(ext)")
      let item = FileViewerItem(
        id: "ql-\(ext)", url: url, profileID: profileID, downloadsDirectory: dir)
      engine.fileViewerPane.open(item, in: [item])
      #expect(
        await eventually {
          if case .quickLook = engine.fileViewerPane.state { return true }
          return false
        })
      #expect(!engine.fileViewerPane.canOpenCurrentAsTab, "Expected Open as tab hidden for .\(ext)")
      #expect(engine.fileViewerPane.openCurrentAsTab() == nil)
      #expect(engine.fileViewerPane.isOpen)
    }

    let htmlURL = try makeFile(in: dir, name: "page.html", data: Data("<p>ok</p>".utf8))
    let htmlItem = FileViewerItem(
      id: "html-tab", url: htmlURL, profileID: profileID, downloadsDirectory: dir)
    engine.fileViewerPane.open(htmlItem, in: [htmlItem])
    #expect(
      await eventually {
        if case .message(_, let res) = engine.fileViewerPane.state {
          return res.engine == .message(.activeWebDocument)
        }
        return false
      })
    #expect(engine.fileViewerPane.canOpenCurrentAsTab)
    let tabID = engine.fileViewerPane.openCurrentAsTab()
    #expect(tabID != nil)
    #expect(!engine.fileViewerPane.isOpen)
    #expect(store.session.selectedPage?.tab.url == htmlURL)
  }

  // MARK: - 13. Keyboard Focus & No Visibility/PiP Churn on Preview Open (Point 7)

  @Test func openingPreviewDoesNotReactivateNormalTabOrTriggerPiPAndClaimsPaneFocus() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    var session = BrowserSession.fresh()
    let rawNormalTabID = session.open(try #require(URL(string: "https://example.test/playing")))
    let normalTabID = try #require(rawNormalTabID)
    let profileID = session.selectedSpace.profileID
    let txt1 = try makeFile(in: dir, name: "one.txt", data: Data("one".utf8))
    let txt2 = try makeFile(in: dir, name: "two.txt", data: Data("two".utf8))

    let (store, engine, runtime) = try makeFixture(session: session)
    defer {
      engine.fileViewerPane.close()
      engine.suspensionTask?.cancel()
    }

    engine.reconcile()
    #expect(await eventually { engine.liveTabs.contains(normalTabID) })
    #expect(store.showLibraryDrawer(.downloads))
    runtime.activatedTabIDs.removeAll()
    let initialFocusCount = engine.fileViewerPane.focusRequestCount

    let items = [
      FileViewerItem(id: "k-1", url: txt1, profileID: profileID, downloadsDirectory: dir),
      FileViewerItem(id: "k-2", url: txt2, profileID: profileID, downloadsDirectory: dir),
    ]
    engine.fileViewerPane.open(items[0], in: items)
    #expect(await eventually { engine.fileViewerPane.activePreviewTabID != nil })

    // Opening a background preview tab must NOT call activateTabID on the user's normal tab
    // (avoiding visibilitychange and Auto-PiP on a playing video).
    #expect(runtime.activatedTabIDs.isEmpty)
    #expect(runtime.enteredPiPTabIDs.isEmpty)
    #expect(store.keyboardHolder == .libraryDrawer)
    #expect(engine.fileViewerPane.focusRequestCount > initialFocusCount)

    // Stepping with arrow keys requests focus for the pane and still never reactivates normalTabID.
    let focusBeforeStep = engine.fileViewerPane.focusRequestCount
    #expect(engine.fileViewerPane.step(1))
    #expect(
      await eventually {
        if case .chromium(let item, _, _) = engine.fileViewerPane.state {
          return item.id == "k-2"
        }
        return false
      })
    #expect(runtime.activatedTabIDs.isEmpty)
    #expect(runtime.enteredPiPTabIDs.isEmpty)
    #expect(store.keyboardHolder == .libraryDrawer)
    #expect(engine.fileViewerPane.focusRequestCount > focusBeforeStep)
  }

  // MARK: - 14. Profile Deletion Closes Preview & Awaits Preview Tab Release

  @Test func prepareForProfileDeletionClosesPreviewPaneAndAwaitsPreviewTabRelease() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    var session = BrowserSession.fresh()
    let rawNormalTabID = session.open(try #require(URL(string: "https://example.test/page")))
    let normalTabID = try #require(rawNormalTabID)
    let profileID = session.selectedSpace.profileID
    let pdfURL = try makeFile(in: dir, name: "doc.pdf", data: Data("%PDF-1.4\n%%EOF\n".utf8))

    let runtime = FileViewerSpyRuntime()
    let (store, engine, _) = try makeFixture(session: session, runtime: runtime)
    defer {
      engine.fileViewerPane.close()
      engine.suspensionTask?.cancel()
    }

    engine.reconcile()
    #expect(await eventually { engine.liveTabs.contains(normalTabID) })

    let item = FileViewerItem(
      id: "del-pdf", url: pdfURL, profileID: profileID, downloadsDirectory: dir)
    engine.fileViewerPane.open(item, in: [item])
    #expect(await eventually { engine.fileViewerPane.activePreviewTabID != nil })
    let previewID = try #require(engine.fileViewerPane.activePreviewTabID)

    // Delay preview tab release asynchronously to prove prepareForProfileDeletion awaits it.
    runtime.deferDiscardReleaseForTabID = previewID.uuidString
    let releaseTask = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(75))
      runtime.finishDeferredDiscardRelease(previewID.uuidString)
    }
    defer { releaseTask.cancel() }

    await engine.prepareForProfileDeletion(profileID)
    #expect(!engine.fileViewerPane.isOpen)
    #expect(engine.fileViewerPane.activePreviewTabID == nil)
    #expect(runtime.discardedTabIDs.contains(previewID.uuidString))
    #expect(runtime.windowID(forTabID: previewID.uuidString) == nil)
    _ = store
  }

  // MARK: - 15. Preview Navigating Away Closes Pane & Opens Normal Tab

  @Test func previewNavigatingAwayFromOpenedFileClosesPaneAndOpensNormalTab() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    var session = BrowserSession.fresh()
    let rawNormalTabID = session.open(try #require(URL(string: "https://example.test/home")))
    let normalTabID = try #require(rawNormalTabID)
    let profileID = session.selectedSpace.profileID
    let pdfURL = try makeFile(in: dir, name: "manual.pdf", data: Data("%PDF-1.4\n%%EOF\n".utf8))

    let (store, engine, runtime) = try makeFixture(session: session)
    defer {
      engine.fileViewerPane.close()
      engine.suspensionTask?.cancel()
    }

    engine.reconcile()
    #expect(await eventually { engine.liveTabs.contains(normalTabID) })

    let item = FileViewerItem(
      id: "nav-pdf", url: pdfURL, profileID: profileID, downloadsDirectory: dir)
    engine.fileViewerPane.open(item, in: [item])
    #expect(await eventually { engine.fileViewerPane.activePreviewTabID != nil })
    let previewID = try #require(engine.fileViewerPane.activePreviewTabID)

    // Same-file fragment jump (e.g. PDF internal page anchor) stays in preview pane.
    runtime.onTabChanged?(
      previewID.uuidString, pdfURL.absoluteString + "#page=3", "manual.pdf", false, false, false)
    #expect(engine.fileViewerPane.isOpen)
    #expect(engine.fileViewerPane.activePreviewTabID == previewID)

    // Navigating away (e.g. clicking an external link in a PDF) closes pane and opens normal tab.
    let targetURL = try #require(URL(string: "https://example.test/from-pdf-link"))
    runtime.onTabChanged?(
      previewID.uuidString, targetURL.absoluteString, "External", true, false, false)
    #expect(!engine.fileViewerPane.isOpen)
    #expect(engine.fileViewerPane.activePreviewTabID == nil)
    #expect(runtime.tabOwners[previewID.uuidString] == nil)
    #expect(store.session.selectedPage?.tab.url == targetURL)
  }

  // MARK: - 16. Filtering Out Open File Closes Pane Without Auto-Loading Neighbor

  @Test func updateItemsClosesPaneWhenOpenFileDropsOutInsteadOfLoadingNeighbor() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    var session = BrowserSession.fresh()
    _ = session.open(try #require(URL(string: "https://example.test/")))
    let profileID = session.selectedSpace.profileID
    let fileA = try makeFile(in: dir, name: "alpha.txt", data: Data("A".utf8))
    let fileB = try makeFile(in: dir, name: "beta.txt", data: Data("B".utf8))

    let (store, engine, runtime) = try makeFixture(session: session)
    defer {
      engine.fileViewerPane.close()
      engine.suspensionTask?.cancel()
    }

    let itemA = FileViewerItem(
      id: "item-a", url: fileA, profileID: profileID, downloadsDirectory: dir)
    let itemB = FileViewerItem(
      id: "item-b", url: fileB, profileID: profileID, downloadsDirectory: dir)
    engine.fileViewerPane.open(itemA, in: [itemA, itemB])
    #expect(await eventually { engine.fileViewerPane.activePreviewTabID != nil })

    // Simulate Library search filtering out itemA while itemB remains visible.
    engine.fileViewerPane.updateItems([itemB])
    #expect(!engine.fileViewerPane.isOpen)
    #expect(engine.fileViewerPane.activePreviewTabID == nil)
    #expect(!runtime.openedFileCalls.contains { $0.url == fileB.absoluteString })
    _ = store
  }

  // MARK: - 17. Late Events From Closing Preview Tabs Never Reach Normal Handlers

  @Test func lateDialogAndPermissionFromClosingPreviewTabAreIntercepted() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    var session = BrowserSession.fresh()
    let rawNormalTabID = session.open(try #require(URL(string: "https://example.test/")))
    let normalTabID = try #require(rawNormalTabID)
    let profileID = session.selectedSpace.profileID
    let txtURL = try makeFile(in: dir, name: "closing.txt", data: Data("bye".utf8))

    let (store, engine, runtime) = try makeFixture(session: session)
    defer {
      engine.fileViewerPane.close()
      engine.suspensionTask?.cancel()
    }

    engine.reconcile()
    #expect(await eventually { engine.liveTabs.contains(normalTabID) })

    let item = FileViewerItem(
      id: "closing-1", url: txtURL, profileID: profileID, downloadsDirectory: dir)
    engine.fileViewerPane.open(item, in: [item])
    #expect(await eventually { engine.fileViewerPane.activePreviewTabID != nil })
    let previewID = try #require(engine.fileViewerPane.activePreviewTabID)

    // Keep preview tab in `closingPreviewTabIDs` while Chromium finishes closing it.
    runtime.deferDiscardReleaseForTabID = previewID.uuidString
    engine.fileViewerPane.close()
    #expect(engine.fileViewerPane.closingPreviewTabIDs.contains(previewID))

    // Late JS dialog and permission request from the closing preview tab must still be intercepted.
    runtime.onJavaScriptDialogRequest?([
      "id": "late-js-1", "windowID": engine.windowID, "tabID": previewID.uuidString,
      "profileID": profileID.uuidString, "dialogType": "beforeUnload", "message": "",
    ])
    runtime.onWebsiteMediaRequest?([
      "id": "late-perm-1", "windowID": engine.windowID, "tabID": previewID.uuidString,
      "profileID": profileID.uuidString, "origin": "file://", "kinds": ["camera"],
    ])
    #expect(runtime.resolvedDialogs["late-js-1"] == true)
    #expect(runtime.resolvedMediaDecisions["late-perm-1"] == "dismiss")
    #expect(store.sheet == nil)
    #expect(store.websitePermissionRequests.isEmpty)

    // Once runtime finishes closing, closingPreviewTabIDs is emptied cleanly.
    runtime.finishDeferredDiscardRelease(previewID.uuidString)
    #expect(engine.fileViewerPane.closingPreviewTabIDs.isEmpty)
  }

  /// Mounts `QLPreviewView` in an offscreen, non-visible `NSWindow` (no focus stealing),
  /// waits until Quick Look finishes loading/drawing subviews, and cleans up.
  private func renderOffscreenQuickLookAndWaitUntilLoaded(url: URL) async throws {
    let window = NSWindow(
      contentRect: NSRect(x: -20000, y: -20000, width: 400, height: 300),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0

    let preview =
      QLPreviewView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), style: .normal)
      ?? QLPreviewView()
    preview.autostarts = false
    preview.shouldCloseWithWindow = false
    window.contentView = preview
    preview.previewItem = url as NSURL
    preview.layoutSubtreeIfNeeded()
    preview.displayIfNeeded()

    defer {
      preview.previewItem = nil
      preview.close()
      window.contentView = nil
      window.close()
    }

    // Wait until Quick Look actually populates its display subviews (never just a fixed sleep).
    let loaded = await eventually(within: .seconds(5)) {
      preview.layoutSubtreeIfNeeded()
      preview.displayIfNeeded()
      return !preview.subviews.isEmpty
    }
    #expect(loaded, "Expected QLPreviewView to load subviews for \(url.lastPathComponent)")
    // Run one additional display pass after subviews mount to ensure any render-time fetch would fire.
    preview.layoutSubtreeIfNeeded()
    preview.displayIfNeeded()
    try await Task.sleep(for: .milliseconds(150))
  }

  /// Creates a valid minimal PDF containing an external `/URI` link and `/JavaScript` open action.
  private func makeMinimalPDFWithScriptAndLink(
    in dir: URL, scriptURL: String, linkURL: String
  ) throws -> URL {
    let pdf = """
      %PDF-1.4
      1 0 obj << /Type /Catalog /Pages 2 0 R /OpenAction << /S /JavaScript /JS (app.launchURL("\(scriptURL)")) >> >> endobj
      2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj
      3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Annots [4 0 R] >> endobj
      4 0 obj << /Type /Annot /Subtype /Link /Rect [10 10 100 40] /A << /S /URI /URI (\(linkURL)) >> >> endobj
      xref
      0 5
      0000000000 65535 f 
      0000000009 00000 n 
      0000000140 00000 n 
      0000000197 00000 n 
      0000000279 00000 n 
      trailer << /Size 5 /Root 1 0 R >>
      startxref
      380
      %%EOF
      """
    return try makeFile(in: dir, name: "check.pdf", data: Data(pdf.utf8))
  }

  /// Creates a valid minimal `.docx` archive referencing an external HTTP image URL.
  private func makeMinimalDocxWithRemoteImage(in dir: URL, remoteImageURL: String) throws -> URL {
    let staging = dir.appending(path: "docx-src")
    let relsDir = staging.appending(path: "_rels")
    let wordDir = staging.appending(path: "word")
    let wordRelsDir = wordDir.appending(path: "_rels")
    try FileManager.default.createDirectory(at: relsDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: wordRelsDir, withIntermediateDirectories: true)

    let contentTypes = """
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
      </Types>
      """
    let rootRels = """
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
      </Relationships>
      """
    let wordRels = """
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="\(remoteImageURL)" TargetMode="External"/>
      </Relationships>
      """
    let documentXML = """
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
        <w:body>
          <w:p><w:r><w:t>Offline preview check</w:t></w:r></w:p>
        </w:body>
      </w:document>
      """

    try Data(contentTypes.utf8).write(to: staging.appending(path: "[Content_Types].xml"))
    try Data(rootRels.utf8).write(to: relsDir.appending(path: ".rels"))
    try Data(wordRels.utf8).write(to: wordRelsDir.appending(path: "document.xml.rels"))
    try Data(documentXML.utf8).write(to: wordDir.appending(path: "document.xml"))

    let docxURL = dir.appending(path: "remote-image.docx")
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/zip")
    process.currentDirectoryURL = staging
    process.arguments = ["-q", "-r", docxURL.path, "."]
    try process.run()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
    return docxURL.resolvingSymlinksInPath().standardizedFileURL
  }
}

/// Minimal POSIX loopback socket listener that counts incoming TCP/HTTP requests.
private final class LocalHTTPRequestCounter: @unchecked Sendable {
  let port: UInt16
  private let serverFD: Int32
  private let lock = NSLock()
  enum Connection: Equatable {
    case radar, empty, request
  }

  private var connections: [Connection] = []
  private var stopped = false

  var unexpectedConnections: [Connection] {
    lock.withLock { connections.filter { $0 != .radar } }
  }

  // Command panel tests can discover this listener from a different test process.
  private var radarRequest: Data {
    Data("GET / HTTP/1.1\r\nHost: localhost:\(port)\r\nConnection: close\r\n\r\n".utf8)
  }

  @discardableResult
  func record(_ data: @autoclosure () -> Data) -> Bool {
    lock.withLock {
      guard !stopped else { return false }
      connections.append(classify(data()))
      return true
    }
  }

  private func classify(_ data: Data) -> Connection {
    if data.isEmpty { return .empty }
    return data == radarRequest ? .radar : .request
  }

  private func readRequest(_ fd: Int32) -> Data {
    // Allow split headers, but never ignore a longer request or wait for an idle peer.
    let expected = radarRequest
    var bytes = [UInt8](repeating: 0, count: expected.count + 1)
    var data = Data()
    let deadline = ContinuousClock.now + .seconds(2)
    while data.count < expected.count, ContinuousClock.now < deadline {
      var socket = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      guard poll(&socket, 1, 25) > 0 else { continue }
      let count = recv(fd, &bytes, bytes.count, MSG_DONTWAIT)
      guard count > 0 else { break }
      data.append(contentsOf: bytes.prefix(count))
      if !expected.starts(with: data) { break }
    }
    return data
  }

  init() throws {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    var yes: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = 0
    addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

    let bindResult = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bindResult == 0, listen(fd, 8) == 0 else {
      close(fd)
      throw POSIXError(.EADDRINUSE)
    }

    var boundAddr = sockaddr_in()
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    let nameResult = withUnsafeMutablePointer(to: &boundAddr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        getsockname(fd, $0, &len)
      }
    }
    guard nameResult == 0 else {
      close(fd)
      throw POSIXError(.EIO)
    }

    self.serverFD = fd
    self.port = UInt16(bigEndian: boundAddr.sin_port)

    DispatchQueue.global(qos: .utility).async { [weak self] in
      self?.acceptLoop()
    }
  }

  private func acceptLoop() {
    while true {
      let clientFD = accept(serverFD, nil, nil)
      if clientFD < 0 { break }
      guard record(readRequest(clientFD)) else {
        close(clientFD)
        break
      }
      var yes: Int32 = 1
      setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
      let response = "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n"
      _ = response.withCString { send(clientFD, $0, strlen($0), 0) }
      close(clientFD)
    }
  }

  func stop() {
    lock.lock()
    stopped = true
    lock.unlock()
    shutdown(serverFD, SHUT_RDWR)
    close(serverFD)
  }
}

/// Spy runtime recording file-viewer preview tab calls, activations, and event resolutions.
private final class FileViewerSpyRuntime: PageRuntimeStandIn {
  struct OpenCall: Equatable {
    let tabID: String
    let profileID: String
    let windowID: String
    let url: String
  }

  var openWindowIDs: Set<String> = []
  var openedTabCalls: [OpenCall] = []
  var openedFileCalls: [OpenCall] = []
  var activatedTabIDs: [String] = []
  var discardedTabIDs: [String] = []
  var deferDiscardReleaseForTabID: String?
  var exitedFullscreenTabIDs: [String] = []
  var enteredPiPTabIDs: [String] = []
  var exitedPiPTabIDs: [String] = []
  var resolvedDialogs: [String: Bool] = [:]
  var resolvedMediaDecisions: [String: String] = [:]
  var resolvedPrints: [String: Bool] = [:]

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

  override func activateTabID(_ tabID: String) {
    activatedTabIDs.append(tabID)
  }

  override func closeTabID(_ tabID: String) {
    let owner = tabOwners.removeValue(forKey: tabID)
    if let windowID = owner?.windowID {
      onTabClosed?(tabID, windowID)
    }
  }

  override func discardTabID(_ tabID: String) {
    discardedTabIDs.append(tabID)
    if deferDiscardReleaseForTabID == tabID {
      return
    }
    let owner = tabOwners.removeValue(forKey: tabID)
    if let windowID = owner?.windowID {
      onTabClosed?(tabID, windowID)
    }
  }

  func finishDeferredDiscardRelease(_ tabID: String) {
    if deferDiscardReleaseForTabID == tabID {
      deferDiscardReleaseForTabID = nil
    }
    let owner = tabOwners.removeValue(forKey: tabID)
    if let windowID = owner?.windowID {
      onTabClosed?(tabID, windowID)
    }
  }

  override func exitFullscreen(forTabID tabID: String, windowID: String, profileID: String) -> Bool
  {
    exitedFullscreenTabIDs.append(tabID)
    return true
  }

  override func enterPictureInPicture(
    inTabID tabID: String, completion: @escaping (Bool) -> Void
  ) {
    enteredPiPTabIDs.append(tabID)
    completion(true)
  }

  override func exitPictureInPicture(inTabID tabID: String) {
    exitedPiPTabIDs.append(tabID)
  }

  override func resolveJavaScriptDialogRequestID(
    _ requestID: String, accepted: Bool, input: String?
  ) {
    resolvedDialogs[requestID] = accepted
  }

  override func resolveWebsitePermissionRequestID(
    _ requestID: String, decision: String, audioDeviceID: String?, videoDeviceID: String?
  ) {
    resolvedMediaDecisions[requestID] = decision
  }

  override func resolvePrintRequestID(_ requestID: String, accepted: Bool) {
    resolvedPrints[requestID] = accepted
  }

  override func stopFinding(inTabID tabID: String) {}
}

private final class FocusableTestView: NSView {
  override var acceptsFirstResponder: Bool { true }
}
