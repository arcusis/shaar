// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Which row the pointer is on, or the New tab button. macOS does not always say that it left a row, for example when the
/// list moves away under it, so the next row ends the one before. Only these two are drawn again.
@MainActor
final class SidebarPointer {
  private var row: UUID?
  private var end: (() -> Void)?

  func enter(_ row: UUID, end: @escaping () -> Void) {
    if self.row != row { self.end?() }
    (self.row, self.end) = (row, end)
  }

  func leave(_ row: UUID) {
    if self.row == row { (self.row, end) = (nil, nil) }
  }
}

extension EnvironmentValues {
  @Entry var sidebarPointer: SidebarPointer?
}
