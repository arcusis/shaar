// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Foundation
import Testing
import UniformTypeIdentifiers

@testable import ArcusisBrowser

/// Records bookmark calls so the store can be tested without a sandbox.
private final class BookmarkRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var made: [URL] = []
  private var started: [URL] = []
  private var stopped: [URL] = []
  var resolution: ResolvedFileBookmark?
  var canStart = true
  var canMake = true

  var madeURLs: [URL] { lock.withLock { made } }
  var startedURLs: [URL] { lock.withLock { started } }
  var stoppedURLs: [URL] { lock.withLock { stopped } }

  var bookmarking: FileBookmarking {
    FileBookmarking(
      make: { [self] url in
        lock.withLock { made.append(url) }
        return canMake ? Data(url.path().utf8) : nil
      },
      resolve: { [self] _ in lock.withLock { resolution } },
      startAccess: { [self] url in
        lock.withLock { started.append(url) }
        return canStart
      },
      stopAccess: { [self] url in lock.withLock { stopped.append(url) } })
  }
}

@Suite @MainActor
struct FileTabStoreTests {
  private func makeFile(named name: String = "page.html") throws -> (root: URL, file: URL) {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appending(path: name)
    try Data("<h1>Local page</h1>".utf8).write(to: file)
    return (root, file.resolvingSymlinksInPath().standardizedFileURL)
  }

  private func store(_ recorder: BookmarkRecorder, isPrivate: Bool = false) throws -> BrowserStore {
    let store =
      isPrivate
      ? BrowserStore(
        privateSession: try .privateWindow(sourceProfileID: UUID(), firstTabID: UUID()))
      : BrowserStore()
    store.fileAccess = FileTabAccess(bookmarking: recorder.bookmarking)
    return store
  }

  private func openedTab(in store: BrowserStore, url: URL) -> BrowserTab? {
    store.session.selectedSpace.tabs.first { $0.url == url }
  }

