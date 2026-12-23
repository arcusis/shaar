// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ChromiumBridge

/// Asks before a private window closes and ends its downloads. Knows only how many there are.
@MainActor
final class PrivateDownloadQuestion {
  /// The engine answers within a turn of the main queue. A window never waits longer than this.
  var patience: Duration = .seconds(1)
  private let runtime: ARCChromiumRuntime
  private let ask: (NSAlert, NSWindow, @escaping (NSApplication.ModalResponse) -> Void) -> Void
  private var counting: [String: Task<Void, Never>] = [:]
  private var alerts: [String: NSAlert] = [:]

  init(
    runtime: ARCChromiumRuntime,
    ask: @escaping (NSAlert, NSWindow, @escaping (NSApplication.ModalResponse) -> Void) -> Void = {
      $0.beginSheetModal(for: $1, completionHandler: $2)
    }
  ) {
    self.runtime = runtime
    self.ask = ask
  }

  /// Goes on when no download runs, or when the user lets them end.
  func whenDownloadsMayEnd(
    context: String, window id: String, in window: NSWindow, goOn: @escaping () -> Void
  ) {
    guard counting[id] == nil, alerts[id] == nil else { return }
    let answered: (Int) -> Void = { [weak self] running in
      guard let self, let waiting = self.counting.removeValue(forKey: id) else { return }
      waiting.cancel()
      guard running > 0 else { return goOn() }
      self.show(Self.alert(running: running), window: id, in: window, goOn: goOn)
    }
    counting[id] = Task { [patience] in
      try? await Task.sleep(for: patience)
      if !Task.isCancelled { answered(0) }
    }
    runtime.countDownloads(inPrivateContextID: context) { answered($0) }
  }

  /// The window is gone.
  func withdraw(window id: String) {
    counting.removeValue(forKey: id)?.cancel()
    hide(window: id)
  }

  /// A page asks something more urgent, so an open question counts as Cancel.
  func hide(window id: String) {
    guard let sheet = alerts.removeValue(forKey: id)?.window else { return }
    sheet.sheetParent?.endSheet(sheet, returnCode: .cancel)
  }

  private func show(
    _ alert: NSAlert, window id: String, in window: NSWindow, goOn: @escaping () -> Void
  ) {
    alerts[id] = alert
    ask(alert, window) { [weak self] response in
      guard self?.alerts.removeValue(forKey: id) != nil else { return }
      if response == .alertFirstButtonReturn { goOn() }
    }
  }

  static func alert(running: Int) -> NSAlert {
    let alert = NSAlert()
    alert.messageText = ShellL10n.string(
      running == 1 ? "A download is still running" : "Downloads are still running")
    alert.informativeText = ShellL10n.string(
      running == 1 ? "It stops when this window closes." : "They stop when this window closes.")
    // Escape keeps the window, and Return does not close it.
    let close = alert.addButton(withTitle: ShellL10n.string("Close window"))
    close.hasDestructiveAction = true
    close.keyEquivalent = ""
    alert.addButton(withTitle: ShellL10n.string("Cancel")).keyEquivalent = "\u{1b}"
    // Command-Q works as before while the question is open.
    alert.window.preventsApplicationTerminationWhenModal = false
    return alert
  }
}
