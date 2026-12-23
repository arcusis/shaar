// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI

extension View {
  /// What closes the site controls besides a click outside them: Escape, another page, and a reload
  /// that the user asks for. A page that reloads itself leaves them open.
  func closesSiteControls(of store: BrowserStore?, isOpen: Bool, close: @escaping () -> Void)
    -> some View
  {
    background {
      EscapeMonitor(isActive: isOpen && store?.isHTMLFullscreen != true, close: close)
    }
    .onChange(of: store?.session.selectedPage?.tab.id) { close() }
    .onChange(of: store?.session.selectedPage?.tab.url) { close() }
    .onChange(of: store?.reloadCount) { close() }
  }
}

private struct EscapeMonitor: NSViewRepresentable {
  let isActive: Bool
  let close: () -> Void

  func makeNSView(context: Context) -> EscapeMonitorView { EscapeMonitorView() }

  func updateNSView(_ view: EscapeMonitorView, context: Context) {
    view.close = close
    view.isActive = isActive
  }

  static func dismantleNSView(_ view: EscapeMonitorView, coordinator: ()) {
    view.isActive = false
  }
}

/// A popover without a text field leaves the keyboard with the page, so Escape never reaches it.
/// While the popover is open, Escape is meant for it and not for the page. A page in fullscreen and
/// an open text field of the window, such as Find in Page, keep theirs.
final class EscapeMonitorView: NSView {
  var close: () -> Void = {}
  private var monitor: Any?

  var isActive = false {
    didSet {
      guard isActive != oldValue else { return }
      if isActive { listen() } else { stopListening() }
    }
  }

  isolated deinit { stopListening() }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// Returns the keys that are not for the popover.
  func route(_ event: NSEvent) -> NSEvent? {
    guard event.keyCode == 53, isForThisWindow(event), !isForATextField(event),
      window?.attachedSheet == nil,
      event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
    else { return event }
    close()
    return nil
  }

  /// The keyboard can be in the browser window or in the popover that belongs to it.
  private func isForThisWindow(_ event: NSEvent) -> Bool {
    guard let window, let target = event.window else { return false }
    return target === window || target.parent === window
  }

  private func isForATextField(_ event: NSEvent) -> Bool {
    event.window === window && window?.firstResponder is NSTextView
  }

  private func listen() {
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self else { return event }
      return self.route(event)
    }
  }

  private func stopListening() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
  }
}
