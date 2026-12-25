// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// macOS still works on an alert for a moment after it was made, so a test that only reads it may
/// not let it go. The app keeps its alerts until they are answered.
extension NSAlert {
  @MainActor private static var kept: [NSAlert] = []

  /// Keeps the alert until the test process ends.
  @MainActor func kept() -> NSAlert {
    Self.kept.append(self)
    return self
  }
}
