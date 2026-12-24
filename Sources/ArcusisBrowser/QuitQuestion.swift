// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore

/// Asks before the app quits, when that stops a download or when the user wants to be asked always.
@MainActor
final class QuitQuestion {
  typealias Answer = (NSApplication.ModalResponse) -> Void
  private let ask: @MainActor (NSAlert, @escaping Answer) -> Void
  private let close: @MainActor (NSAlert) -> Void
  private var isAsking = false
  private var alert: NSAlert?

  init(
    ask: @escaping @MainActor (NSAlert, @escaping Answer) -> Void = QuitQuestion.runModal,
    close: @escaping @MainActor (NSAlert) -> Void = QuitQuestion.stopModal
  ) {
    self.ask = ask
    self.close = close
  }

  /// Quits at once when there is nothing to ask. `count` tells how many downloads run.
  func whenUserAgrees(
    always: Bool, count: (@escaping (Int) -> Void) -> Void, quit: @escaping () -> Void
  ) {
    guard !isAsking else { return }
    isAsking = true
    count { [weak self] running in
      guard let self, isAsking else { return }
      guard running > 0 || always else {
        isAsking = false
        return quit()
      }
      let alert = Self.alert(running: running)
      self.alert = alert
      ask(alert) { [weak self] response in
        guard let self, isAsking else { return }
        withdraw()
        if response == .alertFirstButtonReturn { quit() }
      }
    }
  }

  /// The app quits without an answer.
  func withdraw() {
    isAsking = false
    if let alert { close(alert) }
    alert = nil
  }

  static func alert(running: Int) -> NSAlert {
    guard running > 0 else {
      let alert = NSAlert()
      alert.messageText = ShellL10n.format("Quit %@?", arguments: [.string(ProductIdentity.name)])
      alert.informativeText = ShellL10n.string("Your windows and tabs will be saved.")
      alert.addButton(withTitle: ShellL10n.string("Quit"))
      alert.addButton(withTitle: ShellL10n.string("Cancel")).keyEquivalent = "\u{1b}"
      return alert
    }
    return .aboutRunningDownloads(
      running, one: "It stops when you quit.", several: "They stop when you quit.", button: "Quit")
  }

  /// Starts in a turn of its own. The engine may be in the middle of its answer, and the Dock waits
  /// until its event returns.
  private static func runModal(_ alert: NSAlert, answer: @escaping Answer) {
    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
      MainActor.assumeIsolated {
        NSApp.activate()
        answer(alert.runModal())
      }
    }
    CFRunLoopWakeUp(CFRunLoopGetMain())
  }

  private static func stopModal(_ alert: NSAlert) {
    guard NSApp.modalWindow === alert.window else { return }
    NSApp.stopModal(withCode: .abort)
    // The modal session looks at it after its next event.
    guard
      let event = NSEvent.otherEvent(
        with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)
    else { return }
    NSApp.postEvent(event, atStart: true)
  }
}
