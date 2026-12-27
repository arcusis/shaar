// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

@Suite
struct FileTabSessionTests {
  private let file = URL(string: "file:///Users/example/Documents/report.html")!
  private let bookmark = Data([0x62, 0x6F, 0x6F, 0x6B])

  @Test func openAcceptsALocalFileAndKeepsItsBookmark() throws {
    var session = BrowserSession.fresh()
    let opened = session.open(file, fileBookmark: bookmark)
    let id = try #require(opened)
    let tab = try #require(session.selectedSpace.tabs.first { $0.id == id })
    #expect(tab.url == file)
    #expect(tab.fileBookmark == bookmark)
    #expect(tab.title == "report.html")
    #expect(session.selectedSpace.selectedTabID == id)
  }

  @Test func rejectedSchemesStayRejected() {
    let rejected = [
      "javascript:alert(1)", "data:text/html,hello", "about:blank", "ftp://example.test/a",
      "mailto:someone@example.test", "custom://host/path",
      "devtools://devtools/bundled/js_app.html",
      "file://remote.example/share/page.html", "file:///Users/example/folder/",
      "file:///Users/example/page.html?x=1", "file:///", "file://user:pw@localhost/page.html",
    ]
    for address in rejected {
      var session = BrowserSession.fresh()
      let before = session.selectedSpace.tabs.count
      let result1 = session.open(URL(string: address)!, fileBookmark: bookmark)
      #expect(result1 == nil, "\(address)")
      #expect(session.selectedSpace.tabs.count == before)
    }
  }

  @Test func webTabsNeverCarryABookmark() throws {
    var session = BrowserSession.fresh()
    let opened = session.open(URL(string: "https://example.test")!, fileBookmark: bookmark)
    let id = try #require(opened)
    #expect(session.selectedSpace.tabs.first { $0.id == id }?.fileBookmark == nil)
  }

  @Test func fileTabRoundTripsThroughTheSessionFile() throws {
    var session = BrowserSession.fresh()
    let opened = session.open(file, fileBookmark: bookmark)
    let id = try #require(opened)
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SessionFile(url: directory.appending(path: "session.json"))

    try store.save(session)
    let restored = try #require(try store.load())

    let tab = try #require(restored.selectedSpace.tabs.first { $0.id == id })
    #expect(tab.url == file)
    #expect(tab.fileBookmark == bookmark)
    #expect(restored == session)
  }

  @Test func decodingDropsABookmarkOnANonFileTab() throws {
    let json =
      #"{"id":"00000000-0000-4000-8000-000000000001","url":"https://example.test","title":"T","isPinned":false,"fileBookmark":"Ym9vaw=="}"#
    let tab = try JSONDecoder().decode(BrowserTab.self, from: Data(json.utf8))
    #expect(tab.fileBookmark == nil)
  }

