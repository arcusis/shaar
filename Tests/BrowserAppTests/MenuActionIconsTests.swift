// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite @MainActor struct MenuActionIconsTests {
  @Test func allMenuActionIconsResolveToValidSystemSymbols() {
    #expect(!MenuActionIcon.allCases.isEmpty)
    for icon in MenuActionIcon.allCases {
      #expect(!icon.symbol.isEmpty, "Empty symbol for \(icon.rawValue)")
      #expect(
        NSImage(systemSymbolName: icon.symbol, accessibilityDescription: nil) != nil,
        "Unresolved SF Symbol '\(icon.symbol)' for MenuActionIcon.\(icon.rawValue)")
    }
  }

  @Test func sharedActionsStayConsistentAcrossMenusAndSiteControls() {
    #expect(MenuActionIcon.reload.symbol == SiteAction.reload.symbol)
    #expect(MenuActionIcon.delete.symbol == SiteAction.clearSiteData.symbol)
    #expect(MenuActionIcon.rename.symbol == MenuActionIcon.edit.symbol)
    #expect(MenuActionIcon.agentAllow.symbol == AgentTabSign.symbol)
    #expect(MenuActionIcon.folder.symbol == MenuActionIcon.moveToFolder.symbol)
    #expect(MenuActionIcon.showInFinder.symbol == MenuActionIcon.folder.symbol)
    #expect(MenuActionIcon.spaces.symbol == MenuActionIcon.moveToSpace.symbol)
    #expect(MenuActionIcon.bookmarks.symbol == MenuActionIcon.addBookmark.symbol)
  }

  @Test func downloadActionMappingCoversAllDownloadActions() {
    #expect(MenuActionIcon.downloadAction(.pause) == .pause)
    #expect(MenuActionIcon.downloadAction(.resume) == .resume)
    #expect(MenuActionIcon.downloadAction(.cancel) == .cancel)
    #expect(MenuActionIcon.downloadAction(.remove) == .removeFromList)
  }

  @Test func menuActionButtonAndSubmenuRenderCleanlyInLTRAndRTL() {
    for direction in [LayoutDirection.leftToRight, .rightToLeft] {
      let host = NSHostingView(
        rootView: Menu("Actions", icon: .spaces) {
          Button("Rename", icon: .rename) {}
          Menu("Move to Space", icon: .moveToSpace) {
            Button("Work", icon: .spaces) {}
          }
          Button("Delete", icon: .delete, role: .destructive) {}
        }
        .environment(\.layoutDirection, direction)
      )
      host.layoutSubtreeIfNeeded()
      #expect(host.fittingSize.width > 0)
      #expect(host.fittingSize.height > 0)
    }
  }

  @Test func spaceAndLibraryMenusRenderWithConsistentIcons() {
    let store = BrowserStore(sessionFile: nil)
    let space = store.session.selectedSpace
    let selection = LibraryTabSelection()
    let tabID = store.session.open(URL(string: "https://example.com")!)!

    let spaceHost = NSHostingView(
      rootView: Menu("Space") {
        SpaceMenuContent(store: store, space: space)
      })
    spaceHost.layoutSubtreeIfNeeded()
    #expect(spaceHost.fittingSize.width > 0)

    let tabHost = NSHostingView(
      rootView: Menu("Tab") {
        SidebarTabMenu(
          store: store, tabID: tabID, spaceID: space.id, drafts: SidebarNameDrafts())
      })
    tabHost.layoutSubtreeIfNeeded()
    #expect(tabHost.fittingSize.width > 0)

    let libraryHost = NSHostingView(
      rootView: Menu("Library Tab") {
        LibraryTabMenu(store: store, space: space, tabID: tabID, selection: selection)
      })
    libraryHost.layoutSubtreeIfNeeded()
    #expect(libraryHost.fittingSize.width > 0)
  }

  @Test func menuActionItemsAndSpaceSymbolsExposeNonNilMenuImages() throws {
    _ = NSApplication.shared
    let menu = NSHostingMenu(
      rootView: Group {
        Button("Rename", icon: .rename) {}
        Menu("Move to Space", icon: .moveToSpace) {
          Button(action: {}) {
            SpaceMenuLabel(name: "Work", symbol: "briefcase")
          }
          Button(action: {}) {
            SpaceMenuLabel(name: "Heritage", symbol: CustomSymbolIcon.starOfDavid.rawValue)
          }
          Button(action: {}) {
            SpaceMenuLabel(name: "Launch", symbol: "🚀")
          }
        }
        Button("Delete", icon: .delete, role: .destructive) {}
      })
    menu.delegate?.menuNeedsUpdate?(menu)
    menu.update()

    let renameItem = try #require(menu.items.first { $0.title == "Rename" })
    let moveItem = try #require(menu.items.first { $0.title == "Move to Space" })
    let deleteItem = try #require(menu.items.first { $0.title == "Delete" })
    #expect(renameItem.image != nil)
    #expect(moveItem.image != nil)
    #expect(deleteItem.image != nil)

    let submenu = try #require(moveItem.submenu)
    submenu.delegate?.menuNeedsUpdate?(submenu)
    submenu.update()
    for title in ["Work", "Heritage", "Launch"] {
      let item = try #require(submenu.items.first { $0.title == title })
      #expect(item.image != nil, "Missing menu image for Space item '\(title)'")
    }
  }

  @Test func spaceMenuSymbolsMatchMenuIconPointSize() {
    let emoji = SymbolImage.drawnMenuImage("🚀")
    let custom = CustomSymbolIcon.starOfDavid.templateNSImage(
      pointSize: SymbolImage.menuIconPointSize)
    #expect(emoji.size.height == SymbolImage.menuIconPointSize)
    #expect(custom.size.height == SymbolImage.menuIconPointSize)
  }
}
