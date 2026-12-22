// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

private final class DroppedFileBookmarkRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var made: [URL] = []

  var madeURLs: [URL] { lock.withLock { made } }

  var bookmarking: FileBookmarking {
    FileBookmarking(
      make: { [self] url in
        lock.withLock { made.append(url) }
        return Data(url.path().utf8)
      },
      resolve: { _ in nil },
      startAccess: { _ in true },
      stopAccess: { _ in })
  }
}

private final class UnhandledFileDropRuntime: ARCChromiumRuntime, @unchecked Sendable {
  nonisolated(unsafe) var tabWindows: [String: String] = [:]
  nonisolated(unsafe) var loadedProfiles: Set<String> = []
  nonisolated(unsafe) var openedURLs: [String] = []

  override func isWindowOpenID(_ windowID: String) -> Bool { true }

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    loadedProfiles.insert(profileID)
    completion(nil)
  }

  override func openTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) throws {
    tabWindows[tabID] = windowID
    openedURLs.append(url)
  }

  override func windowID(forTabID tabID: String) -> String? { tabWindows[tabID] }

  override func placeTabIDs(
    _ tabIDs: [String], pinnedIDs: [String], profileID: String, windowID: String
  ) -> Bool { true }

  override func activateTabID(_ tabID: String) {}
  override func activateProfileID(_ profileID: String, windowID: String) {}
  override func clearActiveTab(inWindowID windowID: String) {}
  override func closeTabID(_ tabID: String) {}
  override func discardTabID(_ tabID: String) {}
  override func extensions(forProfileID profileID: String) -> [[String: Any]] { [] }
  override func refreshDownloads(forProfileID profileID: String) {}
}

@Suite @MainActor
struct UnhandledFileDropTests {
  private func makeTempFiles(count: Int) throws -> (root: URL, files: [URL], directory: URL) {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let directory = root.appending(path: "folder")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var files: [URL] = []
    for index in 0..<count {
      let file = root.appending(path: "doc-\(index).html")
      try Data("<h1>\(index)</h1>".utf8).write(to: file)
      files.append(file.resolvingSymlinksInPath().standardizedFileURL)
    }
    return (root, files, directory.resolvingSymlinksInPath().standardizedFileURL)
  }

  private func makeRegularEngine(
    initialURL: URL = URL(string: "https://example.test/page")!
  ) throws -> (
    store: BrowserStore, initialTab: BrowserTab, runtime: UnhandledFileDropRuntime,
    events: BrowserRuntimeEvents, engine: BrowserEngine, bookmarks: DroppedFileBookmarkRecorder
  ) {
    let profile = BrowserProfile(name: "Regular")
    let initialTab = BrowserTab(url: initialURL)
    let space = BrowserSpace(
      profileID: profile.id, name: "Work", symbol: "globe", tint: .ocean, tabs: [initialTab],
      selectedTabID: initialTab.id)
    let session = try BrowserSession(
      profiles: [profile], spaces: [space], selectedSpaceID: space.id)
    let store = BrowserStore(session: session)
    let bookmarks = DroppedFileBookmarkRecorder()
    store.fileAccess = FileTabAccess(bookmarking: bookmarks.bookmarking)
    let runtime = UnhandledFileDropRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(
      events: events, windowID: "regular-window", store: store, presentsNativePanels: false)
    store.library.onLoad = nil
    runtime.tabWindows[initialTab.id.uuidString] = engine.windowID
    _ = events.router.bindTab(initialTab.id.uuidString, windowID: engine.windowID)
    return (store, initialTab, runtime, events, engine, bookmarks)
  }

