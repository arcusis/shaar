// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Testing

@testable import ArcusisBrowser

@Suite(.serialized) @MainActor
struct SidebarAccessibilityTests {
  /// VoiceOver and other programs read the whole tree, so lists that nobody sees must not be in it.
  @Test func onlyTheTabsOfTheSpaceInFrontCanBeRead() throws {
    let store = BrowserStore(
      sessionFile: nil, session: try CountedSidebar.session(tabCount: 1000, spaceCount: 20))
    let page = UnseenPage(
      BrowserSidebar(store: store),
      size: NSSize(width: BrowserChromeLayout.sidebarWidth, height: 900), pause: 0.01)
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
      size: NSSize(width: BrowserChromeLayout.sidebarWidth, height: 700), pause: 0.01)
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
      for _ in 0..<3 { page.settle() }
      let sidebar = try #require(
        page.elements.first { $0.text == BrowserSidebar.accessibilityGroupLabel() })
      #expect(page.host.bounds.contains(sidebar.frame), name)
      #expect(sidebar.frame.width > page.host.bounds.width / 2, name)
    }
  }

  /// The name of the group must not take the place of the name of its only page.
  @Test(arguments: [1, 3]) func eachFavoriteHasItsOwnName(count: Int) throws {
    let store = BrowserStore(
      sessionFile: nil, session: try CountedSidebar.session(tabCount: 24, spaceCount: 2))
    let names = (1...count).map { "Favorite \($0)" }
    for name in names {
      _ = store.session.addFavorite(
        profileID: store.session.selectedSpace.profileID,
        originalURL: URL(string: "https://\(name.suffix(1)).example")!, title: name)
    }
    let page = UnseenPage(
      BrowserSidebar(store: store),
      size: NSSize(width: BrowserChromeLayout.sidebarWidth, height: 700), pause: 0.01)
    defer { page.close() }
    let buttons = page.elements.filter { $0.role == .button }.map(\.text)
    for name in names { #expect(buttons.contains { $0.hasPrefix(name) }, "\(buttons)") }
    #expect(page.elements.count { $0.text == "Favorite pages" } == 1)
  }
}
