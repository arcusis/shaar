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

  /// Lists beside the one in front are built too. They must not make the sidebar wider for VoiceOver.
  @Test func theSidebarIsWhereItIsSeen() throws {
    let store = BrowserStore(
      sessionFile: nil, session: try CountedSidebar.session(tabCount: 24, spaceCount: 5))
    let page = UnseenPage(
      BrowserSidebar(store: store),
      size: NSSize(width: BrowserChromeLayout.sidebarWidth, height: 700))
    defer { page.close() }
    let spaces = store.session.spaces.map(\.id)
    let changes: [(Comment, () -> Void)] = [
      ("start", {}),
      ("a Space in the middle", { store.perform(.space(spaces[1])) }),
      ("the last Space", { store.perform(.space(spaces[4])) }),
      ("a Space moved", { _ = store.moveSpace(spaces[4], before: spaces[1]) }),
    ]
    for (name, change) in changes {
      change()
      for _ in 0..<8 { page.settle() }
      let sidebar = try #require(
        page.elements.first { $0.text == BrowserSidebar.accessibilityGroupLabel() })
      #expect(page.host.bounds.contains(sidebar.frame), name)
      #expect(sidebar.frame.width > page.host.bounds.width / 2, name)
    }
  }
}
