// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

/// Restart Page, a refused reload and a move to another profile or window all close the native
/// document of a tab and open a new one.
@Suite @MainActor
struct UserMuteTests {
  @Test func restartedPageIsMutedInTheTurnThatOpensIt() async throws {
    let browser = try await MutedBrowser()
    defer { browser.engine.suspensionTask?.cancel() }
    #expect(browser.store.performMedia(.setMuted(true), tabID: browser.tab))

    try await browser.restart()
    #expect(browser.runtime.calls == ["open", "mute"])
    #expect(browser.runtime.turnsBetweenOpenAndMute == 0)

    try await browser.restart()
    #expect(browser.runtime.calls == ["open", "mute"])
  }

  @Test func crashedPinThatNeedsANewDocumentStaysMuted() async throws {
    let browser = try await MutedBrowser(isPinned: true)
    defer { browser.engine.suspensionTask?.cancel() }
    #expect(browser.store.performMedia(.setMuted(true), tabID: browser.tab))
    browser.runtime.onRendererGone?(
      browser.tab.uuidString, browser.profile.uuidString, "crashed", 5)
    try await browser.reopen(.normal)
    #expect(browser.runtime.calls == ["open", "mute"])
  }

  @Test func pinWhoseDocumentDisappearedStaysMuted() async throws {
    let browser = try await MutedBrowser(isPinned: true)
    defer { browser.engine.suspensionTask?.cancel() }
    #expect(browser.store.performMedia(.setMuted(true), tabID: browser.tab))
    browser.runtime.destroy(browser.tab.uuidString)
    try #require(!browser.engine.liveTabs.contains(browser.tab))
    try await browser.reopen(.normal)
    #expect(browser.runtime.calls == ["open", "mute"])
  }

  @Test func pageThatMovesToAnotherProfileStaysMuted() async throws {
    let browser = try await MutedBrowser()
    defer { browser.engine.suspensionTask?.cancel() }
    #expect(browser.store.performMedia(.setMuted(true), tabID: browser.tab))
    let created = browser.store.session.createProfile(name: "Work")
    let work = try #require(created)
    browser.runtime.calls = []
    #expect(browser.store.setSpaceProfile(browser.store.session.selectedSpaceID, to: work))
    #expect(await eventually { browser.runtime.calls.contains("open") })
    #expect(browser.runtime.calls == ["open", "mute"])
  }

  @Test(arguments: [true, false])
  func pageThatMovesToAnotherWindowTakesTheUsersMuteAlong(muted: Bool) async throws {
    var session = BrowserSession.fresh()
    let page = try #require(URL(string: "https://music.example/"))
    let opened = session.open(page)
    let tab = try #require(opened)
    let workspace = try BrowserWorkspaceStore(initialSession: session)
    let first = try #require(workspace.workspace.windows.first?.id)
    let second = try workspace.newWindow(from: first)
    let source = try #require(workspace.stores[first])
    let destination = try #require(workspace.stores[second])
    let runtime = MuteRecordingRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engines = try [(first, source), (second, destination)].map { window, store in
      let engine = try BrowserEngine(
        events: events, windowID: window.uuidString, store: store, presentsNativePanels: false)
      store.library.onLoad = nil
      return engine
    }
    defer { for engine in engines { engine.suspensionTask?.cancel() } }
    for engine in engines { engine.reconcile() }
    try #require(await eventually { engines[0].liveTabs.contains(tab) })
    if muted { #expect(source.performMedia(.setMuted(true), tabID: tab)) }

    runtime.calls = []
    #expect(
      destination.onTransferTabFromAnotherWindow?(
        source.dragSessionID, tab, source.session.selectedSpaceID,
        destination.session.selectedSpaceID, nil, nil, nil) == true)
    for engine in engines { engine.reconcile() }
    #expect(await eventually { engines[1].liveTabs.contains(tab) })
    #expect(runtime.opened.filter { $0 == tab.uuidString }.count == 2)
    #expect(runtime.muted == (muted ? [tab.uuidString, tab.uuidString] : []))
    #expect(engines[0].tabsMutedByUser.isEmpty)
  }

  @Test func closedPageIsForgotten() async throws {
    let browser = try await MutedBrowser()
    defer { browser.engine.suspensionTask?.cancel() }
    #expect(browser.store.performMedia(.setMuted(true), tabID: browser.tab))
    browser.runtime.destroy(browser.tab.uuidString)
    #expect(browser.engine.tabsMutedByUser.isEmpty)
  }

  @Test func muteOfASiteOrAnExtensionIsNotTakenOver() async throws {
    let browser = try await MutedBrowser()
    defer { browser.engine.suspensionTask?.cancel() }
    browser.report(muted: true)
    try await browser.restart()
    #expect(browser.runtime.calls == ["open"])
  }

