// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI

/// Sits behind the command panel, with the panel's size, and closes it on a click anywhere else in
/// the window. The click itself goes on to the page, link or button under it (#4097). A click that
/// brings the window forward, moves it or presses a window button leaves the panel open, with the
/// keyboard.
struct CommandPanelClickMonitor: NSViewRepresentable {
  let store: BrowserStore

  func makeNSView(context: Context) -> CommandPanelClickMonitorView {
    let view = CommandPanelClickMonitorView()
    view.store = store
    return view
  }

  func updateNSView(_ view: CommandPanelClickMonitorView, context: Context) {
    view.store = store
  }

  static func dismantleNSView(_ view: CommandPanelClickMonitorView, coordinator: ()) {
    view.removeMonitor()
  }
}

@MainActor
final class CommandPanelClickMonitorView: NSView {
  weak var store: BrowserStore?
  private var monitor: Any?
  private var keyObserver: NSObjectProtocol?
  /// When the window last got the keyboard while the panel was open, on the clock of `NSEvent`.
  private var keySince: TimeInterval = 0

  isolated deinit {
    removeMonitor()
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    removeMonitor()
    guard let window else { return }
    keyObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.keySince = ProcessInfo.processInfo.systemUptime }
    }
    monitor = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    ) { [weak self] event in
      self?.closePanel(for: event)
      return event
    }
  }

  func removeMonitor() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
    keyObserver = nil
    keySince = 0
  }

  func closePanel(for event: NSEvent) {
    guard let store, store.commandIsOpen, store.sheet == nil,
      let window, event.window === window, window.attachedSheet == nil, NSApp.modalWindow == nil,
      !bounds.contains(convert(event.locationInWindow, from: nil)),
      let hit = contentView(under: event, in: window)
    else { return }
    guard wasInUse(window, at: event) else {
      WindowTextFieldFocusAnchor.Coordinator.keepFocusThroughClick(in: window)
      return
    }
    store.dismissCommand()
    // After an ordinary press the pane selects itself, once the button is up (#4114).
    if !event.isOrdinaryPress, let tab = ChromiumPageContainerView.tabID(under: hit) {
      store.focusVisibleSplitPane(tab)
    }
  }

  /// Whether the window had the keyboard when the button went down. The click that brings the whole
  /// app forward can arrive after the window got it, so the time decides.
  private func wasInUse(_ window: NSWindow, at event: NSEvent) -> Bool {
    window.isKeyWindow && event.timestamp >= keySince
  }

  /// Nil for the window's buttons and edges, which belong to its frame, and for areas that drag it.
  private func contentView(under event: NSEvent, in window: NSWindow) -> NSView? {
    guard let content = window.contentView,
      let hit = content.superview?.hitTest(event.locationInWindow),
      hit.isDescendant(of: content), !(hit is WindowDragView)
    else { return nil }
    return hit
  }
}
