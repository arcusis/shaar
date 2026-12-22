// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import Foundation
import Network
import Testing
import WebKit
import os

@testable import ArcusisBrowser

/// Waits for WebKit's own processes to answer.
@MainActor
func waitUntil(
  _ what: Comment, sourceLocation: SourceLocation = #_sourceLocation,
  _ condition: () -> Bool
) async throws {
  try #require(await eventually(condition), what, sourceLocation: sourceLocation)
}

/// One window with a selected tab that WebKit shows. No page is ever in a visible window.
@MainActor
final class WebKitTabFixture {
  let store: BrowserStore
  let runtime: WebKitTestRuntime
  let engine: BrowserEngine
  let profileID: UUID
  let tab: BrowserTab
  let other = BrowserTab(url: URL(string: "https://other.example/")!)

  /// The sites that this fixture's profile opens in WebKit. The real list would load real pages.
  static let webKitSites = ["player.example", "localhost", "127.0.0.1"]

  init(
    _ tab: BrowserTab = BrowserTab(
      url: URL(string: "https://earlier.example/")!, title: "Earlier page"),
    choosesEngine: Bool = true, runtime: WebKitTestRuntime = WebKitTestRuntime(),
    data: WebKitProfileData = WebKitProfileData(),
    playback: WebKitBackgroundPlayback = WebKitBackgroundPlayback()
  ) throws {
    self.tab = tab
    self.runtime = runtime
    let profile = BrowserProfile(name: "WebKit")
    let space = BrowserSpace(
      profileID: profile.id, name: "Test", symbol: "globe", tint: .ocean, tabs: [tab, other],
      selectedTabID: tab.id)
    store = BrowserStore(
      session: try BrowserSession(
        profiles: [profile], spaces: [space], selectedSpaceID: space.id))
    profileID = profile.id
    engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), store: store, lazyPinnedTabs: true,
      webKitTabs: WebKitTabs(
        isEnabled: choosesEngine, stores: Self.temporaryStores(), data: data,
        playback: playback))
    store.library.onLoad = nil
    // A test decides itself when an answer is late. Other tests can hold up the main thread.
    engine.longestArrivalWait = .seconds(60)
    for site in Self.webKitSites {
      store.preferences.choosePageEngine(.webKit, forSite: site, profileID: profileID)
    }
  }

  /// One temporary store per profile, shared like the lasting one.
  private static func temporaryStores() -> WebKitStores {
    var stores: [UUID: WKWebsiteDataStore] = [:]
    return WebKitStores { profileID in
      let store = stores[profileID] ?? .nonPersistent()
      stores[profileID] = store
      return store
    }
  }

  isolated deinit {
    engine.webKitTabs.closeAll()
    engine.suspensionTask?.cancel()
  }

  /// Opens the selected tab in WebKit with authored content instead of a network page.
  @discardableResult
  func open(
    _ html: String = "<title>Player</title><p>one two one</p>",
    at address: String = "https://player.example/"
  ) async throws -> WebKitPage {
    let url = try #require(URL(string: address))
    try #require(engine.webKitTabs.open(tab.id, profileID: profileID, address: url))
    let page = try #require(engine.webKitTabs.page(tab.id))
    try await show(html, at: address, in: page)
    return page
  }

  func show(_ html: String, at address: String, in page: WebKitPage) async throws {
    let url = try #require(URL(string: address))
    let document = engine.pages[page.tabID]?.documentID
    let title = html.firstMatch(of: /<title>(.*?)<\/title>/).map { String($0.1) } ?? ""
    page.view.loadSimulatedRequest(URLRequest(url: url), responseHTML: html)
    try await waitUntil("The page loads") {
      let state = engine.pages[page.tabID]
      // WebKit reports the title a moment after the end of the load.
      return state?.documentID != document && state?.loading == false && page.address == url
        && page.title == title
    }
  }
}

class WebKitTestRuntime: ARCChromiumRuntime {
  nonisolated(unsafe) var opened: [String] = []
  nonisolated(unsafe) var activated: [String] = []
  nonisolated(unsafe) var clearedActiveTab = 0
  nonisolated(unsafe) var savedSettings: [(kind: String, value: String, origin: String)] = []
  nonisolated(unsafe) var downloadsFolder: URL?
  nonisolated(unsafe) var visits: [(row: [String: Any], profileID: String)] = []

  var visitedAddresses: [String] { visits.compactMap { $0.row["u"] as? String } }

