// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct BrowserServicesTests {
  @Test func openAcceptsOneWebURLFromTheServicePasteboard() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let url = try #require(URL(string: "https://example.test/p?q=a%20b"))
    board.setString(" \n\(url)\t", forType: .string)
    #expect(BrowserServiceRequest.openURL(from: board) == .open(url))
    board.clearContents()
    board.setString(url.absoluteString, forType: .URL)
    #expect(BrowserServiceRequest.openURL(from: board) == .open(url))
    for invalid in [
      "", "   ", "not a URL", "about:blank", "shaar://history", "file:///tmp/file",
      "javascript:alert(1)", "https://user@example.test/", "https://example.test:0",
      "https://example.test:", "https://example.test:9999999999999999999999",
      "https://host%40example.test", "https://example.test/a\u{202E}b",
      "https://example.test/a\u{0}b", "https://a.example/\nhttps://b.example/",
      "https://example.test/" + String(repeating: "x", count: IncomingURLPolicy.maximumLength),
    ] {
      board.clearContents()
      board.setString(invalid, forType: .string)
      #expect(BrowserServiceRequest.openURL(from: board) == nil)
    }
  }

  @Test func filesAndMultipleItemsAreRejected() {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let item = NSPasteboardItem()
    item.setString("https://example.test/", forType: .string)
    item.setString("file:///tmp/page.html", forType: .fileURL)
    board.writeObjects([item])
    #expect(BrowserServiceRequest.openURL(from: board) == nil)
    #expect(BrowserServiceRequest.searchText(from: board) == nil)
    board.clearContents()
    board.writeObjects(["https://first.example" as NSString, "https://second.example" as NSString])
    #expect(BrowserServiceRequest.openURL(from: board) == nil)
    #expect(BrowserServiceRequest.searchText(from: board) == nil)
  }

  @Test func searchNormalizesTextAndNeverNavigatesToTheSelection() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    for invalid in [
      "", " \n\t ", "one\u{0}two", "ab\u{202E}cd", String(repeating: "א", count: 2049),
    ] {
      board.clearContents()
      board.setString(invalid, forType: .string)
      #expect(BrowserServiceRequest.searchText(from: board) == nil)
    }
    board.clearContents()
    board.setString("  שלום\n\t C++ & a=b#test ", forType: .string)
    let request = try #require(BrowserServiceRequest.searchText(from: board))
    #expect(request == .search("שלום C++ & a=b#test"))
    let url = try #require(request.destination(using: .startpage))
    #expect(url.host() == "www.startpage.com")
    #expect(url.absoluteString.contains("C%2B%2B"))
    #expect(
      URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems == [
        URLQueryItem(name: "query", value: "שלום C++ & a=b#test")
      ])
    board.clearContents()
    board.setString("https://example.test/", forType: .string)
    let search = try #require(BrowserServiceRequest.searchText(from: board))
    #expect(search.destination(using: .duckDuckGo)?.host() == "duckduckgo.com")
  }

  @Test func providerRegistersRoutesAndRestoresWithoutTakingFocus() throws {
    let application = NSApplication.shared
    let previous = application.servicesProvider as AnyObject?
    let keyWindow = application.keyWindow
    let runtime = PageWindowRuntime()
    let host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: try BrowserWorkspaceStore(),
      presentation: .hiddenProbe, usesPrimaryWindow: false)
    defer {
      host.detach()
      for window in runtime.created { window.close() }
    }
    host.installApplicationDelegate(on: application)
    let provider = try #require(application.servicesProvider as? BrowserServicesProvider)
    #expect(provider.responds(to: NSSelectorFromString("openURLInShaar:userData:error:")))
    #expect(provider.responds(to: NSSelectorFromString("searchWithShaar:userData:error:")))
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    var error: NSString?
    board.setString("http://example.test/", forType: .string)
    provider.openURLInShaar(board, userData: nil, error: &error)
    #expect(error == nil)
    try host.restore()
    let store = try #require(host.contexts.values.first?.store)
    #expect(!store.isPrivate)
    #expect(store.session.selectedPage?.tab.url.absoluteString == "http://example.test/")
    store.preferences.setSearchEngine(.brave, for: store.session.selectedSpace.profileID)
    provider.searchWithShaar(board, userData: nil, error: &error)
    #expect(error == nil)
    #expect(store.session.selectedPage?.tab.url.host() == "search.brave.com")
    #expect(host.miniWindows.isEmpty && host.privateWindowOwners.isEmpty)
    board.clearContents()
    board.setString("not an address", forType: .string)
    provider.openURLInShaar(board, userData: nil, error: &error)
    #expect(error != nil)
    #expect(store.session.selectedPage?.tab.url.host() == "search.brave.com")
    host.detach()
    #expect(application.servicesProvider as AnyObject? === previous)
    #expect(application.keyWindow === keyWindow)
  }
}
