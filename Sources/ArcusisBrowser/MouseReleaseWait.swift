// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

extension NSEvent {
  /// A left press that does not open a menu, as a Control-click does.
  var isOrdinaryPress: Bool { type == .leftMouseDown && !modifierFlags.contains(.control) }
}

/// Runs an action once the left mouse button is up and the click has reached its view.
@MainActor
final class MouseReleaseWait {
  /// How long a mouse-up may still be on its way after the button is up.
  private static let grace: Duration = .milliseconds(250)

  var buttonIsDown: () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }
  private var action: (() -> Void)?
  private var monitor: Any?
  private var fallback: Task<Void, Never>?

  isolated deinit {
    cancel()
  }

  func run(_ action: @escaping () -> Void) {
    cancel()
    self.action = action
    monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
      // Monitors see the event before its view does.
      DispatchQueue.main.async { self?.finish() }
      return event
    }
    fallback = Task { [weak self] in await self?.waitWithoutEvent() }
  }

  func cancel() {
    action = nil
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    fallback?.cancel()
    fallback = nil
  }

  private func finish() {
    let action = action
    cancel()
    action?()
  }

  /// A drag or a menu that starts with the press keeps the mouse-up to itself.
  private func waitWithoutEvent() async {
    do {
      while buttonIsDown() { try await Task.sleep(for: .milliseconds(50)) }
      try await Task.sleep(for: Self.grace)
    } catch { return }
    finish()
  }
}
