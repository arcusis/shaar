// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Testing

@testable import ArcusisBrowser

@Suite
struct HTMLFullscreenWindowStateTests {
  private typealias State = HTMLFullscreenWindowState
  private typealias Surroundings = HTMLFullscreenWindowState.Surroundings

  private let start = ContinuousClock.now

  private func shownState(native: Bool = true) -> State {
    var state = State()
    state.request(true)
    #expect(
      state.next(Surroundings(displaysShareSpace: !native), now: start)
        == .openPageWindow(native: native))
    state.pageWindowEntered()
    #expect(state.phase == .shown(native: native))
    return state
  }

  private func dismisses(_ state: inout State) -> Bool { state.takeDismissal() }

  @Test(arguments: [true, false])
  func keyboardLockNeedsTwoDistinctPresses(native: Bool) {
    var state = shownState(native: native)
    #expect(state.escape(keyboardLocked: false, isRepeat: false) == .passThrough)
    #expect(state.escape(keyboardLocked: true, isRepeat: true) == .passThrough)
    #expect(!state.escapeArmed)
    #expect(state.escape(keyboardLocked: true, isRepeat: false) == .passAndShowHint)
    #expect(state.escape(keyboardLocked: true, isRepeat: true) == .passThrough)
    #expect(state.escapeArmed)
    // Even a page that released its lock on the first press cannot invalidate the hint.
    #expect(state.escape(keyboardLocked: false, isRepeat: false) == .exit)
    #expect(!state.escapeArmed)
  }

  @Test func escapeBelongsOnlyToThisPresentation() {
    var state = State()
    state.request(true)
    _ = state.next(Surroundings(browserIsFullscreen: true), now: start)
    #expect(state.escape(keyboardLocked: true, isRepeat: false) == .passThrough)
    _ = state.endNow()
    state.request(true)
    _ = state.next(Surroundings(), now: start)
    #expect(state.escape(keyboardLocked: true, isRepeat: false) == .passThrough)
    state.pageWindowEntered()
    #expect(state.escape(keyboardLocked: true, isRepeat: false) == .passAndShowHint)
    state.resetEscape()
    #expect(state.escape(keyboardLocked: true, isRepeat: false) == .passAndShowHint)
    state.pageWindowWillExit(now: start)
    #expect(!state.escapeArmed)
    #expect(state.escape(keyboardLocked: true, isRepeat: false) == .passThrough)
    state.pageWindowExited(now: start)
    #expect(state.escape(keyboardLocked: true, isRepeat: false) == .passThrough)
  }

  @Test func floatingVideoNeedsTheExitAndTheBrowserSpace() {
    var state = shownState()
    state.request(false)
    #expect(!state.canFloatAfterReturn(Surroundings()))
    #expect(state.next(Surroundings(), now: start) == .leaveNativeFullscreen)
    #expect(!state.canFloatAfterReturn(Surroundings()))
    state.pageWindowExited(now: start)
    for waiting in [
      Surroundings(browserIsOnActiveSpace: false), Surroundings(browserIsDrawn: false),
    ] {
      #expect(!state.canFloatAfterReturn(waiting))
      #expect(state.next(waiting, now: start) == nil)
    }
    #expect(state.canFloatAfterReturn(Surroundings()))
    #expect(state.next(Surroundings(), now: start) == .returnPage)
  }

  @Test func videoMayFloatAfterReturningWithoutAnAnimation() {
    var state = shownState()
    state.request(false)
    #expect(state.canFloatAfterReturn(Self.atOtherApp))
    #expect(state.next(Self.atOtherApp, now: start) == .returnPage)
    state = shownState(native: false)
    state.request(false)
    #expect(state.canFloatAfterReturn(Surroundings()))
    #expect(state.next(Surroundings(), now: start) == .returnPage)
  }

  @Test func floatingVideoHandsOffBeforeReturnWhenLeavingToAnotherSpace() {
    var state = shownState()
    state.request(false)
    #expect(!state.canFloatBeforeReturn(Surroundings()))
    #expect(state.canFloatBeforeReturn(Self.atOtherApp))

    var held = state
    held.holdOffSpaceForFloatingVideo()
    #expect(held.phase == .left)
    #expect(!held.isMoving)
    #expect(held.ownsPageWindow)

    // Once native exit animation starts, AppKit transiently reports both windows off-Space.
    #expect(state.next(Surroundings(), now: start) == .leaveNativeFullscreen)
    #expect(!state.canFloatBeforeReturn(Surroundings()))
    #expect(!state.canFloatBeforeReturn(Surroundings(browserIsOnActiveSpace: false)))
    #expect(!state.canFloatBeforeReturn(Self.atOtherApp))
    #expect(state.next(Self.atOtherApp, now: start) == nil)
    #expect(state.canFloatAfterReturn(Self.atOtherApp))

    state.pageWindowExited(now: start)
    #expect(!state.canFloatBeforeReturn(Surroundings(browserIsOnActiveSpace: false)))
    #expect(!state.canFloatBeforeReturn(Self.atOtherApp))
    #expect(state.next(Self.atOtherApp, now: start) == nil)
    #expect(state.canFloatAfterReturn(Self.atOtherApp))
    #expect(state.next(Self.atOtherApp, now: start + State.returnLimit) == .returnPage)
  }

  @Test func midExitAnimationOffActiveSpaceDoesNotAbortLeavingOrReturning() {
    var state = shownState()
    state.request(false)
    #expect(state.next(Surroundings(), now: start) == .leaveNativeFullscreen)
    // During native fullscreen exit, macOS briefly reports both windows off the active Space.
    let midExit = Surroundings(
      browserIsOnActiveSpace: false, browserIsDrawn: false, pageWindowIsOnActiveSpace: false,
      pageWindowIsDrawn: false)
    #expect(!state.canFloatBeforeReturn(midExit))
    #expect(state.next(midExit, now: start) == nil)
    state.pageWindowExited(now: start)
    #expect(!state.canFloatBeforeReturn(midExit))
    #expect(state.next(midExit, now: start) == nil)
    #expect(state.next(Surroundings(), now: start) == .returnPage)
    #expect(state.phase == .idle)
  }

  @Test func pageGetsItsOwnWindowAndReturnsAfterTheAnimation() {
    var state = shownState()
    #expect(state.isPresented)
    #expect(state.next(Surroundings(), now: start) == nil)

    state.request(false)
    #expect(state.next(Surroundings(), now: start) == .leaveNativeFullscreen)
    #expect(state.next(Surroundings(), now: start) == nil)
    state.pageWindowWillExit(now: start)
    state.pageWindowExited(now: start)
    #expect(state.next(Surroundings(), now: start) == .returnPage)
    #expect(state.phase == .idle)
    #expect(!dismisses(&state))
  }

  @Test func pageStaysInItsWindowUntilTheBrowserWindowIsDrawn() {
    var state = shownState()
    state.request(false)
    _ = state.next(Surroundings(), now: start)
    state.pageWindowExited(now: start)
    let covered = Surroundings(browserIsDrawn: false)
    #expect(state.next(covered, now: start) == nil)
    #expect(state.isMoving)
    #expect(state.deadline == start + State.returnLimit)
    #expect(state.next(covered, now: start + State.returnLimit) == .returnPage)
  }

  @Test func fullscreenBrowserWindowKeepsThePage() {
    var state = State()
    state.request(true)
    let fullscreen = Surroundings(browserIsFullscreen: true)
    #expect(state.next(fullscreen, now: start) == .fillBrowserWindow)
    #expect(!state.ownsPageWindow)
    #expect(state.isPresented)
    state.request(false)
    #expect(state.next(fullscreen, now: start) == .restoreBrowserWindow)
    #expect(state.phase == .idle)
  }

  @Test func browserWindowLeavingItsFullscreenEndsThePages() {
    var state = State()
    state.request(true)
    _ = state.next(Surroundings(browserIsFullscreen: true), now: start)
    state.browserWindowWillExit()
    #expect(dismisses(&state))
    #expect(
      state.next(Surroundings(browserIsAnimating: true), now: start) == .restoreBrowserWindow)
  }

  @Test func sharedSpaceUsesNoNativeFullscreen() {
    var state = shownState(native: false)
    #expect(!state.isMoving)
    state.request(false)
    #expect(state.next(Surroundings(browserIsDrawn: false), now: start) == .returnPage)
  }

  @Test func requestWaitsForTheBrowserWindowAndItsSpace() {
    var state = State()
    state.request(true)
    #expect(state.next(Surroundings(browserIsAnimating: true), now: start) == nil)
    #expect(state.deadline == start + State.animationLimit)
    // The Space gets its own limit after the animation.
    let later = start + .seconds(2)
    #expect(state.next(Surroundings(browserIsOnActiveSpace: false), now: later) == nil)
    #expect(state.deadline == later + State.spaceLimit)
    #expect(state.next(Surroundings(), now: later) == .openPageWindow(native: true))
  }

  @Test(arguments: [
    (Surroundings(browserIsAnimating: true), State.animationLimit),
    (Surroundings(browserIsOnActiveSpace: false), State.spaceLimit),
  ])
  private func waitingTooLongEndsThePages(_ surroundings: Surroundings, _ limit: Duration) {
    var state = State()
    state.request(true)
    _ = state.next(surroundings, now: start)
    #expect(!dismisses(&state))
    #expect(state.next(surroundings, now: start + limit) == nil)
    #expect(state.phase == .idle)
    #expect(dismisses(&state))
    #expect(!dismisses(&state))
    #expect(state.next(Surroundings(), now: start + limit) == nil)
  }

  @Test func requestWithdrawnWhileWaitingOpensNothing() {
    var state = State()
    state.request(true)
    _ = state.next(Surroundings(browserIsAnimating: true), now: start)
    state.request(false)
    #expect(state.next(Surroundings(), now: start) == nil)
    #expect(state.phase == .idle)
  }

  @Test func exitDuringTheEntryWaitsForItsEnd() {
    var state = State()
    state.request(true)
    _ = state.next(Surroundings(), now: start)
    state.request(false)
    #expect(state.next(Surroundings(), now: start) == nil)
    state.pageWindowEntered()
    #expect(state.next(Surroundings(), now: start) == .leaveNativeFullscreen)
  }

  @Test func newRequestDuringTheExitStartsAgainAfterTheReturn() {
    var state = shownState()
    state.request(false)
    _ = state.next(Surroundings(), now: start)
    state.request(true)
    #expect(state.next(Surroundings(), now: start) == nil)
    state.pageWindowExited(now: start)
    #expect(state.next(Surroundings(), now: start) == .returnPage)
    #expect(!dismisses(&state))
    #expect(state.next(Surroundings(), now: start) == .openPageWindow(native: true))
  }

  @Test func ignoredEntryReturnsThePage() {
    var state = State()
    state.request(true)
    _ = state.next(Surroundings(), now: start)
    #expect(state.next(Surroundings(), now: start + State.animationLimit) == .returnPage)
    #expect(dismisses(&state))
    #expect(state.next(Surroundings(), now: start + State.animationLimit) == nil)
  }

  @Test func rejectedEntryReturnsThePage() {
    var state = State()
    state.request(true)
    _ = state.next(Surroundings(), now: start)
    state.pageWindowFailedToEnter(now: start)
    #expect(dismisses(&state))
    #expect(state.next(Surroundings(), now: start) == .returnPage)
    #expect(state.next(Surroundings(), now: start) == nil)
  }

  @Test func ignoredExitReturnsThePage() {
    var state = shownState()
    state.request(false)
    _ = state.next(Surroundings(), now: start)
    #expect(state.next(Surroundings(), now: start + State.animationLimit) == .returnPage)
  }

  // MARK: - The user turns to another place

  private static let atBrowserWindow = Surroundings(
    pageWindowIsOnActiveSpace: false, pageWouldFloat: true)
  private static let atOtherApp = Surroundings(
    browserIsOnActiveSpace: false, browserIsDrawn: false, pageWindowIsOnActiveSpace: false,
    pageWindowIsDrawn: false, pageWouldFloat: true)
  /// macOS has changed the Space and does not draw the browser window yet.
  private static let onTheWay = Surroundings(
    browserIsDrawn: false, pageWindowIsOnActiveSpace: false, pageWouldFloat: true)

  @Test func turningToTheBrowserWindowBringsThePageBack() {
    var state = shownState()
    // The floating video may ask before the state has seen the reports.
    #expect(state.mayReturn(Self.onTheWay))
    #expect(state.next(Self.onTheWay, now: start) == nil)
    #expect(state.isMoving)
    #expect(state.isPresented)
    #expect(state.deadline == start + State.spaceLimit)
    #expect(state.next(Self.atBrowserWindow, now: start) == .returnPage)
    #expect(state.phase == .idle)
    #expect(dismisses(&state))
  }

  @Test func turningToAnotherAppIsADeparture() {
    var state = shownState()
    #expect(!state.mayReturn(Self.atOtherApp))
    #expect(state.next(Self.atOtherApp, now: start) == nil)
    #expect(state.phase == .left)
    #expect(!state.isMoving)
    #expect(state.isPresented)
    #expect(state.deadline == nil)
    #expect(!dismisses(&state))
  }

  @Test func unclearPlaceBecomesADepartureAtTheLimit() {
    var state = shownState()
    _ = state.next(Self.onTheWay, now: start)
    #expect(state.next(Self.onTheWay, now: start + .milliseconds(500)) == nil)
    #expect(state.deadline == start + State.spaceLimit)
    #expect(state.next(Self.onTheWay, now: start + State.spaceLimit) == nil)
    #expect(state.phase == .left)
    #expect(!state.mayReturn(Self.onTheWay))
  }

  @Test func turningBackToThePageKeepsItsFullscreen() {
    for away in [Self.onTheWay, Self.atOtherApp] {
      var state = shownState()
      _ = state.next(away, now: start)
      #expect(state.next(Surroundings(pageWouldFloat: true), now: start) == nil)
      #expect(state.phase == .shown(native: true))
      #expect(!dismisses(&state))
    }
  }

  @Test func browserWindowAfterAnotherAppBringsThePageBack() {
    var state = shownState()
    _ = state.next(Self.atOtherApp, now: start)
    #expect(state.mayReturn(Self.atBrowserWindow))
    #expect(state.next(Self.atBrowserWindow, now: start) == .returnPage)
  }

  @Test func pageWithoutVideoStaysFullscreen() {
    var state = shownState()
    let place = Surroundings(pageWindowIsOnActiveSpace: false)
    #expect(state.next(place, now: start) == nil)
    #expect(state.phase == .left)
    #expect(state.ownsPageWindow)
    #expect(!dismisses(&state))
    state.request(false)
    #expect(state.next(place, now: start) == .returnPage)
  }

  @Test func exitWhileThePlaceIsUnclearNeedsNoAnimation() {
    var state = shownState()
    _ = state.next(Self.onTheWay, now: start)
    state.request(false)
    #expect(state.next(Self.onTheWay, now: start) == .returnPage)
  }

  @Test func greenButtonEndsThePagesFullscreenOnce() {
    var state = shownState()
    state.pageWindowWillExit(now: start)
    #expect(dismisses(&state))
    // The page confirms its exit, which must not start a second animation.
    state.request(false)
    #expect(state.next(Surroundings(), now: start) == nil)
    state.pageWindowExited(now: start)
    #expect(!dismisses(&state))
    #expect(state.next(Surroundings(), now: start) == .returnPage)
  }

  @Test func leavingFromAnotherSpaceDoesNotPullTheUserBack() {
    var state = shownState()
    state.request(false)
    #expect(
      state.next(Surroundings(pageWindowIsOnActiveSpace: false), now: start) == .returnPage)
  }

  @Test func closingTheBrowserWindowReturnsThePageAtOnce() {
    var shown = shownState()
    #expect(shown.endNow() == .returnPage)
    #expect(dismisses(&shown))
    #expect(shown.phase == .idle)

    var filling = State()
    filling.request(true)
    _ = filling.next(Surroundings(browserIsFullscreen: true), now: start)
    #expect(filling.endNow() == .restoreBrowserWindow)

    var idle = State()
    #expect(idle.endNow() == nil)
    #expect(!dismisses(&idle))
  }
}
