// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserTestSupport
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct SidebarFolderNameTests {
  /// Whoever makes a folder types its name at once, also right after a change of the Space.
  @Test func theNameOfANewFolderHasTheKeyboard() throws {
    let store = BrowserStore(
      sessionFile: nil, session: try CountedSidebar.session(tabCount: 24, spaceCount: 4))
    let page = UnseenPage(
      BrowserSidebar(store: store),
      size: NSSize(width: BrowserChromeLayout.sidebarWidth, height: 700))
    defer { page.close() }
    func nameHasTheKeyboard() -> Bool { page.host.window?.firstResponder is NSTextView }
    for number in [0, 1, 3] {
      store.perform(.space(store.session.spaces[number].id))
      page.settle()
      #expect(!nameHasTheKeyboard(), "The field of the last Space is gone")
      page.press(try #require(page.element("sidebar-pinned-new-folder")))
      #expect(nameHasTheKeyboard())
      // It must not lose the keyboard when the lists have come to rest.
      for _ in 0..<8 { page.settle() }
      #expect(nameHasTheKeyboard())
    }
  }

  /// The way to the name field must not hold on to the sidebar and its store.
  @Test func aClosedSidebarLetsGoOfItsStore() async throws {
    weak var released: BrowserStore?
    try autoreleasepool {
      let store = BrowserStore(
        sessionFile: nil, session: try CountedSidebar.session(tabCount: 24, spaceCount: 4))
      released = store
      let page = UnseenPage(
        BrowserSidebar(store: store),
        size: NSSize(width: BrowserChromeLayout.sidebarWidth, height: 700))
      page.settle()
      page.press(try #require(page.element("sidebar-pinned-new-folder")))
      page.close()
    }
    #expect(await eventually(within: .seconds(10)) { released == nil })
  }
}
