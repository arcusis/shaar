// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import ObjectiveC
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct HostWindowCloseTests {
  @Test func closingNativeWindowClosesUnderlyingEngineWindow() throws {
    let runtime = HostCloseSpyRuntime()
    let windowID = "mini-window-1"
    let window = try runtime.registerObservedWindow(id: windowID)
    defer { window.close() }

    var closingStates: [Bool] = []
    var closedIDs: [String] = []
    runtime.onWindowClosing = { id, closing in
      if id == windowID { closingStates.append(closing) }
    }
    runtime.onWindowClosed = { id, _ in
      closedIDs.append(id)
    }

    window.performClose(nil)

    #expect(runtime.closedWindowIDs == [windowID])
    #expect(closedIDs == [windowID])
    #expect(closingStates == [true, false])
  }

  @Test func closingNativeWindowAfterCloseWindowIDDoesNotReenterCloseWindowID() throws {
    let runtime = HostCloseSpyRuntime()
    let windowID = "mini-window-2"
    let window = try runtime.registerObservedWindow(id: windowID)
    defer { window.close() }
    runtime.markClosing(windowID)

    var closedIDs: [String] = []
    runtime.onWindowClosed = { id, _ in closedIDs.append(id) }

    window.close()

    #expect(runtime.closedWindowIDs.isEmpty)
    #expect(closedIDs == [windowID])
  }

  @Test func closingNativeWindowDuringQuitDoesNotCallCloseWindowID() throws {
    let runtime = HostCloseSpyRuntime()
    let windowID = "mini-window-3"
    let window = try runtime.registerObservedWindow(id: windowID)
    defer { window.close() }
    try runtime.setQuitting(true)

    var closedIDs: [String] = []
    runtime.onWindowClosed = { id, _ in closedIDs.append(id) }

    window.close()

    #expect(runtime.closedWindowIDs.isEmpty)
    #expect(closedIDs == [windowID])
  }

  @Test func closingMiniWindowViaRedButtonClosesEngineWindowAndArchivesTab() throws {
    let runtime = HostCloseSpyRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let target = BrowserStore()
    let targetWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 680, height: 520), styleMask: [.borderless],
      backing: .buffered, defer: false)
    targetWindow.isReleasedWhenClosed = false
    defer {
      targetWindow.close()
      for window in runtime.windows.values { window.close() }
    }

    let url = try #require(URL(string: "https://mini.example/timer"))
    let mini = try MiniBrowserController(
      events: events, target: target, targetWindow: targetWindow, url: url, presentsWindow: false)
    var miniClosed = false
    mini.onClosed = { miniClosed = true }

    mini.window.performClose(nil)

    #expect(runtime.closedWindowIDs == [mini.engine.windowID])
    #expect(miniClosed)
    #expect(target.session.closedTabs.last?.tab.url == url)
  }
}

private final class HostCloseSpyRuntime: ARCShaarRuntime {
  var windows: [String: NSWindow] = [:]
  var closedWindowIDs: [String] = []
  private let shaarWindows = NSMutableDictionary()
  private let shaarClosing = NSMutableSet()
  private let shaarRetired = NSMutableSet()

  override init() {
    super.init()
    setObjectIvar("_shaarWindows", shaarWindows)
    setObjectIvar("_shaarClosingWindowIDs", shaarClosing)
    setObjectIvar("_shaarRetiredWindowIDs", shaarRetired)
  }

  func registerObservedWindow(id: String) throws -> NSWindow {
    let window = MainActor.assumeIsolated {
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 680, height: 520),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      return window
    }
    windows[id] = window
    shaarWindows[id] = NSValue(pointer: UnsafeMutableRawPointer(bitPattern: 0x101)!)
    try installCloseObserver(for: window, id: id)
    return window
  }

  func markClosing(_ id: String) {
    shaarClosing.add(id)
  }

  func setQuitting(_ quitting: Bool) throws {
    let ivar = try #require(
      "_shaarQuitting".withCString { class_getInstanceVariable(ARCShaarRuntime.self, $0) })
    let pointer = Unmanaged.passUnretained(self).toOpaque().advanced(by: ivar_getOffset(ivar))
    pointer.assumingMemoryBound(to: ObjCBool.self).pointee = ObjCBool(quitting)
  }

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {}
  override func isWindowOpenID(_ windowID: String) -> Bool { windows[windowID] != nil }
  override func window(forID windowID: String) -> NSWindow? { windows[windowID] }
  override func hostView(forWindowID windowID: String) -> NSView? {
    let window = windows[windowID]
    return MainActor.assumeIsolated { window?.contentView }
  }

  override func createWindowID(_ windowID: String) throws {
    _ = try registerObservedWindow(id: windowID)
  }

  override func closeWindowID(_ windowID: String) -> Bool {
    closedWindowIDs.append(windowID)
    shaarClosing.add(windowID)
    onWindowClosing?(windowID, true)
    return true
  }

  private func installCloseObserver(for window: NSWindow, id: String) throws {
    let selector = NSSelectorFromString("observeHostWindowClose:windowID:")
    let method = try #require(class_getInstanceMethod(ARCShaarRuntime.self, selector))
    typealias ObserverInstaller = @convention(c) (AnyObject, Selector, NSWindow, NSString) -> Void
    let install = unsafeBitCast(method_getImplementation(method), to: ObserverInstaller.self)
    install(self, selector, window, id as NSString)
  }

  private func setObjectIvar(_ name: String, _ value: AnyObject) {
    guard let ivar = name.withCString({ class_getInstanceVariable(ARCShaarRuntime.self, $0) })
    else { return }
    object_setIvar(self, ivar, value)
  }
}
