// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserTestSupport
import XCTest

@testable import ArcusisBrowser

@MainActor
final class WindowDragRegionTests: XCTestCase {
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
    let settings = try TemporaryDefaults()
    defer { settings.remove() }
    let defaults = settings.defaults

    defaults.set("Maximize", forKey: "AppleActionOnDoubleClick")
    XCTAssertEqual(TitlebarDoubleClickAction.current(in: defaults), .zoom)
    XCTAssertEqual(
      TitlebarDoubleClickAction.current(in: defaults, isFullScreen: true), .doNothing)
  }

  func testTitlebarDoubleClickReadsTheSettingFromDefaults() throws {
    let settings = try TemporaryDefaults()
    defer { settings.remove() }
    let defaults = settings.defaults

    // A value in the suite wins over whatever this Mac's global domain holds.
    defaults.set("None", forKey: "AppleActionOnDoubleClick")
    XCTAssertEqual(TitlebarDoubleClickAction.current(in: defaults), .doNothing)
    defaults.set("Minimize", forKey: "AppleActionOnDoubleClick")
    XCTAssertEqual(TitlebarDoubleClickAction.current(in: defaults), .minimize)
  }

  func testTrafficLightsFrameCoversAllThreeButtonsInWindowCoordinates() throws {
    let window = Self.titledWindow()
    defer { window.close() }
    let frame = try XCTUnwrap(TitlebarInsetsObserver.trafficLightsFrame(in: window))
    for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      let button = try XCTUnwrap(window.standardWindowButton(type))
      let buttonFrame = try XCTUnwrap(button.superview).convert(button.frame, to: nil)
      XCTAssertTrue(frame.contains(buttonFrame), "\(type.rawValue)")
    }
    XCTAssertGreaterThan(frame.minY, window.contentLayoutRect.maxY - 1)
  }

  func testOnlyVisibleTrafficLightsReserveSpace() throws {
    let borderless = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: .borderless,
      backing: .buffered, defer: false)
    borderless.isReleasedWhenClosed = false
    defer { borderless.close() }
    XCTAssertNil(TitlebarInsetsObserver.trafficLightsFrame(in: borderless))
    XCTAssertEqual(TitlebarInsetsObserver.insets(for: borderless), .zero)
    XCTAssertEqual(TitlebarInsetsObserver.insets(for: nil), .zero)

    let window = Self.titledWindow()
    defer { window.close() }
    try XCTUnwrap(window.standardWindowButton(.zoomButton)).isHidden = true
    let close = try XCTUnwrap(window.standardWindowButton(.closeButton))
    let minimize = try XCTUnwrap(window.standardWindowButton(.miniaturizeButton))
    let visible = close.convert(close.bounds, to: nil).union(
      minimize.convert(minimize.bounds, to: nil))
    XCTAssertEqual(TitlebarInsetsObserver.trafficLightsFrame(in: window), visible)
    minimize.isHidden = true
    XCTAssertEqual(
      TitlebarInsetsObserver.trafficLightsFrame(in: window), close.convert(close.bounds, to: nil))
    close.isHidden = true
    XCTAssertNil(TitlebarInsetsObserver.trafficLightsFrame(in: window))
  }

  func testTitledWindowInsetsClearTheTrafficLightsOnTheirSide() throws {
    let window = Self.titledWindow()
    defer { window.close() }
    let lights = try XCTUnwrap(TitlebarInsetsObserver.trafficLightsFrame(in: window))
    let insets = TitlebarInsetsObserver.insets(for: window)
    XCTAssertEqual(insets.left, lights.maxX + BrowserChromeLayout.trafficLightsClearance)
    XCTAssertEqual(insets.right, 0)
  }

  func testObserverPublishesInsetsAfterJoiningAWindow() async {
    let window = Self.titledWindow()
    defer { window.close() }
    var reported: [TitlebarInsets] = []
    let view = TitlebarInsetsObserver.ObserverView()
    view.onChange = { reported.append($0) }
    window.contentView?.addSubview(view)
    let didReport = await eventually { !reported.isEmpty }
    XCTAssertTrue(didReport)
    XCTAssertEqual(reported.last, TitlebarInsetsObserver.insets(for: window))
    XCTAssertFalse(window.isVisible)
  }

  private static func titledWindow() -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    return window
  }
}
