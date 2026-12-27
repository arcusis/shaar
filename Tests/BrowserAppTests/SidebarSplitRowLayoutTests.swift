// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct SidebarSplitRowLayoutTests {
  @Test func splitSegmentsActivateWithReturnAndSpace() {
    var selections = 0
    func select() { selections += 1 }
    #expect(SidebarSplitRow.activate(.return, select: select) == .handled)
    #expect(selections == 1)
    #expect(SidebarSplitRow.activate(.space, select: select) == .handled)
    #expect(selections == 2)
    #expect(SidebarSplitRow.activate(.leftArrow, select: select) == .ignored)
    #expect(selections == 2)
  }

  @Test func hoverAnimationRespectsReduceMotion() {
    #expect(SidebarSplitRow.hoverAnimation(systemSetting: true, override: nil) == nil)
    #expect(SidebarSplitRow.hoverAnimation(systemSetting: false, override: true) == nil)
    #expect(SidebarSplitRow.hoverAnimation(systemSetting: true, override: false) == nil)
    #expect(SidebarSplitRow.hoverAnimation(systemSetting: false, override: false) != nil)
    #expect(SidebarSplitRow.hoverAnimation(systemSetting: false, override: nil) != nil)
  }

  @Test func titlesRequireActualPaneWidthAfterHandleAndSpacing() {
    #expect(
      !SidebarSplitRow.showsTitles(
        totalWidth: 212, segmentCount: 3, hasStackDragHandle: true))
    #expect(
      SidebarSplitRow.showsTitles(
        totalWidth: 240, segmentCount: 3, hasStackDragHandle: true))
    #expect(
      SidebarSplitRow.showsTitles(
        totalWidth: 212, segmentCount: 3, hasStackDragHandle: false))
  }
}
