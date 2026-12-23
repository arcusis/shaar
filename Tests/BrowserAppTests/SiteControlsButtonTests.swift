// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import SwiftUI
import XCTest

@testable import ArcusisBrowser

/// What macOS gets from the button of the site controls. The popover is caught before it is shown,
/// and no window is on a screen.
@MainActor final class SiteControlsButtonTests: XCTestCase {
  /// Lower than the panel of any page.
  private static let screen = NSRect(x: 0, y: 50, width: 1000, height: 360)

  func testThePanelIsAsLowAsTheScreenAtTheFirstClick() throws {
    let popovers = try CaughtPopovers()
    defer { popovers.stop() }
    let store = BrowserStore(sessionFile: nil)
    store.perform(.open(try XCTUnwrap(URL(string: "https://mail.example/inbox"))))
    let tab = try XCTUnwrap(store.session.selectedPage?.tab.id)
    let window = WindowOnALowScreen(visible: Self.screen)
    defer { window.close() }
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: Runtime(window: window)), windowID: "window",
      store: store)
    defer {
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
    }
    engine.liveTabs.insert(tab)
    let page = UnseenPage(
      SiteControlsButton(engine: engine, store: store)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading),
      size: window.frame.size, in: WindowThatSaysItIsVisible(contentRect: window.frame))
    defer { page.close() }

    let button = try XCTUnwrap(
      page.button(ShellL10n.string("Show site controls for this page")))
    page.press(button)
    let panel = try XCTUnwrap(popovers.contents.last, "The button did not open the panel")
    let room = SiteControlsPanel.room(
      beside: window.convertToScreen(button.frame), on: Self.screen)
    XCTAssertEqual(panel.fittingSize.height, room)
  }

  /// Takes the place of the method that shows a popover.
  @MainActor fileprivate final class CaughtPopovers {
    fileprivate static var caught: [NSView] = []
    private let original: Method
    private let replacement: Method

    init() throws {
      original = try XCTUnwrap(
        class_getInstanceMethod(
          NSPopover.self, #selector(NSPopover.show(relativeTo:of:preferredEdge:))))
      replacement = try XCTUnwrap(
        class_getInstanceMethod(
          NSPopover.self, #selector(NSPopover.catchContent(relativeTo:of:preferredEdge:))))
      Self.caught = []
      method_exchangeImplementations(original, replacement)
    }

    var contents: [NSView] { Self.caught }

    func stop() {
      method_exchangeImplementations(original, replacement)
      Self.caught = []
    }
  }

  private final class LowScreen: NSScreen {
    var visible = NSRect.zero
    override var visibleFrame: NSRect { visible }
  }

  private final class WindowThatSaysItIsVisible: NSWindow {
    init(contentRect: NSRect) {
      super.init(
        contentRect: contentRect, styleMask: .borderless, backing: .buffered, defer: true)
    }

    override var isVisible: Bool { true }
    override var occlusionState: NSWindow.OcclusionState { .visible }
  }

  /// The browser window as the app knows it. AppKit cannot draw in one whose screen is made up.
  private final class WindowOnALowScreen: NSWindow {
    private let low = LowScreen()

    init(visible: NSRect) {
      super.init(
        contentRect: NSRect(x: 100, y: 100, width: 600, height: 300), styleMask: .borderless,
        backing: .buffered, defer: true)
      isReleasedWhenClosed = false
      low.visible = visible
    }

    override var screen: NSScreen? { low }
  }

  private final class Runtime: ARCShaarRuntime, @unchecked Sendable {
    private let shownWindow: NSWindow

    init(window: NSWindow) {
      shownWindow = window
      super.init()
    }

    override func window(forID windowID: String) -> NSWindow? { shownWindow }
    override func windowID(forTabID tabID: String) -> String? { "window" }
  }
}

extension NSPopover {
  @objc fileprivate func catchContent(
    relativeTo rect: NSRect, of view: NSView, preferredEdge: NSRectEdge
  ) {
    guard let content = contentViewController?.view else { return }
    content.layoutSubtreeIfNeeded()
    SiteControlsButtonTests.CaughtPopovers.caught.append(content)
  }
}
