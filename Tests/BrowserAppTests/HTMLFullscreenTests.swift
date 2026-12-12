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
struct HTMLFullscreenTests {
  private final class FullscreenRuntime: ARCChromiumRuntime {
    var ownerWindowID: String?
    var ownerProfileID: String?
    var fullscreenExits: [[String]] = []
    var evaluations: [String] = []
    override func windowID(forTabID tabID: String) -> String? { ownerWindowID }
    override func profileID(forTabID tabID: String) -> String? { ownerProfileID }

    override func exitFullscreen(
      forTabID tabID: String, windowID: String, profileID: String
    ) -> Bool {
      fullscreenExits.append([profileID, windowID, tabID])
      return false
    }

    override func evaluate(
      inTabID tabID: String, script: String, completion: @escaping @Sendable (String?) -> Void
    ) {
      if script.contains("document.exitFullscreen()") { evaluations.append(tabID) }
      completion(nil)
    }
  }

  @Test func nativeDismissalRestoresChromeEvenIfPageIgnoresExit() throws {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://video.example")!))
    let id = try #require(store.session.selectedPage?.tab.id)
    let runtime = FullscreenRuntime()
    let engine = try BrowserEngine(events: BrowserRuntimeEvents(runtime: runtime), store: store)
    runtime.ownerWindowID = engine.windowID
    let profile = store.session.selectedSpace.profileID.uuidString
    runtime.ownerProfileID = profile
    engine.liveTabs.insert(id)
    defer {
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
    }
    let presentation = HTMLFullscreenPresentation()
    store.bindHTMLFullscreen(presentation)
    engine.receiveTabFullscreen(id.uuidString, active: true)
    #expect(store.isHTMLFullscreen)
    #expect(!store.htmlFullscreenPresented)
    presentation.onPresented?()
    #expect(store.htmlFullscreenPresented)
    presentation.windowWillExitFullScreen(
      Notification(name: NSWindow.willExitFullScreenNotification))
    #expect(!store.isHTMLFullscreen)
    #expect(!store.htmlFullscreenPresented)
    #expect(runtime.fullscreenExits == [[profile, engine.windowID, id.uuidString]])
    #expect(runtime.evaluations.isEmpty)
    engine.receiveTabFullscreen(id.uuidString, active: false)
    store.syncHTMLFullscreen()
    #expect(!store.isHTMLFullscreen)

    engine.receiveTabFullscreen(id.uuidString, active: true)
    runtime.ownerWindowID = "other-window"
    store.exitHTMLFullscreen()
    #expect(!store.isHTMLFullscreen)
    runtime.ownerWindowID = engine.windowID
    engine.receiveTabFullscreen(id.uuidString, active: true)
    runtime.ownerProfileID = UUID().uuidString
    store.exitHTMLFullscreen()
    #expect(!store.isHTMLFullscreen)
    runtime.ownerProfileID = profile
    engine.receiveTabFullscreen(id.uuidString, active: true)
    engine.liveTabs.remove(id)
    store.exitHTMLFullscreen()
    #expect(!store.isHTMLFullscreen)
    #expect(runtime.fullscreenExits.count == 1)
    #expect(runtime.evaluations.isEmpty)
  }

  @Test func dismissalCannotFollowSelectionChangeDuringChromeRestore() throws {
    var session = BrowserSession.fresh()
    let previous = session.open(URL(string: "https://other.example")!)
    let selected = session.open(URL(string: "https://video.example")!)
    let other = try #require(previous)
    let id = try #require(selected)
    let store = BrowserStore(session: session)
    let runtime = FullscreenRuntime()
    let engine = try BrowserEngine(events: BrowserRuntimeEvents(runtime: runtime), store: store)
    defer {
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
    }
    runtime.ownerWindowID = engine.windowID
    runtime.ownerProfileID = session.selectedSpace.profileID.uuidString
    engine.liveTabs.formUnion([id, other])
    engine.receiveTabFullscreen(id.uuidString, active: true)
    #expect(store.isHTMLFullscreen)
    store.onHTMLFullscreenChanged = { [weak store] active in
      if !active { store?.session.selectTab(other, in: session.selectedSpaceID) }
    }
    store.exitHTMLFullscreen()
    #expect(!store.isHTMLFullscreen)
    #expect(store.session.selectedPage?.tab.id == other)
    #expect(runtime.fullscreenExits.isEmpty)
    #expect(runtime.evaluations.isEmpty)
  }

  @Test func splitFullscreenOnlyShowsSelectedPaneAndPreservesLayout() throws {
    var session = BrowserSession.fresh()
    let left = session.open(URL(string: "https://left.example")!)
    let right = session.open(URL(string: "https://right.example")!)
    let first = try #require(left)
    let second = try #require(right)
    let store = BrowserStore(session: session)
    store.splitTabs(first, second)
    store.focusSplitTab(first)
    let original = try #require(store.selectedSplit)
    store.receiveHTMLFullscreen(first, active: true)
    #expect(store.visiblePageIDs == [first])
    store.receiveHTMLFullscreen(second, active: true)
    store.receiveHTMLFullscreen(second, active: false)
    #expect(store.visiblePageIDs == [first])
    store.receiveHTMLFullscreen(first, active: false)
    #expect(store.selectedSplit == original)
    #expect(store.visiblePageIDs == [first, second])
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
    let secondTab = try #require(store.session.selectedSpace.selectedTab)
    _ = events.router.bindTab(secondTab.id.uuidString, windowID: engine.windowID)

    // Returning to the fullscreen tab restores HTML fullscreen until exit arrives.
    store.perform(.tab(space: store.session.selectedSpaceID, tab: firstTab.id))
    engine.reconcile()
    #expect(store.isHTMLFullscreen)
    #expect(transitions == [true, false, true])

    runtime.onTabFullscreenChanged?(firstTab.id.uuidString, false)
    #expect(!store.isHTMLFullscreen)
    #expect(transitions == [true, false, true, false])

    // A background document may not take over on a later selection.
    runtime.onTabFullscreenChanged?(secondTab.id.uuidString, true)
    store.perform(.tab(space: store.session.selectedSpaceID, tab: secondTab.id))
    engine.reconcile()
    #expect(!store.isHTMLFullscreen)
    store.perform(.tab(space: store.session.selectedSpaceID, tab: firstTab.id))
    engine.reconcile()

    // A dead renderer cannot send a final DOM exit event.
    runtime.onTabFullscreenChanged?(firstTab.id.uuidString, true)
    runtime.onRendererGone?(
      firstTab.id.uuidString, store.session.selectedSpace.profileID.uuidString, "crashed", 1)
    #expect(!store.isHTMLFullscreen)
    #expect(transitions == [true, false, true, false, true, false])
  }
}
