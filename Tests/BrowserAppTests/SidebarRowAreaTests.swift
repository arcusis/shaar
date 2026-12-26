// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Testing

@testable import ArcusisBrowser

/// Where the pointer is on a row. A right click there opens the menu of the row, and beside the rows
/// the one of the list.
@Suite(.serialized) @MainActor
struct SidebarRowAreaTests {
  /// Tab 0 is selected and tab 2 is not. Between two rows there are 4 pt.
  @Test(arguments: [0, 2])
  func aTabTakesThePointerInAllOfItsHeight(number: Int) throws {
    let store = BrowserStore(
      sessionFile: nil, session: try CountedSidebar.session(tabCount: 24, spaceCount: 2))
    let page = UnseenPage(
      BrowserSidebar(store: store),
      size: NSSize(width: BrowserChromeLayout.sidebarWidth, height: 1000), pause: 0.01)
    defer { page.close() }
    let id = store.session.selectedSpace.tabs[number].id
    let row = try #require(page.element("sidebar-tab-select-\(id)"))
    let middle = NSPoint(x: row.frame.midX, y: row.frame.midY)
    for distance in [-15.0, -10, 0, 10, 15] {
      let titles = page.menuTitles(at: NSPoint(x: middle.x, y: middle.y + distance))
      #expect(titles.contains("Close tab"), "\(distance) pt from the middle")
    }
  }
}
