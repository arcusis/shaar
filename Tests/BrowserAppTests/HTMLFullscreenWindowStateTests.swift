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