  @Test func sessionWithAnUnsupportedSchemeTabStillFailsValidation() throws {
    var session = BrowserSession.fresh()
    let opened = session.open(file, fileBookmark: bookmark)
    let id = try #require(opened)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    var json = try #require(String(data: encoder.encode(session), encoding: .utf8))
    json = json.replacingOccurrences(of: file.absoluteString, with: "ftp://example.test/report")
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(BrowserSession.self, from: Data(json.utf8))
    }
    #expect(json.contains("ftp://example.test/report") && id == session.selectedSpace.selectedTabID)
  }

  @Test func navigatingToAnotherFileDropsTheOldBookmark() throws {
    var session = BrowserSession.fresh()
    let opened = session.open(file, fileBookmark: bookmark)
    let id = try #require(opened)
    let other = URL(string: "file:///Users/example/Documents/other.html")!

    let result2 = session.updateTab(id, url: other, title: "")

    #expect(result2)

    let tab = try #require(session.selectedSpace.tabs.first { $0.id == id })
    #expect(tab.url == other)
    #expect(tab.fileBookmark == nil)
    #expect(tab.title == "other.html")
    let result3 = session.setFileBookmark(bookmark, for: id)
    #expect(result3)
    let result4 = session.setFileBookmark(bookmark, for: id)
    #expect(!result4)
  }

  @Test func titleChangeKeepsTheBookmark() throws {
    var session = BrowserSession.fresh()
    let opened = session.open(file, fileBookmark: bookmark)
    let id = try #require(opened)
    let result5 = session.updateTab(id, url: file, title: "Quarterly report")
    #expect(result5)
    #expect(session.selectedSpace.tabs.first { $0.id == id }?.fileBookmark == bookmark)
  }

  @Test func updateTabRejectsFileDirectoriesAndRemoteHosts() throws {
    var session = BrowserSession.fresh()
    let opened = session.open(file, fileBookmark: bookmark)
    let id = try #require(opened)
    let result6 = session.updateTab(id, url: URL(string: "file:///Users/example/")!, title: "x")
    #expect(!result6)
    let result7 = session.updateTab(id, url: URL(string: "file://host.test/a.html")!, title: "x")
    #expect(!result7)
    #expect(session.selectedSpace.tabs.first { $0.id == id }?.url == file)
  }

  @Test func aWebTabCannotNavigateToALocalFile() throws {
    var session = BrowserSession.fresh()
    let opened = session.open(URL(string: "https://example.test")!)
    let id = try #require(opened)
    let changed = session.updateTab(id, url: file, title: "Local")
    #expect(!changed)
    #expect(session.selectedSpace.tabs.first { $0.id == id }?.url.scheme == "https")
  }

  @Test func setFileBookmarkIgnoresWebTabs() throws {
    var session = BrowserSession.fresh()
    let opened = session.open(URL(string: "https://example.test")!)
    let id = try #require(opened)
    let result8 = session.setFileBookmark(bookmark, for: id)
    #expect(!result8)
  }

  @Test func favoritesAndNativePopupsStayWebOnly() throws {
    var session = BrowserSession.fresh()
    let profile = session.selectedSpace.profileID
    let result9 = session.addFavorite(profileID: profile, originalURL: file)
    #expect(result9 == nil)
    let popup = BrowserTab(url: file, fileBookmark: bookmark)
    #expect(
      session.insertNativeTab(popup, profileID: profile, openerID: nil, foreground: true) == nil)
  }

  @Test func closedFileTabReopensWithItsBookmark() throws {
    var session = BrowserSession.fresh()
    let opened = session.open(file, fileBookmark: bookmark)
    let id = try #require(opened)
    session.closeTab(id)
    let closed = try #require(session.closedTabs.first)
    let reopenedID = session.reopenClosedTab(closed.id, in: session.selectedSpaceID)
    let reopened = try #require(reopenedID)
    #expect(session.selectedSpace.tabs.first { $0.id == reopened }?.fileBookmark == bookmark)
    #expect(session.selectedSpace.tabs.first { $0.id == reopened }?.url == file)
  }

  @Test func pinnedFileTabKeepsItsBookmarkInTheWorkspaceCatalog() throws {
    var session = BrowserSession.fresh()
    let opened = session.open(file, fileBookmark: bookmark)
    let id = try #require(opened)
    session.togglePin(id)
    var workspace = try BrowserWorkspace(session: session)
    let first = workspace.windows[0].id
    let second = try workspace.addWindow(from: first)

    let pinned = try #require(workspace.window(second)?.session.selectedSpace.tabs.first)
    #expect(pinned.url == file)
    #expect(pinned.fileBookmark == bookmark)
  }

  @Test func renewingAPinnedBookmarkUpdatesTheCatalogAndWindowsShowingThatFile() throws {
    var session = BrowserSession.fresh()
    let id = session.open(file)!
    session.togglePin(id)
    var workspace = try BrowserWorkspace(session: session)
    let first = workspace.windows[0].id
    let second = try workspace.addWindow()

    session.setFileBookmark(bookmark, for: id)
    try workspace.updateWindow(first, session: session)
    #expect(workspace.catalog.spaces[0].tabs.first?.fileBookmark == bookmark)
    var peer = try #require(workspace.window(second)?.session)
    let pin = try #require(peer.selectedSpace.tabs.first)
    #expect(pin.fileBookmark == bookmark)

    let renewed = Data("renewed".utf8)
    peer.setFileBookmark(renewed, for: pin.id)
    peer.open(URL(string: "https://example.test")!)
    try workspace.updateWindow(second, session: peer)
    #expect(workspace.catalog.spaces[0].tabs.first?.fileBookmark == renewed)
    #expect(workspace.window(first)?.session.selectedSpace.tabs.first?.fileBookmark == renewed)
    let third = try workspace.addWindow()
    #expect(workspace.window(third)?.session.selectedSpace.tabs.first?.fileBookmark == renewed)
    try workspace.validate()
  }

  @Test func navigatingAPinToAnotherFileKeepsBothBookmarksWithTheirOwnURLs() throws {
    var session = BrowserSession.fresh()
    let id = session.open(file, fileBookmark: bookmark)!
    session.togglePin(id)
    var workspace = try BrowserWorkspace(session: session)
    let first = workspace.windows[0].id
    let other = file.deletingLastPathComponent().appending(path: "other.html")
    let otherBookmark = Data("other".utf8)
    session.updateTab(id, url: other, title: "Other")
    session.setFileBookmark(otherBookmark, for: id)
    try workspace.updateWindow(first, session: session)

    let second = try workspace.addWindow()
    var peer = try #require(workspace.window(second)?.session)
    let pin = try #require(peer.selectedSpace.tabs.first)
    #expect(pin.url == file)
    #expect(pin.fileBookmark == bookmark)
    peer.setFileBookmark(Data("renewed".utf8), for: pin.id)
    try workspace.updateWindow(second, session: peer)
    #expect(
      workspace.window(first)?.session.selectedSpace.selectedTab?.fileBookmark == otherBookmark)
    try workspace.validate()
  }

  @Test func transferredFileTabKeepsItsBookmark() throws {
    var source = BrowserSession.fresh()
    var destination = BrowserSession.fresh()
    destination = try BrowserSession(
      profiles: source.profiles, spaces: [source.selectedSpace.emptied()],
      selectedSpaceID: source.selectedSpaceID)
    let opened = source.open(file, fileBookmark: bookmark)
    let id = try #require(opened)
    let space = source.selectedSpaceID

    let result10 = source.transferTab(id, from: space, to: &destination, in: space)

    #expect(result10)

    #expect(destination.selectedSpace.tabs.first { $0.id == id }?.fileBookmark == bookmark)
  }
}

extension BrowserSpace {
  fileprivate func emptied() -> BrowserSpace {
    var space = self
    space.tabs = []
    space.splits = []
    space.selectedTabID = nil
    return space
  }
}
