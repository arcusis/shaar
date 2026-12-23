// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import Testing

  @testable import ArcusisBrowser

  @Suite(.serialized) @MainActor
  struct SidebarAgentSignTests {
    /// A row is built again only when its own values change, and the sign is not one of them. It has
    /// to come and go all the same, for a tab and for a tab in a split.
    @Test(arguments: [2, 4])
    func theSignComesAndGoesWithoutAChangeOfTheRow(index: Int) throws {
      let store = BrowserStore(
        sessionFile: nil, session: try CountedSidebar.session(tabCount: 40, spaceCount: 4))
      let work = SidebarWork()
      let page = UnseenPage(
        BrowserSidebar(store: store).environment(\.sidebarWork, work),
        size: NSSize(width: BrowserChromeLayout.sidebarWidth, height: 900), pause: 0.01)
      let use = AgentTabUse.shared
      let tab = store.session.selectedSpace.tabs[index].id
      defer {
        use.stop(tab)
        use.allow(tab)
        page.close()
      }
      func signs() -> [String] { page.elements.map(\.text).filter { $0.contains("Helper") } }
      page.settle()
      #expect(signs().isEmpty)
      let session = store.session
      (work.lists, work.rows) = (0, 0)

      use.mark(tab, by: "Helper")
      page.settle()
      #expect(signs().contains { $0.contains("Tab \(index) of 0") })
      use.stop(tab)
      page.settle()
      #expect(signs().isEmpty)
      #expect(store.session == session)
      #expect((work.lists, work.rows) == (0, 0))
    }
  }
#endif
