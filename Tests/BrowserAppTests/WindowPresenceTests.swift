// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import CoreGraphics
import Testing

@testable import ArcusisBrowser

@Suite struct WindowPresenceTests {
  private let start = ContinuousClock.now
  private let covered = WindowReport(isDrawn: false)
  private let elsewhere = WindowReport(isDrawn: false, isOnActiveSpace: false)

  private func after(_ milliseconds: Int) -> ContinuousClock.Instant {
    start.advanced(by: .milliseconds(milliseconds))
  }

  private func windowEntry(
    layer: Int, number: Int = 100, ownerPID: pid_t = 42, alpha: Double = 1,
    bounds: CGRect = CGRect(x: 0, y: 0, width: 400, height: 300), onScreen: Bool = true
  ) -> [String: Any] {
    [
      kCGWindowLayer as String: layer,
      kCGWindowNumber as String: number,
      kCGWindowOwnerPID as String: ownerPID,
      kCGWindowAlpha as String: alpha,
      kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(bounds),
      kCGWindowIsOnscreen as String: onScreen,
    ]
  }

  @Test func reportsSayWhetherTheWindowIsOnScreen() {
    #expect(WindowReport().isOnScreen)
    #expect(!covered.isOnScreen)
    #expect(!WindowReport(isOnActiveSpace: false).isOnScreen)
    #expect(!WindowReport(isMiniaturized: true).isOnScreen)
    #expect(!WindowReport(isKey: false).isOnScreen, "another app on the only display")
    #expect(
      WindowReport(isKey: false, hasNormalWindowInFront: false).isOnScreen,
      "inactive window with no normal window in front is still visible")
    #expect(
      !WindowReport(isKey: false, isDrawn: false, hasNormalWindowInFront: false).isOnScreen,
      "covered inactive window is not on screen even without a front window")
    #expect(
      !WindowReport(isKey: false, isOnActiveSpace: false, hasNormalWindowInFront: false).isOnScreen,
      "inactive window on another Space is not on screen")
    #expect(
      WindowReport(isKey: false, hasOtherDisplays: true).isOnScreen,
      "another app on another display can leave this window visible")
    #expect(!WindowReport(isKey: false, isDrawn: false, hasOtherDisplays: true).isOnScreen)
    #expect(
      WindowReport(isOrderedIn: false, isKey: false, isDrawn: false).isOnScreen,
      "a hidden verification window keeps tab-switch behavior")
    #expect(!WindowReport(isOrderedIn: false, isMiniaturized: true, isKey: false).isOnScreen)
  }

  @Test func windowListFilterDetectsNormalWindowsAndOtherAppModals() {
    let ownPID: pid_t = 1000
    let otherPID: pid_t = 2000
    #expect(WindowReport.hasNormalWindowInFront(in: nil, ownPID: ownPID), "nil fails closed")
    #expect(!WindowReport.hasNormalWindowInFront(in: [], ownPID: ownPID))
    #expect(
      WindowReport.hasNormalWindowInFront(
        in: [windowEntry(layer: 0, number: 55, ownerPID: otherPID)], ownPID: ownPID))
    #expect(
      !WindowReport.hasNormalWindowInFront(
        in: [windowEntry(layer: 0, number: 55, ownerPID: ownPID)], excluding: [55], ownPID: ownPID),
      "attached sheets and child windows of this window do not count")
    #expect(
      !WindowReport.hasNormalWindowInFront(
        in: [
          windowEntry(layer: 3, number: 60, ownerPID: ownPID),
          windowEntry(layer: 20, number: 61, ownerPID: otherPID),
          windowEntry(layer: 25, number: 62, ownerPID: otherPID),
          windowEntry(layer: -2_147_483_623, number: 63, ownerPID: otherPID),
          windowEntry(layer: 0, number: 64, ownerPID: otherPID, alpha: 0),
          windowEntry(
            layer: 0, number: 65, ownerPID: otherPID,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1)),
          windowEntry(layer: 0, number: 66, ownerPID: otherPID, onScreen: false),
        ], ownPID: ownPID),
      "floating PiP, Dock, status, desktop, transparent, 1x1 and offscreen windows are ignored")
    let modalLayer = Int(CGWindowLevelForKey(.modalPanelWindow))
    #expect(
      WindowReport.hasNormalWindowInFront(
        in: [windowEntry(layer: modalLayer, number: 70, ownerPID: otherPID)], ownPID: ownPID),
      "another app's modal panel counts as in front")
    #expect(
      !WindowReport.hasNormalWindowInFront(
        in: [windowEntry(layer: modalLayer, number: 71, ownerPID: ownPID)], ownPID: ownPID),
      "Shaar's own modal panel does not count as another app")
  }

  /// A window that is never ordered in and only answers which windows belong to it.
  private final class OwnerWindow: NSWindow {
    private let number: Int
    private let shownSheet: NSWindow?
    private let shownChildren: [NSWindow]
    override var windowNumber: Int { number }
    override var attachedSheet: NSWindow? { shownSheet }
    override var childWindows: [NSWindow]? { shownChildren }

    init(number: Int, sheet: NSWindow? = nil, children: [NSWindow] = []) {
      self.number = number
      shownSheet = sheet
      shownChildren = children
      super.init(
        contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: .titled,
        backing: .buffered, defer: true)
      isReleasedWhenClosed = false
    }
  }

  /// A question on top of a sheet, or a popover inside it, still belongs to the browser window.
  @Test @MainActor func windowsNestedInASheetBelongToTheBrowserWindow() {
    let question = OwnerWindow(number: 3)
    let popover = OwnerWindow(number: 4)
    let sheet = OwnerWindow(number: 2, sheet: question, children: [popover])
    let toolbarPopover = OwnerWindow(number: 5)
    let browser = OwnerWindow(number: 1, sheet: sheet, children: [toolbarPopover])
    let owned = WindowReport.ownedWindowNumbers(of: browser)
    #expect(owned == [2, 3, 4, 5])
    #expect(
      !WindowReport.hasNormalWindowInFront(
        in: [3, 4, 2, 5].map { windowEntry(layer: 0, number: $0) }, excluding: owned))
    #expect(
      WindowReport.hasNormalWindowInFront(
        in: [windowEntry(layer: 0, number: 6)], excluding: owned))
  }

  @Test @MainActor func unorderedWindowWithoutServerIDFailsClosedSafely() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: .titled,
      backing: .buffered, defer: true)
    #expect(window.windowNumber <= 0)
    #expect(WindowReport.hasNormalWindowInFront(of: window))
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
