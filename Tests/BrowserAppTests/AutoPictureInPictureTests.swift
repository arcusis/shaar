// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import XCTest

@testable import ArcusisBrowser

@MainActor
final class AutoPictureInPictureTests: XCTestCase {
  private var entered: [UUID] = []
  private var exited: [UUID] = []
  private var chromiumPages: Set<UUID> = []
  private let video = MediaSessionState(
    playbackState: .playing, actions: [.play, .pause], hasVideo: true)

  private func controller() -> AutoPictureInPicture {
    AutoPictureInPicture(
      engine: .init(
        enter: { [unowned self] in entered.append($0) },
        exit: { [unowned self] in exited.append($0) },
        handlesAutomatically: { [unowned self] in chromiumPages.contains($0) }))
  }

  func testLeavingPlayingVideoOpensAndReturningCloses() {
    let pip = controller()
    let page = UUID()
    let other = UUID()
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    pip.visiblePagesChanged(to: [other], sessions: [page: video], allowed: { _ in true })
    XCTAssertEqual(entered, [page])
    pip.pictureInPictureChanged(page, active: true)
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    XCTAssertEqual(exited, [page])
  }

  func testOnlyAudiblePlayingVideoQualifies() {
    var paused = video
    paused.playbackState = .paused
    var audio = video
    audio.hasVideo = false
    var silent = video
    silent.silent = true
    for state in [paused, audio, silent] {
      let pip = controller()
      let page = UUID()
      pip.visiblePagesChanged(to: [page], sessions: [page: state], allowed: { _ in true })
      pip.visiblePagesChanged(to: [], sessions: [page: state], allowed: { _ in true })
    }
    XCTAssertEqual(entered, [])
  }

