// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct HTMLFullscreenTests {
  private final class FullscreenRuntime: ARCChromiumRuntime {
    var ownerWindowID: String?
    override func windowID(forTabID tabID: String) -> String? { ownerWindowID }
  }

  @Test func htmlFullscreenTracksActiveTabAndResetsOnExitOrTabSwitch() throws {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://x.com/i/status/1")!))
    let firstTab = try #require(store.session.selectedSpace.selectedTab)
    let runtime = FullscreenRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(events: events, store: store)
    runtime.ownerWindowID = engine.windowID
    defer { engine.suspensionTask?.cancel() }
    engine.memoryPressureSource?.cancel()
    engine.memoryPressureSource = nil
    engine.reconcile()
    _ = events.router.bindTab(firstTab.id.uuidString, windowID: engine.windowID)

    var transitions: [Bool] = []
    engine.onHTMLFullscreenChanged = { transitions.append($0) }

    runtime.onTabFullscreenChanged?(firstTab.id.uuidString, true)
    #expect(store.isHTMLFullscreen)
    #expect(transitions == [true])

    // Opening and selecting a second tab exits HTML fullscreen chrome cleanly.
    store.perform(.open(URL(string: "https://example.com/")!))
    engine.reconcile()
    #expect(!store.isHTMLFullscreen)
    #expect(transitions == [true, false])

    // Returning to the fullscreen tab restores HTML fullscreen until exit arrives.
    store.perform(.tab(space: store.session.selectedSpaceID, tab: firstTab.id))
    engine.reconcile()
    #expect(store.isHTMLFullscreen)
    #expect(transitions == [true, false, true])

    runtime.onTabFullscreenChanged?(firstTab.id.uuidString, false)
    #expect(!store.isHTMLFullscreen)
    #expect(transitions == [true, false, true, false])
  }
}
