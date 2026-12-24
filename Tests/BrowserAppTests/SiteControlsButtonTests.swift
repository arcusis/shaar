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
    page.press(button) { !popovers.contents.isEmpty }
    let panel = try XCTUnwrap(popovers.contents.last, "The button did not open the panel")
    let room = SiteControlsPanel.room(
      beside: window.convertToScreen(button.frame), on: Self.screen)
    XCTAssertEqual(panel.fittingSize.height, room)
  }

  // MARK: - What closes them

  func testEscapeClosesThemWhereverTheKeyboardIs() throws {
    for isPrivate in [false, true] {
      let controls = try OpenControls(isPrivate: isPrivate)
      defer { controls.close() }
      for keyboard in [controls.window, controls.popoverWindow] {
        controls.open()
        XCTAssertTrue(controls.areOpen)
        XCTAssertFalse(try controls.escapeGoesOn(in: keyboard), "The page would get the key too")
        try controls.pressEscape(in: keyboard)
        XCTAssertFalse(controls.areOpen, "private \(isPrivate)")
      }
    }
  }

  func testEscapeInAnotherWindowLeavesThemOpen() throws {
    let controls = try OpenControls(isPrivate: false)
    defer { controls.close() }
    let other = NSWindow(
      contentRect: controls.window.frame, styleMask: .borderless, backing: .buffered, defer: false)
    other.isReleasedWhenClosed = false
    defer { other.close() }
    controls.open()
    XCTAssertTrue(try controls.escapeGoesOn(in: other))
    XCTAssertTrue(controls.areOpen)
  }

  func testAPageInFullscreenAndATextFieldKeepTheirEscape() throws {
    let controls = try OpenControls(isPrivate: false)
    defer { controls.close() }
    controls.open()
    let field = NSTextField(string: "Find")
    controls.view.host.addSubview(field)
    XCTAssertTrue(controls.window.makeFirstResponder(field))
    XCTAssertTrue(try controls.escapeGoesOn(in: controls.window))
    XCTAssertTrue(controls.areOpen)

    XCTAssertTrue(controls.window.makeFirstResponder(controls.page))
    let tab = try XCTUnwrap(controls.store.session.selectedPage?.tab.id)
    controls.store.receiveHTMLFullscreen(tab, active: true)
    XCTAssertTrue(controls.store.isHTMLFullscreen)
    controls.view.settle()
    XCTAssertFalse(controls.areOpen, "They listen for Escape in fullscreen")
  }

  func testAReloadOfTheUserClosesThem() throws {
    for isPrivate in [false, true] {
      let controls = try OpenControls(isPrivate: isPrivate)
      defer { controls.close() }
      controls.open()
      XCTAssertTrue(controls.areOpen)
      XCTAssertTrue(controls.store.reloadCurrentPage())
      controls.view.settle()
      XCTAssertFalse(controls.areOpen, "private \(isPrivate)")
    }
  }

  /// The button of an ordinary or a private window above a page that has the keyboard.
  @MainActor private final class OpenControls {
    let store: BrowserStore
    let page = PageThatTakesKeys()
    let window = WindowThatSaysItIsVisible(
      contentRect: NSRect(x: 100, y: 100, width: 600, height: 300), defer: false)
    let popoverWindow = WindowOfThePopover(
      contentRect: NSRect(x: 100, y: 100, width: 320, height: 200), styleMask: .borderless,
      backing: .buffered, defer: false)
    let view: UnseenPage
    private let popovers: CaughtPopovers
    private let engine: BrowserEngine?
    private let session: PrivatePageSession?

    init(isPrivate: Bool) throws {
      popovers = try CaughtPopovers()
      var browsing = BrowserSession.fresh()
      let tab = try XCTUnwrap(
        browsing.open(try XCTUnwrap(URL(string: "https://mail.example/inbox"))))
      store = BrowserStore(session: browsing)
      let runtime = Runtime(window: window)
      let button: AnyView
      if isPrivate {
        engine = nil
        session = PrivatePageSession(
          runtime: runtime, contextID: "context", windowID: "window", firstTabID: tab, store: store)
        button = AnyView(PrivateSiteControlsButton(store: store, runtime: runtime))
      } else {
        session = nil
        let engine = try BrowserEngine(
          events: BrowserRuntimeEvents(runtime: runtime), windowID: "window", store: store)
        engine.liveTabs.insert(tab)
        self.engine = engine
        button = AnyView(SiteControlsButton(engine: engine, store: store))
      }
      store.onReloadPage = { _, _, _ in true }
      view = UnseenPage(
        button.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading),
        size: window.frame.size, in: window)
      view.host.addSubview(page)
      popoverWindow.isReleasedWhenClosed = false
      popoverWindow.owner = window
      XCTAssertTrue(window.makeFirstResponder(page))
    }

    var areOpen: Bool { escapes?.isActive == true }
    private var escapes: EscapeMonitorView? { monitor(in: view.host) }

    func open() {
      guard let button = view.elements.first(where: { $0.role == .button }) else {
        return XCTFail("No button")
      }
      view.press(button)
    }

    func pressEscape(in target: NSWindow) throws {
      NSApplication.shared.sendEvent(try escape(in: target))
      view.settle()
    }

    /// Whether Escape goes on to what has the keyboard while they are open. A key that goes on is not
    /// sent, because macOS beeps when nobody takes it, and that opens the sound output.
    func escapeGoesOn(in target: NSWindow) throws -> Bool {
      let listener = try XCTUnwrap(escapes)
      let goesOn = listener.route(try escape(in: target)) != nil
      view.settle()
      if !goesOn { open() }
      return goesOn
    }

    private func escape(in target: NSWindow) throws -> NSEvent {
      let key = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: target.windowNumber, context: nil, characters: "\u{1b}",
          charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
      XCTAssertTrue(key.window === target)
      return key
    }

    func close() {
      popovers.stop()
      session?.stopSleepingTabWatch()
      engine?.suspensionTask?.cancel()
      engine?.memoryPressureSource?.cancel()
      popoverWindow.close()
      view.close()
    }

    private func monitor(in view: NSView) -> EscapeMonitorView? {
      view as? EscapeMonitorView ?? view.subviews.lazy.compactMap(monitor(in:)).first
    }
  }

  /// macOS makes the window of a popover a child of the window it belongs to.
  private final class WindowOfThePopover: NSWindow {
    weak var owner: NSWindow?
    override var parent: NSWindow? {
      get { owner }
      set {}
    }
  }

  private final class PageThatTakesKeys: NSView {
    override var acceptsFirstResponder: Bool { true }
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
    init(contentRect: NSRect, defer flag: Bool = true) {
      super.init(
        contentRect: contentRect, styleMask: .borderless, backing: .buffered, defer: flag)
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