  func testSiteSettingOffKeepsPageInTab() {
    let pip = controller()
    let page = UUID()
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in false })
    pip.visiblePagesChanged(to: [], sessions: [page: video], allowed: { _ in false })
    XCTAssertEqual(entered, [])
  }

  func testChromiumOwnAutomaticWindowIsNotRequestedTwice() {
    let pip = controller()
    let page = UUID()
    chromiumPages = [page]
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [page: video], allowed: { _ in true })
    XCTAssertEqual(entered, [])
    pip.pictureInPictureChanged(page, active: true)
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    XCTAssertEqual(exited, [page], "returning still closes the automatic window")
  }

  func testManualWindowStaysWhenReturning() {
    let pip = controller()
    let page = UUID()
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    pip.pictureInPictureChanged(page, active: true)
    pip.visiblePagesChanged(to: [], sessions: [page: video], allowed: { _ in true })
    XCTAssertEqual(entered, [], "already open")
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    XCTAssertEqual(exited, [], "the user opened it; Shaar leaves it")
  }

  func testWindowOpeningAfterReturnCloses() {
    let pip = controller()
    let page = UUID()
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [page: video], allowed: { _ in true })
    pip.visiblePagesChanged(to: [page], sessions: [page: video], allowed: { _ in true })
    XCTAssertEqual(exited, [], "nothing open yet")
    pip.pictureInPictureChanged(page, active: true)
    XCTAssertEqual(exited, [page])
  }

  func testLateMediaReportStartsPictureInPictureForAnAlreadyHiddenPage() {
    let pip = controller()
    let page = UUID()
    pip.visiblePagesChanged(to: [page], sessions: [:], allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [:], allowed: { _ in true })
    pip.visiblePagesChanged(to: [], sessions: [page: video], allowed: { _ in true })
    XCTAssertEqual(entered, [page])
  }

  func testBackgroundWindowMakesItsSelectedPageEligibleForAutomaticPiP() {
    let page = UUID()
    XCTAssertEqual(
      BrowserEngine.visiblePagesForAutomaticPictureInPicture(
        [page], windowVisible: true, key: false, miniaturized: false), [])
    XCTAssertEqual(
      BrowserEngine.visiblePagesForAutomaticPictureInPicture(
        [page], windowVisible: true, key: true, miniaturized: false), [page])
    XCTAssertEqual(
      BrowserEngine.visiblePagesForAutomaticPictureInPicture(
        [page], windowVisible: true, key: true, miniaturized: true), [])
    XCTAssertEqual(
      BrowserEngine.visiblePagesForAutomaticPictureInPicture(
        [page], windowVisible: false, key: false, miniaturized: false), [page],
      "hidden verification windows keep tab-switch semantics without ordering on screen")
    XCTAssertEqual(
      BrowserEngine.visiblePagesForAutomaticPictureInPicture(
        [page], windowVisible: true, key: false, miniaturized: false,
        occlusionVisible: true, isOnActiveSpace: true, multiScreen: true), [page],
      "multi-screen visible window stays on screen when switching to another app on another display"
    )
    XCTAssertEqual(
      BrowserEngine.visiblePagesForAutomaticPictureInPicture(
        [page], windowVisible: true, key: false, miniaturized: false,
        occlusionVisible: false, isOnActiveSpace: true, multiScreen: true), [],
      "multi-screen occluded window still triggers automatic PiP")
    XCTAssertEqual(
      BrowserEngine.visiblePagesForAutomaticPictureInPicture(
        [page], windowVisible: true, key: false, miniaturized: false,
        occlusionVisible: true, isOnActiveSpace: false, multiScreen: true), [],
      "window on another macOS Space still triggers automatic PiP")
  }

  func testActiveMeetingCaptureEntersPictureInPictureWhenLeavingTab() {
    let pip = controller()
    let meeting = UUID()
    let other = UUID()
    pip.visiblePagesChanged(
      to: [meeting], sessions: [:], capturingPages: [meeting], allowed: { _ in true })
    pip.visiblePagesChanged(
      to: [other], sessions: [:], capturingPages: [meeting], allowed: { _ in true })
    XCTAssertEqual(entered, [meeting])
    pip.pictureInPictureChanged(meeting, active: true)
    pip.visiblePagesChanged(
      to: [meeting], sessions: [:], capturingPages: [meeting], allowed: { _ in true })
    XCTAssertEqual(exited, [meeting])
  }

  func testStoreSettingIsPerSiteAndProfile() throws {
    var session = BrowserSession.fresh()
    let video = try XCTUnwrap(session.open(URL(string: "https://www.youtube.com/watch?v=1")!))
    let store = BrowserStore(session: session)
    let profile = store.session.selectedSpace.profileID
    var changes: [(String, UUID)] = []
    store.onAutomaticPictureInPictureChanged = { changes.append(($0, $1)) }
    let watch = URL(string: "https://www.youtube.com/watch?v=2")!
    XCTAssertTrue(store.automaticPictureInPictureAllowed(for: watch, profileID: profile))
    XCTAssertTrue(store.automaticPictureInPictureAllowed(forTab: video))

    store.setAutomaticPictureInPicture(false, for: watch, profileID: profile)
    XCTAssertFalse(store.automaticPictureInPictureAllowed(forTab: video))
    XCTAssertTrue(
      store.automaticPictureInPictureAllowed(
        for: URL(string: "https://vimeo.com")!, profileID: profile))
    XCTAssertTrue(store.automaticPictureInPictureAllowed(for: watch, profileID: UUID()))
    XCTAssertEqual(changes.map(\.0), ["www.youtube.com"])

    store.setAutomaticPictureInPicture(true, for: watch, profileID: profile)
    XCTAssertTrue(store.automaticPictureInPictureAllowed(forTab: video))
  }

  func testReplyThatArrivesBeforeActivationIsArmedDoesNotWait() {
    let gate = PictureInPictureEnterGate()
    var activations = 0
    gate.startSwitch()
    let started = gate.begin()
    gate.end(generation: started)
    let deferred = gate.deferActivationIfRequested(timeout: 1) { activations += 1 }
    XCTAssertFalse(deferred)
    XCTAssertEqual(activations, 0)
  }

  func testEnterReplyActivatesOnceAndCancelsTheFallback() {
    let gate = PictureInPictureEnterGate()
    var activations = 0
    gate.startSwitch()
    let started = gate.begin()
    XCTAssertTrue(gate.deferActivationIfRequested(timeout: 0.05) { activations += 1 })
    gate.end(generation: started)
    XCTAssertEqual(activations, 1)
    gate.end(generation: started)
    let quiet = expectation(description: "cancelled fallback stays quiet")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
      XCTAssertEqual(activations, 1)
      quiet.fulfill()
    }
    wait(for: [quiet], timeout: 1)
  }

  func testSwitchWithoutAPlayingVideoDoesNotWait() {
    let gate = PictureInPictureEnterGate()
    var activations: [String] = []
    gate.startSwitch()
    let playing = gate.begin()
    XCTAssertTrue(gate.deferActivationIfRequested(timeout: 1) { activations.append("playing") })

    gate.startSwitch()
    let started = Date()
    let deferred = gate.deferActivationIfRequested(timeout: 1) { activations.append("plain") }
    XCTAssertFalse(deferred)
    XCTAssertLessThan(Date().timeIntervalSince(started), 0.1)
    gate.end(generation: playing)
    XCTAssertEqual(activations, [])
  }

  func testLostEnterReplyUsesTheFallbackOnce() {
    let gate = PictureInPictureEnterGate()
    var activations = 0
    gate.startSwitch()
    let started = gate.begin()
    XCTAssertTrue(gate.deferActivationIfRequested(timeout: 0.05) { activations += 1 })
    let fired = expectation(description: "fallback activated")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
      XCTAssertEqual(activations, 1)
      gate.end(generation: started)
      XCTAssertEqual(activations, 1)
      fired.fulfill()
    }
    wait(for: [fired], timeout: 1)
  }

  func testTwoQuickSwitchesDropTheStaleActivation() {
    let gate = PictureInPictureEnterGate()
    var activations: [String] = []
    gate.startSwitch()
    let first = gate.begin()
    XCTAssertTrue(gate.deferActivationIfRequested(timeout: 0.05) { activations.append("first") })

    gate.startSwitch()
    let second = gate.begin()
    XCTAssertTrue(gate.deferActivationIfRequested(timeout: 1) { activations.append("second") })
    gate.end(generation: first)
    XCTAssertEqual(activations, [], "the first switch was replaced")
    gate.end(generation: second)
    XCTAssertEqual(activations, ["second"])

    let quiet = expectation(description: "replaced fallback stays quiet")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
      XCTAssertEqual(activations, ["second"])
      quiet.fulfill()
    }
    wait(for: [quiet], timeout: 1)
  }

  func testSiteSettingPersists() {
    let file = FileManager.default.temporaryDirectory.appending(
      path: "\(UUID().uuidString)/preferences.json")
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let profile = UUID()
    BrowserPreferencesStore(fileURL: file)
      .setAutomaticPictureInPicture(false, on: "www.youtube.com", for: profile)
    let reloaded = BrowserPreferencesStore(fileURL: file)
    XCTAssertFalse(reloaded.allowsAutomaticPictureInPicture(on: "www.youtube.com", for: profile))
    XCTAssertTrue(reloaded.allowsAutomaticPictureInPicture(on: "vimeo.com", for: profile))
    XCTAssertNil(reloaded.storageNotice)
  }

  func testReentrantReconcileForSameTargetPreservesGateAndRunsLatestClosure() {
    let gate = PictureInPictureEnterGate()
    let playing = UUID()
    let target = Set([UUID()])
    var activations: [String] = []

    gate.startSwitch(target: target)
    _ = gate.begin(for: playing)
    XCTAssertTrue(
      gate.deferActivationIfRequested(timeout: 0.4) { activations.append("gen1") })

    // Re-entrant reconcile for the same target preserves the wait and updates the closure.
    XCTAssertTrue(
      gate.updatePendingSwitch(for: target) { activations.append("gen2") })
    XCTAssertEqual(activations, [], "re-entrant reconcile must not activate prematurely")

    // Different target does not match.
    XCTAssertFalse(
      gate.updatePendingSwitch(for: [UUID()]) { activations.append("other") })

    // Confirming PiP opened releases the gate and runs the latest closure once.
    gate.pictureInPictureOpened(for: playing)
    XCTAssertEqual(activations, ["gen2"])
  }

  func testSyncEnterTrueHoldsGateUntilPiPOpensWhileFalseReleasesImmediately() async throws {
    let profile = BrowserProfile(name: "Default")
    let videoTab = BrowserTab(url: URL(string: "https://www.youtube.com/watch?v=1")!)
    let otherTab = BrowserTab(url: URL(string: "https://example.com/other")!)
    let space = BrowserSpace(
      profileID: profile.id, name: "Main", symbol: "house", tint: .ocean,
      tabs: [videoTab, otherTab], selectedTabID: videoTab.id)
    let session = try BrowserSession(
      profiles: [profile], spaces: [space], selectedSpaceID: space.id)
    let store = BrowserStore(session: session)
    let runtime = AutoPiPTestRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "pip-window", store: store,
      presentsNativePanels: false)
    defer {
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
      engine.memoryPressureSource = nil
    }
    store.library.onLoad = nil

    engine.reconcile()
    for _ in 0..<50 where !engine.liveTabs.contains(videoTab.id) {
      try await Task.sleep(for: .milliseconds(10))
    }
    engine.receiveMediaSession(
      videoTab.id.uuidString,
      payload: [
        "playbackState": "playing", "hasVideo": true, "silent": false,
        "actions": ["play", "pause"],
      ])

    // 1. enterPictureInPicture synchronously returns true -> gate stays held until PiP opens.
    runtime.enterPiPResult = true
    runtime.activatedTabs.removeAll()
    store.selectPage(otherTab.id)
    XCTAssertEqual(runtime.enteredPiPTabs, [videoTab.id.uuidString])
    XCTAssertEqual(
      runtime.activatedTabs, [],
      "sync completion(true) must hold tab activation until PiP actually opens")

    engine.receivePictureInPicture(videoTab.id.uuidString, active: true)
    XCTAssertEqual(
      runtime.activatedTabs, [otherTab.id.uuidString],
      "confirming PiP active releases the gate immediately")

    // Return to video tab and close PiP.
    store.selectPage(videoTab.id)
    XCTAssertEqual(runtime.exitedPiPTabs, [videoTab.id.uuidString])
    engine.receivePictureInPicture(videoTab.id.uuidString, active: false)

    // 2. enterPictureInPicture returns false -> gate releases immediately without waiting.
    runtime.enterPiPResult = false
    runtime.activatedTabs.removeAll()
    store.selectPage(otherTab.id)
    XCTAssertEqual(
      runtime.activatedTabs, [otherTab.id.uuidString],
      "completion(false) must release the gate immediately")
  }

  func testSpaceSwitchAutoPiPAndReentrantReconcileDoNotHidePlayingTabPrematurely() async throws {
    let profileA = BrowserProfile(name: "A")
    let profileB = BrowserProfile(name: "B")
    let videoTab = BrowserTab(url: URL(string: "https://www.youtube.com/watch?v=2")!)
    let spaceBTab = BrowserTab(url: URL(string: "https://example.com/space-b")!)
    let spaceA = BrowserSpace(
      profileID: profileA.id, name: "Space A", symbol: "house", tint: .ocean,
      tabs: [videoTab], selectedTabID: videoTab.id)
    let spaceB = BrowserSpace(
      profileID: profileB.id, name: "Space B", symbol: "folder", tint: .forest,
      tabs: [spaceBTab], selectedTabID: spaceBTab.id)
    let session = try BrowserSession(
      profiles: [profileA, profileB], spaces: [spaceA, spaceB], selectedSpaceID: spaceA.id)
    let store = BrowserStore(session: session)
    let runtime = AutoPiPTestRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "pip-space-window", store: store,
      presentsNativePanels: false)
    defer {
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
      engine.memoryPressureSource = nil
    }
    store.library.onLoad = nil

    engine.reconcile()
    for _ in 0..<50
    where !engine.liveTabs.contains(videoTab.id) || !engine.liveTabs.contains(spaceBTab.id) {
      try await Task.sleep(for: .milliseconds(10))
    }
    engine.receiveMediaSession(
      videoTab.id.uuidString,
      payload: [
        "playbackState": "playing", "hasVideo": true, "silent": false,
        "actions": ["play", "pause"],
      ])

    runtime.enterPiPResult = true
    runtime.activatedTabs.removeAll()

    // Switch to Space B.
    store.perform(.space(spaceB.id))
    XCTAssertEqual(runtime.enteredPiPTabs, [videoTab.id.uuidString])
    XCTAssertEqual(runtime.activatedTabs, [], "Space B must wait until PiP opens")

    // Re-entrant reconcile (e.g. from onTabChanged or profile load) must NOT disarm the gate.
    engine.reconcile()
    XCTAssertEqual(
      runtime.activatedTabs, [],
      "re-entrant reconcile for the same Space must not hide the playing tab prematurely")

    // Once PiP actually opens, Space B activates with the latest reconciliation generation.
    engine.receivePictureInPicture(videoTab.id.uuidString, active: true)
    XCTAssertEqual(runtime.activatedTabs, [spaceBTab.id.uuidString])

    // Switching back to Space A closes the automatic PiP window.
    store.perform(.space(spaceA.id))
    XCTAssertEqual(runtime.exitedPiPTabs, [videoTab.id.uuidString])
  }
}

