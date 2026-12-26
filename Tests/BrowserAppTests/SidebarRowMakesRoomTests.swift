// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreGraphics
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct SidebarRowMakesRoomTests {
  @Test func aRowMovesAwayFromTheLine() {
    #expect(SidebarRowMakesRoom.shift(for: .reorderBefore) > 0)
    #expect(SidebarRowMakesRoom.shift(for: .reorderAfter) < 0)
    for intent in [nil, SidebarTabDropIntent.split, .addToSplit] {
      #expect(SidebarRowMakesRoom.shift(for: intent) == 0)
    }
  }

  /// A program that follows the row on the screen points 4 pt below its upper edge. That is still on
  /// the row after it has moved, and makes the same offer when the program follows it.
  @Test func aRowThatHasMovedStillMakesTheSameOffer() {
    let place: CGFloat = 4
    let shift = SidebarRowMakesRoom.shift(for: .at(place, joinsSplit: false))
    #expect(shift <= place)
    #expect(SidebarTabDropIntent.at(place + shift, joinsSplit: false) == .reorderBefore)
  }
}
