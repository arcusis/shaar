// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Counts what the sidebar builds, so that a test can tell how much work one change costs.
/// The app never sets it.
@MainActor
final class SidebarWork {
  /// Lists of a Space whose rows were put in order again.
  var lists = 0
  /// Tab, split and folder rows whose content was built again.
  var rows = 0

  #if DEBUG
    func countList() { lists += 1 }
    func countRow() { rows += 1 }
  #else
    func countList() {}
    func countRow() {}
  #endif
}

#if DEBUG
  extension EnvironmentValues {
    @Entry var sidebarWork: SidebarWork?
  }
#else
  extension EnvironmentValues {
    var sidebarWork: SidebarWork? {
      get { nil }
      set {}
    }
  }
#endif
