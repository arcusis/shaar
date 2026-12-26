// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The arrow of a folder. It points along the reading direction while the folder is closed, and
/// turns down when it opens. The row says in words whether it is open.
struct SidebarDisclosureChevron: View {
  let isOpen: Bool

  var body: some View {
    // Drawn as in English and then mirrored as a whole. SwiftUI mirrors a turn in Hebrew by itself,
    // so an arrow with an angle of its own there would point up.
    Image(systemName: "chevron.right")
      .font(.system(size: 9, weight: .semibold))
      .rotationEffect(.degrees(isOpen ? 90 : 0))
      .environment(\.layoutDirection, .leftToRight)
      .flipsForRightToLeftLayoutDirection(true)
      .frame(width: 10)
      .accessibilityHidden(true)
  }
}