  @Test func tabThatIsAudibleAgainStaysAudible() async throws {
    let browser = try await MutedBrowser()
    defer { browser.engine.suspensionTask?.cancel() }
    #expect(browser.store.performMedia(.setMuted(true), tabID: browser.tab))
    #expect(browser.store.performMedia(.setMuted(false), tabID: browser.tab))
    try await browser.restart()
    #expect(browser.runtime.calls == ["open"])

    // This time an extension takes the user's mute back.
    #expect(browser.store.performMedia(.setMuted(true), tabID: browser.tab))
    browser.report(muted: true)
    browser.report(muted: false)
    try await browser.restart()
    #expect(browser.runtime.calls == ["open"])
  }

  @Test func refusedMuteIsNotRemembered() async throws {
    let browser = try await MutedBrowser()
    defer { browser.engine.suspensionTask?.cancel() }
    browser.runtime.refusesMute = true
    #expect(!browser.store.performMedia(.setMuted(true), tabID: browser.tab))
    browser.runtime.refusesMute = false
    try await browser.restart()
    #expect(browser.runtime.calls == ["open"])
  }
}

/// One window with one live tab.
@MainActor
private final class MutedBrowser {
  let runtime = MuteRecordingRuntime()
  let store: BrowserStore
  let engine: BrowserEngine
  let tab: UUID
  let profile: UUID

  init(isPinned: Bool = false) async throws {
    let owner = BrowserProfile(name: "Music")
    let page = BrowserTab(
      url: try #require(URL(string: "https://music.example/")), isPinned: isPinned)
    let space = BrowserSpace(
      profileID: owner.id, name: "Test", symbol: "globe", tint: .ocean,
      tabs: [page], selectedTabID: page.id)
    store = BrowserStore(
      session: try BrowserSession(profiles: [owner], spaces: [space], selectedSpaceID: space.id))
    (tab, profile) = (page.id, owner.id)
    engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "music-window", store: store,
      presentsNativePanels: false)
    store.library.onLoad = nil
    engine.reconcile()
    let (engine, runtime, tab) = (engine, runtime, tab)
    try #require(await eventually { engine.liveTabs.contains(tab) && runtime.isPlaced })
  }

  func restart() async throws { try await reopen(.newRenderer) }

  /// Reloads in a way that needs a new native document, and waits for it.
  func reopen(_ mode: PageReloadMode) async throws {
    runtime.calls = []
    try #require(store.onReloadPage?(tab, profile, mode) == true)
    let (engine, runtime, tab) = (engine, runtime, tab)
    try #require(
      await eventually { runtime.calls.contains("open") && engine.liveTabs.contains(tab) })
    runtime.onDocumentCommitted?(tab.uuidString, profile.uuidString, false)
  }

  func report(muted: Bool) {
    engine.receiveMediaSession(
      tab.uuidString, payload: ["playbackState": "playing", "title": "Song", "muted": muted])
  }
}

private final class MuteRecordingRuntime: ARCChromiumRuntime, @unchecked Sendable {
  nonisolated(unsafe) var calls: [String] = []
  nonisolated(unsafe) var opened: [String] = []
  nonisolated(unsafe) var muted: [String] = []
  nonisolated(unsafe) var refusesMute = false
  nonisolated(unsafe) var isPlaced = false
  nonisolated(unsafe) var turnsBetweenOpenAndMute: Int?
  nonisolated(unsafe) private var turnsSinceOpen = 0
  nonisolated(unsafe) private var owners: [String: String] = [:]
  nonisolated(unsafe) private var profiles: [String: String] = [:]

  override func isWindowOpenID(_ windowID: String) -> Bool { true }
  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    completion(nil)
  }
  override func windowID(forTabID tabID: String) -> String? { owners[tabID] }
  override func profileID(forTabID tabID: String) -> String? { profiles[tabID] }

  override func openTabID(_ tabID: String, profileID: String, windowID: String, url: String) throws
  {
    owners[tabID] = windowID
    profiles[tabID] = profileID
    calls.append("open")
    opened.append(tabID)
    turnsSinceOpen = 0
    DispatchQueue.main.async { self.turnsSinceOpen += 1 }
  }

  override func setMuted(_ muted: Bool, tabID: String) -> Bool {
    guard owners[tabID] != nil, !refusesMute else { return false }
    calls.append(muted ? "mute" : "unmute")
    if muted { self.muted.append(tabID) }
    turnsBetweenOpenAndMute = turnsSinceOpen
    return true
  }

  override func closeTabID(_ tabID: String) {
    DispatchQueue.main.async { self.destroy(tabID) }
  }

  override func discardTabID(_ tabID: String) { closeTabID(tabID) }

  func destroy(_ tabID: String) {
    guard let windowID = owners.removeValue(forKey: tabID) else { return }
    profiles[tabID] = nil
    onTabClosed?(tabID, windowID)
  }

  override func reloadTabID(_ tabID: String, profileID: String, mode: ARCPageReloadMode) -> Bool {
    false
  }

  override func placeTabIDs(
    _ tabIDs: [String], pinnedIDs: [String], profileID: String, windowID: String
  ) -> Bool {
    isPlaced = true
    return true
  }

  override func extensions(forProfileID profileID: String) -> [[String: Any]] { [] }
  override func refreshDownloads(forProfileID profileID: String) {}
}
