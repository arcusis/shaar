// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// What the list knows about its last change, which decides how each row comes or goes.
@Suite @MainActor
struct SidebarRowChangesTests {
  /// Tabs 0 and 1, the folder Work with the folder Specs (tab 2) and tab 3 in it, and Empty.
  private struct List {
    let work: BrowserFolder
    let specs: BrowserFolder
    let empty: BrowserFolder
    let tabs: [BrowserTab]
    var session: BrowserSession

    init() throws {
      work = BrowserFolder(name: "Work", isPinned: false)
      specs = BrowserFolder(name: "Specs", parentID: work.id, isPinned: false)
      empty = BrowserFolder(name: "Empty", isPinned: false)
      tabs = [nil, nil, specs.id, work.id].enumerated().map { number, folder in
        BrowserTab(url: URL(string: "https://site\(number).example")!, folderID: folder)
      }
      let profile = BrowserProfile(name: "Work")
      let space = BrowserSpace(
        profileID: profile.id, name: "Home", symbol: "house", tint: .ocean, tabs: tabs,
        selectedTabID: tabs[0].id, folders: [work, specs, empty])
      session = try BrowserSession(
        profiles: [profile], spaces: [space], selectedSpaceID: space.id)
    }

    var spaceID: UUID { session.selectedSpaceID }

    var groups: [SidebarRowGroup] {
      let space = session.selectedSpace
      return SidebarRowGroup.groups(
        space.items(isPinned: false), in: .today,
        tabIndex: SidebarTabIndex(tabs: space.tabs, splits: space.splits),
        folderRowIndex: SidebarFolderRowIndex(space: space, activeFolderID: nil))
    }
  }

  private func run(in folder: BrowserFolder) -> String { "today-after-\(row(of: folder))" }

  private func row(of folder: BrowserFolder) -> String {
    PinnedSidebarItem.folder(folder, depth: 0).id
  }

  private func changes(showing list: List) -> SidebarRowChanges {
    let changes = SidebarRowChanges()
    changes.update(to: list.groups)
    return changes
  }

  /// Work opens as one: Specs, its tab and the tab of Work move the rows below by their height.
  @Test func theContentsOfAFolderComeAndGoAsOneBlock() throws {
    var list = try List()
    let height: CGFloat = 32 + 34 + 34 + 3 * 4
    let expected: [String: SidebarRowChanges.Block] = [
      row(of: list.specs): .init(offset: 0, height: height),
      run(in: list.specs): .init(offset: 36, height: height),
      run(in: list.work): .init(offset: 74, height: height),
    ]
    let changes = changes(showing: list)
    for _ in ["closes", "opens"] {
      list.session.toggleFolder(list.work.id, in: list.spaceID)
      changes.update(to: list.groups)
      for (id, block) in expected { #expect(changes.block(of: id) == block) }
      #expect(changes.block(of: row(of: list.empty)) == .init(), "It only takes another place")
      #expect(!changes.keepsRows(of: run(in: list.work)))
    }
  }

  @Test func aDeletedFolderGoesAloneAndItsTabsStay() throws {
    var list = try List()
    let changes = changes(showing: list)
    list.session.removeFolder(list.work.id, in: list.spaceID)
    changes.update(to: list.groups)
    #expect(
      changes.block(of: row(of: list.work)) == .init(offset: 0, height: 36, isSingleRow: true))
    #expect(!changes.keeps(list.work.id))
    #expect(changes.keeps(list.tabs[3].id))
    #expect(changes.keepsRows(of: run(in: list.work)), "The tab has gone to the others")
    #expect(changes.keeps(list.specs.id) && changes.keeps(list.tabs[2].id))
  }

  /// The folder is new, and its tabs come from their old places.
  @Test func aFolderMadeOfTwoTabsComesAlone() throws {
    var list = try List()
    let changes = changes(showing: list)
    let made = list.session.addFolder(name: "New", in: list.spaceID, section: .today)
    let id = try #require(made)
    for tab in list.tabs.prefix(2) {
      list.session.moveTab(tab.id, from: list.spaceID, to: list.spaceID, folderID: id)
    }
    changes.update(to: list.groups)
    #expect(
      changes.block(of: "folder-\(id)") == .init(offset: 0, height: 36, isSingleRow: true))
    #expect(changes.keepsRows(of: "today-after-folder-\(id)"))
    #expect(changes.keepsRows(of: "today-after-start"), "The run that both have left")
  }

  @Test func aClosedTabIsNotKeptAndAMovedOneIs() throws {
    var list = try List()
    let changes = changes(showing: list)
    let tab = list.tabs[1].id
    list.session.moveTab(tab, from: list.spaceID, to: list.spaceID, folderID: list.specs.id)
    changes.update(to: list.groups)
    #expect(changes.keeps(tab))
    list.session.closeTab(tab)
    changes.update(to: list.groups)
    #expect(!changes.keeps(tab))
  }

  /// A tab in a closed folder has no row, so it comes like a new one.
  @Test func aTabThatWasHiddenIsNotKept() throws {
    var list = try List()
    list.session.toggleFolder(list.work.id, in: list.spaceID)
    let changes = changes(showing: list)
    let tab = list.tabs[3].id
    list.session.moveTab(tab, from: list.spaceID, to: list.spaceID)
    changes.update(to: list.groups)
    #expect(!changes.keeps(tab))
  }

  /// It opens on its own at the end of its folder.
  @Test func aNewFolderComesAlone() throws {
    var list = try List()
    let changes = changes(showing: list)
    let made = list.session.addFolder(
      name: "New", in: list.spaceID, section: .today, parentID: list.work.id)
    let id = try #require(made)
    changes.update(to: list.groups)
    #expect(
      changes.block(of: "folder-\(id)") == .init(offset: 0, height: 47 + 4, isSingleRow: true))
    #expect(!changes.keeps(id))
    #expect(changes.block(of: run(in: list.work)) == .init())
  }

  /// The list is drawn again for many reasons while its rows still move.
  @Test func aChangeOfATitleForgetsNothing() throws {
    var list = try List()
    let changes = changes(showing: list)
    list.session.toggleFolder(list.work.id, in: list.spaceID)
    changes.update(to: list.groups)
    let block = changes.block(of: run(in: list.work))
    #expect(block.height > 0)
    let tab = list.tabs[0]
    _ = list.session.updateTab(tab.id, url: tab.url, title: "Another title")
    changes.update(to: list.groups)
    #expect(changes.block(of: run(in: list.work)) == block)
  }
}
