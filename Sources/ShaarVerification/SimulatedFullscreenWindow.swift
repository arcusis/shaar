// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ObjectiveC

/// What the window reports while macOS animates it into or out of fullscreen.
enum SimulatedDeparture: String, CaseIterable {
  case covered
  case otherSpace
}

/// Makes one hidden window answer AppKit as a key, on-screen window would, and replaces its
/// native fullscreen animation with a timed report that the window is covered or on another
/// Space. The real window is never ordered in, and the real toggle is never called.
@MainActor
final class SimulatedFullscreenWindow {
  /// AppKit reads these on the main thread only, the thread that writes them.
  private final class State: @unchecked Sendable {
    var onScreen = false
    var departure: SimulatedDeparture?
    var fullscreen = false
  }

  static let transitionMilliseconds = 300

  private let window: NSWindow
  private let state = State()
  private(set) var isTransitioning = false
  private(set) var entries = 0
  /// Reported during the next transitions.
  var transitionDeparture = SimulatedDeparture.covered
  var isFullscreen: Bool { state.fullscreen }

  init(_ window: NSWindow) throws {
    self.window = window
    try overrideReports()
  }

  /// Off screen is the window's real state. The trusted click accepts only that.
  func setOnScreen(_ onScreen: Bool) {
    state.onScreen = onScreen
    postOcclusionChange()
    post(onScreen ? NSWindow.didBecomeKeyNotification : NSWindow.didResignKeyNotification)
  }

  /// Reports a departure, or the return from one, the way AppKit announces it.
  func report(_ departure: SimulatedDeparture?) {
    let spaceChanged = (departure == .otherSpace) != (state.departure == .otherSpace)
    state.departure = departure
    postOcclusionChange()
    guard spaceChanged else { return }
    NSWorkspace.shared.notificationCenter.post(
      name: NSWorkspace.activeSpaceDidChangeNotification, object: NSWorkspace.shared)
  }

  private func toggleFullScreen() {
    guard !isTransitioning else { return }
    isTransitioning = true
    let entering = !state.fullscreen
    if entering { entries += 1 }
    post(
      entering
        ? NSWindow.willEnterFullScreenNotification : NSWindow.willExitFullScreenNotification)
    let before = state.departure
    report(transitionDeparture)
    Task {
      try? await Task.sleep(for: .milliseconds(Self.transitionMilliseconds))
      state.fullscreen = entering
      isTransitioning = false
      report(before)
      post(
        entering
          ? NSWindow.didEnterFullScreenNotification : NSWindow.didExitFullScreenNotification)
    }
  }

  private func postOcclusionChange() { post(NSWindow.didChangeOcclusionStateNotification) }

  private func post(_ name: Notification.Name) {
    NotificationCenter.default.post(name: name, object: window)
  }

  // MARK: - Overrides

  /// Replaces the answers of this window only. Every other window keeps its real ones. The
  /// replacements stay for the life of the process, which belongs to one probe.
  private func overrideReports() throws {
    let state = state
    try override(#selector(getter: NSWindow.isVisible)) { state.onScreen || $0 }
    try override(#selector(getter: NSWindow.isKeyWindow)) { state.onScreen || $0 }
    try override(#selector(getter: NSWindow.isOnActiveSpace)) {
      state.onScreen ? state.departure != .otherSpace : $0
    }
    try override(#selector(getter: NSWindow.occlusionState)) { (real: UInt) in
      guard state.onScreen else { return real }
      return state.departure == .covered ? 0 : NSWindow.OcclusionState.visible.rawValue
    }
    try override(#selector(getter: NSWindow.styleMask)) { (real: UInt) in
      state.fullscreen ? real | NSWindow.StyleMask.fullScreen.rawValue : real
    }
    let toggle: @convention(block) (AnyObject, AnyObject?) -> Void = { [weak self] target, _ in
      MainActor.assumeIsolated {
        // No window of a probe may start a real transition.
        guard let self, target === self.window else { return }
        self.toggleFullScreen()
      }
    }
    method_setImplementation(
      try Self.method(#selector(NSWindow.toggleFullScreen(_:))), imp_implementationWithBlock(toggle)
    )
  }

  private func override(_ selector: Selector, _ report: @escaping (Bool) -> Bool) throws {
    typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
    let method = try Self.method(selector)
    let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
    let window = ObjectIdentifier(window)
    let block: @convention(block) (AnyObject) -> Bool = { target in
      let real = original(target, selector)
      return ObjectIdentifier(target) == window ? report(real) : real
    }
    method_setImplementation(method, imp_implementationWithBlock(block))
  }

  private func override(_ selector: Selector, _ report: @escaping (UInt) -> UInt) throws {
    typealias Getter = @convention(c) (AnyObject, Selector) -> UInt
    let method = try Self.method(selector)
    let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
    let window = ObjectIdentifier(window)
    let block: @convention(block) (AnyObject) -> UInt = { target in
      let real = original(target, selector)
      return ObjectIdentifier(target) == window ? report(real) : real
    }
    method_setImplementation(method, imp_implementationWithBlock(block))
  }

  private static func method(_ selector: Selector) throws -> Method {
    guard let method = class_getInstanceMethod(NSWindow.self, selector) else {
      throw SimulationUnavailable()
    }
    return method
  }

  private struct SimulationUnavailable: LocalizedError {
    let errorDescription: String? = "The hidden window cannot simulate fullscreen."
  }
}
