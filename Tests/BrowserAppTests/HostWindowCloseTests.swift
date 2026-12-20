// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import ChromiumBridgeVerification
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

  @Test func duplicateObserveHostWindowCloseRemovesPreviousObserver() throws {
    let runtime = HostCloseSpyRuntime()
    let windowID = "mini-dup-1"
    let firstWindow = try runtime.registerObservedWindow(id: windowID)
    let secondWindow = runtime.makeHostWindow()
    defer {
      firstWindow.close()
      secondWindow.close()
    }
    try runtime.installCloseObserver(for: secondWindow, id: windowID as NSString)

    var closingStates: [Bool] = []
    var closedIDs: [String] = []
    runtime.onWindowClosing = { id, closing in
      if id == windowID { closingStates.append(closing) }
    }
    runtime.onWindowClosed = { id, _ in closedIDs.append(id) }

    firstWindow.close()

    #expect(runtime.closedWindowIDs.isEmpty)
    #expect(closingStates.isEmpty)
    #expect(closedIDs.isEmpty)

    secondWindow.close()

    #expect(runtime.closedWindowIDs == [windowID])
    #expect(closedIDs == [windowID])
    #expect(closingStates == [true, false])
  }

  @Test func observeHostWindowCloseCopiesMutableWindowID() throws {
    let runtime = HostCloseSpyRuntime()
    let expectedID = "mini-copy-1"
    let mutableID = NSMutableString(string: expectedID)
    let window = try runtime.registerObservedWindow(id: expectedID, observedID: mutableID)
    defer { window.close() }
    mutableID.setString("mutated-id")

    var closedIDs: [String] = []
    runtime.onWindowClosed = { id, _ in closedIDs.append(id) }

    window.close()

    #expect(runtime.closedWindowIDs == [expectedID])
    #expect(closedIDs == [expectedID])
  }

  @Test func closingPrivateNativeWindowMarksClosingAndFinishesPrivateWindow() throws {
    let runtime = HostCloseSpyRuntime()
    let contextID = "private-ctx-1"
    let windowID = "private-window-1"
    let (window, entry) = try runtime.registerPrivateWindow(id: windowID, contextID: contextID)
    defer { window.close() }

    var closedEvents: [(String, String)] = []
    runtime.onPrivateWindowClosed = { context, id in
      closedEvents.append((context, id))
    }

    window.performClose(nil)

    let state = ARCProbePrivateShaarStateForTesting(runtime)
    let windows = try #require(state["windows"] as? NSMutableDictionary)
    let contexts = try #require(state["contexts"] as? NSMutableDictionary)
    let context = try #require(contexts[contextID] as? NSMutableDictionary)
    let contextWindows = try #require(context["windows"] as? NSMutableSet)
    let retired = try #require(state["retired"] as? NSMutableSet)
    #expect(entry["closing"] as? Bool == true)
    #expect(entry["closeObserver"] == nil)
    #expect(windows[windowID] == nil)
    #expect(!contextWindows.contains(windowID))
    #expect(retired.contains(windowID))
    #expect(closedEvents.count == 1)
    #expect(closedEvents.first?.0 == contextID)
    #expect(closedEvents.first?.1 == windowID)
  }

  @Test func closingPrivateNativeWindowDuringQuitDoesNotMarkClosing() throws {
    let runtime = HostCloseSpyRuntime()
    let contextID = "private-ctx-2"
    let windowID = "private-window-2"
    let (window, entry) = try runtime.registerPrivateWindow(id: windowID, contextID: contextID)
    defer { window.close() }
    try runtime.setQuitting(true)

    var closedIDs: [String] = []
    runtime.onPrivateWindowClosed = { _, id in closedIDs.append(id) }

    window.close()

    #expect(entry["closing"] as? Bool == false)
    #expect(entry["closeObserver"] == nil)
    #expect(closedIDs == [windowID])
  }

  @Test func closingPrivateNativeWindowWhenAlreadyClosingStillFinishes() throws {
    let runtime = HostCloseSpyRuntime()
    let contextID = "private-ctx-3"
    let windowID = "private-window-3"
    let (window, entry) = try runtime.registerPrivateWindow(
      id: windowID, contextID: contextID, closing: true)
    defer { window.close() }

    var closedIDs: [String] = []
    runtime.onPrivateWindowClosed = { _, id in closedIDs.append(id) }

    window.close()

    let state = ARCProbePrivateShaarStateForTesting(runtime)
    let windows = try #require(state["windows"] as? NSMutableDictionary)
    #expect(entry["closeObserver"] == nil)
    #expect(windows[windowID] == nil)
    #expect(closedIDs == [windowID])
  }

  @Test func duplicateObservePrivateHostWindowCloseRemovesPreviousObserver() throws {
    let runtime = HostCloseSpyRuntime()
    let contextID = "private-ctx-4"
    let windowID = "private-window-4"
    let (firstWindow, entry) = try runtime.registerPrivateWindow(id: windowID, contextID: contextID)
    let secondWindow = runtime.makeHostWindow()
    defer {
      firstWindow.close()
      secondWindow.close()
    }
    try runtime.installPrivateCloseObserver(
      for: secondWindow, windowID: windowID as NSString, contextID: contextID as NSString)

    var closedIDs: [String] = []
    runtime.onPrivateWindowClosed = { _, id in closedIDs.append(id) }

    let state = ARCProbePrivateShaarStateForTesting(runtime)
    let windows = try #require(state["windows"] as? NSMutableDictionary)

    firstWindow.close()

    #expect(entry["closing"] as? Bool == false)
    #expect(windows[windowID] != nil)
    #expect(closedIDs.isEmpty)

    secondWindow.close()

    #expect(entry["closing"] as? Bool == true)
    #expect(windows[windowID] == nil)
    #expect(closedIDs == [windowID])
  }

  @Test func observePrivateHostWindowCloseCopiesMutableKeys() throws {
    let runtime = HostCloseSpyRuntime()
    let expectedContextID = "private-ctx-copy-1"
    let expectedWindowID = "private-copy-1"
    let mutableContextID = NSMutableString(string: expectedContextID)
    let mutableWindowID = NSMutableString(string: expectedWindowID)
    let (window, entry) = try runtime.registerPrivateWindow(
      id: expectedWindowID, contextID: expectedContextID,
      observedWindowID: mutableWindowID, observedContextID: mutableContextID)
    defer { window.close() }
    mutableWindowID.setString("mutated-window")
    mutableContextID.setString("mutated-context")

    var closedEvents: [(String, String)] = []
    runtime.onPrivateWindowClosed = { context, id in
      closedEvents.append((context, id))
    }

    window.close()

    #expect(entry["closing"] as? Bool == true)
    #expect(closedEvents.count == 1)
    #expect(closedEvents.first?.0 == expectedContextID)
    #expect(closedEvents.first?.1 == expectedWindowID)
  }

  @Test func finishPrivateWindowRemovesCloseObserver() throws {
    let runtime = HostCloseSpyRuntime()
    let contextID = "private-ctx-5"
    let windowID = "private-window-5"
    let (window, entry) = try runtime.registerPrivateWindow(id: windowID, contextID: contextID)
    defer { window.close() }
    #expect(entry["closeObserver"] != nil)

    var closedIDs: [String] = []
    runtime.onPrivateWindowClosed = { _, id in closedIDs.append(id) }

    try runtime.finishPrivateWindow(id: windowID)

    let state = ARCProbePrivateShaarStateForTesting(runtime)
    let windows = try #require(state["windows"] as? NSMutableDictionary)
    #expect(windows[windowID] == nil)
    #expect(closedIDs == [windowID])

    // Re-insert the entry to confirm the observer was unregistered from NotificationCenter.
    closedIDs.removeAll()
    entry["closing"] = NSNumber(value: false)
    windows[windowID] = entry

    window.close()

    #expect(closedIDs.isEmpty)
    #expect(entry["closing"] as? Bool == false)
    #expect(windows[windowID] != nil)
    windows.removeObject(forKey: windowID)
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

  func makeHostWindow() -> NSWindow {
    MainActor.assumeIsolated {
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 680, height: 520),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      return window
    }
  }

  func registerObservedWindow(id: String, observedID: NSString? = nil) throws -> NSWindow {
    let window = makeHostWindow()
    windows[id] = window
    shaarWindows[id] = NSValue(pointer: UnsafeMutableRawPointer(bitPattern: 0x101)!)
    try installCloseObserver(for: window, id: observedID ?? id as NSString)
    return window
  }

  func registerPrivateWindow(
    id: String, contextID: String, closing: Bool = false,
    observedWindowID: NSString? = nil, observedContextID: NSString? = nil
  ) throws -> (NSWindow, NSMutableDictionary) {
    let state = ARCProbePrivateShaarStateForTesting(self)
    let contexts = try #require(state["contexts"] as? NSMutableDictionary)
    let privateWindows = try #require(state["windows"] as? NSMutableDictionary)
    contexts[contextID] = NSMutableDictionary(dictionary: [
      "windows": NSMutableSet(object: id)
    ])
    let entry = NSMutableDictionary(dictionary: [
      "contextID": contextID,
      "handle": NSValue(pointer: UnsafeMutableRawPointer(bitPattern: 0x202)!),
      "tabs": NSMutableSet(),
      "closing": NSNumber(value: closing),
    ])
    privateWindows[id] = entry
    let window = makeHostWindow()
    try installPrivateCloseObserver(
      for: window,
      windowID: observedWindowID ?? id as NSString,
      contextID: observedContextID ?? contextID as NSString)
    return (window, entry)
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

  func installCloseObserver(for window: NSWindow, id: NSString) throws {
    let selector = NSSelectorFromString("observeHostWindowClose:windowID:")
    let method = try #require(class_getInstanceMethod(ARCShaarRuntime.self, selector))
    typealias ObserverInstaller = @convention(c) (AnyObject, Selector, NSWindow, NSString) -> Void
    let install = unsafeBitCast(method_getImplementation(method), to: ObserverInstaller.self)
    install(self, selector, window, id)
  }

  func installPrivateCloseObserver(
    for window: NSWindow, windowID: NSString, contextID: NSString
  ) throws {
    let selector = NSSelectorFromString("observePrivateHostWindowClose:windowID:contextID:")
    let method = try #require(class_getInstanceMethod(ARCShaarRuntime.self, selector))
    typealias ObserverInstaller =
      @convention(c) (
        AnyObject, Selector, NSWindow, NSString, NSString
      ) -> Void
    let install = unsafeBitCast(method_getImplementation(method), to: ObserverInstaller.self)
    install(self, selector, window, windowID, contextID)
  }

  func finishPrivateWindow(id: String) throws {
    let selector = NSSelectorFromString("finishPrivateWindowID:")
    let method = try #require(class_getInstanceMethod(ARCShaarRuntime.self, selector))
    typealias Finisher = @convention(c) (AnyObject, Selector, NSString) -> Void
    let finish = unsafeBitCast(method_getImplementation(method), to: Finisher.self)
    finish(self, selector, id as NSString)
  }

  private func setObjectIvar(_ name: String, _ value: AnyObject) {
    guard let ivar = name.withCString({ class_getInstanceVariable(ARCShaarRuntime.self, $0) })
    else { return }
    object_setIvar(self, ivar, value)
  }
}
