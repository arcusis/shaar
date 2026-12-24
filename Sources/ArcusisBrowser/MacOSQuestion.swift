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
    if isRightToLeft { alert.mirror() }
    return alert
  }

  /// The app itself is left to right in every language, and so are its alerts. After its layout an
  /// alert keeps what is changed. macOS 26 puts the symbol at the edge, macOS 27 in the middle.
  private func mirror() {
    layout()
    guard let content = window.contentView else { return }
    let parts = content.subviews.map { ($0, content.bounds.width - $0.frame.maxX) }
    Self.turn(content)
    content.layoutSubtreeIfNeeded()
    for (part, x) in parts where part.frame.minX != x { part.frame.origin.x = x }
  }

  private static func turn(_ view: NSView) {
    view.userInterfaceLayoutDirection = .rightToLeft
    (view as? NSTextField)?.alignment = .right
    view.subviews.forEach(turn)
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
