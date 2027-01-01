// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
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
  private var clickWindow: NSWindow?

  /// The sites that this fixture's profile opens in WebKit. The real list would load real pages.
  static let webKitSites = ["player.example", "localhost", "127.0.0.1"]

  init(
    _ tab: BrowserTab = BrowserTab(
      url: URL(string: "https://earlier.example/")!, title: "Earlier page"),
    choosesEngine: Bool = true, runtime: WebKitTestRuntime = WebKitTestRuntime(),
    data: WebKitProfileData = WebKitProfileData(),
    playback: WebKitBackgroundPlayback = WebKitBackgroundPlayback(),
    protectedVideo: WebKitProtectedVideoWatch = WebKitProtectedVideoWatch(),
    canMute: Bool = WebKitPrivateInterface.canMute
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
        playback: playback, protectedVideo: protectedVideo, canMute: canMute))
    store.library.onLoad = nil
    // A test decides itself when an answer is late. Other tests can hold up the main thread.
    engine.longestArrivalWait = .seconds(60)
    for site in Self.webKitSites {
      store.preferences.choosePageEngine(.webKit, forSite: site, profileID: profileID)
    }
  }

  /// One temporary store per profile, shared like the lasting one.
  static func temporaryStores() -> WebKitStores {
    var stores: [UUID: WKWebsiteDataStore] = [:]
    return WebKitStores { profileID in
      let store = stores[profileID] ?? .nonPersistent()
      stores[profileID] = store
      return store
    }
  }

  isolated deinit {
    clickWindow?.contentView = nil
    clickWindow?.close()
    clickWindow = nil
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
      // WebKit reports the title a moment after the end of the load. A page can add to it at once.
      return state?.documentID != document && state?.loading == false && page.address == url
        && (page.title == title || page.title.hasPrefix(title + " "))
    }
  }
}

