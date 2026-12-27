// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// Chromium can leave a document or switch tabs before AppKit finishes animating.
/// Only an entry requested by this document may trigger a matching native exit.
struct HTMLFullscreenState {
  enum Transition { case entering, exiting }
  enum Action: Equatable {
    case enter, exit
    case resize(NSRect)
  }

  var requested = false
  private(set) var transition: Transition?
  private var ownsNative = false
  private(set) var restoreFrame: NSRect?
  var needsFrameRestore: Bool { !requested && transition == nil && restoreFrame != nil }

  mutating func willTransition(_ direction: Transition) {
    if direction == .exiting && transition != .exiting {
      // A user-initiated exit wins even if Chromium sends its exit later.
      requested = false
      ownsNative = false
    }
    transition = direction
  }

  mutating func didTransition(failed: Bool = false) {
    if failed {
      // Do not retry a rejected toggle or claim a later green-button entry.
      ownsNative = false
      requested = false
    }
    transition = nil
  }

  mutating func next(
    native: Bool, frame: NSRect, sharedSpaceFrame: NSRect?
  ) -> Action? {
    guard transition == nil else { return nil }
    if requested {
      guard !native else { return nil }
      if restoreFrame != nil {
        // Keep the same presentation even if only one display remains.
        guard let sharedSpaceFrame, frame != sharedSpaceFrame else { return nil }
        return .resize(sharedSpaceFrame)
      }
      if let sharedSpaceFrame {
        restoreFrame = frame
        return .resize(sharedSpaceFrame)
      }
      ownsNative = true
      transition = .entering
      return .enter
    }
    if ownsNative {
      ownsNative = false
      if native {
        transition = .exiting
        return .exit
      }
    }
    if !native, let restoreFrame {
      self.restoreFrame = nil
      return .resize(restoreFrame)
    }
    return nil
  }
}

@MainActor
final class HTMLFullscreenPresentation: NSObject, NSWindowDelegate, HTMLFullscreenPresenting {
  struct Displays {
    let current: NSRect
    let frames: [NSRect]
    let shareSpace: Bool

    @MainActor
    static func read(for window: NSWindow) -> Self? {
      let screens = NSScreen.screens.filter { !$0.visibleFrame.isEmpty }
      let current = window.screen.flatMap { screens.contains($0) ? $0 : nil }
      guard let screen = current ?? screens.first else { return nil }
      return Self(
        current: screen.visibleFrame, frames: screens.map(\.visibleFrame),
        shareSpace: !NSScreen.screensHaveSeparateSpaces && screens.count > 1)
    }

    /// A sliver of the old frame can still intersect the desktop after a disconnect.
    func restoredFrame(_ frame: NSRect, originalDisplays: [NSRect]) -> NSRect {
      if frames == originalDisplays || frames.contains(where: { $0.contains(frame) }) {
        return frame
      }
      let width = min(frame.width, current.width)
      let height = min(frame.height, current.height)
      return NSRect(
        x: min(max(frame.minX, current.minX), current.maxX - width),
        y: min(max(frame.minY, current.minY), current.maxY - height),
        width: width, height: height)
    }
  }

  private let displays: @MainActor (NSWindow) -> Displays?
  private var originalDisplays: [NSRect] = []
  private weak var window: NSWindow?
  private var state = HTMLFullscreenState()
  private var transitionWatchdog: Task<Void, Never>?
  private let transitionTimeout: Duration
  private var screenObserver: NSObjectProtocol?
  var onDismiss: (() -> Void)?
  var onPresented: (() -> Void)?
  var onTransitionEnded: (() -> Void)?
  /// The page never leaves the browser window here, so these two are never called.
  var onPlacementChanged: (() -> Void)?
  var onLeft: (() -> Void)?
  var onCloseRequest: (() -> Void)?
  let fillsBrowserWindow = true
  let pageWindow: NSWindow? = nil
  let pageWindowTabID: UUID? = nil
  var transitioning: Bool { state.transition != nil }
  var restoreFrame: NSRect? { state.restoreFrame }

  init(
    transitionTimeout: Duration = .seconds(3),
    displays: @escaping @MainActor (NSWindow) -> Displays? = Displays.read
  ) {
    self.transitionTimeout = transitionTimeout
    self.displays = displays
    super.init()
  }

