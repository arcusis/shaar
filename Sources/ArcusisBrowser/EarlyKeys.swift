// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import OSLog

/// Keys that arrive after the command panel or Find was asked for and before its field has the
/// keyboard. The page would get them. They are kept as events and not as text, because input
/// methods and dead keys need those, and the field gets them in the same order.
///
/// A page in a fullscreen window of its own has to leave that first, and the field is asked for only
/// then. The keys of that time wait too.
@MainActor
final class EarlyKeys {
  /// Tests replace this: AppKit gives no key to a window that is not on screen.
  var send: (NSEvent) -> Void = { NSApp.sendEvent($0) }
  private enum Wait: Equatable {
    case fullscreenEnd
    case field(KeyboardHolder)
  }

  private var wait: Wait?
  /// The browser window, for keys that the page's own window gets on its way out. Some of them arrive
  /// only after the field was asked for.
  private weak var browserWindow: NSWindow?
  /// The window that had the keyboard at the shortcut. The page can have left it while keys still name it.
  private weak var pageWindow: NSWindow?
  private var keys: [NSEvent] = []
  private(set) var recoveringFocus = false
  private var remainingTicks = 0
  private var limit: Task<Void, Never>?

  private var waitsForFullscreenEnd: Bool { wait == .fullscreenEnd }

  enum FieldFocus { case lost, ready, transferred, abandoned }

  private func trace(_ reason: String, pending: Int? = nil) {
    let count = pending ?? keys.count
    Logger(subsystem: "com.arcusis.browser", category: "key-trace").notice(
      "EarlyKeys \(reason, privacy: .public) count=\(count)")
  }

  func focusChanged(_ focus: FieldFocus, holder: () -> KeyboardHolder) {
    trace("focus \(focus)")
    switch focus {
    case .lost:
      let field = holder()
      guard field == .commandPanel || field == .findField else { return }
      guard wait == nil else { return }
      start(for: field)
      recoveringFocus = true
    case .transferred:
      if recoveringFocus { deliver(holder: holder) } else { fieldClosed() }
    case .ready: deliver(holder: holder)
    case .abandoned: fieldClosed()
    }
  }

  func start(for field: KeyboardHolder, preservingPendingKeys: Bool = false) {
    if preservingPendingKeys, wait == .field(field) {
      trace("start preserve")
      return
    }
    if !waitsForFullscreenEnd { stop(reason: "new field") }
    trace("start field")
    wait = .field(field)
    startLimit(seconds: 10)
  }

  /// WebKit alone may take four seconds to end its fullscreen.
  func startAtFullscreenEnd(in browserWindow: NSWindow, from pageWindow: NSWindow?) {
    stop(reason: "new fullscreen wait")
    trace("start fullscreen")
    wait = .fullscreenEnd
    self.browserWindow = browserWindow
    self.pageWindow = pageWindow
    startLimit(seconds: 5)
  }

  /// From the shortcut in fullscreen until the field has the keyboard, whichever window is active. A
  /// key of any other window is not meant for the field.
  func isOnItsWay(_ key: NSEvent) -> Bool {
    guard let browserWindow else { return false }
    return key.window == nil || key.window === browserWindow || key.window === pageWindow
  }

  /// Fullscreen has ended or has not, and the command has run. Without a field nothing waits.
  func fullscreenEnded() {
    if waitsForFullscreenEnd { stop(reason: "fullscreen ended without field") }
  }

  /// The panel or Find is closed. Opening one closes the other, also at the end of fullscreen.
  func fieldClosed() {
    if !waitsForFullscreenEnd { stop(reason: "field closed") }
  }

  func stop() {
    stop(reason: "replacement command")
  }

  private func stop(reason: String) {
    trace("stop \(reason)")
    limit?.cancel()
    limit = nil
    recoveringFocus = false
    wait = nil
    browserWindow = nil
    pageWindow = nil
    keys = []
  }

