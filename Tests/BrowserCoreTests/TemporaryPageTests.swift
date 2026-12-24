// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

@Suite
struct TemporaryPageTests {
  private static let pages = [
    URL(string: "blob:https://shop.example/550e8400-e29b-41d4-a716-446655440000")!,
    URL(string: "view-source:https://shop.example/orders?page=2")!,
  ]

  @Test(arguments: [
    "blob:https://shop.example/550e8400-e29b-41d4-a716-446655440000",
    "blob:http://localhost:3000/550e8400-e29b-41d4-a716-446655440000#page=2",
    "blob:http://[::1]:8080/550e8400-e29b-41d4-a716-446655440000",
  ])
  func blobPagesFromWebOriginsAreAccepted(address: String) throws {
    #expect(NavigationInput.isWebBlobURL(try #require(URL(string: address))))
  }

  @Test(arguments: [
    "blob:null/550e8400-e29b-41d4-a716-446655440000",
    "blob:file:///Users/example/page.html",
    "blob:chrome://settings",
    "blob:chrome-extension://abcdefghijklmnop/page.html",
    "blob:blob:https://shop.example/550e8400",
    "blob:data:text/html,hello",
    "blob:https://user:password@shop.example/550e8400",
    "https://shop.example/blob:https://shop.example/550e8400",
  ])
  func otherBlobAddressesAreRejected(address: String) throws {
    let url = try #require(URL(string: address))
    #expect(!NavigationInput.isWebBlobURL(url))
  }

  @Test(arguments: [
    ("view-source:https://shop.example/orders?page=2", "https://shop.example/orders?page=2"),
    ("view-source:http://localhost:3000/100%25#top", "http://localhost:3000/100%25#top"),
    ("view-source:http://[::1]:8080/", "http://[::1]:8080/"),
  ])
  func sourcePageNamesItsWebsite(address: String, website: String) throws {
    let url = try #require(URL(string: address))
    #expect(NavigationInput.websiteOfSourcePage(url) == URL(string: website))
    #expect(NavigationInput.isTemporaryPageURL(url) && !NavigationInput.isWebBlobURL(url))
  }

  @Test(arguments: [
    "view-source:", "view-source:file:///Users/example/page.html", "view-source:chrome://settings",
    "view-source:chrome-extension://abcdefghijklmnop/page.html",
    "view-source:view-source:https://shop.example/", "view-source:data:text/html,hello",
    "view-source:https://user:password@shop.example/", "https://shop.example/",
  ])
  func otherSourceAddressesAreRejected(address: String) throws {
    #expect(!NavigationInput.isTemporaryPageURL(try #require(URL(string: address))))
  }

  @Test(arguments: pages)
  func temporaryAddressesCannotBeTyped(page: URL) {
    #expect(NavigationInput.destination(for: page.absoluteString) == nil)
  }

  @Test(arguments: pages)
  func anOpenTabFollowsItsPageToATemporaryAddress(page: URL) throws {
    var session = BrowserSession.fresh()
    let opened = BrowserTab(url: URL(string: "about:blank")!)
    session.insertNativeTab(
      opened, profileID: session.selectedSpace.profileID, openerID: nil, foreground: true)

    let followed = session.updateTab(opened.id, url: page, title: "Receipt")
    #expect(followed)
    #expect(session.page(forTabID: opened.id)?.tab.url == page)
    session.updateTab(opened.id, url: URL(string: "blob:null/550e8400")!, title: "")
    #expect(session.page(forTabID: opened.id)?.tab.url == page)
    try session.validate()
  }

  @Test(arguments: pages)
  func aPinKeepsAnAddressThatCanLoadAgain(page: URL) throws {
    var (session, web, temporary) = try session(showing: page)
    session.togglePin(temporary)
    #expect(session.page(forTabID: temporary)?.tab.isPinned == false)

    session.togglePin(web)
    session.updateTab(web, url: page, title: "Receipt")
    #expect(session.page(forTabID: web)?.tab.url.host() == "shop.example")
    try session.validate()
  }

  @Test(arguments: pages)
  func aClosedTemporaryPageCannotBeReopened(page: URL) throws {
    var (session, _, temporary) = try session(showing: page)
    session.closeTab(temporary)
    #expect(session.page(forTabID: temporary) == nil)
    #expect(session.closedTabs.isEmpty)
  }

  @Test(arguments: pages)
  func sessionFileLeavesOutTemporaryPages(page: URL) throws {
    let (session, web, _) = try session(showing: page)
    try withTemporaryDirectory { directory in
      let file = SessionFile(url: directory.appending(path: "session.json"))
      try file.save(session)
      let saved = try #require(try file.load())
      #expect(saved.selectedSpace.tabs.map(\.id) == [web])
      #expect(saved.selectedSpace.selectedTabID == web)
      #expect(saved.closedTabs.isEmpty)
    }
  }

  @Test(arguments: pages)
  func workspaceFileAndItsBackupsLeaveOutTemporaryPages(page: URL) throws {
    let (session, web, temporary) = try session(showing: page)
    let workspace = try BrowserWorkspace(session: session)
    #expect(workspace.windows[0].session.page(forTabID: temporary) != nil)
    try withTemporaryDirectory { directory in
      let saving = workspaceFile(in: directory.appending(path: "saved"))
      try saving.save(workspace)
      let saved = try #require(try saving.load())
      #expect(saved.windows[0].session.selectedSpace.tabs.map(\.id) == [web])

      let closing = workspaceFile(in: directory.appending(path: "closed"))
      closing.saveRollingBackupNow(workspace)
      for file in [saving, closing] {
        let backup = try file.loadBackup(at: try #require(file.listBackups().first).url)
        #expect(backup.windows[0].session.selectedSpace.tabs.map(\.id) == [web])
      }
    }
  }

  private func session(
    showing url: URL
  ) throws -> (BrowserSession, web: UUID, temporary: UUID) {
    var session = BrowserSession.fresh()
    let opened = session.open(URL(string: "https://shop.example/orders")!)
    let web = try #require(opened)
    let page = BrowserTab(url: url)
    let space = session.insertNativeTab(
      page, profileID: session.selectedSpace.profileID, openerID: web, foreground: true)
    try #require(space != nil)
    return (session, web, page.id)
  }

  private func workspaceFile(in directory: URL) -> WorkspaceFile {
    WorkspaceFile(
      url: directory.appending(path: "workspace.json"),
      legacySessionURL: directory.appending(path: "session.json"))
  }

  private func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory)
  }
}
