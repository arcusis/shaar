// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import XCTest

@testable import ArcusisBrowser

@MainActor
final class WindowDragRegionTests: XCTestCase {
  func testTitlebarDragFrameStaysInSafeAreaAndPastTrafficLights() throws {
    let bounds = NSRect(x: 0, y: 0, width: 1200, height: 800)
    let layout = NSRect(x: 0, y: 0, width: 1200, height: 772)
    let trafficLights = NSRect(x: 8, y: 778, width: 72, height: 16)

    let frame = try XCTUnwrap(
      WindowDragRegion.titlebarDragFrame(
        contentBounds: bounds, contentLayoutRect: layout, trafficLightsFrame: trafficLights))

    XCTAssertEqual(frame, NSRect(x: 124, y: 772, width: 1076, height: 28))
    XCTAssertFalse(frame.intersects(trafficLights))
    try capture(bounds: bounds, trafficLights: trafficLights, dragFrame: frame)
  }

  func testTitlebarDoubleClickFollowsTheSystemSetting() {
    for (value, action) in [
      ("Fill", TitlebarDoubleClickAction.zoom), ("Maximize", .zoom), ("Minimize", .minimize),
      ("None", .doNothing),
    ] {
      XCTAssertEqual(
        TitlebarDoubleClickAction.resolve(action: value, legacyMinimize: true), action, value)
    }
  }

  func testLegacyMinimizeSettingAppliesOnlyWhenTheActionIsUnset() {
    XCTAssertEqual(TitlebarDoubleClickAction.resolve(action: nil, legacyMinimize: false), .zoom)
    XCTAssertEqual(
      TitlebarDoubleClickAction.resolve(action: nil, legacyMinimize: true), .minimize)
  }

  func testTitlebarDoubleClickDoesNothingInFullScreen() {
    for value in [nil, "Fill", "Maximize", "Minimize", "None"] {
      XCTAssertEqual(
        TitlebarDoubleClickAction.resolve(
          action: value, legacyMinimize: true, isFullScreen: true),
        .doNothing, value ?? "unset")
    }
  }

  func testTitlebarDoubleClickInFullScreenIgnoresDefaults() throws {
    let suite = "WindowDragRegionTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    defaults.set("Maximize", forKey: "AppleActionOnDoubleClick")
    XCTAssertEqual(TitlebarDoubleClickAction.current(in: defaults), .zoom)
    XCTAssertEqual(
      TitlebarDoubleClickAction.current(in: defaults, isFullScreen: true), .doNothing)
  }

  func testTitlebarDoubleClickReadsTheSettingFromDefaults() throws {
    let suite = "WindowDragRegionTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    // A value in the suite wins over whatever this Mac's global domain holds.
    defaults.set("None", forKey: "AppleActionOnDoubleClick")
    XCTAssertEqual(TitlebarDoubleClickAction.current(in: defaults), .doNothing)
    defaults.set("Minimize", forKey: "AppleActionOnDoubleClick")
    XCTAssertEqual(TitlebarDoubleClickAction.current(in: defaults), .minimize)
  }

  func testNoTitlebarStripMeansNoDragView() {
    let bounds = NSRect(x: 0, y: 0, width: 900, height: 600)
    XCTAssertNil(
      WindowDragRegion.titlebarDragFrame(
        contentBounds: bounds, contentLayoutRect: bounds, trafficLightsFrame: nil))
  }

  func testMissingTrafficLightGeometryFailsClosed() {
    let bounds = NSRect(x: 0, y: 0, width: 900, height: 600)
    let layout = NSRect(x: 0, y: 0, width: 900, height: 572)
    XCTAssertNil(
      WindowDragRegion.titlebarDragFrame(
        contentBounds: bounds, contentLayoutRect: layout, trafficLightsFrame: nil))
  }

