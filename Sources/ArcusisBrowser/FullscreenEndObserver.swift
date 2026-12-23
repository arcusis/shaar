// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// Tells when the user may have left a fullscreen window, in any way that macOS reports.
@MainActor
final class FullscreenEndObserver {
  private let onEnd: @MainActor () -> Void
  private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

  init(onEnd: @escaping @MainActor () -> Void) {
    self.onEnd = onEnd
    observe(NSWindow.didExitFullScreenNotification) { _ in true }
    // Without its fullscreen window a space ends, and only then a window can come behind.
    observe(
      NSWorkspace.activeSpaceDidChangeNotification, in: NSWorkspace.shared.notificationCenter
    ) { _ in true }
    observe(NSWindow.willCloseNotification) { window in
      window.map { $0.styleMask.contains(.fullScreen) && !$0.isOnActiveSpace } == true
    }
  }

  private func observe(
    _ name: Notification.Name, in center: NotificationCenter = .default,
    when isEnd: @escaping @MainActor (NSWindow?) -> Bool
  ) {
    let token = center.addObserver(forName: name, object: nil, queue: .main) {
      [weak self] notification in
      nonisolated(unsafe) let window = notification.object as? NSWindow
      MainActor.assumeIsolated {
        guard isEnd(window) else { return }
        // A window that closes is still there until its report has ended.
        DispatchQueue.main.async { self?.onEnd() }
      }
    }
    observers.append((center, token))
  }

  isolated deinit {
    for observer in observers { observer.center.removeObserver(observer.token) }
  }
}
