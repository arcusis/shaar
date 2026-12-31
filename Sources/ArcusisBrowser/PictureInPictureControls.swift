// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ChromiumBridge
import OSLog

/// Chromium owns video playback. A transparent child panel hosts the controls.
@MainActor
final class PictureInPictureControls {
  /// Commands that reach the page or the engine; minimize and restore stay here.
  enum Command: Equatable {
    case play, pause, close, backToTab
    case skip(TimeInterval)
    case seek(TimeInterval)
    case action(PictureInPictureAction)
  }

  static let skipInterval: TimeInterval = 10
  private static let logger = Logger(
    subsystem: "com.arcusis.browser", category: "picture-in-picture")
  /// Bounded recheck intervals (150ms, 400ms, 800ms, 1200ms) after attach or Space transitions.
  private static let placementCheckIntervals: [Duration] = [
    .milliseconds(150), .milliseconds(250), .milliseconds(400), .milliseconds(400),
  ]

  /// The tab whose video the controls drive.
  private(set) var tabID: UUID?
  private(set) weak var videoWindow: NSWindow?
  private(set) var panel: NSPanel?
  /// The video window's frame before it tucked away; nil while it is on screen.
  private(set) var untuckedFrame: CGRect?
  let view = PictureInPictureControlsView()
  var onCommand: ((UUID, Command) -> Void)?
  private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
  /// Waits for Chromium to show the window it reported.
  private var pendingAttachment: Task<Void, Never>?
  private var placementCheck: Task<Void, Never>?
  private var enlargement: (original: CGRect, enlarged: CGRect)?
  private var gesture: (frame: CGRect, edges: PictureInPictureGeometry.Edges)?
  /// The window the user moved or resized. Chromium shows the same window again after closing it,
  /// so its place stays the user's choice.
  private weak var windowPlacedByUser: NSWindow?
  /// Remembers each display's non-fullscreen visible frame (excluding menu bar and Dock).
  /// On a fullscreen Space, AppKit reports `visibleFrame == frame`, so direct fullscreen-to-fullscreen
  /// transitions would otherwise place the floating video behind the Dock.
  struct VisibleFrameCache {
    private var desktopFrames: [CGRect: CGRect] = [:]

    mutating func resolve(frame: CGRect, visibleFrame: CGRect) -> CGRect {
      if visibleFrame != frame {
        desktopFrames[frame] = visibleFrame
        return visibleFrame
      }
      return desktopFrames[frame] ?? visibleFrame
    }
  }

  private let workspaceCenter: NotificationCenter
  private let customVisibleFrameForWindow: ((NSWindow) -> CGRect?)?
  private var visibleFrameCache = VisibleFrameCache()

  init(
    workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
    visibleFrameForWindow: ((NSWindow) -> CGRect?)? = nil
  ) {
    self.workspaceCenter = workspaceCenter
    self.customVisibleFrameForWindow = visibleFrameForWindow
    refreshVisibleFrameCache()
    view.onControl = { [weak self] in self?.press($0) }
    view.onSeek = { [weak self] seconds in
      guard let self, let clock = view.presentation.clock, !view.presentation.isLive,
        seconds.isFinite, (0...clock.duration).contains(seconds)
      else { return }
      send(.seek(seconds))
    }
    view.onGesture = { [weak self] in self?.handle($0) }
  }

  private func refreshVisibleFrameCache() {
    for screen in NSScreen.screens {
      _ = visibleFrameCache.resolve(frame: screen.frame, visibleFrame: screen.visibleFrame)
    }
  }

  private func visibleFrame(for window: NSWindow) -> CGRect? {
    if let customVisibleFrameForWindow { return customVisibleFrameForWindow(window) }
    guard let screen = window.screen ?? NSScreen.main else { return nil }
    return visibleFrameCache.resolve(frame: screen.frame, visibleFrame: screen.visibleFrame)
  }

  isolated deinit {
    pendingAttachment?.cancel()
    detach()
  }

  var isAttached: Bool { panel != nil }

  /// Attaches to the tab's window once Chromium shows it; Chromium reports the window as it
  /// opens it.
  func attach(
    tabID: UUID, siteURL: URL? = nil, finding find: @escaping () -> NSWindow?,
    video: @escaping () -> PictureInPictureVideo?
  ) {
    detach()
    self.tabID = tabID
    pendingAttachment = Task { [weak self] in
      for _ in 0..<50 {
        guard !Task.isCancelled else { return }
        if let window = find() {
          self?.attach(to: window, tabID: tabID, video: video())
          self?.view.setBackToTabSite(siteURL)
          return
        }
        try? await Task.sleep(for: .milliseconds(100))
        if Task.isCancelled { return }
      }
    }
  }