/// Gives each profile a lasting store with something in it.
@MainActor
func saveWebKitCookies(forProfiles profiles: [UUID]) async throws {
  let stores = WebKitStores()
  for id in profiles {
    let cookie = HTTPCookie(properties: [
      .name: "session", .value: "1", .domain: "player.example", .path: "/",
      .expires: Date(timeIntervalSinceNow: 3_600),
    ])
    await stores.store(forProfile: id).httpCookieStore.setCookie(try #require(cookie))
  }
}

/// WebKit lets go of a store a moment after its last use, so this tries again.
@MainActor
func removeDeletedWebKitStores(
  noting preferences: BrowserPreferencesStore, profileExists: (UUID) -> Bool
) async throws {
  for _ in 0..<100 where !preferences.webKit.storesToRemove.isEmpty {
    await WebKitProfileData().removeDeletedStores(noting: preferences, profileExists: profileExists)
    try await Task.sleep(for: .milliseconds(50))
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
  /// Requests for `/silent`, held open without an answer until the server stops.
  private let silent = OSAllocatedUnfairLock<[NWConnection]>(initialState: [])

  init() throws {
    listener = try NWListener(using: .tcp, on: .any)
    listener.newConnectionHandler = { [moving, silent] connection in
      connection.start(queue: .global())
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
        // A slow site: the connection stays open without an answer.
        let path = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst()
          .first
        if path?.hasSuffix("/silent") == true {
          return silent.withLock { $0.append(connection) }
        }
        if path == "/moved" { return moving.withLock { $0 = connection } }
        Self.answer(String(decoding: data ?? Data(), as: UTF8.self), on: connection)
      }
    }
    listener.start(queue: .global())
  }

  deinit {
    listener.cancel()
    for connection in silent.withLock({ $0 }) { connection.cancel() }
  }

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

extension WebKitTabFixture {
  struct UnacknowledgedClick: Error, CustomStringConvertible {
    let description = "WebKit did not acknowledge the link click after three attempts."
  }

  /// Clicks a link in the page with real mouse events, because WebKit reports the modifier keys and
  /// the button of no others. The script can change the link first. The window of the page never comes on the screen.
  func click(
    linkTo address: URL, in page: WebKitPage, with flags: NSEvent.ModifierFlags = [],
    middle: Bool = false, after script: String = ""
  ) async throws {
    let link = "<a href='\(address.absoluteString)' style='position:fixed;inset:0'>Link</a>"
    let frame = NSRect(x: 0, y: 0, width: 400, height: 300)
    // Allocate the backing window device (`defer: false`) so `windowNumber` is valid for
    // synthetic NSEvents, while never ordering the window onto the screen.
    let window = NSWindow(
      contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    page.view.frame = frame
    window.contentView = page.view
    window.layoutIfNeeded()
    page.view.layoutSubtreeIfNeeded()
    clickWindow = window
    let linksURL = "https://player.example/links"
    try await show("<title>Links</title>\(link)", at: linksURL, in: page)
    let clickEvent = middle ? "auxclick" : "click"
    // The page has to be laid out before it can find the link under the pointer.
    let ready =
      try await page.view.callAsyncJavaScript(
        """
        \(script);
        window.__shaarLinkClicks = 0;
        const link = document.querySelector('a');
        if (link) {
          link.addEventListener('\(clickEvent)', () => { window.__shaarLinkClicks += 1; });
        }
        const deadline = performance.now() + 15000;
        while (performance.now() < deadline) {
          if (document.elementFromPoint(200, 150)?.closest('a')) return true;
          await new Promise(done => setTimeout(done, 20));
        }
        return Boolean(document.elementFromPoint(200, 150)?.closest('a'));
        """,
        contentWorld: .page) as? Bool
    try #require(ready == true, "The link never became hit-testable at (200, 150)")
    // Synchronize the UIProcess/WebContent compositing pipeline before dispatching mouse events.
    let snapshotConfig = WKSnapshotConfiguration()
    snapshotConfig.rect = frame
    _ = try? await page.view.takeSnapshot(configuration: snapshotConfig)

    let initialWebKitTabCount = engine.webKitTabs.ids.count
    let initialChromiumTabCount = runtime.opened.count
    let point = NSPoint(x: 200, y: 150)
    for attempt in 1...3 {
      try await sendSyntheticClick(
        in: page.view, windowNumber: window.windowNumber, at: point, flags: flags, middle: middle,
        eventNumberBase: attempt * 2)
      let delivered = await waitForClickReaction(
        in: page, linksURL: linksURL, initialWebKitTabCount: initialWebKitTabCount,
        initialChromiumTabCount: initialChromiumTabCount, timeout: .seconds(2))
      if delivered { return }
    }
    throw UnacknowledgedClick()
  }

  private func sendSyntheticClick(
    in view: WKWebView, windowNumber: Int, at point: NSPoint,
    flags: NSEvent.ModifierFlags, middle: Bool, eventNumberBase: Int
  ) async throws {
    if middle {
      view.otherMouseDown(with: try Self.middleButton(.otherMouseDown, at: point, flags))
      try await Task.sleep(for: .milliseconds(20))
      view.otherMouseUp(with: try Self.middleButton(.otherMouseUp, at: point, flags))
      return
    }
    let down = try #require(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: point, modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
        context: nil, eventNumber: eventNumberBase, clickCount: 1, pressure: 1))
    view.mouseDown(with: down)
    try await Task.sleep(for: .milliseconds(20))
    let up = try #require(
      NSEvent.mouseEvent(
        with: .leftMouseUp, location: point, modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
        context: nil, eventNumber: eventNumberBase + 1, clickCount: 1, pressure: 1))
    view.mouseUp(with: up)
  }

  /// Waits briefly for WebKit to acknowledge the synthetic click via DOM click delivery,
  /// in-page navigation, or opening a new tab. Returns `false` only when zero reaction occurred.
  private func waitForClickReaction(
    in page: WebKitPage, linksURL: String, initialWebKitTabCount: Int,
    initialChromiumTabCount: Int, timeout: Duration
  ) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline && !Task.isCancelled {
      if engine.webKitTabs.ids.count != initialWebKitTabCount
        || runtime.opened.count != initialChromiumTabCount
        || page.view.url?.absoluteString != linksURL
        || page.address.absoluteString != linksURL
        || engine.pages[page.tabID]?.loading == true
      {
        return true
      }
      if let clicks = try? await page.view.evaluateJavaScript("window.__shaarLinkClicks || 0")
        as? Int, clicks > 0
      {
        return true
      }
      try? await Task.sleep(for: .milliseconds(25))
    }
    return false
  }

  /// Only a system event knows its button. Without a window it counts from the top of the screen.
  private static func middleButton(
    _ type: CGEventType, at point: NSPoint, _ flags: NSEvent.ModifierFlags
  ) throws -> NSEvent {
    func event(at place: CGPoint) throws -> NSEvent {
      let event = try #require(
        CGEvent(
          mouseEventSource: nil, mouseType: type, mouseCursorPosition: place, mouseButton: .center))
      event.flags = CGEventFlags(rawValue: UInt64(flags.rawValue))
      return try #require(NSEvent(cgEvent: event))
    }
    let height = try event(at: .zero).locationInWindow.y
    return try event(at: CGPoint(x: point.x, y: height - point.y))
  }
}