  private func startLimit(seconds: Int) {
    limit?.cancel()
    remainingTicks = seconds * 10
    limit = Task { [weak self] in
      // Time in which the app answers. A longer pause of the main thread counts once.
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        guard let self else { return }
        self.advanceLimit()
      }
    }
  }

  func advanceLimit() {
    guard remainingTicks > 0 else { return }
    remainingTicks -= 1
    if remainingTicks == 0 { stop(reason: "timeout") }
  }

  /// True if the key waits for the field, so nothing else may get it. `holder` is who may have the
  /// keyboard now: once the panel is closed or covered by a sheet, no key waits any more.
  func keep(_ key: NSEvent, holder: KeyboardHolder) -> Bool {
    switch wait {
    case nil:
      trace("keep idle")
      return false
    case .fullscreenEnd where holder != .sheet:
      if key.type == .keyDown && !isForField(key) {
        trace("keep outside field")
        return false
      }
    case .field(holder): break
    default:
      stop(reason: "keep holder changed")
      return false
    }
    // The release of a key that the page saw going down still belongs to the page.
    if key.type == .keyUp {
      guard keys.contains(where: { $0.keyCode == key.keyCode }) else {
        trace("keep unmatched release")
        return false
      }
      if !recoveringFocus {
        trace("keep paired release consumed")
        return true
      }
    }
    keys.append(key)
    trace("keep queued")
    return true
  }

  /// The field has the keyboard now. A kept key can close the panel, as Return does. Then letters
  /// are not typed anywhere, but a shortcut of the app still counts: a second Command-T opens the
  /// panel again, and it keeps the keys after it once more.
  func deliver(holder: () -> KeyboardHolder) {
    trace("deliver begin")
    guard case .field(let field) = wait else {
      trace("deliver no field")
      return
    }
    // The field can settle while another window is key. Its anchor retries on activation.
    if let window = browserWindow ?? keys.first?.window, !window.isKeyWindow {
      trace("deliver wait for key window")
      return
    }
    let (waiting, browserWindow) = (keys, browserWindow)
    stop(reason: "deliver queued events")
    var remaining = waiting.count
    for key in waiting {
      guard let window = browserWindow ?? key.window, window.isKeyWindow else {
        trace("deliver missing or inactive window", pending: remaining)
        return
      }
      if wait != nil || holder() == field || isAppShortcut(key) {
        trace("deliver send", pending: remaining)
        send(fresh(key, in: window))
      } else {
        trace("deliver holder changed", pending: remaining)
      }
      remaining -= 1
    }
    trace("deliver complete", pending: remaining)
  }

  /// An event keeps the text that somebody read from it first. For the letter after a dead key that
  /// is the letter without its accent, as long as the field has not got the dead key.
  private func fresh(_ key: NSEvent, in window: NSWindow) -> NSEvent {
    guard key.window === window else { return moved(key, to: window) }
    guard let copy = key.cgEvent?.copy().flatMap(NSEvent.init(cgEvent:)), copy.window === window
    else { return key }
    return copy
  }

  /// A key that the page's own window got. An accent typed there before a letter is lost.
  private func moved(_ key: NSEvent, to window: NSWindow) -> NSEvent {
    NSEvent.keyEvent(
      with: key.type, location: .zero, modifierFlags: key.modifierFlags, timestamp: key.timestamp,
      windowNumber: window.windowNumber, context: nil, characters: key.characters ?? "",
      charactersIgnoringModifiers: key.charactersIgnoringModifiers ?? "",
      isARepeat: key.isARepeat, keyCode: key.keyCode) ?? key
  }

  /// While the page is still in fullscreen, most shortcuts are not for the field.
  private func isForField(_ key: NSEvent) -> Bool {
    guard !key.modifierFlags.isDisjoint(with: [.command, .control]) else { return true }
    return menuItems(for: key).contains { item in
      let command = (item.representedObject as? String).flatMap(BrowserMenuCommand.init(rawValue:))
      return item.action == #selector(NSText.paste(_:)) || command?.opensField == true
    }
  }

  private func isAppShortcut(_ key: NSEvent) -> Bool {
    menuItems(for: key).contains { $0.representedObject is String }
  }

  private func menuItems(for key: NSEvent) -> [NSMenuItem] {
    NSApp.mainMenu.map { ShortcutPageRouting.items(matching: key, in: $0) } ?? []
  }
}

extension BrowserMenuCommand {
  /// The command panel or Find, whose field gets what is typed right after the shortcut.
  var opensField: Bool { self == .newTab || self == .search || self == .find }
}