  private func waitUntil(
    attempts: Int = 100, condition: () -> Bool
  ) async throws {
    for _ in 0..<attempts where !condition() {
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  @Test func singleAndMultiFileDropOpensForegroundTabsWithBookmarksAndPreservesCurrentTab()
    async throws
  {
    let (root, files, _) = try makeTempFiles(count: 2)
    defer { try? FileManager.default.removeItem(at: root) }
    let (store, initialTab, runtime, _, engine, bookmarks) = try makeRegularEngine()
    defer { engine.suspensionTask?.cancel() }

    runtime.onUnhandledFileDrop?(
      engine.windowID, initialTab.id.uuidString, files.map(\.absoluteString), true)
    try await waitUntil { store.session.selectedSpace.tabs.count == 3 }

    let tabs = store.session.selectedSpace.tabs
    #expect(tabs.count == 3)
    #expect(tabs[0].id == initialTab.id)
    #expect(tabs[0].url.absoluteString == "https://example.test/page")
    #expect(tabs[1].url == files[0])
    #expect(tabs[2].url == files[1])
    #expect(tabs[1].fileBookmark == Data(files[0].path().utf8))
    #expect(tabs[2].fileBookmark == Data(files[1].path().utf8))
    #expect(store.session.selectedSpace.selectedTabID == tabs[2].id)
    #expect(bookmarks.madeURLs == files)
  }

  @Test func backgroundLocalFileLinkOpensInBackgroundWithBookmarkAndKeepsCurrentTabSelected()
    async throws
  {
    let (root, files, _) = try makeTempFiles(count: 2)
    defer { try? FileManager.default.removeItem(at: root) }
    let (store, initialTab, runtime, _, engine, bookmarks) = try makeRegularEngine(
      initialURL: files[0])
    defer { engine.suspensionTask?.cancel() }

    runtime.onUnhandledFileDrop?(
      engine.windowID, initialTab.id.uuidString, [files[1].absoluteString], false)
    try await waitUntil { store.session.selectedSpace.tabs.count == 2 }

    let tabs = store.session.selectedSpace.tabs
    #expect(tabs.count == 2)
    #expect(tabs[0].id == initialTab.id)
    #expect(tabs[1].url == files[1])
    #expect(tabs[1].fileBookmark == Data(files[1].path().utf8))
    #expect(store.session.selectedSpace.selectedTabID == initialTab.id)
    #expect(bookmarks.madeURLs == [files[1]])
  }

  @Test func closingWindowMidFlightDuringBackgroundFileFilteringMutatesNoTabs() async throws {
    let (root, files, _) = try makeTempFiles(count: 1)
    defer { try? FileManager.default.removeItem(at: root) }
    let (store, initialTab, runtime, _, engine, _) = try makeRegularEngine()
    defer { engine.suspensionTask?.cancel() }

    runtime.onUnhandledFileDrop?(
      engine.windowID, initialTab.id.uuidString, [files[0].absoluteString], true)
    runtime.onWindowClosed?(engine.windowID, false)

    try await Task.sleep(for: .milliseconds(80))
    #expect(engine.isClosed)
    #expect(store.session.selectedSpace.tabs.count == 1)
    #expect(store.session.selectedSpace.tabs[0].id == initialTab.id)
  }

  @Test func dropCapsAtMaximumFilesAndFiltersDirectoriesAndNonFileURLs() async throws {
    let (root, files, directory) = try makeTempFiles(count: 70)
    defer { try? FileManager.default.removeItem(at: root) }
    let (store, initialTab, runtime, _, engine, _) = try makeRegularEngine()
    defer { engine.suspensionTask?.cancel() }

    // Directories and non-file URLs produce zero opened tabs.
    runtime.onUnhandledFileDrop?(
      engine.windowID, initialTab.id.uuidString,
      [
        directory.absoluteString,
        "https://example.test/not-a-file",
        "javascript:alert(1)",
        "file://remote.example/share/a.html",
        "file:///nonexistent-\(UUID().uuidString).html",
      ], true)
    try await Task.sleep(for: .milliseconds(60))
    #expect(store.session.selectedSpace.tabs.count == 1)

    // 70 valid files are capped at IncomingFileOpenPolicy.maximumFiles (64).
    runtime.onUnhandledFileDrop?(
      engine.windowID, initialTab.id.uuidString, files.map(\.absoluteString), true)
    try await waitUntil {
      store.session.selectedSpace.tabs.count == 1 + IncomingFileOpenPolicy.maximumFiles
    }
    #expect(store.session.selectedSpace.tabs.count == 1 + IncomingFileOpenPolicy.maximumFiles)
    #expect(store.session.selectedSpace.tabs[0].id == initialTab.id)
  }

  @Test func privateWindowRejectsUnhandledFileDropAndDoesNotReplaceCurrentTab() async throws {
    let (root, files, _) = try makeTempFiles(count: 1)
    defer { try? FileManager.default.removeItem(at: root) }
    let firstTabID = UUID()
    let store = BrowserStore(
      privateSession: try .privateWindow(sourceProfileID: UUID(), firstTabID: firstTabID))
    let runtime = UnhandledFileDropRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(
      events: events, windowID: "private-window", store: store, presentsNativePanels: false)
    defer { engine.suspensionTask?.cancel() }
    store.library.onLoad = nil
    runtime.tabWindows[firstTabID.uuidString] = engine.windowID
    _ = events.router.bindTab(firstTabID.uuidString, windowID: engine.windowID)

    let beforeTabs = store.session.selectedSpace.tabs
    runtime.onUnhandledFileDrop?(
      engine.windowID, firstTabID.uuidString, [files[0].absoluteString], true)
    runtime.onUnhandledFileDrop?(
      engine.windowID, firstTabID.uuidString, [files[0].absoluteString], false)
    try await Task.sleep(for: .milliseconds(60))

    #expect(store.session.selectedSpace.tabs == beforeTabs)
    NativeBrowserHost.openValidatedDroppedFiles([files[0]], isPrivate: true, in: store)
    #expect(store.session.selectedSpace.tabs == beforeTabs)
    #expect(!store.openValidatedLocalFile(files[0], foreground: true))
    #expect(!store.openValidatedLocalFile(files[0], foreground: false))
  }

  @Test func mismatchedWindowRoutingIgnoresUnhandledFileDrop() async throws {
    let (root, files, _) = try makeTempFiles(count: 1)
    defer { try? FileManager.default.removeItem(at: root) }
    let (store, initialTab, runtime, _, engine, _) = try makeRegularEngine()
    defer { engine.suspensionTask?.cancel() }

    runtime.onUnhandledFileDrop?(
      "other-window", initialTab.id.uuidString, [files[0].absoluteString], true)
    try await Task.sleep(for: .milliseconds(60))
    #expect(store.session.selectedSpace.tabs.count == 1)
  }

  @Test func bridgePayloadGateRequiresABIMinor29RegularSessionValidSchemaAndForegroundFlag() {
    let payload: [String: Any] = [
      "kind": "unhandled_file_drop",
      "schemaVersion": 1,
      "urls": ["file:///tmp/one.html", "file:///tmp/two.html"],
    ]

    // ABI minor < 29 is ignored.
    #expect(ARCUnhandledFileDropURLsFromPayload(payload, 28, false) == nil)
    // Private session is ignored even at ABI minor 29.
    #expect(ARCUnhandledFileDropURLsFromPayload(payload, 29, true) == nil)
    // Regular session at ABI minor 29 succeeds and defaults foreground to true.
    #expect(
      ARCUnhandledFileDropURLsFromPayload(payload, 29, false) == [
        "file:///tmp/one.html", "file:///tmp/two.html",
      ])
    #expect(ARCUnhandledFileDropForegroundFromPayload(payload))
    #expect(
      !ARCUnhandledFileDropForegroundFromPayload([
        "kind": "unhandled_file_drop", "schemaVersion": 1, "foreground": false,
      ]))
    #expect(
      ARCUnhandledFileDropForegroundFromPayload([
        "kind": "unhandled_file_drop", "schemaVersion": 1, "foreground": true,
      ]))

