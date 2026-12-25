// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// Notes which text field got the keyboard. All windows of a process share one text editor. A window of
/// a test that runs beside this one can take it a moment later, and a window that is not in use never
/// gets it back. So a test asks who got the keyboard, and not who has it now.
class FieldKeyboardWindow: NSWindow {
  private(set) weak var fieldThatGotTheKeyboard: NSTextField?

  override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
    let isDone = super.makeFirstResponder(responder)
    if isDone, let field = responder as? NSTextField, let editor = field.currentEditor(),
      firstResponder === editor
    {
      fieldThatGotTheKeyboard = field
    }
    return isDone
  }
}