  func attach(to window: NSWindow, tabID: UUID, video: PictureInPictureVideo?) {
    detach()
    self.tabID = tabID
    videoWindow = window
    // Before the panel, which copies the window's behavior.
    ARCShowVideoWindowOverFullscreenApps(window)
    let panel = makePanel(over: window)
    self.panel = panel
    update(video)
    window.addChildWindow(panel, ordered: .above)
    observe(window)
    checkPlacementAfterTransition()
    keepClearOfDock()
  }

  func detach(from tabID: UUID) {
    if self.tabID == tabID { detach() }
  }

  func detach() {
    pendingAttachment?.cancel()
    pendingAttachment = nil
    placementCheck?.cancel()
    placementCheck = nil
    for observer in observers { observer.center.removeObserver(observer.token) }
    observers.removeAll()
    if let panel {
      videoWindow?.removeChildWindow(panel)
      panel.orderOut(nil)
    }
    panel = nil
    videoWindow = nil
    tabID = nil
    untuckedFrame = nil
    gesture = nil
    enlargement = nil
    view.setBackToTabSite(nil)
    view.resetInteraction()
    view.presentation = .init()
  }

  /// Applies the page's latest report. Until the page reports, skipping stays hidden.
  func update(_ video: PictureInPictureVideo?) {
    var state = view.presentation
    state.isPlaying = video?.isPlaying ?? true
    state.isLive = video?.isLive ?? true
    state.clock = video?.clock
    state.actions = video?.actions ?? []
    state.microphoneOn = video?.microphoneOn
    state.cameraOn = video?.cameraOn
    view.presentation = state
  }

  func minimize() {
    guard let window = videoWindow, untuckedFrame == nil,
      let screen = visibleFrame(for: window)
    else { return }
    untuckedFrame = window.frame
    view.presentation.tuckedLeft = PictureInPictureGeometry.tucksLeft(window.frame, in: screen)
    view.presentation.isTucked = true
    window.setFrame(PictureInPictureGeometry.tucked(window.frame, in: screen), display: true)
  }

  func restore() {
    guard let window = videoWindow, let frame = untuckedFrame else { return }
    untuckedFrame = nil
    view.presentation.isTucked = false
    window.setFrame(frame, display: true)
    keepClearOfDock()
  }

  func close() { send(.close) }

  private func toggleSize() {
    guard let window = videoWindow, untuckedFrame == nil,
      let screen = visibleFrame(for: window)
    else { return }
    if let enlargement {
      var frame = enlargement.original
      if window.frame.origin != enlargement.enlarged.origin {
        frame.origin.x = window.frame.midX - frame.width / 2
        frame.origin.y = window.frame.midY - frame.height / 2
      }
      window.setFrame(PictureInPictureGeometry.moved(frame, into: screen), display: true)
      self.enlargement = nil
    } else {
      let frame = window.frame
      let area = screen.insetBy(dx: 12, dy: 12)
      let scale = min(
        2, min(area.width, window.maxSize.width) / frame.width,
        min(area.height, window.maxSize.height) / frame.height)
      guard scale > 1 else { return }
      let enlarged = frame.insetBy(
        dx: frame.width * (1 - scale) / 2,
        dy: frame.height * (1 - scale) / 2)
      window.setFrame(PictureInPictureGeometry.moved(enlarged, into: screen), display: true)
      enlargement = (frame, window.frame)
    }
    view.presentation.enlarged = enlargement != nil
  }

  private func press(_ control: PictureInPictureControlsView.Control) {
    switch control {
    case .enlarge: toggleSize()
    case .previous, .next, .microphone, .camera, .hangUp:
      guard let action = control.action, view.presentation.actions.contains(action) else { return }
      send(.action(action))
    case .minimize: minimize()
    case .restore: restore()
    case .close: close()
    case .backToTab: send(.backToTab)
    case .skipBack: send(.skip(-Self.skipInterval))
    case .skipForward: send(.skip(Self.skipInterval))
    case .playPause: send(view.presentation.isPlaying ? .pause : .play)
    }
  }

  /// Closing returns a tucked window to its place first, so Chromium remembers that place.
  private func send(_ command: Command) {
    guard let tabID else { return }
    if command == .close || command == .backToTab { restore() }
    onCommand?(tabID, command)
  }

  private func handle(_ event: PictureInPictureControlsView.Gesture) {
    guard let window = videoWindow else { return }
    switch event {
    case .began(let edges):
      gesture = (window.frame, edges)
    case .changed(let delta):
      guard let gesture else { return }
      if !gesture.edges.isEmpty {
        enlargement = nil
        view.presentation.enlarged = false
      }
      windowPlacedByUser = window
      window.setFrame(frame(for: gesture, moved: delta, in: window), display: true)
    case .ended:
      gesture = nil
    }
  }

