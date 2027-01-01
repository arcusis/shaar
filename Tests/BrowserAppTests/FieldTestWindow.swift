// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// A closed test window must not reclaim the shared field editor from the next window.
class FieldTestWindow: NSWindow {
  private var closed = false
  var claimsKeyboard: Bool { true }
  final override var isKeyWindow: Bool { !closed && claimsKeyboard }

  override func close() {
    closed = true
    super.close()
  }
}