private final class AutoPiPTestRuntime: ARCChromiumRuntime, @unchecked Sendable {
  nonisolated(unsafe) var enterPiPResult = true
  nonisolated(unsafe) var enteredPiPTabs: [String] = []
  nonisolated(unsafe) var exitedPiPTabs: [String] = []
  nonisolated(unsafe) var activatedTabs: [String] = []
  nonisolated(unsafe) var tabOwners: [String: (windowID: String, profileID: String)] = [:]

  override func isWindowOpenID(_ windowID: String) -> Bool { true }

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    completion(nil)
  }

  override func openTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) throws {
    tabOwners[tabID] = (windowID, profileID)
  }

  override func windowID(forTabID tabID: String) -> String? { tabOwners[tabID]?.windowID }

  override func profileID(forTabID tabID: String) -> String? { tabOwners[tabID]?.profileID }

  override func activateProfileID(_ profileID: String, windowID: String) {}

  override func activateTabID(_ tabID: String) {
    activatedTabs.append(tabID)
  }

  override func extensions(forProfileID profileID: String) -> [[String: Any]] { [] }

  override func placeTabIDs(
    _ tabIDs: [String], pinnedIDs: [String], profileID: String, windowID: String
  ) -> Bool {
    true
  }

  override func refreshDownloads(forProfileID profileID: String) {}

  override func engineHandlesAutoPictureInPicture(forTabID tabID: String) -> Bool { false }

  override func enterPictureInPicture(
    inTabID tabID: String, completion: @escaping (Bool) -> Void
  ) {
    enteredPiPTabs.append(tabID)
    completion(enterPiPResult)
  }

  override func exitPictureInPicture(inTabID tabID: String) {
    exitedPiPTabs.append(tabID)
  }
}
