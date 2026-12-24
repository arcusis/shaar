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
  private var counting: Set<String> = []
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
    guard !counting.contains(id), alerts[id] == nil else { return }
    counting.insert(id)
    count(in: [context]) { [weak self] running in
      guard let self, counting.remove(id) != nil else { return }
      guard running > 0 else { return goOn() }
      show(Self.alert(running: running), window: id, in: window, goOn: goOn)
    }
  }

  /// How many downloads run in these contexts. One that does not answer in time counts as none.
  func count(in contexts: [String], answer: @escaping (Int) -> Void) {
    guard !contexts.isEmpty else { return answer(0) }
    let count = DownloadCount(contexts: contexts.count, answer: answer)
    count.end(after: patience)
    for context in contexts {
      runtime.countDownloads(inPrivateContextID: context) { count.add($0) }
    }
  }

  /// The window is gone.
  func withdraw(window id: String) {
    counting.remove(id)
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
    let alert = NSAlert.aboutRunningDownloads(
      running, one: "It stops when this window closes.",
      several: "They stop when this window closes.", button: "Close window")
    // Command-Q works as before while the question is open.
    alert.window.preventsApplicationTerminationWhenModal = false
    return alert
  }
}

extension NSAlert {
  /// Escape goes back, and Return does not end the downloads.
  static func aboutRunningDownloads(
    _ running: Int, one: String, several: String, button: String
  ) -> NSAlert {
    let alert = NSAlert()
    alert.messageText = ShellL10n.string(
      running == 1 ? "A download is still running" : "Downloads are still running")
    alert.informativeText = ShellL10n.string(running == 1 ? one : several)
    let end = alert.addButton(withTitle: ShellL10n.string(button))
    end.hasDestructiveAction = true
    end.keyEquivalent = ""
    alert.addButton(withTitle: ShellL10n.string("Cancel")).keyEquivalent = "\u{1b}"
    return alert
  }
}

/// Adds up what the private contexts answer, and answers once.
@MainActor
private final class DownloadCount {
  private var open: Int
  private var running = 0
  private var answer: ((Int) -> Void)?
  private var patience: Task<Void, Never>?

  init(contexts: Int, answer: @escaping (Int) -> Void) {
    open = contexts
    self.answer = answer
  }

  func add(_ count: Int) {
    running += count
    open -= 1
    if open == 0 { finish() }
  }

  func end(after patience: Duration) {
    self.patience = Task {
      try? await Task.sleep(for: patience)
      if !Task.isCancelled { finish() }
    }
  }

  private func finish() {
    patience?.cancel()
    let answer = answer
    self.answer = nil
    answer?(running)
  }
}
