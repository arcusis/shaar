// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Testing

@testable import ArcusisBrowser

/// The menus of the sidebar are made when they are opened. Here each entry is chosen and does its work.
/// "Copy URL" is left out: it would replace what the person at this Mac has copied.
@Suite(.serialized) @MainActor
struct SidebarMenuTests {
  /// Tabs 1 and 11 are pinned, 5 stands in Folder 1, 11 in Folder 0, and 3 and 4 are a split.
  private struct Sidebar {
    let store: BrowserStore
    let page: UnseenPage
    let home: UUID
    let ids: [UUID]

    @MainActor init() throws {
      store = BrowserStore(
        sessionFile: nil, session: try CountedSidebar.session(tabCount: 24, spaceCount: 3))
      home = store.session.selectedSpaceID
      ids = store.session.selectedSpace.tabs.map(\.id)
      page = UnseenPage(
        BrowserSidebar(store: store)
          .environment(
            \.browserChromeAccessibilityOverrides,
            BrowserChromeAccessibilityOverrides(reduceMotion: true)),
        size: NSSize(width: BrowserChromeLayout.sidebarWidth, height: 1000), pause: 0.01)
    }

    @MainActor var space: BrowserSpace { store.session.spaces.first { $0.id == home }! }
    @MainActor func tab(_ number: Int) -> BrowserTab? {
      space.tabs.first { $0.id == ids[number] }
    }
    /// The place of a tab among the ones that stand with it.
    @MainActor func place(_ number: Int) -> Int? {
      let tab = tab(number)
      return space.tabs.filter { $0.isPinned == tab?.isPinned && $0.folderID == tab?.folderID }
        .firstIndex { $0.id == ids[number] }
    }
    @MainActor func row(_ number: Int) throws -> UnseenPage.Element {
      try #require(page.element("sidebar-tab-select-\(ids[number])"))
    }
    /// A tab in a split has no row of its own.
    @MainActor func named(_ text: String) throws -> UnseenPage.Element {
      try #require(page.elements.first { $0.text.hasPrefix(text) })
    }
  }

  @Test func aTabIsKeptAlivePinnedAndMoved() throws {
    let sidebar = try Sidebar()
    defer { sidebar.page.close() }
    let page = sidebar.page
    #expect(page.choose("Keep tab alive", fromMenuOf: try sidebar.row(6)))
    #expect(sidebar.tab(6)?.keepAlive == true)
    #expect(page.choose("Stop keeping tab alive", fromMenuOf: try sidebar.row(6)))
    #expect(sidebar.tab(6)?.keepAlive == false)

    let place = try #require(sidebar.place(7))
    #expect(page.choose("Move down", fromMenuOf: try sidebar.row(7)))
    #expect(sidebar.place(7) == place + 1)
    #expect(page.choose("Move up", fromMenuOf: try sidebar.row(7)))
    #expect(sidebar.place(7) == place)

    #expect(page.choose("Pin tab", fromMenuOf: try sidebar.row(6)))
    #expect(sidebar.tab(6)?.isPinned == true)
    #expect(page.choose("Unpin tab", fromMenuOf: try sidebar.row(6)))
    #expect(sidebar.tab(6)?.isPinned == false)

    #expect(page.choose("Move to Folder", "Folder 2", fromMenuOf: try sidebar.row(7)))
    #expect(sidebar.tab(7)?.folderID == sidebar.space.folders[2].id)
    #expect(page.choose("Move to Folder", "Outside folders", fromMenuOf: try sidebar.row(7)))
    #expect(sidebar.tab(7)?.folderID == nil)

    let target = sidebar.store.session.spaces[1]
    #expect(page.choose("Move to Space", target.name, fromMenuOf: try sidebar.row(7)))
    #expect(sidebar.tab(7) == nil)
    #expect(sidebar.store.session.spaces[1].tabs.contains { $0.id == sidebar.ids[7] })
  }