  func attach(to window: NSWindow) {
    guard window.delegate == nil else { return }
    if screenObserver != nil { stopObservingWindow() }
    self.window = window
    window.delegate = self
    screenObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.screenChanged() }
    }
  }

  isolated deinit {
    stopObservingWindow()
  }

  private func stopObservingWindow() {
    cancelTransitionWatchdog()
    if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    screenObserver = nil
    if window?.delegate === self { window?.delegate = nil }
    window = nil
    state = HTMLFullscreenState()
    originalDisplays = []
  }

  func detach() {
    stopObservingWindow()
    onDismiss = nil
    onPresented = nil
    onTransitionEnded = nil
    onPlacementChanged = nil
    onLeft = nil
    onCloseRequest = nil
  }

  func request(_ active: Bool) {
    state.requested = active
    scheduleUpdate()
  }

  private func scheduleUpdate() {
    // Unwind the renderer callback or AppKit notification before toggling.
    DispatchQueue.main.async { [weak self] in self?.update() }
  }

  private func update() {
    guard let window, window.isVisible, !window.isMiniaturized,
      !state.requested || window.isKeyWindow || state.restoreFrame != nil
    else { return }
    guard let displays = displays(window) else { return }
    let restoring = state.needsFrameRestore
    // With a shared Space, macOS blanks the other displays on native entry.
    // Expand the existing window only on its own display in that configuration.
    let shared = state.restoreFrame != nil || displays.shareSpace
    switch state.next(
      native: window.styleMask.contains(.fullScreen), frame: window.frame,
      sharedSpaceFrame: shared ? displays.current : nil)
    {
    case .enter, .exit:
      armTransitionWatchdog()
      window.toggleFullScreen(nil)
    case .resize(let frame):
      let target: NSRect
      if restoring {
        target = displays.restoredFrame(frame, originalDisplays: originalDisplays)
        originalDisplays = []
      } else {
        if originalDisplays.isEmpty { originalDisplays = displays.frames }
        target = frame
      }
      window.setFrame(target, display: true, animate: false)
    case nil: break
    }
    if state.requested && !transitioning { onPresented?() }
  }

  private func screenChanged() {
    if state.restoreFrame != nil || state.requested { scheduleUpdate() }
  }

  func windowDidChangeScreen(_ notification: Notification) { screenChanged() }

  /// The close button. Without a host that asks the pages first, the window closes at once.
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    onCloseRequest?()
    return onCloseRequest == nil
  }

  func windowDidBecomeKey(_ notification: Notification) { scheduleUpdate() }
  // A shared-Space window can reappear without becoming key after a hidden site exits.
  func windowDidDeminiaturize(_ notification: Notification) {
    screenChanged()
  }
  func windowDidChangeOcclusionState(_ notification: Notification) {
    if state.needsFrameRestore { scheduleUpdate() }
  }
  func windowWillEnterFullScreen(_ notification: Notification) {
    state.willTransition(.entering)
    armTransitionWatchdog()
  }
  func windowWillExitFullScreen(_ notification: Notification) {
    armTransitionWatchdog()
    let requested = state.requested
    state.willTransition(.exiting)
    if requested && !state.requested { onDismiss?() }
  }
  func windowDidEnterFullScreen(_ notification: Notification) { transitionEnded() }
  func windowDidExitFullScreen(_ notification: Notification) { transitionEnded() }
  func windowDidFailToEnterFullScreen(_ window: NSWindow) { transitionFailed() }
  func windowDidFailToExitFullScreen(_ window: NSWindow) { transitionFailed() }

  private func transitionFailed() {
    let requested = state.requested
    transitionEnded(failed: true)
    if requested { onDismiss?() }
  }

  private func transitionEnded(failed: Bool = false) {
    cancelTransitionWatchdog()
    state.didTransition(failed: failed)
    scheduleUpdate()
    onTransitionEnded?()
  }

  private func armTransitionWatchdog() {
    cancelTransitionWatchdog()
    let timeout = transitionTimeout
    transitionWatchdog = Task { @MainActor [weak self] in
      try? await Task.sleep(for: timeout)
      guard !Task.isCancelled, let self, self.transitioning else { return }
      let isNative = self.window?.styleMask.contains(.fullScreen) == true
      let expectedNative = self.state.transition == .entering
      if isNative != expectedNative {
        self.transitionFailed()
      } else {
        self.transitionEnded(failed: false)
      }
    }
  }

  private func cancelTransitionWatchdog() {
    transitionWatchdog?.cancel()
    transitionWatchdog = nil
  }
}
