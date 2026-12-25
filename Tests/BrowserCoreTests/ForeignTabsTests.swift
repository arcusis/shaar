// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

struct ForeignTabsTests {
  @Test func groupsBecomePinnedFoldersAndOtherTabsStayOpen() {
    let tabs = ForeignTabs(
      tabs: [
        .init(address: "https://mail.example/", title: "Mail", isPinned: true, group: "a"),
        .init(address: "https://one.example/", title: "One", group: "a"),
        .init(address: "https://news.example/", title: "News"),
        .init(address: "https://two.example/", title: "Two", group: "a"),
        .init(address: "https://three.example/", title: "Three", group: "b"),
        .init(address: "chrome://settings/", title: "Settings", group: "c"),
        .init(address: nil),
      ], groupNames: ["a": "Trip\nto Rome", "c": "Only settings"])
    var intake = ImportedSidebarIntake()
    var openTabNotes = ImportedSidebar.Notes()

    let space = tabs.space(
      of: .edge, id: "Default", name: "Home", intake: &intake, openTabNotes: &openTabNotes)

    #expect(space.source == .edge)
    #expect(space.id == "Default")
    #expect(space.name == "Home")
    #expect(
      space.folders.map(\.name) == ["Trip to Rome", BrowserLocalization.string("Untitled folder")])
    #expect(space.pinnedTabs.map(\.title) == ["Mail", "One", "Two", "Three"])
    #expect(
      space.pinnedTabs.map(\.folderID)
        == [nil, space.folders[0].id, space.folders[0].id, space.folders[1].id])
    #expect(space.pinnedTabs.allSatisfy { $0.isPinned })
    #expect(space.openTabs.map(\.title) == ["News"])
    #expect(space.openTabs.allSatisfy { !$0.isPinned })
    #expect(intake.notes.refusedAddresses == 1)
    #expect(openTabNotes.refusedAddresses == 1)
  }

  @Test func aTabWithoutANameTakesItFromTheHistory() {
    let tabs = ForeignTabs(tabs: [
      .init(address: "https://mail.example/", title: ""),
      .init(address: "https://plan.example/", title: "Plan"),
      .init(address: "https://new.example/", title: nil), .init(address: nil, title: nil),
    ])
    let history = ["https://mail.example/", "https://plan.example/"].map {
      BrowserImportItem(kind: .history, title: "Visited", address: $0)
    }

    #expect(tabs.named(from: history).tabs.map(\.title) == ["Visited", "Plan", nil, nil])
    #expect(tabs.named(from: []).tabs.map(\.title) == [nil, "Plan", nil, nil])
  }

  @Test func fiveHundredTabsWithALongPastAreReadQuickly() throws {
    var file = ChromiumSessionFile()
    file.window(1)
    for tab: Int32 in 1...500 {
      file.tab(tab, in: 1, at: tab, address: "https://page.example/\(tab)", group: UInt64(tab / 10))
      for page: Int32 in 1...20 {
        file.page(page, in: tab, address: "https://page.example/\(tab)/\(page)", title: "Page")
      }
      file.select(page: 20, in: tab)
    }
    var intake = ImportedSidebarIntake()
    var openTabNotes = ImportedSidebar.Notes()

    let start = ContinuousClock.now
    let space = try ChromiumSessionReader.read(file.data)
      .space(of: .chrome, id: "Default", name: "Home", intake: &intake, openTabNotes: &openTabNotes)
    let duration = start.duration(to: .now)
    print("fiveHundredTabsWithALongPastAreReadQuickly: \(duration)")

    #expect(space.pinnedTabs.count == 500)
    #expect(space.folders.count == 51)
    #expect(duration < .seconds(5))
  }
}
