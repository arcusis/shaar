// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

extension EnvironmentValues {
  /// Whether the sidebar stands still: the system setting, or the one that a test has chosen.
  var sidebarReduceMotion: Bool {
    browserChromeAccessibilityOverrides.reduceMotionEnabled(
      systemSetting: accessibilityReduceMotion)
  }
}

/// How the sidebar moves. Rows that push each other move by the same spring, so they stay together.
/// Nothing moves with Reduce Motion.
enum SidebarMotion {
  /// Rows that come, go or take another place.
  static func rows(reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.82)
  }

  /// Plates and marks that answer the pointer or the selection.
  static func highlight(reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : .easeOut(duration: 0.12)
  }
}