    // Invalid schemaVersion, wrong kind, empty list, or control characters are rejected.
    #expect(
      ARCUnhandledFileDropURLsFromPayload(
        ["kind": "unhandled_file_drop", "schemaVersion": 2, "urls": ["file:///tmp/a.html"]], 29,
        false) == nil)
    #expect(
      ARCUnhandledFileDropURLsFromPayload(
        ["kind": "opened", "schemaVersion": 1, "urls": ["file:///tmp/a.html"]], 29, false) == nil)
    #expect(
      ARCUnhandledFileDropURLsFromPayload(
        ["kind": "unhandled_file_drop", "schemaVersion": 1, "urls": [String]()], 29, false) == nil)
    #expect(
      ARCUnhandledFileDropURLsFromPayload(
        ["kind": "unhandled_file_drop", "schemaVersion": 1, "urls": ["file:///tmp/a\n.html"]], 29,
        false) == nil)

    // Payload URL array is capped at 64.
    let many = (0..<70).map { "file:///tmp/f-\($0).html" }
    let parsed = ARCUnhandledFileDropURLsFromPayload(
      ["kind": "unhandled_file_drop", "schemaVersion": 1, "urls": many], 29, false)
    #expect(parsed?.count == IncomingFileOpenPolicy.maximumFiles)
  }

  @Test func nativeTabOpenedRemainsClosedToFileURLs() throws {
    let (root, files, _) = try makeTempFiles(count: 1)
    defer { try? FileManager.default.removeItem(at: root) }
    let (store, initialTab, _, _, engine, _) = try makeRegularEngine()
    defer { engine.suspensionTask?.cancel() }

    let accepted = store.nativeTabOpened(
      BrowserTab(url: files[0]), profileID: store.session.selectedSpace.profileID,
      openerID: initialTab.id, foreground: true)
    #expect(!accepted)
    #expect(store.session.selectedSpace.tabs.count == 1)
  }
}
