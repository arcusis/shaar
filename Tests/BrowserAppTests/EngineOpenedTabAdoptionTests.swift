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

  @Test(arguments: [
    "chrome-extension://nngceckbapebfimnlniiiahkandclblb/welcome.html",
    "blob:null/550e8400", "blob:file:///Users/example/page.html",
  ])
  func rejectedEngineOpenedTabIsDiscardedAfterTheEventCallbackReturns(address: String) async throws
  {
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
      rejected.uuidString, store.session.selectedSpace.profileID.uuidString, address,
      opener.id.uuidString, true)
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

  @Test(arguments: ["blob:https://shop.example/550e8400", "blob:http://localhost:3000/550e8400"])
  func openedBlobPageStaysOpenAndIsNeverPutToSleep(address: String) async throws {
    let (store, opener) = try makeStore()
    let runtime = EngineOpenedTabRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "blob-window", store: store,
      presentsNativePanels: false)
    defer { engine.suspensionTask?.cancel() }
    store.library.onLoad = nil
    engine.reconcile()
    try await waitUntilReady(engine, runtime: runtime, opener: opener)

    let page = UUID()
    let profile = store.session.selectedSpace.profileID
    runtime.owners[page.uuidString] = engine.windowID
    runtime.onNewTab?(page.uuidString, profile.uuidString, address, opener.id.uuidString, true)

    #expect(store.session.selectedPage?.tab.id == page)
    #expect(store.session.selectedPage?.tab.url.absoluteString == address)
    #expect(engine.liveTabs.contains(page))
    let candidates = engine.sleepingCandidates(in: store)
    #expect(candidates.first { $0.id == page }?.keepAlive == true)
    #expect(candidates.first { $0.id == opener.id }?.keepAlive == false)

    #expect(store.onReloadPage?(page, profile, .newRenderer) == false)
    #expect(runtime.closes.isEmpty)
    #expect(store.onReloadPage?(opener.id, profile, .newRenderer) == true)
    #expect(runtime.closes == [opener.id.uuidString])
  }

  @Test func blankPageThatLoadsABlobAddressUpdatesItsTab() async throws {
    let (store, opener) = try makeStore()
    let runtime = EngineOpenedTabRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "blob-window", store: store,
      presentsNativePanels: false)
    defer { engine.suspensionTask?.cancel() }
    store.library.onLoad = nil
    engine.reconcile()
    try await waitUntilReady(engine, runtime: runtime, opener: opener)

    let page = UUID()
    let profile = store.session.selectedSpace.profileID.uuidString
    runtime.owners[page.uuidString] = engine.windowID
    runtime.profiles[page.uuidString] = profile
    runtime.onNewTab?(page.uuidString, profile, "", opener.id.uuidString, true)
    #expect(store.session.selectedPage?.tab.url.absoluteString == "about:blank")

    let address = "blob:https://shop.example/550e8400"
    runtime.onTabChanged?(page.uuidString, address, "Receipt", false, false, false)

    #expect(store.session.selectedPage?.tab.url.absoluteString == address)
    #expect(store.session.selectedPage?.tab.title == "Receipt")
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
  nonisolated(unsafe) var profiles: [String: String] = [:]
  nonisolated(unsafe) var closes: [String] = []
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

  override func profileID(forTabID tabID: String) -> String? { profiles[tabID] }

  override func closeTabID(_ tabID: String) { closes.append(tabID) }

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
