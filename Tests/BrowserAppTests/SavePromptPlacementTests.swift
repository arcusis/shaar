// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct SavePromptPlacementTests {
  @Test func promptMirrorsAcrossTheWindowOnASecondaryDisplay() {
    let frame = NSRect(x: -1440, y: 80, width: 1200, height: 800)
    let size = NSSize(width: 360, height: 196)
    let rtl = SavePromptPlacement.origin(in: frame, panelSize: size, isRightToLeft: true)
    let ltr = SavePromptPlacement.origin(in: frame, panelSize: size, isRightToLeft: false)

    #expect(rtl == NSPoint(x: -1424, y: 612))
    #expect(ltr == NSPoint(x: -616, y: 612))
    #expect(frame.contains(NSRect(origin: rtl, size: size)))
    #expect(frame.contains(NSRect(origin: ltr, size: size)))
  }

  @Test func partiallyOffscreenRTLWindowKeepsThePromptOnTheVisibleLeftEdge() {
    let frame = NSRect(x: -100, y: 240, width: 1200, height: 800)
    let visible = NSRect(x: 40, y: 30, width: 1440, height: 900)
    let size = NSSize(width: 320, height: 180)
    let origin = SavePromptPlacement.origin(in: frame, panelSize: size, isRightToLeft: true)
    let clamped = SavePromptPlacement.clampedOrigin(
      origin, panelSize: size, visibleFrame: visible)

    #expect(origin == NSPoint(x: -84, y: 788))
    #expect(clamped == NSPoint(x: 40, y: 750))
  }

  @Test func promptOriginStaysWithinTheVisibleScreenFrame() {
    let visibleFrame = NSRect(x: 40, y: 30, width: 1440, height: 900)
    let panelSize = NSSize(width: 360, height: 196)
    let upperRight = SavePromptPlacement.clampedOrigin(
      NSPoint(x: 1400, y: 890), panelSize: panelSize, visibleFrame: visibleFrame)
    let lowerLeft = SavePromptPlacement.clampedOrigin(
      NSPoint(x: -200, y: -200), panelSize: panelSize, visibleFrame: visibleFrame)

    #expect(upperRight == NSPoint(x: 1120, y: 734))
    #expect(lowerLeft == NSPoint(x: 40, y: 30))
    #expect(visibleFrame.contains(NSRect(origin: upperRight, size: panelSize)))
    #expect(visibleFrame.contains(NSRect(origin: lowerLeft, size: panelSize)))
  }

  @Test func hiddenVerificationPlacesPanelOffscreenBeforeShowingIt() {
    let panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 360, height: 196),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)

    SavePromptPlacement.place(panel, relativeTo: nil, forceOffscreen: true)

    #expect(panel.frame.origin == SavePromptPlacement.offscreen)
    #expect(NSScreen.screens.allSatisfy { !$0.frame.intersects(panel.frame) })
  }
}
