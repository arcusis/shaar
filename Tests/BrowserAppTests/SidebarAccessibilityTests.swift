// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct SidebarAccessibilityTests {
  /// VoiceOver and other programs read the whole tree, so lists that nobody sees must not be in it.
  @Test func onlyTheTabsOfTheSpaceInFrontCanBeRead() throws {
    let store = BrowserStore(
      sessionFile: nil, session: try CountedSidebar.session(tabCount: 1000, spaceCount: 20))
    let page = UnseenPage(
      BrowserSidebar(store: store),
      size: NSSize(width: BrowserChromeLayout.sidebarWidth, height: 900))
    defer { page.close() }
    for number in [0, 1, 7] {
      store.perform(.space(store.session.spaces[number].id))
      page.settle()
      let names = page.elements.map(\.text).filter { $0.contains(" of ") }
      #expect(!names.isEmpty)
      #expect(names.filter { !$0.contains(" of \(number)") } == [])
    }
  }
}