  @Test func openAndDropBookmarkTheGrantedURLBeforeCanonicalizingTheTab() throws {
    let (root, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: root) }
    let link = root.appending(path: "chosen.html")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
    let recorder = BookmarkRecorder()
    let store = try store(recorder)
    NativeBrowserHost.routeOpenFileSelection([link]) { store.perform(.open($0)) }
    let dropped = try #require(BrowserExternalDrop.openableURL(from: link as NSURL))
    #expect(store.openValidatedLocalFile(dropped, foreground: false))
    #expect(recorder.madeURLs == [link, link])
    let tabs = store.session.selectedSpace.tabs.filter { $0.url == file }
    #expect(tabs.count == 2)
    #expect(tabs.allSatisfy { $0.fileBookmark == Data(link.path().utf8) })
  }

  @Test func openFileMenuReachesAnOpenTab() throws {
    let (root, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: root) }
    let recorder = BookmarkRecorder()
    let store = try store(recorder)

    NativeBrowserHost.routeOpenFileSelection([file]) { store.perform(.open($0)) }

    let tab = try #require(openedTab(in: store, url: file))
    #expect(store.session.selectedSpace.selectedTabID == tab.id)
    #expect(tab.fileBookmark == Data(file.path().utf8))
    #expect(recorder.madeURLs == [file])
  }

  @Test func finderOpenWithReachesAnOpenTab() throws {
    let (root, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: root) }
    let recorder = BookmarkRecorder()
    let store = try store(recorder)
    let list = NSAppleEventDescriptor.list()
    list.insert(NSAppleEventDescriptor(fileURL: file), at: 1)

    for url in IncomingFileOpenPolicy.fileURLs(from: list) { store.perform(.open(url)) }

    let tab = try #require(openedTab(in: store, url: file))
    #expect(tab.fileBookmark != nil)
  }

  @Test func droppedFileReachesAnOpenTab() async throws {
    let (root, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: root) }
    let recorder = BookmarkRecorder()
    let store = try store(recorder)
    let provider = NSItemProvider(contentsOf: file)
    let provider2 = try #require(provider)

    let delivered: URL? = await withCheckedContinuation { continuation in
      let accepted = BrowserExternalDrop.receive([provider2]) { continuation.resume(returning: $0) }
      if !accepted { continuation.resume(returning: nil) }
    }
    let dropped = try #require(delivered)
    store.perform(.open(dropped))

    let tab = try #require(openedTab(in: store, url: file))
    #expect(tab.fileBookmark != nil)
  }

  @Test func privateWindowOpensTheFileWithoutAnyBookmark() throws {
    let (root, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: root) }
    let recorder = BookmarkRecorder()
    let store = try store(recorder, isPrivate: true)

    store.perform(.open(file))

    let tab = try #require(openedTab(in: store, url: file))
    #expect(tab.fileBookmark == nil)
    #expect(recorder.madeURLs.isEmpty)
    #expect(store.launchURL(for: tab) == file)
  }

  @Test func webAndUnsupportedAddressesNeverMakeABookmark() throws {
    let recorder = BookmarkRecorder()
    let store = try store(recorder)
    let before = store.session.selectedSpace.tabs.count

    store.perform(.open(URL(string: "https://example.test/")!))
    store.perform(.open(URL(string: "javascript:alert(1)")!))
    store.perform(.open(URL(string: "file://remote.example/share/a.html")!))

    #expect(store.session.selectedSpace.tabs.count == before + 1)
    #expect(recorder.madeURLs.isEmpty)
  }

  @Test func restoredFileTabResolvesItsBookmarkAndHoldsAccess() throws {
    let (root, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: root) }
    let recorder = BookmarkRecorder()
    let store = try store(recorder)
    store.perform(.open(file))
    let tab = try #require(openedTab(in: store, url: file))
    let moved = file.deletingLastPathComponent().appending(path: "moved.html")
    try FileManager.default.moveItem(at: file, to: moved)
    recorder.resolution = ResolvedFileBookmark(url: moved, isStale: false)

    #expect(store.launchURL(for: tab) == moved)
    let updated = try #require(store.session.page(forTabID: tab.id)?.tab)
    #expect(updated.url == moved)
    #expect(updated.fileBookmark == tab.fileBookmark)
    #expect(store.launchURL(for: updated) == moved)
    #expect(recorder.startedURLs == [moved])
    #expect(store.fileAccess.heldScopeCount == 1)

    store.session.closeTab(tab.id)
    store.save()
    #expect(recorder.stoppedURLs == [moved])
    #expect(store.fileAccess.heldScopeCount == 0)
  }

  @Test func unresolvableBookmarkNeverOpensAReplacementAtTheStoredAddress() throws {
    let (root, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: root) }
    let recorder = BookmarkRecorder()
    let store = try store(recorder)
    store.perform(.open(file))
    let tab = try #require(openedTab(in: store, url: file))

    #expect(store.launchURL(for: tab) == nil)
    #expect(recorder.startedURLs.isEmpty)
  }

  @Test func webTabsLaunchTheirOwnAddress() throws {
    let recorder = BookmarkRecorder()
    let store = try store(recorder)
    let tab = BrowserTab(url: URL(string: "https://example.test/")!)
    #expect(store.launchURL(for: tab) == tab.url)
  }

  @Test func navigatingToAnotherFileMintsANewBookmark() throws {
    let (root, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: root) }
    let other = root.appending(path: "other.html")
    try Data("<p>Other</p>".utf8).write(to: other)
    let recorder = BookmarkRecorder()
    let store = try store(recorder)
    store.perform(.open(file))
    let tab = try #require(openedTab(in: store, url: file))

    store.nativeTabChanged(tab.id, url: other, title: "Other")

    let updated = try #require(store.session.page(forTabID: tab.id)?.tab)
    #expect(updated.url == other)
    #expect(updated.fileBookmark == Data(other.path().utf8))
  }

  @Test(arguments: [false, true], [false, true])
  func restorePersistsTheResolvedFileBeforeAnyNavigation(stale: Bool, moved: Bool) throws {
    let (root, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: root) }
    let disk = WorkspaceFile(
      url: root.appending(path: "workspace.json"),
      legacySessionURL: root.appending(path: "session.json"))
    let original = Data("saved".utf8)
    var session = BrowserSession.fresh()
    let opened = session.open(file, fileBookmark: original)
    let id = try #require(opened)
    try disk.save(BrowserWorkspace(session: session))
    let resolved = moved ? file.deletingLastPathComponent().appending(path: "new.html") : file
    if moved { try FileManager.default.moveItem(at: file, to: resolved) }
    let recorder = BookmarkRecorder()
    recorder.resolution = ResolvedFileBookmark(url: resolved, isStale: stale)
    let workspace = try BrowserWorkspaceStore(file: disk)
    let store = try #require(workspace.stores.values.first)
    store.fileAccess = FileTabAccess(bookmarking: recorder.bookmarking)
    let tab = try #require(store.session.selectedPage?.tab)
    #expect(tab.id == id)
    #expect(tab.fileBookmark == original)
    #expect(store.launchURL(for: tab) == resolved)
    try workspace.flushSaves()
    let saved = try #require(try disk.load()?.windows.first?.session.selectedPage?.tab)
    #expect(saved.id == id)
    #expect(saved.url == resolved)
    #expect(saved.fileBookmark == (stale ? Data(resolved.path().utf8) : original))
    store.nativeTabChanged(id, url: resolved, title: "Local page")
    #expect(recorder.madeURLs == (stale ? [resolved] : []))
    #expect(recorder.startedURLs == [resolved])
    #expect(recorder.stoppedURLs.isEmpty)
    store.nativeTabChanged(id, url: URL(string: "https://example.test/")!, title: "Web")
    #expect(recorder.stoppedURLs == [resolved])
    #expect(store.fileAccess.heldScopeCount == 0)
    try workspace.flushSaves()
  }

  @Test func failedStaleRenewalRetainsUsableBookmarkAndBalancesDuplicateScopes() throws {
    let (root, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: root) }
    let recorder = BookmarkRecorder()
    recorder.resolution = ResolvedFileBookmark(url: file, isStale: true)
    recorder.canMake = false
    let store = try store(recorder)
    let original = Data([1])
    let opened = store.session.open(file, fileBookmark: original)
    let id = try #require(opened)
    let tab = try #require(store.session.page(forTabID: id)?.tab)
    #expect(store.launchURL(for: tab) == file)
    #expect(store.session.page(forTabID: id)?.tab.fileBookmark == original)
    let duplicateID = try #require(store.duplicateTab(id, in: store.session.selectedSpaceID))
    let duplicate = try #require(store.session.page(forTabID: duplicateID)?.tab)
    #expect(store.launchURL(for: duplicate) == file)
    #expect(recorder.startedURLs == [file, file])
    store.closeTab(id)
    #expect(recorder.stoppedURLs == [file])
    store.fileAccess = FileTabAccess()
    #expect(recorder.stoppedURLs == [file, file])
  }

  @Test func deniedAndMissingFilesNeverLeakOrInventAccess() throws {
    let (root, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: root) }
    let recorder = BookmarkRecorder()
    let store = try store(recorder)
    store.perform(.open(file))
    let tab = try #require(store.session.selectedPage?.tab)
    recorder.resolution = ResolvedFileBookmark(url: file, isStale: true)
    recorder.canStart = false
    #expect(store.launchURL(for: tab) == nil)
    #expect(recorder.stoppedURLs.isEmpty)
    recorder.canStart = true
    try FileManager.default.removeItem(at: file)
    #expect(store.launchURL(for: tab) == nil)
    #expect(recorder.startedURLs == [file, file])
    #expect(recorder.stoppedURLs == [file])
    #expect(recorder.madeURLs == [file])
    #expect(store.fileAccess.heldScopeCount == 0)
    #expect(store.launchURL(for: BrowserTab(url: file)) == nil)
  }

  @Test func systemBookmarkingRoundTripsARealFile() throws {
    let (root, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: root) }
    let access = FileTabAccess(bookmarking: .system)
    guard let bookmark = access.bookmark(for: file) else {
      // Some unsandboxed hosts refuse scoped bookmarks; the injected tests cover the logic.
      return
    }
    let tab = BrowserTab(url: file, fileBookmark: bookmark)

    #expect(access.prepare(tab)?.url.resolvingSymlinksInPath() == file)
    access.release(keeping: [])
  }

  @Test func duplicatingALocalFileTabPreservesItsBookmarkInRegularWindowsOnly() throws {
    let (root, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: root) }
    let recorder = BookmarkRecorder()
    let regular = try store(recorder)
    regular.perform(.open(file))
    let original = try #require(openedTab(in: regular, url: file))

    #expect(regular.canDuplicateTabURL(file))
    let duplicateID = try #require(
      regular.duplicateTab(original.id, in: regular.session.selectedSpaceID))
    let duplicate = try #require(regular.session.page(forTabID: duplicateID)?.tab)
    #expect(duplicate.id != original.id)
    #expect(duplicate.url == file)
    #expect(duplicate.fileBookmark == original.fileBookmark)

    let privateStore = try store(recorder, isPrivate: true)
    privateStore.perform(.open(file))
    let privateTab = try #require(openedTab(in: privateStore, url: file))
    #expect(!privateStore.canDuplicateTabURL(file))
    #expect(
      privateStore.duplicateTab(privateTab.id, in: privateStore.session.selectedSpaceID) == nil)
  }

  @Test func privateWindowExternalDropRejectsLocalFiles() throws {
    let (root, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(
      !BrowserExternalDrop.typeIdentifiers(allowFiles: false).contains(UTType.fileURL.identifier))
    #expect(BrowserExternalDrop.openableURL(from: file as NSURL, allowFiles: false) == nil)
    #expect(BrowserExternalDrop.openableURL(from: file as NSURL, allowFiles: true) == file)
    let web = try #require(URL(string: "https://example.test/page"))
    #expect(BrowserExternalDrop.openableURL(from: web as NSURL, allowFiles: false) == web)
    let provider = try #require(NSItemProvider(contentsOf: file))
    #expect(!BrowserExternalDrop.canReceive([provider], allowFiles: false))
    #expect(!BrowserExternalDrop.receive([provider], allowFiles: false) { _ in })
  }
}
