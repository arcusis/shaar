// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Testing

@testable import ArcusisBrowser

/// A private window has tabs, folders and Spaces, but no pinned tabs and no Favorites.
@Suite(.serialized) @MainActor
struct PrivateWindowSidebarTests {
  private struct Window {
    let store: BrowserStore
    let space: UUID
    let tabs: [UUID]

    @MainActor init(isPrivate: Bool = true) throws {
      store =
        isPrivate
        ? BrowserStore(
          privateSession: try BrowserSession.privateWindow(
            sourceProfileID: UUID(), firstTabID: UUID()))
        : BrowserStore(sessionFile: nil)
      space = store.session.selectedSpaceID
      for number in 0..<3 {
        store.perform(.open(URL(string: "https://site\(number).example")!))
      }
      tabs = store.session.selectedSpace.tabs.suffix(3).map(\.id)
    }

    @MainActor func transfer(_ number: Int) -> SidebarTransfer {
      .tab(sessionID: store.dragSessionID, sourceSpaceID: space, tabID: tabs[number])
    }

    @MainActor func folder(_ id: UUID?) -> BrowserFolder? {
      store.session.selectedSpace.folders.first { $0.id == id }
    }

    @MainActor func sidebar() -> UnseenPage {
      UnseenPage(
        BrowserSidebar(store: store)
          .environment(
            \.browserChromeAccessibilityOverrides,
            BrowserChromeAccessibilityOverrides(reduceMotion: true)),
        size: NSSize(width: BrowserChromeLayout.sidebarWidth, height: 700), pause: 0.01)
    }
  }

  @Test func nothingPinsATabOrMakesAFavorite() throws {
    let window = try Window()
    let (store, space) = (window.store, window.space)
    let folder = try #require(store.createFolder(name: "Work", in: space))
    let before = store.session

    store.togglePin(window.tabs[0])
    #expect(!store.moveTab(window.tabs[0], from: space, to: space, pinned: true))
    #expect(!store.acceptSidebarDrop(window.transfer(0), into: space, pinned: true))
    #expect(!store.moveFolder(folder, from: space, to: space, pinned: true))
    #expect(store.createFolder(name: "Pinned", in: space, section: .pinned) == nil)
    #expect(!store.canAddTabToFavorites(window.tabs[0], in: space))
    #expect(!store.canFavoriteCurrentPage && !store.addCurrentPageAsFavorite())
    #expect(!store.acceptFavoritesDrop(window.transfer(0)))
    #expect(!store.acceptFavoritesDrop(.url(URL(string: "https://other.example")!)))

    #expect(store.session == before)
  }

  /// Only an ordinary window has a place for the first favorite, which lies over the title.
  @Test(arguments: [true, false])
  func aDragCoversTheTitleOnlyWhereFavoritesAre(isPrivate: Bool) throws {
    let window = try Window(isPrivate: isPrivate)
    let sidebar = window.sidebar()
    defer { sidebar.close() }
    #expect(sidebar.element("sidebar-space-header-menu") != nil)

    window.store.sidebarDrag = window.transfer(0)
    sidebar.settle()
    #expect((sidebar.element("sidebar-space-header-menu") != nil) == isPrivate)
  }

  @Test func anOrdinaryWindowStillPinsAndKeepsFavorites() throws {
    let window = try Window(isPrivate: false)
    let (store, space) = (window.store, window.space)
    store.togglePin(window.tabs[0])
    #expect(store.moveTab(window.tabs[1], from: space, to: space, pinned: true))
    #expect(store.session.selectedSpace.tabs.count { $0.isPinned } == 2)
    #expect(store.acceptFavoritesDrop(window.transfer(2)))
    #expect(store.profileFavorites.count == 1)
    #expect(window.folder(store.createFolder(name: "Work", in: space))?.isPinned == true)
  }

  @Test func theSidebarOffersNoPinsAndNoFavorites() throws {
    let window = try Window()
    let page = window.sidebar()
    defer { page.close() }
    #expect(!page.has("Pinned"))
    #expect(page.element("sidebar-pinned-new-folder") == nil)
    let row = try #require(page.element("sidebar-tab-select-\(window.tabs[0])"))
    #expect(!page.choose("Pin tab", fromMenuOf: row))
    #expect(!page.choose("Add to Favorites", fromMenuOf: row))
    #expect(page.choose("Keep tab alive", fromMenuOf: row), "The menu itself works")
  }

  @Test func everyNewFolderStandsAmongTheTabs() throws {
    let window = try Window()
    let store = window.store
    let made = try #require(store.createFolder(name: "Work", in: window.space))
    #expect(window.folder(made)?.isPinned == false)
    #expect(store.moveTab(window.tabs[0], from: window.space, to: window.space, folderID: made))
    let inner = try #require(store.createFolder(name: "Inner", in: window.space, parentID: made))
    #expect(window.folder(inner)?.parentID == made)
    try store.session.validate()
  }

  @Test func aTabOfAFolderStandsFurtherIn() throws {
    let window = try Window()
    let store = window.store
    let folder = try #require(store.createFolder(name: "Work", in: window.space))
    #expect(store.moveTab(window.tabs[0], from: window.space, to: window.space, folderID: folder))
    let page = window.sidebar()
    defer { page.close() }
    func start(_ number: Int) throws -> CGFloat {
      try #require(page.element("sidebar-tab-select-\(window.tabs[number])")).frame.minX
    }
    #expect(try start(0) > start(1))
  }

  @Test func aTabHeldOverAnotherMakesAFolderOfBoth() throws {
    let window = try Window()
    let store = window.store
    let made = store.createFolderFromDrop(window.transfer(2), onto: window.tabs[0], name: "Both")
    #expect(window.folder(made)?.isPinned == false)
    #expect(
      store.session.selectedSpace.tabs.filter { $0.folderID == made }.map(\.id)
        == [window.tabs[0], window.tabs[2]])
    try store.session.validate()

    let ordinary = try Window(isPrivate: false)
    #expect(
      ordinary.store.createFolderFromDrop(
        ordinary.transfer(2), onto: ordinary.tabs[0], name: "Both") == nil)
  }

  @Test func theSpaceMenuNamesASpaceAndMakesAFolderButChangesNoProfile() throws {
    let window = try Window()
    let store = window.store
    #expect(
      store.createSpace(
        name: "Second", sharingProfile: store.session.selectedSpace.profileID, tint: .ocean))
    store.perform(.space(window.space))
    let page = window.sidebar()
    defer { page.close() }
    let dot = try #require(page.elements.first { $0.text == "Switch to Second" })
    #expect(!page.choose("Set Profile", fromMenuOf: dot))
    #expect(page.choose("Rename Space…", fromMenuOf: dot))
    #expect(store.spaceEditor == .edit(try #require(store.session.spaces.last).id))
    store.spaceEditor = nil
    #expect(page.choose("New Folder", fromMenuOf: dot))
    #expect(store.sheet != nil && store.session.selectedSpace.name == "Second")
  }

  @Test func theMenuBarOffersSpacesAndNoFavorites() {
    #expect(PrivateBrowserHost.supportsPrivateCommand(.newSpace))
    #expect(PrivateBrowserHost.supportsPrivateCommand(.editSpace))
    #expect(PrivateBrowserHost.supportsPrivateCommand(.createFolder))
    #expect(!PrivateBrowserHost.supportsPrivateCommand(.addFavorite))
  }
}
