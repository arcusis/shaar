// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct EngineOpenedTabAdoptionTests {
  @Test func engineOpenedWelcomeTabIsPlacedAfterTheEventCallbackReturns() async throws {
    let (store, opener) = try makeStore()
    let runtime = EngineOpenedTabRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "welcome-window", store: store,
      presentsNativePanels: false)
    defer { engine.suspensionTask?.cancel() }
    store.library.onLoad = nil
    engine.reconcile()
    try await waitUntilReady(engine, runtime: runtime, opener: opener)

    let welcome = UUID()
    let profile = store.session.selectedSpace.profileID.uuidString
    runtime.owners[welcome.uuidString] = engine.windowID
    let placesBefore = runtime.placements.count
    runtime.insideEngineEvent = true
    runtime.onNewTab?(
      welcome.uuidString, profile, "https://bitwarden.com/browser-start", opener.id.uuidString, true
    )
    runtime.insideEngineEvent = false

    #expect(runtime.reentrantPlaces == 0)
    #expect(runtime.placements.count == placesBefore)
    #expect(store.session.page(forTabID: welcome)?.tab.url.host() == "bitwarden.com")
    #expect(engine.liveTabs.contains(welcome))

    for _ in 0..<40 where runtime.placements.count == placesBefore {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(runtime.reentrantPlaces == 0)
    let placed = try #require(runtime.placements.last)
    #expect(placed.contains(opener.id.uuidString))
    #expect(placed.contains(welcome.uuidString))
    #expect(runtime.placements.count == placesBefore + 1)
  }

  @Test func rejectedEngineOpenedTabIsDiscardedAfterTheEventCallbackReturns() async throws {
    let (store, opener) = try makeStore()
    let runtime = EngineOpenedTabRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "welcome-window", store: store,
      presentsNativePanels: false)
    defer { engine.suspensionTask?.cancel() }
    store.library.onLoad = nil
    engine.reconcile()
    try await waitUntilReady(engine, runtime: runtime, opener: opener)

    let rejected = UUID()
    runtime.owners[rejected.uuidString] = engine.windowID
    runtime.insideEngineEvent = true
    runtime.onNewTab?(
      rejected.uuidString, store.session.selectedSpace.profileID.uuidString,
      "chrome-extension://nngceckbapebfimnlniiiahkandclblb/welcome.html", opener.id.uuidString, true
    )
    runtime.insideEngineEvent = false

    #expect(runtime.reentrantDiscards == 0)
    #expect(runtime.discards.isEmpty)
    #expect(store.session.page(forTabID: rejected) == nil)
    for _ in 0..<40 where runtime.discards.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(runtime.discards == [rejected.uuidString])
    #expect(runtime.reentrantDiscards == 0)
  }

  @Test func droppedLocalFileOpenedFromWebPageIsAdoptedWithBookmark() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "note שלום.html")
    try Data("<h1>Dropped</h1>".utf8).write(to: file)
    let canonical = file.resolvingSymlinksInPath().standardizedFileURL

    let (store, opener) = try makeStore()
    store.fileAccess = FileTabAccess(
      bookmarking: FileBookmarking(
        make: { Data($0.path().utf8) },
        resolve: { _ in nil },
        startAccess: { _ in false },
        stopAccess: { _ in }))
    let runtime = EngineOpenedTabRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "drop-window", store: store,
      presentsNativePanels: false)
    defer { engine.suspensionTask?.cancel() }
    store.library.onLoad = nil
    engine.reconcile()
    try await waitUntilReady(engine, runtime: runtime, opener: opener)

    let dropped = UUID()
    let profile = store.session.selectedSpace.profileID.uuidString
    runtime.owners[dropped.uuidString] = engine.windowID
    let placesBefore = runtime.placements.count
    runtime.insideEngineEvent = true
    runtime.onNewTab?(
      dropped.uuidString, profile, file.absoluteString, opener.id.uuidString, true
    )
    runtime.insideEngineEvent = false

    #expect(runtime.reentrantPlaces == 0)
    #expect(engine.liveTabs.contains(dropped))
    let adopted = try #require(store.session.page(forTabID: dropped)?.tab)
    #expect(adopted.url == canonical)
    #expect(adopted.fileBookmark == Data(canonical.path().utf8))
    #expect(store.session.selectedPage?.tab.id == dropped)
    #expect(store.session.page(forTabID: opener.id)?.tab.url == opener.url)

    for _ in 0..<40 where runtime.placements.count == placesBefore {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(runtime.discards.isEmpty)
    let placed = try #require(runtime.placements.last)
    #expect(placed.contains(opener.id.uuidString))
    #expect(placed.contains(dropped.uuidString))
  }

  @Test func localFilePopupFromNonWebOpenerBackgroundOrDirectoryIsRejected() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let openerFile = root.appending(path: "opener.html")
    let targetFile = root.appending(path: "secret.html")
    try Data("<h1>Opener</h1>".utf8).write(to: openerFile)
    try Data("<h1>Secret</h1>".utf8).write(to: targetFile)

    let (store, webOpener) = try makeStore()
    let openedLocal = store.session.open(openerFile)
    let localOpenerID = try #require(openedLocal)
    let runtime = EngineOpenedTabRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "drop-window", store: store,
      presentsNativePanels: false)
    defer { engine.suspensionTask?.cancel() }
    store.library.onLoad = nil
    engine.reconcile()
    try await waitUntilReady(engine, runtime: runtime, opener: webOpener)

    let profile = store.session.selectedSpace.profileID.uuidString
    let dirWithoutSlash = URL(fileURLWithPath: root.path, isDirectory: false)
    let cases: [(address: String, opener: String?, foreground: Bool)] = [
      (targetFile.absoluteString, localOpenerID.uuidString, true),
      (targetFile.absoluteString, nil, true),
      (targetFile.absoluteString, webOpener.id.uuidString, false),
      (root.absoluteString, webOpener.id.uuidString, true),
      (dirWithoutSlash.absoluteString, webOpener.id.uuidString, true),
    ]
    var expectedDiscards: [String] = []
    for testCase in cases {
      let id = UUID()
      expectedDiscards.append(id.uuidString)
      runtime.owners[id.uuidString] = engine.windowID
      runtime.insideEngineEvent = true
      runtime.onNewTab?(
        id.uuidString, profile, testCase.address, testCase.opener, testCase.foreground)
      runtime.insideEngineEvent = false
      #expect(store.session.page(forTabID: id) == nil)
      #expect(!engine.liveTabs.contains(id))
    }

    for _ in 0..<40 where runtime.discards.count < expectedDiscards.count {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(runtime.discards == expectedDiscards)
    #expect(runtime.reentrantDiscards == 0)
  }

  /// A loaded profile with no live tab in the window has no engine browser there. Placing its
  /// empty tab list is refused with SHAAR_NOT_FOUND on every reconcile, so it is not sent (#3849).
  @Test func profileWithoutLiveTabsIsNotPlaced() async throws {
    let (store, opener) = try makeStore()
    let idle = BrowserProfile(name: "Idle")
    let idleSpace = BrowserSpace(
      profileID: idle.id, name: "Idle", symbol: "globe", tint: .ocean, tabs: [],
      selectedTabID: nil)
    store.session = try BrowserSession(
      profiles: store.session.profiles + [idle], spaces: store.session.spaces + [idleSpace],
      selectedSpaceID: store.session.selectedSpaceID)
    let runtime = EngineOpenedTabRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "welcome-window", store: store,
      presentsNativePanels: false)
    defer { engine.suspensionTask?.cancel() }
    store.library.onLoad = nil
    engine.reconcile()
    try await waitUntilReady(engine, runtime: runtime, opener: opener)
    for _ in 0..<40 where !runtime.loadedProfiles.contains(idle.id.uuidString) {
      try await Task.sleep(for: .milliseconds(10))
    }
    engine.reconcile()

    #expect(runtime.loadedProfiles.contains(idle.id.uuidString))
    #expect(!runtime.placedProfiles.contains(idle.id.uuidString))
    #expect(runtime.placements.allSatisfy { !$0.isEmpty })
  }

  private func waitUntilReady(
    _ engine: BrowserEngine, runtime: EngineOpenedTabRuntime, opener: BrowserTab
  ) async throws {
    for _ in 0..<40 where !engine.liveTabs.contains(opener.id) || runtime.placements.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(engine.liveTabs.contains(opener.id))
    #expect(!runtime.placements.isEmpty)
  }

  private func makeStore() throws -> (BrowserStore, BrowserTab) {
    let profile = BrowserProfile(name: "Extensions")
    let opener = BrowserTab(url: URL(string: "https://chromewebstore.google.com/detail/bitwarden")!)
    let space = BrowserSpace(
      profileID: profile.id, name: "Test", symbol: "globe", tint: .ocean,
      tabs: [opener], selectedTabID: opener.id)
    return (
      BrowserStore(
        session: try BrowserSession(
          profiles: [profile], spaces: [space], selectedSpaceID: space.id)), opener
    )
  }
}

