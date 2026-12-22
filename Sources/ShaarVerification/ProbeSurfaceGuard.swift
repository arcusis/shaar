// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Foundation
import ObjectiveC

private final class SurfaceRecord: @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [String] = []
  private var installed: [String] = []

  var count: Int {
    lock.lock()
    defer { lock.unlock() }
    return recorded.count
  }

  var selectors: [String] {
    lock.lock()
    defer { lock.unlock() }
    return installed
  }

  func names(after index: Int) -> [String] {
    lock.lock()
    defer { lock.unlock() }
    guard index >= 0, index < recorded.count else { return [] }
    return Array(recorded[index...])
  }

  func note(_ name: String) {
    lock.lock()
    if !recorded.contains(name) { recorded.append(name) }
    lock.unlock()
  }

  func storeInstalled(_ values: [String]) {
    lock.lock()
    if installed.isEmpty { installed = values }
    lock.unlock()
  }

  private var watching = true

  func shouldWatch() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return watching
  }

  func stopWatching() {
    lock.lock()
    watching = false
    lock.unlock()
  }
}

/// Keeps hidden probes off screen: every window except the one invisible rendering surface is
/// refused when it asks to come forward, and the names of those windows are recorded.
enum SurfaceGuard {
  private static let record = SurfaceRecord()
  @MainActor private static var invisibleRenderingWindow: ObjectIdentifier?

  static var count: Int { record.count }
  static var installed: [String] { record.selectors }

  static func names(after index: Int) -> [String] { record.names(after: index) }

  static func note(_ name: String) { record.note(name) }

  /// Called for every refused request to order a window in, with the selector used. The record
  /// above keeps one entry per class; a probe that needs each request and its window sets this.
  @MainActor static var onOrderIn: ((NSWindow, String) -> Void)?

  @MainActor static func refuseOrderIn(_ window: NSWindow, selector: String) {
    note(String(describing: type(of: window)))
    onOrderIn?(window, selector)
  }

  @MainActor static func allowInvisibleRendering(in window: NSWindow) {
    invisibleRenderingWindow = ObjectIdentifier(window)
  }

  @MainActor static func disallowInvisibleRendering(in window: NSWindow) {
    if invisibleRenderingWindow == ObjectIdentifier(window) {
      invisibleRenderingWindow = nil
    }
  }

  @MainActor static func isInvisibleRenderingSurface(_ window: NSWindow) -> Bool {
    invisibleRenderingWindow == ObjectIdentifier(window)
      && PlatformParityRenderSurfacePolicy.isInvisible(
        alphaValue: window.alphaValue, ignoresMouseEvents: window.ignoresMouseEvents)
  }

  @MainActor private static var acceptsInvisibleChildren = false
  @MainActor private static var unconstrainedSurface = false

  /// Runs `body` while AppKit leaves the surface's frame as set, so it can move off every
  /// display. A titled window is otherwise kept partly on screen.
  @MainActor static func withUnconstrainedSurface<T>(_ body: () throws -> T) rethrows -> T {
    unconstrainedSurface = true
    defer { unconstrainedSurface = false }
    return try body()
  }

  @MainActor static func leavesFrameUnconstrained(_ window: NSWindow) -> Bool {
    unconstrainedSurface && invisibleRenderingWindow == ObjectIdentifier(window)
  }

  /// Lets the invisible rendering surface take child windows, such as a payment sheet, so a
  /// probe can capture them. Each child is made invisible and click-through before it attaches.
  @MainActor static func setAcceptsInvisibleChildren(_ accepts: Bool) {
    acceptsInvisibleChildren = accepts
  }

  @MainActor static func isInvisibleChild(_ window: NSWindow) -> Bool {
    guard let parent = window.parent else { return false }
    return isInvisibleRenderingSurface(parent)
      && PlatformParityRenderSurfacePolicy.isInvisible(
        alphaValue: window.alphaValue, ignoresMouseEvents: window.ignoresMouseEvents)
  }

  /// Makes `child` invisible when the surface accepts children. False means refuse it.
  @MainActor static func prepareInvisibleChild(_ child: NSWindow, of parent: NSWindow) -> Bool {
    guard acceptsInvisibleChildren, isInvisibleRenderingSurface(parent) else { return false }
    child.alphaValue = 0
    child.ignoresMouseEvents = true
    return true
  }

