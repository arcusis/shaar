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

  /// Reports itself on screen without ever being ordered there.
  private final class OnScreenWindow: NSWindow {
    var covered = false
    var isElsewhere = false
    var key = true
    var normalWindowInFront = true
    override var isVisible: Bool { true }
    override var isKeyWindow: Bool { key }
    override var isOnActiveSpace: Bool { !isElsewhere }
    override var occlusionState: NSWindow.OcclusionState { covered ? [] : .visible }
  }

  private final class PlayingRuntime: ARCChromiumRuntime {
    var nativeWindow: NSWindow?
    var pictureInPictureRequests: [String] = []
    var pictureInPictureExits: [String] = []
    override func window(forID windowID: String) -> NSWindow? { nativeWindow }
    override func enterPictureInPicture(
      inTabID tabID: String, completion: @escaping (Bool) -> Void
    ) {
      pictureInPictureRequests.append(tabID)
      completion(true)
    }
    override func exitPictureInPicture(inTabID tabID: String) {
      pictureInPictureExits.append(tabID)
    }
  }

  /// A tab that plays an eligible video in a window that answers as if it were on screen.
  @MainActor
  private struct PlayingWindow {
    let store = BrowserStore()
    let runtime = PlayingRuntime()
    let window = OnScreenWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: .titled,
      backing: .buffered, defer: true)
    let presentation = HTMLFullscreenPresentation()
    let engine: BrowserEngine
    let id: UUID
    private static let transition = Notification(name: NSWindow.willEnterFullScreenNotification)

    init() throws {
      store.perform(.open(URL(string: "https://video.example")!))
      id = try #require(store.session.selectedPage?.tab.id)
      runtime.nativeWindow = window
      engine = try BrowserEngine(events: BrowserRuntimeEvents(runtime: runtime), store: store)
      engine.windowReport = { [weak window] _ in
        guard let window else { return WindowReport(isOrderedIn: false) }
        return WindowReport(
          isOrderedIn: window.isVisible, isMiniaturized: window.isMiniaturized,
          isKey: window.isKeyWindow, isDrawn: window.occlusionState.contains(.visible),
          isOnActiveSpace: window.isOnActiveSpace, hasOtherDisplays: false,
          hasNormalWindowInFront: window.normalWindowInFront)
      }
      store.engine = engine
      engine.liveTabs.insert(id)
      store.media.update(
        id, state: MediaSessionState(playbackState: .playing, actions: [.pause], hasVideo: true))
      store.bindHTMLFullscreen(presentation)
      engine.handOffPictureInPicture()
    }

    /// Changes what the window answers, then reports it as the window's observers do.
    func report(
      covered: Bool, onActiveSpace: Bool = true, key: Bool = true,
      normalWindowInFront: Bool = true
    ) {
      window.covered = covered
      window.isElsewhere = !onActiveSpace
      window.key = key
      window.normalWindowInFront = normalWindowInFront
      engine.handOffPictureInPicture()
    }

    func beginTransition(entering: Bool) {
      if entering {
        presentation.windowWillEnterFullScreen(Self.transition)
      } else {
        presentation.windowWillExitFullScreen(Self.transition)
      }
    }

    func endTransition(entering: Bool) {
      if entering {
        presentation.windowDidEnterFullScreen(Self.transition)
      } else {
        presentation.windowDidExitFullScreen(Self.transition)
      }
    }

    /// Everything macOS reports until just after the animation, in the order measured in a real
    /// window (#3955). The window is still covered when this returns.
    func animate(entering: Bool) {
      beginTransition(entering: entering)
      report(covered: true, onActiveSpace: false)
      report(covered: true)
      endTransition(entering: entering)
      report(covered: true)
    }

    /// Waits until a report that stays true counts.
    func settle() async { await engine.windowPresenceRecheck?.value }

    func stop() {
      engine.windowPresenceRecheck?.cancel()
      engine.spaceReturnRecheck?.cancel()
      engine.frontWindowRecheck?.cancel()
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
    }
  }

  /// Longer than any report has to stay true before the app believes it.
  private nonisolated static let longerThanSettling = Duration.milliseconds(400)

  /// Chromium exits fullscreen when its video moves to picture-in-picture. macOS still reports the
  /// window as covered after the animation has ended, for a time that differs between machines, so
  /// neither a short nor a long wait may count as leaving (#3955).
  @Test(arguments: [true, false], [Duration.zero, longerThanSettling])
  func windowThatMacOSHasNotShownYetIsNotLeavingThePage(
    entering: Bool, wait: Duration
  ) async throws {
    let playing = try PlayingWindow()
    defer { playing.stop() }
    playing.animate(entering: entering)
    try await Task.sleep(for: wait)
    playing.engine.handOffPictureInPicture()
    playing.report(covered: false)
    #expect(playing.runtime.pictureInPictureRequests.isEmpty)

    // The same window leaves for another Space, and this time it stays away.
    playing.report(covered: true, onActiveSpace: false)
    await playing.settle()
    #expect(playing.runtime.pictureInPictureRequests == [playing.id.uuidString])
  }

  @Test func switchingToAnotherAppDuringTheAnimationIsLeavingThePage() async throws {
    let playing = try PlayingWindow()
    defer { playing.stop() }
    playing.animate(entering: true)
    #expect(playing.runtime.pictureInPictureRequests.isEmpty)
    playing.report(covered: true, onActiveSpace: false, key: false)
    await playing.settle()
    #expect(playing.runtime.pictureInPictureRequests == [playing.id.uuidString])
  }

  @Test func reportThatDoesNotLastIsNotLeavingThePage() async throws {
    let playing = try PlayingWindow()
    defer { playing.stop() }
    playing.report(covered: true)
    playing.report(covered: false)
    try await Task.sleep(for: Self.longerThanSettling)
    #expect(playing.runtime.pictureInPictureRequests.isEmpty)

    playing.report(covered: true)
    await playing.settle()
    #expect(playing.runtime.pictureInPictureRequests == [playing.id.uuidString])
  }

  /// Leaving a fullscreen video opens picture-in-picture, Chromium then ends the fullscreen, and
  /// the native exit that follows must not close the window the user just got.
  @Test func nativeExitAfterLeavingKeepsPictureInPictureOpen() async throws {
    let playing = try PlayingWindow()
    defer { playing.stop() }
    playing.report(covered: true, onActiveSpace: false)
    await playing.settle()
    #expect(playing.runtime.pictureInPictureRequests == [playing.id.uuidString])
    playing.engine.autoPictureInPicture.pictureInPictureChanged(playing.id, active: true)

    playing.animate(entering: false)
    try await Task.sleep(for: Self.longerThanSettling)
    #expect(playing.runtime.pictureInPictureExits.isEmpty)

    playing.report(covered: false)
    #expect(playing.runtime.pictureInPictureExits == [playing.id.uuidString])
  }

  /// When macOS returns from another Space and activates Finder (with no Finder window) or gives
  /// key focus to the floating video, the browser window is unobstructed again: automatic
  /// picture-in-picture closes without taking the keyboard, while manual picture-in-picture and
  /// windows behind another app stay open (#4039).
  @Test func returningToUnobstructedWindowClosesAutomaticPiPWithoutTakingKeyboard() throws {
    let playing = try PlayingWindow()
    defer { playing.stop() }
    playing.report(covered: true, onActiveSpace: false, key: false)
    #expect(playing.runtime.pictureInPictureRequests == [playing.id.uuidString])
    playing.engine.autoPictureInPicture.pictureInPictureChanged(playing.id, active: true)

    // Another app's normal window is in front on this Space: PiP stays open.
    playing.report(covered: false, onActiveSpace: true, key: false, normalWindowInFront: true)
    #expect(playing.runtime.pictureInPictureExits.isEmpty)

    // No normal window is in front (e.g., Finder active with no window, or PiP had focus):
    // automatic PiP closes without making the browser window key.
    playing.report(covered: false, onActiveSpace: true, key: false, normalWindowInFront: false)
    #expect(playing.runtime.pictureInPictureExits == [playing.id.uuidString])
    #expect(!playing.window.isKeyWindow)

    // Manual PiP on the same unobstructed inactive window stays open.
    playing.engine.autoPictureInPicture.pictureInPictureChanged(playing.id, active: false)
    playing.engine.autoPictureInPicture.pictureInPictureChanged(playing.id, active: true)
    playing.report(covered: true, onActiveSpace: false, key: false)
    playing.report(covered: false, onActiveSpace: true, key: false, normalWindowInFront: false)
    #expect(playing.runtime.pictureInPictureExits == [playing.id.uuidString])
  }

  /// macOS can notify of app activation or a Space change before `isOnActiveSpace` flips; one
  /// bounded recheck catches the settled Space and closes automatic picture-in-picture (#4039).
  @Test func delayedSpaceArrivalAfterActivationClosesAutomaticPiP() async throws {
    let playing = try PlayingWindow()
    defer { playing.stop() }
    playing.report(covered: true, onActiveSpace: false, key: false)
    playing.engine.autoPictureInPicture.pictureInPictureChanged(playing.id, active: true)

    // Activation arrives while the browser window is still off the active Space.
    playing.engine.spaceOrActivationChanged()
    #expect(playing.engine.spaceReturnRecheck != nil)
    #expect(playing.runtime.pictureInPictureExits.isEmpty)

    // The Space finishes revealing before the recheck fires, without another notification.
    playing.window.covered = false
    playing.window.isElsewhere = false
    playing.window.normalWindowInFront = false
    await playing.engine.spaceReturnRecheck?.value
    #expect(playing.runtime.pictureInPictureExits == [playing.id.uuidString])
    #expect(!playing.window.isKeyWindow)
  }

  /// Returning to an unobstructed inactive window must keep automatic picture-in-picture open
  /// for a background tab that is not currently selected (#4039).
  @Test func backgroundTabPictureInPictureStaysOpenOnUnobstructedReturn() throws {
    let playing = try PlayingWindow()
    defer { playing.stop() }
    playing.store.perform(.open(URL(string: "https://other.example")!))
    let otherID = try #require(playing.store.session.selectedPage?.tab.id)
    playing.engine.liveTabs.insert(otherID)
    playing.engine.handOffPictureInPicture()
    #expect(playing.runtime.pictureInPictureRequests == [playing.id.uuidString])
    playing.engine.autoPictureInPicture.pictureInPictureChanged(playing.id, active: true)

    playing.report(covered: true, onActiveSpace: false, key: false)
    playing.report(covered: false, onActiveSpace: true, key: false, normalWindowInFront: false)
    #expect(playing.runtime.pictureInPictureExits.isEmpty)
  }

  /// WindowServer z-order checks only run when picture-in-picture is open or a currently visible
  /// live tab is eligible to enter it (#4039).
  @Test func frontWindowCheckOnlyRunsForVisibleEligibleMediaOrOpenPiP() throws {
    let playing = try PlayingWindow()
    defer { playing.stop() }
    #expect(
      playing.engine.needsFrontWindowCheck(visibleLive: [playing.id], capturing: []),
      "visible playing video needs the front-window check")

    playing.store.perform(.open(URL(string: "https://other.example")!))
    let otherID = try #require(playing.store.session.selectedPage?.tab.id)
    playing.engine.liveTabs.insert(otherID)
    #expect(
      !playing.engine.needsFrontWindowCheck(visibleLive: [otherID], capturing: []),
      "background-tab video alone does not trigger a front-window check")

    playing.engine.autoPictureInPicture.pictureInPictureChanged(playing.id, active: true)
    #expect(
      playing.engine.needsFrontWindowCheck(visibleLive: [otherID], capturing: []),
      "an open PiP window enables the front-window check")
  }

  /// When another app's normal window is already in front on key resignation or activation,
  /// automatic picture-in-picture opens immediately without an extra settle wait or recheck (#4039).
  @Test func immediateFrontWindowOpensPiPWithoutSettleWait() throws {
    let playing = try PlayingWindow()
    defer { playing.stop() }
    playing.window.key = false
    playing.window.normalWindowInFront = true

    playing.engine.windowResignedKey()
    #expect(!playing.engine.windowPresence.isOnScreen)
    #expect(playing.engine.windowPresenceRecheck == nil)
    #expect(playing.engine.frontWindowRecheck == nil)
    #expect(playing.runtime.pictureInPictureRequests == [playing.id.uuidString])
  }

  /// A newly launched app can activate before its normal window commits to WindowServer. Short
  /// 50 ms steps catch delayed commits (e.g. 200 ms and 400 ms), open automatic picture-in-picture
  /// immediately without an extra settle wait, and stop checking at once (#4039).
  @Test func delayedFrontWindowAfterAppActivationOpensAutomaticPiP() async throws {
    for commitStep in [4, 8] {
      let playing = try PlayingWindow()
      defer { playing.stop() }
      playing.window.key = false
      playing.window.normalWindowInFront = false
      var checks = 0
      let baseReport = try #require(playing.engine.windowReport)
      playing.engine.windowReport = { window in
        checks += 1
        // Call 1 is windowResignedKey, call 2 is spaceOrActivationChanged, then steps 1...commitStep.
        if checks == commitStep + 2 { playing.window.normalWindowInFront = true }
        return baseReport(window)
      }

      playing.engine.windowResignedKey()
      let firstTask = try #require(playing.engine.frontWindowRecheck)
      playing.engine.spaceOrActivationChanged(appActivated: true)
      let secondTask = try #require(playing.engine.frontWindowRecheck)
      #expect(firstTask != secondTask, "second notification cancels and reschedules one recheck")
      #expect(playing.runtime.pictureInPictureRequests.isEmpty)

      await secondTask.value
      #expect(checks == commitStep + 2, "stops on the exact step the front window commits")
      #expect(playing.runtime.pictureInPictureRequests == [playing.id.uuidString])
      #expect(playing.engine.windowPresenceRecheck == nil, "no extra settle double-wait")
      #expect(playing.engine.frontWindowRecheck == nil)
    }
  }

  /// Activating the empty Finder desktop leaves no normal window in front; short-step checks stop
  /// at the 600 ms upper bound (12 x 50 ms) without opening picture-in-picture (#4039).
  @Test func emptyFinderDesktopAfterActivationStaysOnScreenWithoutPiP() async throws {
    #expect(WindowPresence.frontWindowRecheckInterval == .milliseconds(50))
    #expect(WindowPresence.frontWindowRecheckMaxSteps == 12)
    let playing = try PlayingWindow()
    defer { playing.stop() }
    playing.window.key = false
    playing.window.normalWindowInFront = false
    var checks = 0
    let baseReport = try #require(playing.engine.windowReport)
    playing.engine.windowReport = { window in
      checks += 1
      return baseReport(window)
    }

    playing.engine.spaceOrActivationChanged(appActivated: true)
    let task = try #require(playing.engine.frontWindowRecheck)
    await task.value
    #expect(
      checks == 1 + WindowPresence.frontWindowRecheckMaxSteps,
      "runs one immediate check plus at most 12 bounded 50 ms steps (600 ms)")
    #expect(playing.engine.windowPresence.isOnScreen)
    #expect(playing.runtime.pictureInPictureRequests.isEmpty)
    #expect(playing.engine.frontWindowRecheck == nil)
  }

  /// Short-step checks stop immediately if the page becomes hidden (window occluded, moved to
  /// another Space, or tab switched away) (#4039).
  @Test func frontWindowRecheckStopsImmediatelyWhenPageBecomesHidden() async throws {
    // 1. Window becomes occluded during the short-step checks.
    let occluded = try PlayingWindow()
    defer { occluded.stop() }
    occluded.window.key = false
    occluded.window.normalWindowInFront = false
    var checks = 0
    let baseReport = try #require(occluded.engine.windowReport)
    occluded.engine.windowReport = { window in
      checks += 1
      if checks == 3 { occluded.window.covered = true }
      return baseReport(window)
    }
    occluded.engine.spaceOrActivationChanged(appActivated: true)
    let task = try #require(occluded.engine.frontWindowRecheck)
    await task.value
    #expect(checks == 3, "stops on the exact step the page becomes hidden")
    #expect(occluded.runtime.pictureInPictureRequests == [occluded.id.uuidString])
    #expect(occluded.engine.windowPresenceRecheck == nil)
    #expect(occluded.engine.frontWindowRecheck == nil)

    // 2. Active tab switches away so the playing page is no longer visible.
    let switched = try PlayingWindow()
    defer { switched.stop() }
    switched.window.key = false
    switched.window.normalWindowInFront = false
    switched.engine.windowResignedKey()
    #expect(switched.engine.frontWindowRecheck != nil)
    switched.store.perform(.open(URL(string: "https://other.example")!))
    let otherID = try #require(switched.store.session.selectedPage?.tab.id)
    switched.engine.liveTabs.insert(otherID)
    switched.engine.handOffPictureInPicture()
    #expect(switched.engine.frontWindowRecheck == nil)
  }

  /// Regaining key focus, departing to another Space, or closing the window cancels pending
  /// short-step front-window checks immediately (#4039).
  @Test func becomingKeyDepartingOrClosingCancelsPendingFrontWindowRecheck() async throws {
    // 1. Regaining key focus.
    let playing = try PlayingWindow()
    defer { playing.stop() }
    playing.window.key = false
    playing.window.normalWindowInFront = false
    playing.engine.windowResignedKey()
    #expect(playing.engine.frontWindowRecheck != nil)
    playing.report(covered: false, onActiveSpace: true, key: true, normalWindowInFront: false)
    #expect(playing.engine.frontWindowRecheck == nil)
    #expect(playing.runtime.pictureInPictureRequests.isEmpty)

    // 2. Departing to another Space.
    playing.window.key = false
    playing.window.normalWindowInFront = false
    playing.engine.windowResignedKey()
    #expect(playing.engine.frontWindowRecheck != nil)
    playing.report(covered: false, onActiveSpace: false, key: false, normalWindowInFront: false)
    #expect(playing.engine.frontWindowRecheck == nil)

    // 3. Closing the window.
    let closing = try PlayingWindow()
    defer { closing.stop() }
    closing.window.key = false
    closing.window.normalWindowInFront = false
    closing.engine.windowResignedKey()
    let closingTask = try #require(closing.engine.frontWindowRecheck)
    closing.runtime.onWindowClosed?(closing.engine.windowID, false)
    #expect(closing.engine.frontWindowRecheck == nil)
    await closingTask.value
    #expect(closing.runtime.pictureInPictureRequests.isEmpty)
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

  @Test func pageInTheOtherPaneOfASplitSelectsItsPaneAndFillsTheScreen() throws {
    var session = BrowserSession.fresh()
    let tabs = ["left", "right", "behind"].map {
      session.open(URL(string: "https://\($0).example")!)
    }
    let (left, right) = (try #require(tabs[0]), try #require(tabs[1]))
    let behind = try #require(tabs[2])
    let store = BrowserStore(session: session)
    store.splitTabs(left, right)
    store.focusSplitTab(left)

    store.receiveHTMLFullscreen(behind, active: true)
    #expect(!store.isHTMLFullscreen && store.session.selectedPage?.tab.id == left)
    store.receiveHTMLFullscreen(right, active: true)
    #expect(store.session.selectedPage?.tab.id == right)
    #expect(store.visiblePageIDs == [right])
    store.receiveHTMLFullscreen(right, active: false)
    #expect(store.visiblePageIDs == [left, right])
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
