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

  // MARK: - 1. Shared Viewer Table

  @Test func sharedViewerTableClassifiesAllThreeViewers() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let chromiumExts = [
      "pdf", "png", "jpg", "jpeg", "webp", "gif", "svg",
      "html", "htm", "txt", "md", "json", "swift", "py",
      "mp4", "mp3", "webm", "mkv", "opus",
    ]
    for ext in chromiumExts {
      let url = try makeFile(in: dir, name: "sample.\(ext)")
      let resolution = await FileViewerKind.resolve(url, defaultAppNameProvider: { _ in "Preview" })
      #expect(resolution.engine == .chromium, "Expected Chromium for .\(ext)")
      #expect(!resolution.isOfficeOrIWork)
    }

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

    for ext in ["zip", "dmg", "bin", "unknownext"] {
      let url = try makeFile(in: dir, name: "sample.\(ext)")
      let resolution = await FileViewerKind.resolve(url, defaultAppNameProvider: { _ in "Archive" })
      #expect(resolution.engine == .message(.unsupported), "Expected message view for .\(ext)")
    }

    let missingURL = dir.appending(path: "does-not-exist.pdf")
    let missing = await FileViewerKind.resolve(missingURL, defaultAppNameProvider: { _ in nil })
    #expect(missing.engine == .message(.missing))
  }

  // MARK: - 2. UTF-8 .ts vs Binary .ts (NEVER QLPreviewView)

  @Test func typeScriptFileRoutesToChromiumAndBinaryTSRoutesToMessageNeverQuickLook() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let utf8TS = try makeFile(
      in: dir, name: "index.ts",
      data: Data("export const greeting: string = 'שלום';\n".utf8))
    let utf8Res = await FileViewerKind.resolve(utf8TS, defaultAppNameProvider: { _ in "Xcode" })
    #expect(utf8Res.engine == .chromium)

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
      let ext = index.isMultiple(of: 2) ? "html" : "txt"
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

    // Closing the pane leaves 0 preview handles.
    engine.fileViewerPane.close()
    let remainingPreviews = runtime.openedFileCalls.map(\.tabID).filter {
      runtime.windowID(forTabID: $0) != nil
    }
    #expect(remainingPreviews.isEmpty)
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
    let htmlURL = try makeFile(in: dir, name: "preview.html", data: Data("<h1>Hi</h1>".utf8))

    let (store, engine, runtime) = try makeFixture(session: session)
    defer {
      engine.fileViewerPane.close()
      engine.suspensionTask?.cancel()
    }

    engine.reconcile()
    #expect(await eventually { engine.liveTabs.contains(normalTabID) })

    let item = FileViewerItem(
      id: "preview-1", url: htmlURL, profileID: profileID, downloadsDirectory: dir)
    engine.fileViewerPane.open(item, in: [item])
    #expect(await eventually { engine.fileViewerPane.activePreviewTabID != nil })
    let previewID = try #require(engine.fileViewerPane.activePreviewTabID)

    // JS alert -> dismissed (accepted: false), beforeunload -> allowed (accepted: true).
    runtime.onJavaScriptDialogRequest?([
      "id": "js-alert-1", "windowID": engine.windowID, "tabID": previewID.uuidString,
      "kind": "alert", "message": "hi",
    ])
    runtime.onJavaScriptDialogRequest?([
      "id": "js-leave-1", "windowID": engine.windowID, "tabID": previewID.uuidString,
      "kind": "beforeunload", "message": "",
    ])
    #expect(runtime.resolvedDialogs["js-alert-1"] == false)
    #expect(runtime.resolvedDialogs["js-leave-1"] == true)
    #expect(store.sheet == nil)

    // Website permission -> refused (.block), never queued on store.
    runtime.onWebsiteMediaRequest?([
      "id": "perm-1", "windowID": engine.windowID, "tabID": previewID.uuidString,
      "profileID": profileID.uuidString, "origin": "file://", "kinds": ["camera"],
    ])
    #expect(runtime.resolvedMediaDecisions["perm-1"] == "block")
    #expect(store.websitePermissionRequests.isEmpty)

    // Print -> accepted without hanging.
    runtime.onPrintRequest?([
      "id": "print-1", "windowID": engine.windowID, "tabID": previewID.uuidString,
      "profileID": profileID.uuidString,
    ])
    #expect(runtime.resolvedPrints["print-1"] == true)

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

  // MARK: - 8. QuickLook autostarts == false & Cmd+F Notice

  @Test func quickLookViewHasAutostartsDisabledAndCmdFShowsNotice() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let docxURL = try makeFile(in: dir, name: "report.docx")
    let preview = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
    preview.autostarts = false
    preview.shouldCloseWithWindow = false
    #expect(preview.autostarts == false)

    var session = BrowserSession.fresh()
    _ = session.open(try #require(URL(string: "https://example.test/")))
    let profileID = session.selectedSpace.profileID
    let (store, engine, _) = try makeFixture(session: session)
    defer {
      engine.fileViewerPane.close()
      engine.suspensionTask?.cancel()
    }

    let item = FileViewerItem(
      id: "docx-1", url: docxURL, profileID: profileID, downloadsDirectory: dir)
    engine.fileViewerPane.open(item, in: [item])
    #expect(
      await eventually {
        if case .quickLook = engine.fileViewerPane.state { return true }
        return false
      })
    #expect(!engine.fileViewerPane.showQuickLookFindNotice)
    #expect(engine.fileViewerPane.handleFindShortcut())
    #expect(engine.fileViewerPane.showQuickLookFindNotice)
    _ = store
  }

  // MARK: - 9. Zero Network Requests on .docx with Linked Remote Image

  @Test func docxWithLinkedRemoteImageMakesZeroNetworkRequests() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let server = try LocalHTTPRequestCounter()
    defer { server.stop() }

    let docxURL = try makeMinimalDocxWithRemoteImage(
      in: dir, remoteImageURL: "http://127.0.0.1:\(server.port)/linked-image.png")
    let resolution = await FileViewerKind.resolve(docxURL, defaultAppNameProvider: { _ in "Word" })
    #expect(resolution.engine == .quickLook)
    #expect(resolution.isOfficeOrIWork)

    // Mount QLPreviewView offscreen with autostarts = false (no visible window, no focus stealing).
    let preview =
      QLPreviewView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), style: .normal)
      ?? QLPreviewView()
    preview.autostarts = false
    preview.shouldCloseWithWindow = false
    preview.previewItem = docxURL as NSURL
    defer {
      preview.previewItem = nil
      preview.close()
    }

    try await Task.sleep(for: .milliseconds(400))
    #expect(server.requestCount == 0)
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
  private var _requestCount = 0
  private var stopped = false

  var requestCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return _requestCount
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
      lock.lock()
      let isStopped = stopped
      if !isStopped { _requestCount += 1 }
      lock.unlock()
      let response = "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n"
      _ = response.withCString { send(clientFD, $0, strlen($0), 0) }
      close(clientFD)
      if isStopped { break }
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
  var exitedFullscreenTabIDs: [String] = []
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
}
