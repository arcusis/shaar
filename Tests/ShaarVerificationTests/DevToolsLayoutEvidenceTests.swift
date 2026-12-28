// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Testing

@testable import ShaarVerification

@Suite @MainActor struct DevToolsLayoutEvidenceTests {
  @Test func closedDockAllowsOnlyTheReturningPage() {
    let card = NSView()
    let page = NSView()
    let inspector = NSView()
    let returning = NSView()
    func released(_ selected: NSView?) -> Bool {
      DevToolsProbe.releasedDock(page: page, inspector: inspector, card: card, selected: selected)
    }
    #expect(released(nil))
    card.addSubview(returning)
    #expect(released(returning))
    #expect(!released(nil))
    card.addSubview(page)
    #expect(!released(returning))
    page.removeFromSuperview()
    card.addSubview(inspector)
    #expect(!released(returning))
    inspector.removeFromSuperview()
    card.addSubview(NSView())
    #expect(!released(returning))
  }

  @Test func rememberedDockAcceptsOnePointRoundingButRejectsGeometryChanges() {
    let initial = NSRect(x: 0, y: 0, width: 428, height: 660)
    #expect(
      DevToolsProbe.rememberedDockFrameMatches(
        initial, NSRect(x: 0, y: 0, width: 429, height: 660)))
    #expect(
      !DevToolsProbe.rememberedDockFrameMatches(
        initial, NSRect(x: 0, y: 0, width: 431, height: 660)))
    #expect(!DevToolsProbe.rememberedDockFrameMatches(initial, nil))
  }

  @Test func parkingWaitsForTheOriginalSplitterBeforeResizing() {
    let unparked = (
      card: NSRect(x: 0, y: 0, width: 984, height: 729),
      page: NSRect(x: 0, y: 0, width: 429, height: 729)
    )
    let card = NSRect(x: 0, y: 0, width: 808, height: 591)
    func parked(_ width: CGFloat) -> DevToolsProbe.DockFrame {
      (card, NSRect(x: 0, y: 0, width: width, height: 591))
    }
    #expect(DevToolsProbe.dockSampleMatches(unparked, unparked: nil))
    // AppKit clipped the height first. Only the 253-point page preserves the 555-point dock.
    #expect(!DevToolsProbe.dockSampleMatches(parked(429), unparked: unparked))
    for width: CGFloat in [252, 253, 254] {
      #expect(DevToolsProbe.dockSampleMatches(parked(width), unparked: unparked))
    }
    #expect(!DevToolsProbe.dockSampleMatches(parked(255), unparked: unparked))
    let resized = NSRect(x: 0, y: 0, width: 748, height: 551)
    let page = NSRect(x: 0, y: 0, width: 193, height: 551)
    #expect(
      DevToolsProbe.resizedDockFrameMatches(
        initial: parked(253).page, original: card, resized: resized, page: page))
    #expect(
      !DevToolsProbe.resizedDockFrameMatches(
        initial: parked(429).page, original: card, resized: resized, page: page))
  }

  @Test func suspendedFrontendMayParkButCannotUseEitherFallbackAsItsSplitter() {
    let unparked = (
      card: NSRect(x: 0, y: 0, width: 984, height: 729),
      page: NSRect(x: 0, y: 0, width: 590.4, height: 729)
    )
    #expect(DevToolsProbe.dockSampleMatches(unparked, unparked: nil))
    let card = NSRect(x: 0, y: 0, width: 808, height: 591)
    func matches(_ width: CGFloat) -> Bool {
      let page = NSRect(x: 0, y: 0, width: width, height: 591)
      return DevToolsProbe.dockSampleMatches((card, page), unparked: unparked)
    }
    #expect(!matches(590))
    #expect(!matches(808 * 0.6))
    #expect(matches(253))
  }

  @Test func resizedDockWaitsForTheSplitterInsteadOfJustClippingThePage() {
    let original = NSRect(x: 0, y: 0, width: 984, height: 729)
    let initial = NSRect(x: 0, y: 0, width: 429, height: 729)
    let resized = NSRect(x: 0, y: 0, width: 924, height: 689)
    func matches(_ page: NSRect) -> Bool {
      DevToolsProbe.resizedDockFrameMatches(
        initial: initial, original: original, resized: resized, page: page)
    }

    // The native host can clamp the height before Chromium updates the splitter.
    #expect(!matches(NSRect(x: 0, y: 0, width: 429, height: 689)))
    #expect(matches(NSRect(x: 0, y: 0, width: 369, height: 689)))
    #expect(matches(NSRect(x: 0, y: 0, width: 368, height: 689)))
    #expect(matches(NSRect(x: 0, y: 0, width: 370, height: 689)))
    #expect(!matches(NSRect(x: 0, y: 0, width: 371, height: 689)))
    #expect(!matches(NSRect(x: 2, y: 0, width: 369, height: 689)))
    #expect(!matches(NSRect(x: 0, y: 2, width: 369, height: 689)))
    #expect(!matches(NSRect(x: 0, y: 0, width: 369, height: 687)))
  }

  @Test func resizedDockRequiresMoreThanTenPointsOfShrinkOnBothAxes() {
    let original = NSRect(x: 0, y: 0, width: 984, height: 729)
    let initial = NSRect(x: 0, y: 0, width: 429, height: 729)
    for (dx, dy): (CGFloat, CGFloat) in [(0, 0), (10, 40), (60, 10), (-60, -40)] {
      let resized = NSRect(x: 0, y: 0, width: original.width - dx, height: original.height - dy)
      let page = NSRect(x: 0, y: 0, width: initial.width - dx, height: initial.height - dy)
      #expect(
        !DevToolsProbe.resizedDockFrameMatches(
          initial: initial, original: original, resized: resized, page: page))
    }
  }

  @Test func reopenedDockPreservesItsWidthAcrossDifferentCardSizes() {
    let original = NSRect(x: 0, y: 0, width: 808, height: 591)
    let initial = NSRect(x: 0, y: 0, width: 253, height: 591)
    let restored = NSRect(x: 0, y: 0, width: 984, height: 729)
    func matches(_ page: NSRect) -> Bool {
      DevToolsProbe.restoredDockFrameMatches(
        initial: initial, original: original, restored: restored, page: page)
    }

    // Both cards leave 555 points for the right dock.
    for width: CGFloat in [428, 429, 430] {
      #expect(matches(NSRect(x: 0, y: 0, width: width, height: 729)))
    }
    #expect(!matches(initial))
    #expect(!matches(NSRect(x: 0, y: 0, width: 253, height: 729)))
    #expect(!matches(NSRect(x: 0, y: 0, width: 431, height: 729)))
    #expect(!matches(NSRect(x: 2, y: 0, width: 429, height: 729)))
    #expect(!matches(NSRect(x: 0, y: 40, width: 429, height: 689)))
  }

  @Test func reopenedDockRejectsInvalidInitialFramesAndTemporaryCrops() {
    let card = NSRect(x: 0, y: 0, width: 900, height: 700)
    let page = NSRect(x: 0, y: 0, width: 500, height: 700)
    func matches(_ initial: NSRect, _ reopened: NSRect) -> Bool {
      DevToolsProbe.restoredDockFrameMatches(
        initial: initial, original: card, restored: card, page: reopened)
    }

    #expect(matches(page, page))
    #expect(!matches(card, card))
    let empty = NSRect(x: 0, y: 0, width: 0, height: 700)
    #expect(!matches(empty, empty))
    #expect(!matches(page.offsetBy(dx: 2, dy: 0), page))
    #expect(!matches(page.offsetBy(dx: 0, dy: 2), page))
    #expect(!matches(NSRect(x: 0, y: 0, width: 500, height: 698), page))
    // Same 400-point dock width, but one sample is Chromium's temporary 60% crop.
    let wider = NSRect(x: 0, y: 0, width: 1000, height: 700)
    let placeholder = NSRect(x: 0, y: 0, width: 600, height: 700)
    #expect(
      !DevToolsProbe.restoredDockFrameMatches(
        initial: placeholder, original: wider, restored: card, page: page))
    #expect(
      !DevToolsProbe.restoredDockFrameMatches(
        initial: page, original: card, restored: wider, page: placeholder))
  }

  @Test func emptyBoundsPlaceholderIsTheSixtyPercentCrop() {
    let container = NSRect(x: 0, y: 0, width: 984, height: 729)
    #expect(
      DevToolsProbe.isEmptyBoundsPlaceholder(
        NSRect(x: 0, y: 0, width: 590.4, height: 729), in: container))
    #expect(
      !DevToolsProbe.isEmptyBoundsPlaceholder(
        NSRect(x: 0, y: 0, width: 429, height: 729), in: container))
    #expect(
      !DevToolsProbe.isEmptyBoundsPlaceholder(
        NSRect(x: 12, y: 0, width: 590.4, height: 729), in: container))
  }

  @Test func dockAuditRequiresOpenGeometryAndARealResize() {
    let state: [AnyHashable: Any] = [
      "open": true, "pageWidth": 700.0, "containerWidth": 1000.0, "pageHeight": 600.0,
      "sameWindow": true, "sameContainer": true, "frontendHitNearTabStrip": true,
      "pageAboveFrontend": true, "frontendCoversContainer": true, "geometryReady": true,
      "gap": 0.0, "frontendWidth": 1000.0, "frontendHeight": 600.0,
    ]
    #expect(DevToolsDockEvidence.matches(state, open: true))
    #expect(!DevToolsDockEvidence.matches(state, open: false))
    #expect(!DevToolsDockEvidence.matches(state, open: true, previousWidth: 995))
    #expect(DevToolsDockEvidence.matches(state, open: true, previousWidth: 980))
    var broken = state
    broken["sameWindow"] = false
    #expect(!DevToolsDockEvidence.matches(broken, open: true))
  }
}
