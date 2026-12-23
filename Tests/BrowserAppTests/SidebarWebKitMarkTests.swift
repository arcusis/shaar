// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite(.serialized) @MainActor
struct SidebarWebKitMarkTests {
  /// A row is built again only when its own values change. The engine of its page is one of them,
  /// and it can change while the tab itself stays as it was.
  @Test func theMarkComesAndGoesAndBuildsOnlyItsRow() async throws {
    let fixture = try WebKitTabFixture()
    let work = SidebarWork()
    let page = UnseenPage(
      BrowserSidebar(store: fixture.store).environment(\.sidebarWork, work),
      size: NSSize(width: BrowserChromeLayout.sidebarWidth, height: 900), pause: 0.01)
    defer { page.close() }
    let (tabs, first, second) = (fixture.engine.webKitTabs, fixture.tab.id, fixture.other.id)
    func marked() -> Set<UUID> {
      let rows = page.elements.filter { $0.text.contains("macOS web engine") }
      return Set(
        [first, second].filter { id in
          rows.contains { $0.identifier == "sidebar-tab-select-\(id.uuidString)" }
        })
    }
    page.settle()
    #expect(marked().isEmpty)

    try await fixture.open()
    page.settle()
    #expect(marked() == [first])
    let session = fixture.store.session

    (work.lists, work.rows) = (0, 0)
    #expect(tabs.open(second, profileID: fixture.profileID, address: fixture.other.url))
    page.settle()
    #expect(marked() == [first, second])
    #expect((work.lists, work.rows) == (0, 1))

    (work.lists, work.rows) = (0, 0)
    #expect(tabs.close(first))
    page.settle()
    #expect(marked() == [second])
    #expect((work.lists, work.rows) == (0, 1))
    #expect(fixture.store.session == session)
  }
}
