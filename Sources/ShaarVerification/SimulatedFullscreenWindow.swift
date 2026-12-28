// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ObjectiveC

/// How a window leaves the screen for good. The window server draws neither kind.
enum SimulatedDeparture: String {
  case covered
  case otherSpace
}

/// How long macOS takes to show the window after it has announced the end of the animation.
enum SimulatedArrival: Int {
  /// Measured on a hosted runner (#3955).
  case measured = 14
  /// Far longer than the app lets a window report settle.
  case slow = 1000
}

/// Makes one hidden window answer AppKit as a key, on-screen window would, and replaces its
/// native fullscreen animation with the reports a real window gave, in the same order (#3955).
/// The real window is never ordered in, and the real toggle is never called.
@MainActor
final class SimulatedFullscreenWindow {
  /// AppKit reads these on the main thread only, the thread that writes them.
  private final class State: @unchecked Sendable {
    var onScreen = false
    var key = false
    var departure: SimulatedDeparture?
    /// The animation hides the window and moves it to another Space for a while.
    var hiddenByAnimation = false
    var movedByAnimation = false
    var fullscreen = false
    /// AppKit's real answer was "visible" at least once, so the simulation leaked.
    var wasOrderedIn = false
    var isDrawn: Bool { departure == nil && !hiddenByAnimation }
    var isOnActiveSpace: Bool { departure != .otherSpace && !movedByAnimation }
  }

  /// Every simulated window, so one replaced toggle can serve all of them.
  private static let simulated = NSMapTable<NSWindow, SimulatedFullscreenWindow>
    .weakToWeakObjects()

  private let window: NSWindow
  private let state = State()
  private var animation: Task<Void, Error>?
  /// Runs past the end of the native transition, until macOS shows the window.
  private(set) var isAnimating = false
  private var isTransitioning = false
  private(set) var entries = 0
  var arrival = SimulatedArrival.measured
  var onExit: (() -> Void)?
  var isFullscreen: Bool { state.fullscreen }
  var wasOrderedIn: Bool { state.wasOrderedIn }

  init(_ window: NSWindow) throws {
    self.window = window
    Self.simulated.setObject(self, forKey: window)
    try overrideReports()
  }

  /// Off screen is the window's real state. The trusted click accepts only that.
  func setOnScreen(_ onScreen: Bool) {
    state.onScreen = onScreen
    state.key = onScreen
    postOcclusionChange()
    post(onScreen ? NSWindow.didBecomeKeyNotification : NSWindow.didResignKeyNotification)
  }

  func resignKey() {
    state.key = false
    post(NSWindow.didResignKeyNotification)
  }

  /// Reports a departure, or the return from one, the way AppKit announces it.
  func report(_ departure: SimulatedDeparture?) {
    let wasOnActiveSpace = state.isOnActiveSpace
    state.departure = departure
    postOcclusionChange()
    if state.isOnActiveSpace != wasOnActiveSpace { postSpaceChange() }
  }

  private func toggleFullScreen() {
    guard !isTransitioning else { return }
    animation?.cancel()
    let entering = !state.fullscreen
    if entering { entries += 1 }
    isTransitioning = true
    isAnimating = true
    animation = Task { try await animate(entering: entering) }
  }

  /// The order and the pauses come from a trace of the shipping app entering fullscreen.
  private func animate(entering: Bool) async throws {
    post(
      entering
        ? NSWindow.willEnterFullScreenNotification : NSWindow.willExitFullScreenNotification)
    try await Task.sleep(for: .milliseconds(177))
    state.hiddenByAnimation = true
    state.movedByAnimation = true
    postOcclusionChange()
    try await Task.sleep(for: .milliseconds(425))
    state.movedByAnimation = false
    postSpaceChange()
    try await Task.sleep(for: .milliseconds(118))
    state.fullscreen = entering
    isTransitioning = false
    post(
      entering
        ? NSWindow.didEnterFullScreenNotification : NSWindow.didExitFullScreenNotification)
    try await Task.sleep(for: .milliseconds(8))
    // The window is still hidden: this is the report that ended website fullscreen.
    postOcclusionChange()
    try await Task.sleep(for: .milliseconds(arrival.rawValue))
    state.hiddenByAnimation = false
    isAnimating = false
    postOcclusionChange()
    if !entering { onExit?() }
  }

  private func postOcclusionChange() { post(NSWindow.didChangeOcclusionStateNotification) }

  private func postSpaceChange() {
    NSWorkspace.shared.notificationCenter.post(
      name: NSWorkspace.activeSpaceDidChangeNotification, object: NSWorkspace.shared)
  }

  private func post(_ name: Notification.Name) {
    NotificationCenter.default.post(name: name, object: window)
  }

  // MARK: - Overrides

  /// Replaces the answers of this window only. Every other window keeps its real ones, also one
  /// that gets the address of this window after its end. The replacements stay for the life of the
  /// process, which belongs to one probe.
  private func overrideReports() throws {
    let state = state
    try override(#selector(getter: NSWindow.isVisible)) {
      if $0 { state.wasOrderedIn = true }
      return state.onScreen || $0
    }
    try override(#selector(getter: NSWindow.isKeyWindow)) { state.onScreen ? state.key : $0 }
    try override(#selector(getter: NSWindow.isOnActiveSpace)) {
      state.onScreen ? state.isOnActiveSpace : $0
    }
    try override(#selector(getter: NSWindow.occlusionState)) { (real: UInt) in
      guard state.onScreen else { return real }
      return state.isDrawn ? NSWindow.OcclusionState.visible.rawValue : 0
    }
    try override(#selector(getter: NSWindow.styleMask)) { (real: UInt) in
      state.fullscreen ? real | NSWindow.StyleMask.fullScreen.rawValue : real
    }
    // No window of a probe may start a real transition, or come forward for real.
    try replace(#selector(NSWindow.toggleFullScreen(_:))) { $0.toggleFullScreen() }
    try replace(#selector(NSWindow.makeKeyAndOrderFront(_:))) {
      $0.post(NSWindow.didBecomeKeyNotification)
    }
  }

  private func replace(
    _ selector: Selector, _ action: @escaping @MainActor (SimulatedFullscreenWindow) -> Void
  ) throws {
    let block: @convention(block) (AnyObject, AnyObject?) -> Void = { target, _ in
      MainActor.assumeIsolated {
        guard let window = target as? NSWindow,
          let simulated = Self.simulated.object(forKey: window)
        else { return }
        action(simulated)
      }
    }
    method_setImplementation(try Self.method(selector), imp_implementationWithBlock(block))
  }

  private func override(_ selector: Selector, _ report: @escaping (Bool) -> Bool) throws {
    typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
    let method = try Self.method(selector)
    let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
    let block: @convention(block) (AnyObject) -> Bool = { [weak window] target in
      let real = original(target, selector)
      return target === window ? report(real) : real
    }
    method_setImplementation(method, imp_implementationWithBlock(block))
  }

  private func override(_ selector: Selector, _ report: @escaping (UInt) -> UInt) throws {
    typealias Getter = @convention(c) (AnyObject, Selector) -> UInt
    let method = try Self.method(selector)
    let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
    let block: @convention(block) (AnyObject) -> UInt = { [weak window] target in
      let real = original(target, selector)
      return target === window ? report(real) : real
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
