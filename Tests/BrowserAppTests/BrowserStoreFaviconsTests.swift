// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct BrowserStoreFaviconsTests {
  @Test func privatePagesIgnoreSavedIconsButUseTheirLiveIcon() throws {
    let profileID = UUID()
    let tabID = UUID()
    let session = try BrowserSession.privateWindow(sourceProfileID: profileID, firstTabID: tabID)
    let store = BrowserStore(privateSession: session)
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let cache = FaviconCache(directory: directory)
    cache.store(FaviconFixture.icon(.red), for: tabID, profileID: profileID)
    store.faviconCache = cache

    #expect(store.favicon(forPage: tabID) == nil)

    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: ARCChromiumRuntime()), store: store)
    defer { engine.suspensionTask?.cancel() }
    engine.memoryPressureSource?.cancel()
    engine.memoryPressureSource = nil
    engine.seedFavicon(FaviconFixture.icon(.blue), for: tabID)

    let live = try #require(store.favicon(forPage: tabID))
    #expect(FaviconFixture.matches(live, .blue))
  }

  @Test func regularUnpinnedTabsPersistFaviconsAndFallBackByHostWhenSleeping() throws {
    let store = BrowserStore()
    let profileID = store.session.selectedSpace.profileID
    store.perform(.open(URL(string: "https://app.clickup.com/tasks")!))
    let firstTab = try #require(store.session.selectedSpace.selectedTab)
    store.perform(.open(URL(string: "https://app.clickup.com/list")!))
    let secondTab = try #require(store.session.selectedSpace.selectedTab)
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let cache = FaviconCache(directory: directory)
    store.faviconCache = cache

    #expect(store.remembersFavicon(forTab: firstTab.id))
    store.rememberFavicon(FaviconFixture.icon(.green), forTab: firstTab.id, host: "app.clickup.com")

    // Both the tab itself and an unloaded sibling tab on the same host resolve the cached icon.
    let cachedFirst = try #require(store.favicon(for: firstTab, profileID: profileID))
    #expect(FaviconFixture.matches(cachedFirst, .green))

    let cachedSibling = try #require(store.favicon(for: secondTab, profileID: profileID))
    #expect(FaviconFixture.matches(cachedSibling, .green))
  }
}