  override func importHistoryRows(
    _ rows: [[String: Any]], source: String, profileID: String,
    completion: @escaping @MainActor (Error?) -> Void
  ) {
    visits += rows.map { ($0, profileID) }
    MainActor.assumeIsolated {
      onLibraryChanged?(profileID, "history")
      completion(nil)
    }
  }

  override func quit() {}

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    completion(nil)
  }

  override func openTabID(_ tabID: String, profileID: String, windowID: String, url: String) throws
  {
    opened.append(tabID)
  }

  override func activateTabID(_ tabID: String) { activated.append(tabID) }

  override func clearActiveTab(inWindowID windowID: String) { clearedActiveTab += 1 }

  override func refreshDownloads(forProfileID profileID: String) {}

  override func extensions(forProfileID profileID: String) -> [[String: Any]] { [] }

  override func downloadsDirectory(forProfileID profileID: String) -> URL? { downloadsFolder }

  override func siteSettings(
    forOrigin origin: String, profileID: String,
    completion: @escaping @MainActor ([String: [AnyHashable: Any]]?, Error?) -> Void
  ) {
    MainActor.assumeIsolated { completion([:], nil) }
  }

  override func setSiteSetting(
    _ type: String, value: String, origin: String, profileID: String,
    completion: @escaping @MainActor (Error?) -> Void
  ) {
    savedSettings.append((type, value, origin))
    MainActor.assumeIsolated { completion(nil) }
  }
}

/// Serves one file on this Mac. The first answer stops halfway until the client asks again.
final class LoopbackFileServer: Sendable {
  static let body = Data(repeating: 0x61, count: 4_000_000)
  private let listener: NWListener
  /// The request for `/moved`, which waits for `redirect()`.
  private let moving = OSAllocatedUnfairLock<NWConnection?>(initialState: nil)

  init() throws {
    listener = try NWListener(using: .tcp, on: .any)
    listener.newConnectionHandler = { [moving] connection in
      connection.start(queue: .global())
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
        // A slow site: the connection stays open without an answer.
        let path = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst()
          .first
        guard path?.hasSuffix("/silent") != true else { return }
        if path == "/moved" { return moving.withLock { $0 = connection } }
        Self.answer(String(decoding: data ?? Data(), as: UTF8.self), on: connection)
      }
    }
    listener.start(queue: .global())
  }

  deinit { listener.cancel() }

  @MainActor func url() async throws -> URL {
    try await waitUntil("The server starts") { listener.port?.rawValue ?? 0 != 0 }
    return try #require(URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/file"))
  }

  /// Cannot load, because this server speaks no TLS.
  @MainActor func secureURL() async throws -> URL {
    let address = try await url().absoluteString.replacing("http:", with: "https:")
    return try #require(URL(string: address))
  }

  var wasAskedToMove: Bool { moving.withLock { $0 != nil } }

  /// Sends the request for `/moved` on to `/page`.
  func redirect() {
    let head = "HTTP/1.1 302 Found\r\nLocation: /page\r\nContent-Length: 0\r\n\r\n"
    moving.withLock { $0 }?.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
  }

  private static func answer(_ request: String, on connection: NWConnection) {
    if request.hasPrefix("GET /empty") {
      let empty = Data("HTTP/1.1 204 No Content\r\n\r\n".utf8)
      connection.send(content: empty, completion: .contentProcessed { _ in })
      return
    }
    if request.hasPrefix("GET /page") {
      let page = Data(
        "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nConnection: close\r\n\r\nPage".utf8)
      connection.send(content: page, completion: .contentProcessed { _ in connection.cancel() })
      return
    }
    let start = request.lowercased().components(separatedBy: "range: bytes=").dropFirst().first
      .flatMap { Int($0.prefix { $0.isNumber }) }
    let first = start ?? 0
    let status = start == nil ? "200 OK" : "206 Partial Content"
    let range =
      start == nil ? "" : "Content-Range: bytes \(first)-\(body.count - 1)/\(body.count)\r\n"
    let head = """
      HTTP/1.1 \(status)\r
      Content-Type: application/octet-stream\r
      Content-Disposition: attachment; filename="film.bin"\r
      Content-Length: \(body.count - first)\r
      Accept-Ranges: bytes\r
      ETag: "one"\r
      Last-Modified: Mon, 21 Dec 2026 10:00:00 GMT\r
      \(range)\r

      """
    let sent = start == nil ? body.prefix(body.count / 2) : body.suffix(from: first)
    // `/cut` loses the connection halfway, so the download fails but can continue.
    let isCut = request.hasPrefix("GET /cut") && start == nil
    connection.send(
      content: Data(head.utf8) + sent,
      completion: .contentProcessed { _ in if isCut { connection.cancel() } })
  }
}
