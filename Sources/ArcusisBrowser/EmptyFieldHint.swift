// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore

/// Shows the hint of an empty text field from its first letter in a right-to-left language.
///
/// All text fields share one editor. A long text makes it wider than a field, and it stays so. An
/// empty field then shows its left end, while the hint and the caret stand at its right end. macOS
/// scrolls there by itself as soon as the field has a text.
@MainActor
enum EmptyFieldHint {
  private(set) static var observer: (any NSObjectProtocol)?

  /// One observer serves the whole app, however often this is called.
  static func start(for language: BrowserLanguage) {
    guard language.isRightToLeft, observer == nil else { return }
    observer = NotificationCenter.default.addObserver(
      forName: NSTextView.didChangeSelectionNotification, object: nil, queue: nil
    ) { note in
      // A text view normally posts on the main thread; hop safely if anything posts off-main.
      nonisolated(unsafe) let editor = note.object as? NSTextView
      if Thread.isMainThread {
        MainActor.assumeIsolated {
          if let editor { show(in: editor) }
        }
      } else {
        DispatchQueue.main.async {
          if let editor { show(in: editor) }
        }
      }
    }
  }

  /// Only the fields of the app are aligned to the right, those in panels of macOS are not. Text
  /// that an input method is composing counts as text.
  static func show(in editor: NSTextView) {
    guard editor.isFieldEditor, editor.string.isEmpty, editor.alignment == .right else { return }
    editor.scrollRangeToVisible(editor.selectedRange())
  }
}
