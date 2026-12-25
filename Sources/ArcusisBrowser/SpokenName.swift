// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

extension View {
  /// The only name of this view for VoiceOver. The symbols in it keep quiet.
  ///
  /// The name of a menu belongs on its label, not on the menu itself. There macOS 27 does not use it
  /// everywhere: three dots bring the name "More", whatever they are for.
  func spoken(as name: String) -> some View {
    accessibilityElement(children: .ignore).accessibilityLabel(name)
  }
}
