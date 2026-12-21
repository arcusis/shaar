// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI

/// Sits behind the command panel, with the panel's size, and closes it on a click anywhere else in
/// the window. The click itself goes on to the page, link or button under it (#4097).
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

  isolated deinit {
    removeMonitor()
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    removeMonitor()
    guard window != nil else { return }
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
  }

  func closePanel(for event: NSEvent) {
    guard let store, store.commandIsOpen, store.sheet == nil,
      let window, event.window === window, window.attachedSheet == nil, NSApp.modalWindow == nil,
      !bounds.contains(convert(event.locationInWindow, from: nil)),
      let hit = window.contentView?.hitTest(event.locationInWindow)
    else { return }
    store.dismissCommand()
    // The pane's own monitor may have run first, while the open panel still held it back.
    if let tab = ChromiumPageContainerView.tabID(under: hit) { store.focusVisibleSplitPane(tab) }
  }
}
