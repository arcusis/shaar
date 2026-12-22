// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

@Suite
struct BlobTabTests {
  private let blob = URL(string: "blob:https://shop.example/550e8400-e29b-41d4-a716-446655440000")!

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

  @Test func blobAddressesCannotBeTyped() {
    #expect(NavigationInput.destination(for: blob.absoluteString) == nil)
  }

  @Test func anOpenTabFollowsItsPageToABlobAddress() throws {
    var session = BrowserSession.fresh()
    let opened = BrowserTab(url: URL(string: "about:blank")!)
    session.insertNativeTab(
      opened, profileID: session.selectedSpace.profileID, openerID: nil, foreground: true)

    let followed = session.updateTab(opened.id, url: blob, title: "Receipt")
    #expect(followed)
    #expect(session.page(forTabID: opened.id)?.tab.url == blob)
    session.updateTab(opened.id, url: URL(string: "blob:null/550e8400")!, title: "")
    #expect(session.page(forTabID: opened.id)?.tab.url == blob)
    try session.validate()
  }

  @Test func aPinKeepsAnAddressThatCanLoadAgain() throws {
    var (session, web, blobTab) = try sessionShowingABlobPage()
    session.togglePin(blobTab)
    #expect(session.page(forTabID: blobTab)?.tab.isPinned == false)

    session.togglePin(web)
    session.updateTab(web, url: blob, title: "Receipt")
    #expect(session.page(forTabID: web)?.tab.url.host() == "shop.example")
    try session.validate()
  }

  @Test func aClosedBlobTabCannotBeReopened() throws {
    var (session, _, blobTab) = try sessionShowingABlobPage()
    session.closeTab(blobTab)
    #expect(session.page(forTabID: blobTab) == nil)
    #expect(session.closedTabs.isEmpty)
  }

  @Test func sessionFileLeavesOutBlobTabs() throws {
    let (session, web, _) = try sessionShowingABlobPage()
    try withTemporaryDirectory { directory in
      let file = SessionFile(url: directory.appending(path: "session.json"))
      try file.save(session)
      let saved = try #require(try file.load())
      #expect(saved.selectedSpace.tabs.map(\.id) == [web])
      #expect(saved.selectedSpace.selectedTabID == web)
      #expect(saved.closedTabs.isEmpty)
    }
  }

  @Test func workspaceFileAndItsBackupsLeaveOutBlobTabs() throws {
    let (session, web, blobTab) = try sessionShowingABlobPage()
    let workspace = try BrowserWorkspace(session: session)
    #expect(workspace.windows[0].session.page(forTabID: blobTab) != nil)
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

  private func sessionShowingABlobPage() throws -> (BrowserSession, web: UUID, blob: UUID) {
    var session = BrowserSession.fresh()
    let opened = session.open(URL(string: "https://shop.example/orders")!)
    let web = try #require(opened)
    let page = BrowserTab(url: blob)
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
