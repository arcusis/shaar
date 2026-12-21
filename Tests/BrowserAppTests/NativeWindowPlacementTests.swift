// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Testing

@testable import ArcusisBrowser

@Test func restoredWindowGeometryClampsToAvailableScreensAndMinimumSize() {
  let screen = NSRect(x: 0, y: 0, width: 1600, height: 1000)
  let frame = NativeWindowPlacement.frame(
    saved: WorkspaceWindowGeometry(x: 9000, y: -9000, width: 3000, height: 2000),
    source: nil, screens: [screen])
  #expect(screen.contains(frame))
  #expect(frame.width == 1600 && frame.height == 1000)
  let cascaded = NativeWindowPlacement.frame(
    saved: nil, source: NSRect(x: 100, y: 100, width: 900, height: 650), screens: [screen])
  #expect(cascaded == NSRect(x: 122, y: 78, width: 900, height: 650))
}

@Test func restoredWindowFitsScreenSmallerThanNormalWindowMinimum() {
  let screen = NSRect(x: 120, y: 80, width: 700, height: 480)
  let frame = NativeWindowPlacement.frame(
    saved: WorkspaceWindowGeometry(x: 9000, y: -9000, width: 1200, height: 800),
    source: nil, screens: [screen])
  #expect(screen.contains(frame))
  #expect(frame == screen)
}

@Test func offscreenRestoredWindowMovesToNearestRemainingDisplay() {
  let primary = NSRect(x: 0, y: 0, width: 1600, height: 1000)
  let secondary = NSRect(x: 1600, y: 0, width: 1600, height: 1000)
  let saved = WorkspaceWindowGeometry(x: 4000, y: 100, width: 900, height: 650)

  let frame = NativeWindowPlacement.frame(saved: saved, source: nil, screens: [primary, secondary])

  #expect(secondary.contains(frame))
  #expect(frame == NSRect(x: 2300, y: 100, width: 900, height: 650))
}

private let popupChrome = NSSize(width: 16, height: 48)
private let display = NSRect(x: 0, y: 80, width: 1600, height: 890)
private let displayTop: CGFloat = 1000

private func popupFrame(
  _ width: CGFloat, _ height: CGFloat, at origin: NSPoint? = nil, source: NSRect? = nil,
  screens: [NSRect] = [display]
) -> NSRect {
  NativeWindowPlacement.popupFrame(
    ARCRequestedWindowBounds(
      contentSize: NSSize(width: width, height: height), hasOrigin: origin != nil,
      origin: origin ?? .zero),
    chrome: popupChrome, source: source, screens: screens, primaryDisplayTop: displayTop)
}

@Test func popupGetsItsPageSizePlusWindowChromeAtTheCornerThePageNamed() {
  let frame = popupFrame(360, 600, at: NSPoint(x: 200, y: 150))
  #expect(frame == NSRect(x: 200, y: 1000 - 150 - 648, width: 376, height: 648))
}

@Test func popupWithoutAPositionOpensBesideTheWindowItCameFrom() {
  let source = NSRect(x: 100, y: 150, width: 1200, height: 780)
  let frame = popupFrame(480, 400, source: source)
  #expect(frame.minX == 122 && frame.maxY == source.maxY - 22)
  #expect(frame.size == NSSize(width: 496, height: 448))
}

@Test func popupWithoutAPositionOrSourceOpensAtTheScreenCorner() {
  let frame = popupFrame(480, 400)
  #expect(frame.minX == display.minX + 22 && frame.maxY == display.maxY - 22)
}

@Test func popupIsKeptWholeOnItsScreen() {
  #expect(popupFrame(9000, 9000, at: .zero) == display)
  let offscreen = popupFrame(360, 600, at: NSPoint(x: 5000, y: 5000))
  #expect(display.contains(offscreen))
  #expect(offscreen.size == NSSize(width: 376, height: 648))
}

@Test func popupOpensOnTheSecondDisplayThePageNamed() {
  let second = NSRect(x: 1600, y: 0, width: 1200, height: 900)
  let frame = popupFrame(360, 600, at: NSPoint(x: 1700, y: 200), screens: [display, second])
  #expect(frame == NSRect(x: 1700, y: 152, width: 376, height: 648))
}

@Test func popupPlacementSurvivesMissingScreens() {
  let frame = popupFrame(360, 600, screens: [])
  #expect(frame.size == NSSize(width: 376, height: 648))
}