  static func startWatchdog() {
    Thread.detachNewThread {
      while record.shouldWatch() {
        Thread.sleep(forTimeInterval: 1)
        DispatchQueue.main.async {
          MainActor.assumeIsolated { hideUnexpectedWindows() }
        }
      }
    }
  }

  static func stopWatchdog() { record.stopWatching() }

  @MainActor static func hideUnexpectedWindows() {
    if let modal = NSApp.modalWindow {
      note("modal \(type(of: modal))")
      NSApp.abortModal()
    }
    for window in NSApp.windows where window.isVisible {
      if isInvisibleRenderingSurface(window) || isInvisibleChild(window) { continue }
      note("visible \(type(of: window))")
      window.orderOut(nil)
    }
  }

  static func install() {
    guard record.selectors.isEmpty else { return }
    record.storeInstalled([
      exchange(
        NSWindow.self, #selector(NSWindow.orderFront(_:)),
        #selector(NSWindow.parityOrderFront(_:)),
        "orderFront"),
      exchange(
        NSWindow.self, #selector(NSWindow.makeKeyAndOrderFront(_:)),
        #selector(NSWindow.parityMakeKeyAndOrderFront(_:)), "makeKeyAndOrderFront"),
      exchange(
        NSWindow.self, #selector(NSWindow.orderFrontRegardless),
        #selector(NSWindow.parityOrderFrontRegardless), "orderFrontRegardless"),
      exchange(
        NSWindow.self, #selector(NSWindow.makeKey), #selector(NSWindow.parityMakeKey), "makeKey"),
      exchange(
        NSWindow.self, #selector(NSWindow.order(_:relativeTo:)),
        #selector(NSWindow.parityOrder(_:relativeTo:)), "orderWindow"),
      exchange(
        NSWindow.self, #selector(NSWindow.constrainFrameRect(_:to:)),
        #selector(NSWindow.parityConstrainFrameRect(_:to:)), "constrainFrameRect"),
      exchange(
        NSWindow.self, #selector(NSWindow.addChildWindow(_:ordered:)),
        #selector(NSWindow.parityAddChildWindow(_:ordered:)), "addChildWindow"),
      exchange(
        NSApplication.self, NSSelectorFromString("activate"),
        NSSelectorFromString("parity_activate"), "activate"),
      exchange(
        NSApplication.self, NSSelectorFromString("activateIgnoringOtherApps:"),
        NSSelectorFromString("parity_activateIgnoringOtherApps:"), "activateIgnoringOtherApps"),
      exchange(
        NSApplication.self, #selector(NSApplication.runModal(for:)),
        #selector(NSApplication.parityRunModal(for:)), "runModal"),
      exchange(
        NSSavePanel.self, #selector(NSSavePanel.runModal), #selector(NSSavePanel.parityRunModal),
        "savePanel"),
    ])
  }

  private static func exchange(
    _ cls: AnyClass, _ original: Selector, _ replacement: Selector, _ name: String
  ) -> String {
    guard let first = class_getInstanceMethod(cls, original),
      let second = class_getInstanceMethod(cls, replacement)
    else { return "missing \(name)" }
    method_exchangeImplementations(first, second)
    return name
  }
}

extension NSWindow {
  @objc(parity_orderFront:) fileprivate func parityOrderFront(_ sender: Any?) {
    if SurfaceGuard.isInvisibleRenderingSurface(self) {
      guard
        let implementation = class_getMethodImplementation(
          NSWindow.self, #selector(NSWindow.parityOrderFront(_:)))
      else { return }
      let original = unsafeBitCast(
        implementation, to: (@convention(c) (AnyObject, Selector, Any?) -> Void).self)
      original(self, #selector(NSWindow.parityOrderFront(_:)), sender)
      return
    }
    SurfaceGuard.refuseOrderIn(self, selector: "orderFront")
  }

  /// Ordering a window out always goes through; ordering one in is refused like orderFront.
  @objc(parity_orderWindow:relativeTo:) fileprivate func parityOrder(
    _ place: NSWindow.OrderingMode, relativeTo other: Int
  ) {
    guard place == .out || SurfaceGuard.isInvisibleRenderingSurface(self) else {
      SurfaceGuard.refuseOrderIn(self, selector: "orderWindow")
      return
    }
    guard
      let implementation = class_getMethodImplementation(
        NSWindow.self, #selector(NSWindow.parityOrder(_:relativeTo:)))
    else { return }
    let original = unsafeBitCast(
      implementation,
      to: (@convention(c) (AnyObject, Selector, NSWindow.OrderingMode, Int) -> Void).self)
    original(self, #selector(NSWindow.parityOrder(_:relativeTo:)), place, other)
  }

  /// A child window comes on screen with its parent, so a child of the on-screen invisible
  /// rendering surface is refused unless the surface accepts invisible children. Children of
  /// hidden windows stay hidden and go through.
  @objc(parity_addChildWindow:ordered:) fileprivate func parityAddChildWindow(
    _ child: NSWindow, ordered place: NSWindow.OrderingMode
  ) {
    if SurfaceGuard.isInvisibleRenderingSurface(self) {
      SurfaceGuard.note("child \(type(of: child))")
      guard SurfaceGuard.prepareInvisibleChild(child, of: self) else { return }
    }
    guard
      let implementation = class_getMethodImplementation(
        NSWindow.self, #selector(NSWindow.parityAddChildWindow(_:ordered:)))
    else { return }
    let original = unsafeBitCast(
      implementation,
      to: (@convention(c) (AnyObject, Selector, NSWindow, NSWindow.OrderingMode) -> Void).self)
    original(self, #selector(NSWindow.parityAddChildWindow(_:ordered:)), child, place)
  }

  @objc(parity_constrainFrameRect:toScreen:) fileprivate func parityConstrainFrameRect(
    _ frame: NSRect, to screen: NSScreen?
  ) -> NSRect {
    if SurfaceGuard.leavesFrameUnconstrained(self) { return frame }
    guard
      let implementation = class_getMethodImplementation(
        NSWindow.self, #selector(NSWindow.parityConstrainFrameRect(_:to:)))
    else { return frame }
    let original = unsafeBitCast(
      implementation,
      to: (@convention(c) (AnyObject, Selector, NSRect, NSScreen?) -> NSRect).self)
    return original(self, #selector(NSWindow.parityConstrainFrameRect(_:to:)), frame, screen)
  }

  @objc(parity_makeKeyAndOrderFront:) fileprivate func parityMakeKeyAndOrderFront(
    _ sender: Any?
  ) {
    SurfaceGuard.refuseOrderIn(self, selector: "makeKeyAndOrderFront")
  }

  @objc(parity_orderFrontRegardless) fileprivate func parityOrderFrontRegardless() {
    SurfaceGuard.refuseOrderIn(self, selector: "orderFrontRegardless")
  }

  @objc(parity_makeKey) fileprivate func parityMakeKey() {
    SurfaceGuard.note("event makeKey \(type(of: self))")
    // A hidden window can be key without coming on screen. Chromium's dialogs
    // abort, and later free a dangling pointer, when this call is dropped.
    guard !isVisible else { return }
    guard
      let implementation = class_getMethodImplementation(
        NSWindow.self, #selector(NSWindow.parityMakeKey))
    else { return }
    let original = unsafeBitCast(
      implementation, to: (@convention(c) (AnyObject, Selector) -> Void).self)
    original(self, #selector(NSWindow.parityMakeKey))
  }
}

extension NSApplication {
  @objc(parity_activate) fileprivate func parityActivate() {
    SurfaceGuard.note("event activate")
  }

  @objc(parity_activateIgnoringOtherApps:) fileprivate func parityActivateIgnoringOtherApps(
    _ ignore: Bool
  ) {
    SurfaceGuard.note("event activate")
  }

  @objc(parity_runModalForWindow:) fileprivate func parityRunModal(
    for window: NSWindow
  ) -> NSApplication.ModalResponse {
    SurfaceGuard.note("modal \(type(of: window))")
    return .abort
  }
}

extension NSSavePanel {
  @objc(parity_runModal) fileprivate func parityRunModal() -> NSApplication.ModalResponse {
    SurfaceGuard.note(String(describing: type(of: self)))
    return .cancel
  }
}
