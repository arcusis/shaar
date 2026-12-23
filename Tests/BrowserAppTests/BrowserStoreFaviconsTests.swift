// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation
import Observation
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

  /// Every row of the sidebar asks for its icon. If the answer depended on the session, one new
  /// title would send all rows through all tabs again.
  @Test(arguments: [false, true])
  func theIconOfATabDoesNotDependOnTheSession(isPinned: Bool) {
    let store = BrowserStore()
    let profileID = store.session.selectedSpace.profileID
    let tab = BrowserTab(url: URL(string: "https://site.example")!, isPinned: isPinned)
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let cache = FaviconCache(directory: directory)
    store.faviconCache = cache
    nonisolated(unsafe) var looksAgain = 0
    func look() {
      withObservationTracking {
        _ = store.favicon(for: tab, profileID: profileID)
      } onChange: {
        looksAgain += 1
      }
    }

    look()
    store.perform(.open(URL(string: "https://other.example")!))
    #expect(looksAgain == 0)
    cache.store(FaviconFixture.icon(.green), for: tab.id, profileID: profileID, host: nil)
    #expect(looksAgain == 1)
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