private final class EngineOpenedTabRuntime: ARCChromiumRuntime, @unchecked Sendable {
  nonisolated(unsafe) var owners: [String: String] = [:]
  nonisolated(unsafe) var placements: [[String]] = []
  nonisolated(unsafe) var placedProfiles: [String] = []
  nonisolated(unsafe) var loadedProfiles: Set<String> = []
  nonisolated(unsafe) var discards: [String] = []
  nonisolated(unsafe) var insideEngineEvent = false
  nonisolated(unsafe) var reentrantPlaces = 0
  nonisolated(unsafe) var reentrantDiscards = 0

  override func isWindowOpenID(_ windowID: String) -> Bool { true }

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    loadedProfiles.insert(profileID)
    completion(nil)
  }

  override func openTabID(_ tabID: String, profileID: String, windowID: String, url: String) throws
  {
    owners[tabID] = windowID
  }

  override func windowID(forTabID tabID: String) -> String? { owners[tabID] }

  override func placeTabIDs(
    _ tabIDs: [String], pinnedIDs: [String], profileID: String, windowID: String
  ) -> Bool {
    if insideEngineEvent { reentrantPlaces += 1 }
    placements.append(tabIDs)
    placedProfiles.append(profileID)
    return true
  }

  override func discardTabID(_ tabID: String) {
    if insideEngineEvent { reentrantDiscards += 1 }
    discards.append(tabID)
    owners[tabID] = nil
  }

  override func extensions(forProfileID profileID: String) -> [[String: Any]] { [] }

  override func refreshDownloads(forProfileID profileID: String) {}
}