  func testFlippedContentViewPlacesStripAtTopEdge() throws {
    let bounds = NSRect(x: 0, y: 0, width: 900, height: 600)
    let layout = NSRect(x: 0, y: 28, width: 900, height: 572)
    let trafficLights = NSRect(x: 8, y: 4, width: 72, height: 16)
    let frame = try XCTUnwrap(
      WindowDragRegion.titlebarDragFrame(
        contentBounds: bounds, contentLayoutRect: layout, trafficLightsFrame: trafficLights,
        isFlipped: true))
    XCTAssertEqual(frame, NSRect(x: 124, y: 0, width: 776, height: 28))
  }

  func testRightToLeftTitlebarLeavesDragAreaBeforeRightSideTrafficLights() throws {
    let bounds = NSRect(x: 0, y: 0, width: 1200, height: 800)
    let layout = NSRect(x: 0, y: 0, width: 1200, height: 772)
    let trafficLights = NSRect(x: 1120, y: 778, width: 72, height: 16)

    let frame = try XCTUnwrap(
      WindowDragRegion.titlebarDragFrame(
        contentBounds: bounds, contentLayoutRect: layout,
        trafficLightsFrame: trafficLights, isRightToLeft: true,
        trailingAccessoryWidth: 112))

    XCTAssertEqual(frame, NSRect(x: 0, y: 772, width: 1076, height: 28))
    XCTAssertFalse(frame.intersects(trafficLights))
  }

  func testRightToLeftLayoutAlsoHandlesLeftSideTrafficLights() throws {
    let bounds = NSRect(x: 0, y: 0, width: 1200, height: 800)
    let layout = NSRect(x: 0, y: 0, width: 1200, height: 772)
    let trafficLights = NSRect(x: 8, y: 778, width: 72, height: 16)

    let frame = try XCTUnwrap(
      WindowDragRegion.titlebarDragFrame(
        contentBounds: bounds, contentLayoutRect: layout,
        trafficLightsFrame: trafficLights, isRightToLeft: true,
        trailingAccessoryWidth: 112))

    XCTAssertEqual(frame, NSRect(x: 88, y: 772, width: 1000, height: 28))
    XCTAssertFalse(frame.intersects(trafficLights))
  }

  func testUpdateTitlebarDragViewSkipsRedundantFrameAssignment() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let contentView = window.contentView!
    let view = FrameCountingView(frame: .zero)
    contentView.addSubview(view)

    WindowDragRegion.updateTitlebarDragView(view, window: window, contentView: contentView)
    let assignmentsAfterFirstUpdate = view.frameSetCount

    WindowDragRegion.updateTitlebarDragView(view, window: window, contentView: contentView)
    XCTAssertEqual(view.frameSetCount, assignmentsAfterFirstUpdate)
  }

  private func capture(bounds: NSRect, trafficLights: NSRect, dragFrame: NSRect) throws {
    let view = DragGeometryCaptureView(
      frame: bounds, trafficLights: trafficLights, dragFrame: dragFrame)
    let image = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(bounds.width),
        pixelsHigh: Int(bounds.height),
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0))
    let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: image))
    view.displayIgnoringOpacity(bounds, in: context)
    let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
    try data.write(
      to: URL(fileURLWithPath: "/tmp/browser-titlebar-drag-region.png"), options: .atomic)
  }
}

@MainActor
private final class FrameCountingView: NSView {
  var frameSetCount = 0

  override var frame: NSRect {
    didSet { frameSetCount += 1 }
  }
}

@MainActor
private final class DragGeometryCaptureView: NSView {
  private let trafficLights: NSRect
  private let dragFrame: NSRect

  init(frame: NSRect, trafficLights: NSRect, dragFrame: NSRect) {
    self.trafficLights = trafficLights
    self.dragFrame = dragFrame
    super.init(frame: frame)
  }

  required init?(coder: NSCoder) { nil }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.windowBackgroundColor.setFill()
    dirtyRect.fill()
    NSColor.systemRed.setFill()
    NSBezierPath(rect: trafficLights).fill()
    NSColor.systemGreen.setFill()
    NSBezierPath(rect: dragFrame).fill()
  }
}
