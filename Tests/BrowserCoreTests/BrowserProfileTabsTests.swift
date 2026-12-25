// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

struct BrowserProfileTabsTests {
  @Test(arguments: [BrowserImportSource.chrome, .edge, .brave])
  func theNewestSessionWithWebPagesCounts(_ source: BrowserImportSource) throws {
    let folder = try ProfileFixture()
    try folder.write(session("https://oldest.example/"), to: "Sessions/Session_100")
    try folder.write(session("https://newer.example/"), to: "Sessions/Session_9000")
    try folder.write(session("chrome://newtab/"), to: "Sessions/Session_10000")
    try folder.write(session("https://tabs.example/"), to: "Sessions/Tabs_20000")
    try folder.write(session("https://name.example/"), to: "Sessions/Session_last")
    try folder.write(ChromiumSessionFile(version: 5).data, to: "Sessions/Session_30000")

    #expect(
      BrowserProfileTabs.read(profileAt: folder.url, source: source)?.tabs.map(\.address)
        == ["https://newer.example/"])
  }

  @Test func withoutAReadableSessionThePinnedTabsOfTheSettingsArrive() throws {
    let folder = try ProfileFixture()
    #expect(BrowserProfileTabs.read(profileAt: folder.url, source: .chrome) == nil)

    try folder.write(Data(#"{"pinned_tabs":[]}"#.utf8), to: "Preferences")
    #expect(BrowserProfileTabs.read(profileAt: folder.url, source: .chrome) == nil)

    let settings = #"{"pinned_tabs":[{"url":"https://mail.example/"},{"id":4},"text"]}"#
    try folder.write(Data(settings.utf8), to: "Preferences")
    #expect(
      BrowserProfileTabs.read(profileAt: folder.url, source: .chrome)?.tabs
        == [.init(address: "https://mail.example/", isPinned: true)])

    try folder.write(session("chrome://newtab/"), to: "Sessions/Session_1")
    #expect(BrowserProfileTabs.read(profileAt: folder.url, source: .chrome) == ForeignTabs())
  }

  @Test func firefoxFilesAreTakenInTheirOrder() throws {
    let folder = try ProfileFixture()
    func write(_ name: String, to path: String) throws {
      let json = #"{"windows":[{"tabs":[{"entries":[{"url":"https://\#(name).example/"}]}]}]}"#
      try folder.write(packedSession(json), to: path)
    }
    func address() -> String?? {
      BrowserProfileTabs.read(profileAt: folder.url, source: .firefox)?.tabs.first?.address
    }

    #expect(address() == nil)
    try write("previous", to: "sessionstore-backups/previous.jsonlz4")
    #expect(address() == "https://previous.example/")
    try write("running", to: "sessionstore-backups/recovery.jsonlz4")
    #expect(address() == "https://running.example/")
    try write("quit", to: "sessionstore.jsonlz4")
    #expect(address() == "https://quit.example/")
    try folder.write(Data("damaged".utf8), to: "sessionstore.jsonlz4")
    #expect(address() == "https://running.example/")
  }

  @Test(arguments: [BrowserImportSource.arc, .safari])
  func othersHaveNoSuchFiles(_ source: BrowserImportSource) throws {
    #expect(BrowserProfileTabs.read(profileAt: try ProfileFixture().url, source: source) == nil)
  }

  private func session(_ address: String) -> Data {
    var file = ChromiumSessionFile()
    file.window(1)
    file.tab(1, in: 1, at: 0, address: address)
    return file.data
  }
}
