// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// Keys that arrive after the command panel or Find was asked for and before its field has the
/// keyboard. The page would get them. They are kept as events and not as text, because input
/// methods and dead keys need those, and the field gets them in the same order.
@MainActor
final class EarlyKeys {
  /// Tests replace this: AppKit gives no key to a window that is not on screen.
  var send: (NSEvent) -> Void = { NSApp.sendEvent($0) }
  private var field: KeyboardHolder?
  private var keys: [NSEvent] = []
  private var limit: Task<Void, Never>?

  func start(for field: KeyboardHolder) {
    stop()
    self.field = field
    limit = Task { [weak self] in
      // Two seconds in which the app answers. A longer pause of the main thread counts once.
      for _ in 0..<20 {
        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
      }
      self?.stop()
    }
  }

  func stop() {
    limit?.cancel()
    limit = nil
    field = nil
    keys = []
  }

  /// True if the key waits for the field, so nothing else may get it. `holder` is who may have the
  /// keyboard now: once the panel is closed or covered by a sheet, no key waits any more.
  func keep(_ key: NSEvent, holder: KeyboardHolder) -> Bool {
    guard let field else { return false }
    guard holder == field else {
      stop()
      return false
    }
    // The release of a key that the page saw going down still belongs to the page.
    if key.type == .keyUp { return keys.contains { $0.keyCode == key.keyCode } }
    keys.append(key)
    return true
  }

  /// The field has the keyboard now. A kept key can close the panel, as Return does. Then letters
  /// are not typed anywhere, but a shortcut of the app still counts: a second Command-T opens the
  /// panel again, and it keeps the keys after it once more.
  func deliver(holder: () -> KeyboardHolder) {
    guard let field else { return }
    let waiting = keys
    stop()
    for key in waiting {
      guard key.window?.isKeyWindow == true else { return }
      if self.field != nil || holder() == field || isAppShortcut(key) { send(fresh(key)) }
    }
  }

  /// An event keeps the text that somebody read from it first. For the letter after a dead key that
  /// is the letter without its accent, as long as the field has not got the dead key.
  private func fresh(_ key: NSEvent) -> NSEvent {
    guard let copy = key.cgEvent?.copy().flatMap(NSEvent.init(cgEvent:)),
      copy.window === key.window
    else { return key }
    return copy
  }

  private func isAppShortcut(_ key: NSEvent) -> Bool {
    guard let menu = NSApp.mainMenu else { return false }
    return ShortcutPageRouting.items(matching: key, in: menu).contains {
      $0.representedObject is String
    }
  }
}
