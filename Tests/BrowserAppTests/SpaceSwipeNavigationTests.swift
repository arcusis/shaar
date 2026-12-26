// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite
struct SpaceSwipeNavigationTests {
  @MainActor
  @Test func changingSidebarStoreRebindsItsWindowSwipeMonitor() throws {
    func makeStore() throws -> BrowserStore {
      let profile = BrowserProfile(name: "Personal")
      let first = BrowserSpace(
        profileID: profile.id, name: "First", symbol: "house", tint: .lavender)
      let second = BrowserSpace(
        profileID: profile.id, name: "Second", symbol: "briefcase", tint: .ocean)
      let session = try BrowserSession(
        profiles: [profile], spaces: [first, second], selectedSpaceID: first.id)
      return BrowserStore(sessionFile: nil, session: session)
    }

    let originalStore = try makeStore()
    let replacementStore = try makeStore()
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
      styleMask: [.titled], backing: .buffered, defer: false)
    let view = SpaceSwipeMonitorView(frame: window.contentView!.bounds)
    let pager = SpacePagerState()
    view.store = originalStore
    view.pager = pager
    window.contentView?.addSubview(view)
    defer { view.detachFromWindow() }
    let monitor = SpaceSwipeWindowMonitor.owner(for: window)
    let event = try #require(makeWindowEvent(for: window))
    let originalSpaceID = originalStore.session.selectedSpaceID
    let replacementSpaceID = replacementStore.session.selectedSpaceID