  @Test func aTabIsCopiedMadeAFavoriteAndClosed() throws {
    let sidebar = try Sidebar()
    defer { sidebar.page.close() }
    let (page, store) = (sidebar.page, sidebar.store)
    let url = try #require(sidebar.tab(8)?.url)
    #expect(page.choose("Duplicate Tab", fromMenuOf: try sidebar.row(8)))
    #expect(sidebar.space.tabs.count { $0.url == url } == 2)
    #expect(page.choose("Add to Favorites", fromMenuOf: try sidebar.row(9)))
    #expect(
      store.profileFavorites.map(\.originalURL) == [URL(string: "https://site9.space0.example")])
    #expect(page.choose("Close tab", fromMenuOf: try sidebar.row(6)))
    #expect(sidebar.tab(6) == nil)
    #expect(page.choose("Reopen last closed tab", fromMenuOf: try sidebar.named("New tab")))
    #expect(sidebar.space.tabs.contains { $0.url.host == "site6.space0.example" })
    #expect(page.choose("Close Other Tabs", fromMenuOf: try sidebar.row(8)))
    #expect(sidebar.space.tabs.filter { !$0.isPinned }.map(\.id) == [sidebar.ids[8]])
    #expect(sidebar.tab(1) != nil, "Pinned tabs stay")
  }

  /// VoiceOver opens a menu without the click that closes the panel.
  @Test func reloadAndFavoriteCloseTheOpenPanelAndDoTheirWork() throws {
    let sidebar = try Sidebar()
    defer { sidebar.page.close() }
    let (page, store) = (sidebar.page, sidebar.store)
    var reloaded: [UUID] = []
    store.onReloadPage = { id, _, _ in
      reloaded.append(id)
      return true
    }
    let addresses = [9, 4].map { sidebar.tab($0)?.url }
    for number in [9, 4] {
      let name = "Tab \(number) of 0"
      store.showCommand()
      #expect(page.choose("Reload", fromMenuOf: try sidebar.named(name)))
      #expect(reloaded.last == sidebar.ids[number] && !store.commandIsOpen)
      store.showCommand()
      #expect(page.choose("Add to Favorites", fromMenuOf: try sidebar.named(name)))
      #expect(!store.commandIsOpen)
      page.settle()
    }
    #expect(store.profileFavorites.map(\.originalURL) == addresses)
  }

  @Test func aSplitIsMadeAndTakenApart() throws {
    let sidebar = try Sidebar()
    defer { sidebar.page.close() }
    let (page, store) = (sidebar.page, sidebar.store)
    let ids = sidebar.ids
    func split(of number: Int) -> Set<UUID> {
      Set(sidebar.space.splits.first { $0.tabIDs.contains(ids[number]) }?.tabIDs ?? [])
    }
    #expect(page.choose("Split View with…", "Tab 8 of 0", fromMenuOf: try sidebar.row(6)))
    #expect(split(of: 6) == [ids[6], ids[8]])
    store.perform(.tab(space: sidebar.home, tab: ids[6]))
    page.settle()
    let edge = try #require(SplitEdge.allCases.first).menuTitle(isRightToLeft: false)
    #expect(page.choose("Add to Split View", edge, fromMenuOf: try sidebar.row(9)))
    #expect(split(of: 6) == [ids[6], ids[8], ids[9]])
    #expect(page.choose("Separate from Split", fromMenuOf: try sidebar.named("Tab 9 of 0")))
    #expect(split(of: 9).isEmpty)
    #expect(split(of: 6) == [ids[6], ids[8]])
  }

  @Test func aTabInASplitHasAMenuOfItsOwn() throws {
    let sidebar = try Sidebar()
    defer { sidebar.page.close() }
    let (page, store) = (sidebar.page, sidebar.store)
    #expect(page.choose("Keep tab alive", fromMenuOf: try sidebar.named("Tab 4 of 0")))
    #expect(sidebar.tab(4)?.keepAlive == true)
    #expect(sidebar.tab(3)?.keepAlive == false)
    let url = try #require(sidebar.tab(4)?.url)
    #expect(page.choose("Duplicate Tab", fromMenuOf: try sidebar.named("Tab 4 of 0")))
    #expect(sidebar.space.tabs.count { $0.url == url } == 2)
    let folder = sidebar.space.folders[2]
    #expect(
      page.choose("Move to Folder", folder.name, fromMenuOf: try sidebar.named("Tab 3 of 0")))
    #expect(sidebar.tab(3)?.folderID == folder.id)
    store.splitTabs(sidebar.ids[6], sidebar.ids[8])
    page.settle()
    #expect(page.choose("Close tab", fromMenuOf: try sidebar.named("Tab 6 of 0")))
    #expect(sidebar.tab(6) == nil)
    #expect(sidebar.tab(8) != nil)
  }

  @Test func aFolderIsMoved() throws {
    let sidebar = try Sidebar()
    defer { sidebar.page.close() }
    let (page, store) = (sidebar.page, sidebar.store)
    let (first, second) = (sidebar.space.folders[1].id, sidebar.space.folders[2].id)
    func order() -> [UUID] {
      sidebar.space.folders.filter { !$0.isPinned && $0.parentID == nil }.map(\.id)
    }
    #expect(page.choose("Move down", fromMenuOf: try sidebar.named("Folder 1")))
    #expect(order() == [second, first])
    #expect(page.choose("Move up", fromMenuOf: try sidebar.named("Folder 1")))
    #expect(order() == [first, second])
    store.moveFolder(second, from: sidebar.home, to: sidebar.home, parentID: first)
    page.settle()
    #expect(order() == [first])
    #expect(page.choose("Move out one level", fromMenuOf: try sidebar.named("Folder 2")))
    #expect(Set(order()) == [first, second])
    let target = store.session.spaces[1]
    #expect(
      page.choose("Move to Space", target.name, fromMenuOf: try sidebar.named("Folder 2")))
    #expect(order() == [first])
    #expect(store.session.spaces[1].folders.contains { $0.id == second })
  }
}
