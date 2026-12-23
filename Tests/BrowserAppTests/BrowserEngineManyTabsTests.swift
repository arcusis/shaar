// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor struct BrowserEngineManyTabsTests {
  @Test func onlyOpenPagesCostEngineQuestions() async throws {
    let store = BrowserStore(session: try Self.session(spaces: 30, tabsPerSpace: 100))
    let runtime = CountingTabRuntime()
    let engine = try Self.engine(store: store, runtime: runtime)
    defer { Self.stop(engine) }
    engine.reconcile()
    #expect(await eventually { runtime.opened.count == 1 })
    try await Task.sleep(for: .milliseconds(20))

    let selected = try #require(store.session.selectedPage?.tab)
    #expect(runtime.opened == [selected.id.uuidString])
    runtime.ownerQuestions = 0
    engine.reconcile()

    #expect(runtime.ownerQuestions < 10)
    #expect(runtime.opened == [selected.id.uuidString])
  }

  /// Chromium knows nothing about these tabs, so no question about them could ever end.
  @Test func savedTabsOfTheMacOSWebEngineWaitUntilTheyAreSelected() async throws {
    let store = BrowserStore(session: try Self.session(spaces: 30, tabsPerSpace: 100))
    let runtime = CountingTabRuntime()
    let webKitTabs = WebKitTabs(isEnabled: true, stores: WebKitTabFixture.temporaryStores())
    let engine = try Self.engine(store: store, runtime: runtime, webKitTabs: webKitTabs)
    defer {
      Self.stop(engine)
      webKitTabs.closeAll()
    }
    let space = store.session.spaces[0]
    let address = try #require(URL(string: "https://player.example/"))
    store.preferences.choosePageEngine(
      .webKit, forSite: "player.example", profileID: space.profileID)
    let saved = (0..<100).compactMap { _ in store.session.open(address) }
    #expect(saved.count == 100)
    store.perform(.tab(space: space.id, tab: space.tabs[0].id))
    engine.reconcile()
    #expect(await eventually { runtime.opened.count == 1 })
    try await Task.sleep(for: .milliseconds(20))
    runtime.ownerQuestions = 0
    engine.reconcile()
    #expect(runtime.ownerQuestions < 10)
    #expect(!saved.contains { webKitTabs.page($0) != nil })

    store.perform(.tab(space: space.id, tab: saved[50]))
    engine.reconcile()
    #expect(await eventually { webKitTabs.page(saved[50]) != nil })
    runtime.ownerQuestions = 0
    engine.reconcile()
    #expect(runtime.ownerQuestions < 10)
    #expect(saved.filter { webKitTabs.page($0) != nil } == [saved[50]])
    #expect(runtime.opened == [space.tabs[0].id.uuidString])
  }

  @Test func aTabHeldByAnotherWindowIsStillAwaited() async throws {
    let store = BrowserStore(session: try Self.session(spaces: 1, tabsPerSpace: 3))
    let runtime = CountingTabRuntime()
    let engine = try Self.engine(store: store, runtime: runtime)
    defer { Self.stop(engine) }
    let other = BrowserRuntimeClient(windowID: "other-window", profileIDs: { [] })
    let router = engine.events.router
    try router.register(other)
    let arriving = store.session.spaces[0].tabs[2].id.uuidString
    #expect(router.bindTab(arriving, windowID: other.windowID))
    engine.reconcile()
    #expect(await eventually { runtime.opened.count == 1 })
    #expect(!runtime.opened.contains(arriving))

    router.forgetTab(arriving, windowID: other.windowID)
    #expect(await eventually { runtime.opened.contains(arriving) })
  }

  private static func session(spaces count: Int, tabsPerSpace: Int) throws -> BrowserSession {
    let profile = BrowserProfile(name: "Profile")
    let spaces = (0..<count).map { space in
      BrowserSpace(
        profileID: profile.id, name: "Space \(space)", symbol: "house", tint: .ocean,
        tabs: (0..<tabsPerSpace).map {
          BrowserTab(url: URL(string: "https://example.com/\(space)/\($0)")!)
        })
    }
    return try BrowserSession(profiles: [profile], spaces: spaces, selectedSpaceID: spaces[0].id)
  }

  private static func engine(
    store: BrowserStore, runtime: ARCChromiumRuntime, webKitTabs: WebKitTabs = WebKitTabs()
  ) throws -> BrowserEngine {
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "window", store: store,
      presentsNativePanels: false, lazyPinnedTabs: true,
      webKitTabs: webKitTabs)
    store.library.onLoad = nil
    return engine
  }

  private static func stop(_ engine: BrowserEngine) {
    engine.suspensionTask?.cancel()
    engine.memoryPressureSource?.cancel()
    engine.memoryPressureSource = nil
  }
}

private final class CountingTabRuntime: ARCChromiumRuntime, @unchecked Sendable {
  nonisolated(unsafe) var ownerQuestions = 0
  nonisolated(unsafe) var opened: [String] = []
  nonisolated(unsafe) private var windows: [String: String] = [:]

  override func isWindowOpenID(_ windowID: String) -> Bool { true }

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    completion(nil)
  }

  override func openTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) throws {
    opened.append(tabID)
    windows[tabID] = windowID
  }

  override func windowID(forTabID tabID: String) -> String? {
    ownerQuestions += 1
    return windows[tabID]
  }

  override func activateProfileID(_ profileID: String, windowID: String) {}
  override func activateTabID(_ tabID: String) {}
  override func extensions(forProfileID profileID: String) -> [[String: Any]] { [] }
  override func placeTabIDs(
    _ tabIDs: [String], pinnedIDs: [String], profileID: String, windowID: String
  ) -> Bool { true }
  override func refreshDownloads(forProfileID profileID: String) {}
}
