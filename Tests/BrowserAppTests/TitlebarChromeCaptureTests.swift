// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import SwiftUI
import XCTest

@testable import ArcusisBrowser

/// Renders the browser window in titled, never-shown windows and measures the page content area.
@MainActor
final class TitlebarChromeCaptureTests: XCTestCase {
  private static let size = NSSize(width: 1200, height: 780)
  private var language: BrowserLanguage { BrowserLanguage.currentLaunchLanguage }
  private var output: URL {
    URL(
      fileURLWithPath: "build/Verification/titlebar-chrome/\(language.localeIdentifier)",
      isDirectory: true)
  }

  func testCapturesTitledWindowChromeAndMeasuresPageContent() throws {
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    var measurements: [[String: Any]] = []
    for (name, store) in try scenarios() {
      let capture = TitledWindowCapture(
        BrowserWindow(store: store).transaction {
          $0.animation = nil
          $0.disablesAnimations = true
        }, size: Self.size)
      defer { capture.close() }
      XCTAssertFalse(capture.window.isVisible)
      let bitmap = try capture.render(to: output.appending(path: "\(name).png"))
      let column = language.isRightToLeft ? 40 : Self.size.width - 40
      let extent = try XCTUnwrap(
        PageContentExtent(in: bitmap, column: column, startingAt: Self.size.height * 0.75),
        "\(name): no page content at the measured column")
      let expectedTop =
        capture.titlebarHeight
        + BrowserChromeLayout.webContentTop(
          placement: .titlebar,
          titlebarRowOverflow: BrowserChromeLayout.titlebarRowOverflow(
            titlebarHeight: capture.titlebarHeight))
      // The page card's 1-point top border overlays the first content row, as on the other edges.
      XCTAssertEqual(
        extent.top, expectedTop + 1, "\(name): web content starts below the titlebar row")
      XCTAssertEqual(
        extent.bottom, Self.size.height - BrowserChromeLayout.pageCardInset, accuracy: 1)
      try assertTitlebarRowIsDraggableBesideTheTrafficLights(capture, scenario: name)
      measurements.append([
        "scenario": name, "titlebarHeight": capture.titlebarHeight,
        "contentTop": extent.top, "contentBottom": extent.bottom, "contentHeight": extent.height,
      ])
    }
    let report: [String: Any] = [
      "window": ["width": Self.size.width, "height": Self.size.height],
      "measurements": measurements,
    ]
    let data = try JSONSerialization.data(
      withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
    try data.write(to: output.appending(path: "measurements.json"), options: .atomic)
  }

  func testMinimumWidthWithLocalhostDiagnostics() throws {
    var session = BrowserSession.fresh()
    let url = try XCTUnwrap(
      URL(
        string: "http://127.0.0.1:5173/host-beta-final/"
          + String(repeating: "component/", count: 12)))
    let tab = try XCTUnwrap(session.open(url))
    let store = BrowserStore(session: session)
    let runtime = TitlebarRuntime()
    runtime.tabOwners[tab.uuidString] = ("titlebar", session.selectedSpace.profileID.uuidString)
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "titlebar",
      store: store, presentsNativePanels: false)
    defer {
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
    }
    engine.liveTabs.insert(tab)
    engine.setPage(PageState(loading: false, canGoBack: false, canGoForward: false), for: tab)
    let state = LocalhostErrorPillState()
    engine.localhostErrorPills[tab] = state
    let capture = TitledWindowCapture(
      BrowserWindow(store: store).transaction { $0.disablesAnimations = true }, size: Self.size)
    defer { capture.close() }
    let window = capture.window
    let minimum = NSSize(width: 760, height: 520)
    capture.host.layoutSubtreeIfNeeded()
    window.setFrame(NSRect(origin: window.frame.origin, size: minimum), display: false)
    for scenario in ["empty", "visible", "dismissed"] {
      if scenario == "visible" {
        let payload = Data(#"{"eventID":2,"leaseID":17,"data":{"text":"failure"}}"#.utf8)
        state.receive(try JSONDecoder().decode(TabPanelEvent.self, from: payload))
      } else if scenario == "dismissed" {
        state.dismiss()
      }
      // The insets observer reports the traffic lights on the next main-queue turn.
      let settled = expectation(description: "Titlebar insets reported")
      DispatchQueue.main.async { settled.fulfill() }
      wait(for: [settled], timeout: 5)
      capture.host.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
      XCTAssertFalse(window.isVisible)
      XCTAssertEqual(window.frame.size, minimum)
      try assertTitlebarRowIsDraggableBesideTheTrafficLights(capture, scenario: scenario)
      let frame = try XCTUnwrap(window.contentView?.superview)
      let page = try XCTUnwrap(frame.hitTest(NSPoint(x: frame.bounds.midX, y: frame.bounds.midY)))
      XCTAssertFalse(page is WindowDragView, scenario)
    }
  }

  /// The empty parts of the titlebar row take window drags, the gap after the traffic lights is
  /// one of them, and the traffic lights still take their own clicks.
  private func assertTitlebarRowIsDraggableBesideTheTrafficLights(
    _ capture: TitledWindowCapture, scenario: String
  ) throws {
    let window = capture.window
    let frame = try XCTUnwrap(window.contentView?.superview)
    let lights = try XCTUnwrap(TitlebarInsetsObserver.trafficLightsFrame(in: window))
    let insets = TitlebarInsetsObserver.insets(for: window)
    let drags = Self.dragViews(in: capture.host)
      .map { ($0, $0.convert($0.bounds, to: nil)) }
      .filter { $0.1.minY >= window.contentLayoutRect.maxY - 1 && $0.1.width >= 4 }
    XCTAssertGreaterThanOrEqual(drags.count, 3, "\(scenario): titlebar drag regions")
    XCTAssertTrue(
      drags.contains { $0.1.minX <= lights.maxX && $0.1.maxX >= insets.left + 5.5 },
      "\(scenario): no control may sit between the traffic lights and the row's first control")
    // The outermost points belong to the window's resize edge, not to the row.
    let resizeEdge: CGFloat = 8
    let probes = drags.compactMap { drag, rect -> (WindowDragView, NSPoint)? in
      let x = min(rect.maxX - 3, window.frame.width - resizeEdge)
      let point = NSPoint(x: x, y: rect.midY)
      return x > rect.minX && !lights.contains(point) ? (drag, point) : nil
    }
    XCTAssertGreaterThanOrEqual(probes.count, 2, "\(scenario): reachable drag regions")
    for (drag, point) in probes {
      XCTAssertTrue(frame.hitTest(point) === drag, "\(scenario): drag region at \(point)")
    }
    for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      let button = try XCTUnwrap(window.standardWindowButton(type))
      let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: frame)
      let hit = frame.hitTest(center)
      XCTAssertTrue(hit === button || hit?.isDescendant(of: button) == true, "\(scenario)")
    }
  }

  private static func dragViews(in view: NSView) -> [WindowDragView] {
    (view as? WindowDragView).map { [$0] } ?? view.subviews.flatMap { dragViews(in: $0) }
  }

  private func scenarios() throws -> [(String, BrowserStore)] {
    let shown = BrowserStore.preview(showCommand: false)
    let hidden = BrowserStore.preview(showCommand: false)
    hidden.sidebarIsVisible = false
    let privateStore = BrowserStore(
      privateSession: try BrowserSession.privateWindow(sourceProfileID: UUID(), firstTabID: UUID()))
    var session = BrowserSession.fresh()
    let first = try XCTUnwrap(session.open(URL(string: "https://first.example")!))
    let second = try XCTUnwrap(session.open(URL(string: "https://second.example")!))
    XCTAssertTrue(session.splitTabs(first, second, in: session.selectedSpaceID))
    let split = BrowserStore(session: session)
    return [
      ("sidebar-shown", shown), ("sidebar-hidden", hidden), ("private", privateStore),
      ("split", split),
    ]
  }
}

private final class TitlebarRuntime: PageRuntimeStandIn {
  override func manageExtensions(
    forProfileID profileID: String, operation: ARCExtensionManagementOperation,
    extensionID: String?, enabled: Bool, completion: @escaping (String?) -> Void
  ) {
    completion("[]")
  }

  override func extensionsDirectory(forProfileID profileID: String) -> URL? { nil }
}
