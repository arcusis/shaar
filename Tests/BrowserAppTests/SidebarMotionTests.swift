// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct SidebarMotionTests {
  @Test func nothingMovesWithReduceMotion() {
    #expect(SidebarMotion.rows(reduceMotion: true) == nil)
    #expect(SidebarMotion.highlight(reduceMotion: true) == nil)
    #expect(SidebarMotion.rows(reduceMotion: false) != nil)
    #expect(SidebarMotion.highlight(reduceMotion: false) != nil)
  }

  /// A test can only ask for less motion than the system allows.
  @Test func theSystemSettingAlwaysCounts() {
    var values = EnvironmentValues()
    let system = values.accessibilityReduceMotion
    #expect(values.sidebarReduceMotion == system)
    values.browserChromeAccessibilityOverrides.reduceMotion = false
    #expect(values.sidebarReduceMotion == system)
    values.browserChromeAccessibilityOverrides.reduceMotion = true
    #expect(values.sidebarReduceMotion)
  }
}
