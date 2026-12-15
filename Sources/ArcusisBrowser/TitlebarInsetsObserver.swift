// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI

/// Reports how much of each end of the titlebar row the hosting window's traffic lights need.
struct TitlebarInsetsObserver: NSViewRepresentable {
  @Binding var insets: TitlebarInsets

  func makeNSView(context: Context) -> ObserverView {
    let view = ObserverView()
    bind(view)
    return view
  }

  func updateNSView(_ view: ObserverView, context: Context) {
    bind(view)
  }

  private func bind(_ view: ObserverView) {
    view.onChange = { value in
      if insets != value { insets = value }
    }
  }

  /// The union of the close, minimize and zoom buttons in window coordinates, or nil when the
  /// window does not show all three.
  static func trafficLightsFrame(in window: NSWindow) -> NSRect? {
    let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
      .compactMap { window.standardWindowButton($0) }
      .filter { !$0.isHidden }
    guard buttons.count == 3 else { return nil }
    let frames = buttons.compactMap { button in
      button.superview.map { $0.convert(button.frame, to: nil) }
    }
    guard let first = frames.first else { return nil }
    return frames.dropFirst().reduce(first) { $0.union($1) }
  }

  static func insets(for window: NSWindow?) -> TitlebarInsets {
    guard let window else { return .zero }
    return BrowserChromeLayout.titlebarInsets(
      trafficLights: trafficLightsFrame(in: window), windowWidth: window.frame.width)
  }

  final class ObserverView: NSView {
    var onChange: ((TitlebarInsets) -> Void)?
    private var observers: [NSObjectProtocol] = []

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      observers.forEach(NotificationCenter.default.removeObserver)
      observers = []
      guard let window else { return }
      let center = NotificationCenter.default
      for name in [
        NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification,
        NSWindow.didExitFullScreenNotification,
      ] {
        observers.append(
          center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleReport() }
          })
      }
      scheduleReport()
    }

    /// Reports after the current layout pass so SwiftUI state never changes mid-update.
    private func scheduleReport() {
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.onChange?(TitlebarInsetsObserver.insets(for: self.window))
      }
    }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }
  }
}
