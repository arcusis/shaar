// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Testing

@testable import ArcusisBrowser

@Suite struct WindowPresenceTests {
  private let start = ContinuousClock.now
  private let covered = WindowReport(isDrawn: false)
  private let elsewhere = WindowReport(isDrawn: false, isOnActiveSpace: false)

  private func after(_ milliseconds: Int) -> ContinuousClock.Instant {
    start.advanced(by: .milliseconds(milliseconds))
  }

  @Test func reportsSayWhetherTheWindowIsOnScreen() {
    #expect(WindowReport().isOnScreen)
    #expect(!covered.isOnScreen)
    #expect(!WindowReport(isOnActiveSpace: false).isOnScreen)
    #expect(!WindowReport(isMiniaturized: true).isOnScreen)
    #expect(!WindowReport(isKey: false).isOnScreen, "another app on the only display")
    #expect(
      WindowReport(isKey: false, hasOtherDisplays: true).isOnScreen,
      "another app on another display can leave this window visible")
    #expect(!WindowReport(isKey: false, isDrawn: false, hasOtherDisplays: true).isOnScreen)
    #expect(
      WindowReport(isOrderedIn: false, isKey: false, isDrawn: false).isOnScreen,
      "a hidden verification window keeps tab-switch behavior")
    #expect(!WindowReport(isOrderedIn: false, isMiniaturized: true, isKey: false).isOnScreen)
  }

  @Test func coveredWindowLeavesOnlyOnceTheReportHasLasted() {
    for report in [covered, elsewhere] {
      var presence = WindowPresence()
      presence.update(report, now: after(0))
      presence.update(report, now: after(149))
      #expect(presence.isOnScreen)
      #expect(presence.needsRecheck)
      presence.update(report, now: after(150))
      #expect(!presence.isOnScreen)
      #expect(!presence.needsRecheck)
      presence.update(WindowReport(), now: after(151))
      #expect(presence.isOnScreen)
    }
  }

  @Test func anInterruptedReportStartsOver() {
    var presence = WindowPresence()
    presence.update(covered, now: after(0))
    presence.update(WindowReport(), now: after(100))
    #expect(!presence.needsRecheck)
    presence.update(covered, now: after(110))
    presence.update(covered, now: after(200))
    #expect(presence.isOnScreen)
  }

  @Test func minimizingAndSwitchingAppsCountAtOnce() {
    for report in [WindowReport(isMiniaturized: true), WindowReport(isKey: false)] {
      var presence = WindowPresence()
      presence.update(report, now: after(0))
      #expect(!presence.isOnScreen)
      #expect(!presence.needsRecheck)
    }
  }

  @Test func fullscreenWaitsForTheWindowWithoutATimeLimit() {
    var presence = WindowPresence()
    presence.update(elsewhere, isTransitioning: true, now: after(351))
    presence.update(covered, isTransitioning: true, now: after(776))
    presence.transitionEnded()
    presence.update(covered, now: after(894))
    presence.update(covered, now: after(60_000))
    #expect(presence.isOnScreen)
    #expect(!presence.needsRecheck)

    presence.update(WindowReport(), now: after(60_001))
    presence.update(covered, now: after(60_002))
    #expect(presence.needsRecheck, "the wait ends when the window has been shown")
  }

  @Test func leavingBeforeFullscreenAppearsStillCounts() {
    var presence = WindowPresence()
    presence.transitionEnded()
    presence.update(WindowReport(isKey: false, isDrawn: false), now: after(0))
    #expect(!presence.isOnScreen)

    var otherDisplay = WindowPresence()
    let left = WindowReport(isKey: false, isDrawn: false, hasOtherDisplays: true)
    otherDisplay.transitionEnded()
    otherDisplay.update(left, now: after(0))
    #expect(otherDisplay.isOnScreen)
    otherDisplay.update(left, now: after(150))
    #expect(!otherDisplay.isOnScreen)
  }

  @Test func transitionNeitherRemovesNorReturnsAWindow() {
    var left = WindowPresence()
    left.update(WindowReport(isKey: false), now: after(0))
    left.update(WindowReport(), isTransitioning: true, now: after(1))
    #expect(!left.isOnScreen)
    left.transitionEnded()
    left.update(covered, now: after(2))
    #expect(!left.isOnScreen)
    left.update(WindowReport(), now: after(3))
    #expect(left.isOnScreen)

    var minimized = WindowPresence()
    minimized.update(WindowReport(isMiniaturized: true), isTransitioning: true, now: after(0))
    #expect(!minimized.isOnScreen)
  }

  @Test func transitionDropsAReportFromBeforeIt() {
    var presence = WindowPresence()
    presence.update(covered, now: after(0))
    presence.update(covered, isTransitioning: true, now: after(200))
    #expect(presence.isOnScreen)
    #expect(!presence.needsRecheck)
  }
}