    view.store = replacementStore
    #expect(monitor.route(event, deltaX: 2, deltaY: 0, eventWindow: window) == nil)
    #expect(originalStore.session.selectedSpaceID == originalSpaceID)
    #expect(replacementStore.session.selectedSpaceID != replacementSpaceID)
  }

  @MainActor
  @Test func monitorRoutesAuthoredWindowEventWithLibraryDrawerGuard() throws {
    let pageURL = URL(string: "https://example.test")!
    let profile = BrowserProfile(name: "Personal")
    let otherProfile = BrowserProfile(name: "Work")
    let tab = BrowserTab(url: pageURL)
    let selectedSpace = BrowserSpace(
      profileID: profile.id, name: "Personal", symbol: "house", tint: .lavender,
      tabs: [tab], selectedTabID: tab.id)
    let otherSpace = BrowserSpace(
      profileID: otherProfile.id, name: "Work", symbol: "briefcase", tint: .ocean)
    let session = try BrowserSession(
      profiles: [profile, otherProfile], spaces: [selectedSpace, otherSpace],
      selectedSpaceID: selectedSpace.id)
    let store = BrowserStore(sessionFile: nil, session: session)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
      styleMask: [.titled], backing: .buffered, defer: false)
    let foreignWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
      styleMask: [.titled], backing: .buffered, defer: false)
    let monitor = SpaceSwipeWindowMonitor.owner(for: window)
    let client = NSObject()
    monitor.attach(client, store: store)
    defer { monitor.detach(client) }
    let initialSpaceID = store.session.selectedSpaceID
    let authoredEvent = try #require(makeWindowEvent(for: window))

    #expect(store.showLibraryDrawer(.spaces))
    #expect(
      monitor.route(authoredEvent, deltaX: 2, deltaY: 0, eventWindow: window) === authoredEvent)
    #expect(store.session.selectedSpaceID == initialSpaceID)

    store.closeLibraryDrawer()
    #expect(monitor.route(authoredEvent, deltaX: 2, deltaY: 0, eventWindow: window) == nil)
    #expect(store.session.selectedSpaceID != initialSpaceID)
    let afterClosedDrawerSwipeSpaceID = store.session.selectedSpaceID

    let wrongWindowSwipe = try #require(makeWindowEvent(for: foreignWindow))
    #expect(
      monitor.route(wrongWindowSwipe, deltaX: 2, deltaY: 0, eventWindow: foreignWindow)
        === wrongWindowSwipe)
    #expect(store.session.selectedSpaceID == afterClosedDrawerSwipeSpaceID)

    store.perform(.space(selectedSpace.id))
    let afterSwipeSpaceID = store.session.selectedSpaceID
    let request = try #require(
      WebsitePermissionRequest(
        id: "swipe-consent", profileID: profile.id,
        tabID: tab.id, pageURL: pageURL,
        requestingOrigin: URL(string: "https://example.test")!, kinds: [.camera]))
    #expect(store.requestWebsitePermission(request))
    #expect(
      monitor.route(authoredEvent, deltaX: 2, deltaY: 0, eventWindow: window) === authoredEvent)
    #expect(store.session.selectedSpaceID == afterSwipeSpaceID)
  }

  @MainActor
  @Test func detachingNewestSwipeClientRestoresEarlierRightToLeftClient() throws {
    let store = BrowserStore()
    let firstSpace = store.session.spaces[0].id
    let nextSpace = store.session.spaces[1].id
    #expect(
      store.createSpace(
        name: "Third", sharingProfile: store.session.spaces[0].profileID, tint: .forest))
    store.perform(.space(firstSpace))

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
      styleMask: [.titled], backing: .buffered, defer: false)
    let monitor = SpaceSwipeWindowMonitor.owner(for: window)
    let earlier = SpaceSwipeMonitorView()
    earlier.store = store
    earlier.isRightToLeft = true
    let newer = SpaceSwipeMonitorView()
    newer.store = store
    newer.isRightToLeft = false
    monitor.attach(earlier, store: store)
    monitor.attach(newer, store: store)
    defer { monitor.detach(earlier) }
    monitor.detach(newer)

    let event = try #require(makeWindowEvent(for: window))
    #expect(monitor.route(event, deltaX: 2, deltaY: 0, eventWindow: window) == nil)
    #expect(store.session.selectedSpaceID == nextSpace)
  }

  @Test func handledSwipeConsumesEventAndCyclesInExpectedDirection() {
    var offsets: [Int] = []

    let previous = SpaceSwipeNavigationDecision.route(
      deltaX: 2, deltaY: 0, eventBelongsToWindow: true,
      commandPressed: false, modalOwnsInput: false
    ) { offsets.append($0) }
    let next = SpaceSwipeNavigationDecision.route(
      deltaX: -2, deltaY: 0, eventBelongsToWindow: true,
      commandPressed: false, modalOwnsInput: false
    ) { offsets.append($0) }

    #expect(previous == .consumed)
    #expect(next == .consumed)
    #expect(offsets == [-1, 1])
  }

  @Test func ignoredSwipeForwardsEventWithoutChangingSpace() {
    let cases: [(CGFloat, CGFloat, Bool, Bool, Bool)] = [
      (0, 2, true, false, false),
      (2, 2, true, false, false),
      (2, 0, false, false, false),
      (2, 0, true, true, false),
      (2, 0, true, false, true),
    ]
    var actions = 0

    for (deltaX, deltaY, belongs, command, modal) in cases {
      let result = SpaceSwipeNavigationDecision.route(
        deltaX: deltaX, deltaY: deltaY, eventBelongsToWindow: belongs,
        commandPressed: command, modalOwnsInput: modal
      ) { _ in actions += 1 }
      #expect(result == .forwarded)
    }

    #expect(actions == 0)
  }

  @MainActor
  @Test func monitorOwnershipInstallsOnceAndCleansUpAtLastDetachOrInvalidation() {
    final class Client {}
    var installs = 0
    var removals = 0
    let ownership = SpaceSwipeMonitorOwnership(
      install: { installs += 1 }, remove: { removals += 1 })
    let first = Client()
    let second = Client()

    ownership.attach(first)
    ownership.attach(first)
    ownership.attach(second)
    #expect(installs == 1)
    #expect(removals == 0)

    ownership.detach(first)
    #expect(removals == 0)
    #expect(ownership.hasClients)

    ownership.detach(second)
    ownership.detach(second)
    #expect(removals == 1)
    #expect(!ownership.hasClients)

    ownership.attach(first)
    ownership.invalidate()
    ownership.invalidate()
    #expect(installs == 2)
    #expect(removals == 2)
  }

  @MainActor
  @Test func destroyedClientReleasesMonitorOwnership() {
    final class Client {}
    var installs = 0
    var removals = 0
    let ownership = SpaceSwipeMonitorOwnership(
      install: { installs += 1 }, remove: { removals += 1 })
    var client: Client? = Client()

    ownership.attach(client!)
    #expect(installs == 1)
    #expect(ownership.hasClients)

    client = nil

    #expect(!ownership.hasClients)
    #expect(removals == 1)
  }

  @MainActor
  @Test func scrollOutsideSidebarRejectsWithoutStartingPagerOrConsumingEvent() throws {
    let store = BrowserStore()
    let initialSpaceID = store.session.selectedSpaceID
    let window = OnScreenWindowDouble(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let sidebarView = SpaceSwipeMonitorView(frame: NSRect(x: 0, y: 0, width: 240, height: 600))
    let pager = SpacePagerState()
    pager.width = 240
    sidebarView.store = store
    sidebarView.pager = pager
    window.contentView?.addSubview(sidebarView)
    defer { sidebarView.detachFromWindow() }

    let monitor = SpaceSwipeWindowMonitor.owner(for: window)

    // Pre-seed pager with non-zero movement so we can verify rejected .began does not reset it.
    pager.move(delta: 40, timestamp: 1.0, index: 0, count: 2)
    let offsetBefore = pager.offset

    let beganOutside = SyntheticScrollEvent(
      targetWindow: window, location: NSPoint(x: 500, y: 300),
      phase: .began, hasPrecise: true, deltaX: 0, deltaY: 0, timestamp: 2.0)
    let changedOutside = SyntheticScrollEvent(
      targetWindow: window, location: NSPoint(x: 500, y: 300),
      phase: .changed, hasPrecise: true, deltaX: -50, deltaY: 0, timestamp: 2.016)
    let endedOutside = SyntheticScrollEvent(
      targetWindow: window, location: NSPoint(x: 500, y: 300),
      phase: .ended, hasPrecise: true, deltaX: 0, deltaY: 0, timestamp: 2.032)

    #expect(monitor.route(beganOutside) === beganOutside)
    #expect(pager.offset == offsetBefore)
    #expect(monitor.route(changedOutside) === changedOutside)
    #expect(monitor.route(endedOutside) === endedOutside)
    #expect(store.session.selectedSpaceID == initialSpaceID)
  }

  /// The first point of a finger that starts slightly to the side.
  @MainActor
  @Test(arguments: [(1, 0), (2, -1), (-3, 1)] as [(CGFloat, CGFloat)])
  func aSlantedStartLeavesAVerticalGestureToTheList(start: (CGFloat, CGFloat)) throws {
    let store = BrowserStore()
    let window = OnScreenWindowDouble(
      contentRect: NSRect(x: 0, y: 0, width: 240, height: 600),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let sidebarView = SpaceSwipeMonitorView(frame: NSRect(x: 0, y: 0, width: 240, height: 600))
    let pager = SpacePagerState()
    pager.width = 240
    sidebarView.store = store
    sidebarView.pager = pager
    window.contentView?.addSubview(sidebarView)
    defer { sidebarView.detachFromWindow() }
    let monitor = SpaceSwipeWindowMonitor.owner(for: window)

    func isLeftToTheList(
      _ phase: NSEvent.Phase, _ deltaX: CGFloat, _ deltaY: CGFloat, momentum: NSEvent.Phase = []
    ) -> Bool {
      let event = SyntheticScrollEvent(
        targetWindow: window, location: NSPoint(x: 100, y: 300), phase: phase,
        momentumPhase: momentum, hasPrecise: true, deltaX: deltaX, deltaY: deltaY, timestamp: 1)
      return monitor.route(event) === event
    }
    #expect(isLeftToTheList(.began, 0, 0))
    #expect(isLeftToTheList(.changed, start.0, start.1))
    #expect(isLeftToTheList(.changed, 0, -30))
    #expect(isLeftToTheList(.changed, 2, -30))
    #expect(isLeftToTheList(.ended, 0, 0))
    #expect(isLeftToTheList([], 0, -20, momentum: .began))
    #expect(pager.offset == 0)
  }

  @MainActor
  private struct Sidebar {
    let store = BrowserStore(session: .fresh())
    let window = OnScreenWindowDouble(
      contentRect: NSRect(x: 0, y: 0, width: 240, height: 600),
      styleMask: [.titled], backing: .buffered, defer: true)
    let view = SpaceSwipeMonitorView(frame: NSRect(x: 0, y: 0, width: 240, height: 600))
    let pager = SpacePagerState()

    init() {
      store.perform(.space(store.session.spaces[0].id))
      window.isReleasedWhenClosed = false
      pager.width = 240
      view.store = store
      view.pager = pager
      window.contentView?.addSubview(view)
    }

    func close() {
      view.detachFromWindow()
      window.close()
    }

    func consumed(
      _ phase: NSEvent.Phase, _ delta: CGFloat = 0, at timestamp: TimeInterval = 1,
      momentum: NSEvent.Phase = []
    ) -> Bool {
      let event = SyntheticScrollEvent(
        targetWindow: window, location: NSPoint(x: 100, y: 300), phase: phase,
        momentumPhase: momentum, hasPrecise: true, deltaX: delta, deltaY: 0, timestamp: timestamp)
      return SpaceSwipeWindowMonitor.owner(for: window).route(event) == nil
    }
  }

  @Test @MainActor func focusLossCancelsTrackingAndReleasesMomentum() {
    let sidebar = Sidebar()
    defer { sidebar.close() }
    let initial = sidebar.store.session.selectedSpaceID
    #expect(sidebar.consumed(.began, -160))
    #expect(sidebar.pager.offset == -160)
    sidebar.window.loseKeyboard()
    #expect(sidebar.pager.offset == 0)
    #expect(!sidebar.consumed(.began, -160))
    sidebar.window.key = true
    #expect(!sidebar.consumed(.ended))
    #expect(sidebar.store.session.selectedSpaceID == initial)

    #expect(sidebar.consumed(.began, -160))
    #expect(sidebar.consumed(.ended))
    #expect(sidebar.consumed([], momentum: .began))
    sidebar.window.loseKeyboard()
    sidebar.window.key = true
    #expect(!sidebar.consumed([], momentum: .changed))
  }

  @Test @MainActor func cancellationAndRestartDiscardPreviousTravel() {
    let sidebar = Sidebar()
    defer { sidebar.close() }
    let initial = sidebar.store.session.selectedSpaceID
    #expect(sidebar.consumed(.began, -160))
    #expect(sidebar.consumed(.cancelled))
    #expect(!sidebar.consumed([], momentum: .began))
    #expect(sidebar.pager.offset == 0)
    #expect(sidebar.consumed(.began, -160))
    #expect(!sidebar.consumed(.began, -2))
    #expect(sidebar.pager.offset == 0)
    #expect(sidebar.consumed(.changed, -2))
    #expect(sidebar.pager.offset == -4)
    #expect(sidebar.consumed(.ended))
    #expect(sidebar.store.session.selectedSpaceID == initial)
  }

  @Test @MainActor func losingTheLastNeighbourForwardsTheRestOfTheSwipe() {
    let sidebar = Sidebar()
    defer { sidebar.close() }
    let initial = sidebar.store.session.selectedSpaceID
    #expect(sidebar.consumed(.began, -140))
    for space in sidebar.store.session.spaces where space.id != initial {
      #expect(sidebar.store.removeSpace(space.id))
    }
    #expect(!sidebar.consumed(.changed, -50))
    #expect(sidebar.pager.offset == 0)
    #expect(!sidebar.consumed(.ended))
    #expect(!sidebar.consumed(.began, -160))
    #expect(sidebar.store.session.selectedSpaceID == initial)
  }

  @Test @MainActor func changingDirectionOrDetachingResetsTheOriginalPager() {
    let sidebar = Sidebar()
    defer { sidebar.close() }
    #expect(sidebar.consumed(.began, -140))
    sidebar.view.isRightToLeft = true
    #expect(sidebar.pager.offset == 0)
    #expect(!sidebar.consumed(.ended))
    #expect(sidebar.consumed(.began, 140))
    sidebar.view.detachFromWindow()
    #expect(sidebar.pager.offset == 0)
  }

  @Test @MainActor func rightToLeftSwipeMirrorsMovementAndVelocity() {
    let sidebar = Sidebar()
    defer { sidebar.close() }
    sidebar.view.isRightToLeft = true
    #expect(sidebar.consumed(.began, 10, at: 0))
    #expect(sidebar.consumed(.changed, 20, at: 0.01))
    #expect(sidebar.pager.offset == -30)
    #expect(sidebar.consumed(.ended, at: 0.02))
    #expect(sidebar.store.session.selectedSpaceID == sidebar.store.session.spaces[1].id)
  }

  @Test @MainActor func pausesAndDuplicateTimestampsDiscardVelocity() {
    let sidebar = Sidebar()
    defer { sidebar.close() }
    let initial = sidebar.store.session.selectedSpaceID
    for pause in [true, false] {
      #expect(sidebar.consumed(.began, -10))
      #expect(sidebar.consumed(.changed, -20, at: 1.01))
      if !pause { #expect(sidebar.consumed(.changed, -1, at: 1.01)) }
      #expect(sidebar.consumed(.ended, at: pause ? 1.5 : 1.02))
      #expect(sidebar.store.session.selectedSpaceID == initial)
    }
  }

  @Test func snapThresholdAndResistanceStayBounded() {
    func target(_ offset: CGFloat, _ velocity: CGFloat = 0) -> Int {
      SpacePagerDecision.targetIndex(
        index: 2, count: 8, offset: offset, velocity: velocity, width: 100)
    }
    #expect(target(-49) == 2)
    #expect(target(-50) == 3)
    #expect(target(-5, -100_000) == 3)
    #expect(target(-210, -100_000) == 5)
    #expect(SpacePagerDecision.rubberBand(90, index: 0, count: 1, width: 100) == 0)
    #expect(SpacePagerDecision.rubberBand(.nan, index: 0, count: 2, width: 100) == 0)
    let limit = SpacePagerDecision.rubberBand(
      .greatestFiniteMagnitude, index: 0, count: 2, width: 100)
    #expect(limit > 0 && limit <= 100)
  }

  @MainActor
  private func makeWindowEvent(for window: NSWindow) -> NSEvent? {
    NSEvent.mouseEvent(
      with: .leftMouseDragged, location: NSPoint(x: 2, y: 0), modifierFlags: [],
      timestamp: 0, windowNumber: window.windowNumber, context: nil,
      eventNumber: 1, clickCount: 1,
      pressure: 1)
  }
}

private final class SyntheticScrollEvent: NSEvent {
  private let _window: NSWindow?
  private let _location: NSPoint
  private let _phase: NSEvent.Phase
  private let _momentumPhase: NSEvent.Phase
  private let _hasPrecise: Bool
  private let _deltaX: CGFloat
  private let _deltaY: CGFloat
  private let _timestamp: TimeInterval

  init(
    targetWindow: NSWindow?, location: NSPoint, phase: NSEvent.Phase,
    momentumPhase: NSEvent.Phase = [], hasPrecise: Bool, deltaX: CGFloat, deltaY: CGFloat,
    timestamp: TimeInterval
  ) {
    self._window = targetWindow
    self._location = location
    self._phase = phase
    self._momentumPhase = momentumPhase
    self._hasPrecise = hasPrecise
    self._deltaX = deltaX
    self._deltaY = deltaY
    self._timestamp = timestamp
    super.init()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var window: NSWindow? { _window }
  override var locationInWindow: NSPoint { _location }
  override var phase: NSEvent.Phase { _phase }
  override var momentumPhase: NSEvent.Phase { _momentumPhase }
  override var hasPreciseScrollingDeltas: Bool { _hasPrecise }
  override var scrollingDeltaX: CGFloat { _deltaX }
  override var scrollingDeltaY: CGFloat { _deltaY }
  override var modifierFlags: NSEvent.ModifierFlags { [] }
  override var timestamp: TimeInterval { _timestamp }
}