  private func frame(
    for gesture: (frame: CGRect, edges: PictureInPictureGeometry.Edges), moved delta: CGSize,
    in window: NSWindow
  ) -> CGRect {
    guard !gesture.edges.isEmpty else {
      return gesture.frame.offsetBy(dx: delta.width, dy: delta.height)
    }
    return PictureInPictureGeometry.resized(
      gesture.frame, edges: gesture.edges, by: delta, minimum: window.minSize,
      maximum: window.maxSize)
  }

  private func makePanel(over window: NSWindow) -> NSPanel {
    let panel = NSPanel(
      contentRect: window.frame, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.hidesOnDeactivate = false
    panel.becomesKeyOnlyIfNeeded = true
    panel.level = window.level
    panel.collectionBehavior = window.collectionBehavior
    panel.contentView = view
    view.frame = NSRect(origin: .zero, size: window.frame.size)
    view.autoresizingMask = [.width, .height]
    matchVisibility(of: window, panel: panel)
    return panel
  }

  /// The engine keeps its window transparent and click-through in background test runs;
  /// the controls follow so nothing appears on screen.
  private func matchVisibility(of window: NSWindow, panel: NSPanel) {
    let hidden = window.alphaValue == 0
    panel.alphaValue = hidden ? 0 : 1
    panel.ignoresMouseEvents = hidden || window.ignoresMouseEvents
  }

  private func observe(_ window: NSWindow) {
    let center = NotificationCenter.default
    for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
      observe(name, of: window, in: center) { $0.followVideoWindow() }
    }
    observe(NSWindow.willCloseNotification, of: window, in: center) { $0.detach() }
    observe(NSWindow.didChangeOcclusionStateNotification, of: window, in: center) {
      guard let video = $0.videoWindow, video.isVisible, !video.isOnActiveSpace,
        !video.isMiniaturized, !NSApp.isHidden
      else { return }
      $0.checkPlacementAfterTransition()
    }
    // The Space can change before macOS reports the new screen area, so both events count.
    observe(NSWorkspace.activeSpaceDidChangeNotification, in: workspaceCenter) {
      $0.refreshVisibleFrameCache()
      $0.checkPlacementAfterTransition()
      $0.keepClearOfDock()
    }
    observe(NSApplication.didChangeScreenParametersNotification, in: center) {
      $0.refreshVisibleFrameCache()
      $0.keepClearOfDock()
    }
  }

  /// WindowServer can remove the old fullscreen Space or pin a reused PiP window to Space 1
  /// when Chromium re-shows it later in the transition. Check all four bounded intervals without
  /// polling during ordinary playback.
  private func checkPlacementAfterTransition() {
    placementCheck?.cancel()
    placementCheck = Task { [weak self] in
      for (step, delay) in Self.placementCheckIntervals.enumerated() {
        do { try await Task.sleep(for: delay) } catch { return }
        guard let self, let window = self.videoWindow, !window.isMiniaturized, !NSApp.isHidden
        else { return }
        self.keepClearOfDock()
        guard window.isVisible, !window.isOnActiveSpace else { continue }
        let frame = window.frame
        Self.logger.notice(
          "PiP off active Space at check \(step + 1): isOnActiveSpace=\(window.isOnActiveSpace) behavior=0x\(String(window.collectionBehavior.rawValue, radix: 16), privacy: .public) alpha=\(window.alphaValue) frame=\(NSStringFromRect(frame), privacy: .public)"
        )
        ARCShowVideoWindowOverFullscreenApps(window)
      }
    }
  }

  private func observe(
    _ name: Notification.Name, of object: NSWindow? = nil, in center: NotificationCenter,
    perform action: @escaping @MainActor @Sendable (PictureInPictureControls) -> Void
  ) {
    let token = center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        action(self)
      }
    }
    observers.append((center, token))
  }

  /// Chromium places the video by the screen area it knows at that moment. While Shaar leaves
  /// fullscreen that is still the whole screen, and the Dock then comes up over the video.
  private func keepClearOfDock() {
    guard let window = videoWindow, window !== windowPlacedByUser, untuckedFrame == nil,
      gesture == nil, let screen = visibleFrame(for: window)
    else { return }
    let frame = PictureInPictureGeometry.moved(window.frame, into: screen)
    if frame != window.frame { window.setFrame(frame, display: true) }
  }

  private func followVideoWindow() {
    guard let window = videoWindow, let panel else { return }
    panel.setFrame(window.frame, display: true)
    matchVisibility(of: window, panel: panel)
  }
}
