// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore

extension NSAlert {
  /// A question in the form of macOS, with an answer that goes on and Cancel. Escape cancels. Return
  /// goes on, unless something is lost by that.
  static func question(
    _ title: String, _ text: String, button: String, losesSomething: Bool,
    isRightToLeft: Bool = BrowserLanguage.currentLaunchLanguage.isRightToLeft
  ) -> NSAlert {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = text
    let goOn = alert.addButton(withTitle: button)
    if losesSomething {
      goOn.hasDestructiveAction = true
      goOn.keyEquivalent = ""
    }
    alert.addButton(withTitle: ShellL10n.string("Cancel")).keyEquivalent = "\u{1b}"
    if isRightToLeft { alert.mirrorButtons() }
    return alert
  }

  /// The app itself is left to right in every language, and macOS puts Cancel at the left of it,
  /// also when it is added first. After its layout an alert keeps what is changed, until the next one.
  private func mirrorButtons() {
    layout()
    buttons.first?.superview?.userInterfaceLayoutDirection = .rightToLeft
  }

  static func aboutRunningDownloads(
    _ running: Int, one: String, several: String, button: String
  ) -> NSAlert {
    question(
      ShellL10n.string(
        running == 1 ? "A download is still running" : "Downloads are still running"),
      ShellL10n.string(running == 1 ? one : several), button: ShellL10n.string(button),
      losesSomething: true)
  }
}
