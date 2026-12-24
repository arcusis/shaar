// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// What a menu offers, and what its items do. The menu never opens.
@MainActor
private struct UnopenedMenu {
  let menu: NSMenu

  init(_ content: some View) { self.init(menu: NSHostingMenu(rootView: content)) }

  private init(menu: NSMenu) {
    // An item sends its action through the app, which exists only after its first use.
    _ = NSApplication.shared
    self.menu = menu
    menu.delegate?.menuNeedsUpdate?(menu)
    menu.update()
  }

  var titles: [String] { menu.items.filter { !$0.isSeparatorItem }.map(\.title) }

  func item(_ key: String) throws -> NSMenuItem {
    try #require(menu.items.first { $0.title == ShellL10n.string(key) })
  }

  func submenu(_ key: String) throws -> UnopenedMenu {
    UnopenedMenu(menu: try #require(try item(key).submenu))
  }

  func choose(_ title: String) throws {
    let index = menu.indexOfItem(withTitle: title)
    try #require(index >= 0)
    menu.performActionForItem(at: index)
  }

  func chooseCommand(_ key: String) throws { try choose(ShellL10n.string(key)) }
}

@Suite(.serialized) @MainActor
struct LibrarySpaceActionsTests {
  private func tabMenu(
    _ fixture: LibraryMovesFixture, tab: UUID, selection: LibraryTabSelection, space: UUID? = nil
  ) throws -> UnopenedMenu {
    UnopenedMenu(
      LibraryTabMenu(
        store: fixture.store, space: try fixture.space(space ?? fixture.source), tabID: tab,
        selection: selection))
  }

  @Test func menuOfAMarkedTabMovesAllMarkedTabs() throws {
    let fixture = try LibraryMovesFixture()
    let selection = LibraryTabSelection()
    try tabMenu(fixture, tab: fixture.tabs[1], selection: selection).chooseCommand("Select Tab")
    selection.toggle(fixture.tabs[2])
    #expect(selection.tabIDs == Set(fixture.tabs[1...2]))

    let menu = try tabMenu(fixture, tab: fixture.tabs[1], selection: selection)
    #expect(menu.titles.contains(ShellL10n.string("Deselect Tab")))
    #expect(menu.titles.contains(ShellL10n.plural("%d tabs", count: 2)))
    let destinations = try menu.submenu("Move to Space")
    #expect(destinations.titles == ["Shared"])
    try destinations.choose("Shared")
    #expect(try fixture.space(fixture.shared).tabs.map(\.id) == Array(fixture.tabs[1...2]))
    #expect(selection.tabIDs.isEmpty)
  }

  @Test func menuSaysWhenNoOtherSpaceSharesTheProfile() throws {
    let fixture = try LibraryMovesFixture()
    let menu = try tabMenu(
      fixture, tab: UUID(), selection: LibraryTabSelection(), space: fixture.foreign)
    #expect(
      try menu.submenu("Move to Space").titles
        == [ShellL10n.string("No other spaces share this profile")])
  }

  @Test func menuOfASpaceMovesItAndStopsAtTheEnds() throws {
    let fixture = try LibraryMovesFixture()
    let store = fixture.store
    func menu(_ id: UUID) throws -> UnopenedMenu {
      UnopenedMenu(SpaceMenuContent(store: store, space: try fixture.space(id)))
    }
    #expect(try !menu(fixture.source).item("Move left").isEnabled)
    #expect(try !menu(fixture.foreign).item("Move right").isEnabled)
    try menu(fixture.source).chooseCommand("Move right")
    #expect(store.session.spaces.map(\.id) == [fixture.shared, fixture.source, fixture.foreign])
    try menu(fixture.source).chooseCommand("Move left")
    #expect(store.session.spaces.map(\.id) == [fixture.source, fixture.shared, fixture.foreign])
    try menu(fixture.shared).chooseCommand("Delete Space")
    #expect(store.spacePendingDeletion == fixture.shared)
    #expect(store.session.spaces.count == 3)
  }

  /// The overview in the Library, as the app shows it.
  private func library(_ store: BrowserStore) throws -> UnseenPage {
    try #require(store.showLibraryDrawer(.spaces))
    return UnseenPage(
      BrowserLibraryDrawer(store: store), size: NSSize(width: 1100, height: 640))
  }

  private func title(_ space: String, profile: String) -> String {
    PanelsL10n.format("Select Space %@, Profile %@", .string(space), .string(profile))
  }

  @Test func refusedDropSaysWhyUnderTheSearchField() throws {
    let fixture = try LibraryMovesFixture()
    let page = try library(fixture.store)
    defer { page.close() }
    let refusal = ShellL10n.string("Tabs can move only between spaces sharing a profile.")
    #expect(!page.has(refusal))
    #expect(
      !fixture.store.acceptLibraryDrop(fixture.transfer(fixture.tabs[1]), into: fixture.foreign))
    page.settle()
    #expect(page.has(refusal))
    #expect(
      fixture.store.acceptLibraryDrop(fixture.transfer(fixture.tabs[1]), into: fixture.shared))
    page.settle()
    #expect(!page.has(refusal))
  }

  @Test func clickOnACardOrATabGoesThereAndClosesTheLibrary() throws {
    let fixture = try LibraryMovesFixture()
    let store = fixture.store
    let cards = try library(store)
    cards.press(try #require(cards.button(title("Shared", profile: "Daily")))) {
      store.libraryDrawerSection == nil
    }
    cards.close()
    #expect(store.session.selectedSpaceID == fixture.shared)
    #expect(store.libraryDrawerSection == nil)

    let rows = try library(store)
    rows.press(try #require(rows.button("Tab 1, https://tab1.example"))) {
      store.libraryDrawerSection == nil
    }
    rows.close()
    #expect(store.session.selectedSpaceID == fixture.source)
    #expect(store.session.selectedSpace.selectedTabID == fixture.tabs[1])
    #expect(store.libraryDrawerSection == nil)
  }

  @Test func pencilAndNewSpaceOpenTheEditor() throws {
    let fixture = try LibraryMovesFixture()
    let store = fixture.store
    for (label, route) in [
      (PanelsL10n.format("Edit %@", .string("Shared")), SpaceEditorRoute.edit(fixture.shared)),
      (PanelsL10n.string("New Space"), .create),
    ] {
      let page = try library(store)
      page.press(try #require(page.button(label))) { store.spaceEditor == route }
      page.close()
      #expect(store.spaceEditor == route)
      store.spaceEditor = nil
    }
  }

  @Test func clickOnAFolderHidesItsTabs() throws {
    let fixture = try LibraryMovesFixture()
    let store = fixture.store
    let folder = try #require(
      store.createFolder(name: "Reading", in: fixture.source, section: .today))
    #expect(
      store.moveTab(fixture.tabs[1], from: fixture.source, to: fixture.source, folderID: folder))
    let page = try library(store)
    defer { page.close() }
    let tab = "Tab 1, https://tab1.example"
    let label = PanelsL10n.format("Folder: %@", .string("Reading"))
    #expect(page.button(tab) != nil)
    page.press(try #require(page.button(label))) { page.button(tab) == nil }
    #expect(page.button(tab) == nil)
    #expect(page.button("Tab 2, https://tab2.example") != nil)
    page.press(try #require(page.button(label))) { page.button(tab) != nil }
    #expect(page.button(tab) != nil)
  }
}
