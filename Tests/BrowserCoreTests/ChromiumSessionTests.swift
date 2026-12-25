// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

/// All pages are invented. The shape follows the public source of Chromium.
struct ChromiumSessionTests {
  @Test func tabsArriveInTheOrderOfTheirWindowsWithNamesPinsAndGroups() throws {
    var file = ChromiumSessionFile()
    file.window(2)
    file.tab(21, in: 2, at: 0, address: "https://second.example/", title: "Second window")
    file.window(1)
    file.tab(12, in: 1, at: 1, address: "https://plan.example/", title: "Reise 🧳", group: 7)
    file.tab(11, in: 1, at: 0, address: "https://mail.example/", title: "דואר", isPinned: true)
    file.name(group: 7, "Summer")

    let session = try ChromiumSessionReader.read(file.data)

    #expect(
      session.tabs == [
        .init(address: "https://mail.example/", title: "דואר", isPinned: true),
        .init(address: "https://plan.example/", title: "Reise 🧳", group: "7-7"),
        .init(address: "https://second.example/", title: "Second window"),
      ])
    #expect(session.groupNames == ["7-7": "Summer"])
  }

  @Test func aPageMayComeBeforeTheWindowOfItsTab() throws {
    var file = ChromiumSessionFile()
    file.page(0, in: 1, address: "https://early.example/", title: "Early")
    file.change(0, 4, 1)
    file.window(4)

    #expect(
      try ChromiumSessionReader.read(file.data).tabs
        == [.init(address: "https://early.example/", title: "Early")])
  }

  @Test func laterChangesWin() throws {
    var file = ChromiumSessionFile()
    file.window(1)
    file.tab(1, in: 1, at: 0, address: "https://closed.example/")
    file.tab(2, in: 1, at: 1, address: "https://moved.example/", isPinned: true, group: 7)
    file.window(2)
    file.tab(3, in: 2, at: 0, address: "https://gone.example/")
    file.closeTab(1)
    file.closeWindow(2)
    file.change(12, 2, 0)
    file.put(2, in: nil)
    file.page(0, in: 2, address: "https://now.example/", title: "Now")

    #expect(
      try ChromiumSessionReader.read(file.data).tabs
        == [.init(address: "https://now.example/", title: "Now")])
  }

  @Test func popupsAppsAndWindowsWithoutAKindStayOut() throws {
    var file = ChromiumSessionFile()
    for kind: Int32 in 1...4 {
      file.window(kind, kind: kind)
      file.tab(kind, in: kind, at: 0, address: "https://other.example/")
    }
    file.tab(9, in: 9, at: 0, address: "https://unknown.example/")

    #expect(try ChromiumSessionReader.read(file.data).tabs.isEmpty)
  }

  @Test func thePageInFrontIsTheOneThatArrives() throws {
    var file = ChromiumSessionFile()
    file.window(1)
    for tab: Int32 in 1...6 {
      file.tab(tab, in: 1, at: tab, address: "https://p0.example/")
      for page: Int32 in 1...4 {
        file.page(page, in: tab, address: "https://p\(page).example/")
      }
      file.select(page: 2, in: tab)
    }
    file.removePages(in: 2, fromEnd: 2)
    file.removePages(in: 3, fromStart: 2)
    file.removePages(in: 4, at: 1, count: 2)
    file.removePages(in: 5, at: 0, count: 5)
    file.removePages(in: 6, at: -1, count: .max)

    let addresses = try ChromiumSessionReader.read(file.data).tabs.map(\.address)

    #expect(
      addresses == [
        "https://p2.example/", "https://p1.example/", "https://p2.example/",
        "https://p0.example/", "https://p2.example/",
      ])
  }

  @Test func brokenAndUnknownChangesArePassedOver() throws {
    var file = ChromiumSessionFile()
    file.window(1)
    for kind: UInt8 in [0, 2, 5, 6, 7, 9, 11, 12, 16, 17, 24, 25, 27, 99, 255] {
      file.change(kind)
      file.change(kind, 5)
    }
    file.change(6, 0, 5, 0, .max)
    file.change(6, 0, 5, 0, -1)
    file.change(27, 0, 1, 0, 1, 0, 3)
    file.tab(1, in: 1, at: 0, address: "https://good.example/")
    let whole = file.data
    file.tab(2, in: 1, at: 1, address: "https://cut.example/")

    let good = [ForeignTabs.Tab(address: "https://good.example/", title: "")]
    #expect(try ChromiumSessionReader.read(whole).tabs == good)
    #expect(try ChromiumSessionReader.read(whole + Data([200, 0, 6, 1])).tabs == good)
    #expect(try ChromiumSessionReader.read(whole + Data(count: 40)).tabs == good)
    for length in whole.count...file.data.count {
      #expect(try ChromiumSessionReader.read(file.data.prefix(length)).tabs.first == good[0])
    }
  }

  @Test(arguments: [
    Data(), Data("SNSS".utf8), Data("not a session file".utf8),
    ChromiumSessionFile(version: 1).data,
    ChromiumSessionFile(version: 5).data,
  ])
  func encryptedOldAndOtherFilesAreRefused(_ data: Data) {
    #expect(throws: BrowserImport.ImportError.self) { try ChromiumSessionReader.read(data) }
  }

  @Test func aTabWithEndlessPagesStaysSmall() throws {
    var file = ChromiumSessionFile()
    file.window(1)
    file.tab(1, in: 1, at: 0, address: "https://first.example/")
    for page: Int32 in 1...1_500 { file.page(page, in: 1, address: "https://p\(page).example/") }
    file.select(page: 1_400, in: 1)

    #expect(
      try ChromiumSessionReader.read(file.data).tabs.map(\.address) == ["https://p999.example/"])
  }
}
