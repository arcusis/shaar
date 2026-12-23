// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
import WebKit

@testable import ArcusisBrowser

@Suite(.serialized) @MainActor
struct WebKitStoresTests {
  private func cookie(_ value: String) throws -> HTTPCookie {
    try #require(
      HTTPCookie(properties: [
        .name: "session", .value: value, .domain: "player.example", .path: "/",
        .expires: Date(timeIntervalSinceNow: 3_600),
      ]))
  }

  @Test func eachProfileHasItsOwnLastingStoreThatCanBeRemoved() async throws {
    let stores = WebKitStores()
    let first = UUID()
    let second = UUID()
    try await { () async throws in
      let one = stores.store(forProfile: first)
      let two = stores.store(forProfile: second)
      #expect(one.isPersistent && two.isPersistent)
      #expect(one.identifier == first && two.identifier == second)
      await one.httpCookieStore.setCookie(try cookie("one"))
      #expect(await one.httpCookieStore.allCookies().map(\.value) == ["one"])
      #expect(await two.httpCookieStore.allCookies().isEmpty)
    }()
    try await remove(first)
    try await remove(second)
    #expect(await !WKWebsiteDataStore.allDataStoreIdentifiers.contains(first))
    #expect(await stores.store(forProfile: first).httpCookieStore.allCookies().isEmpty)
    try await remove(first)
  }

  /// WebKit lets go of a closed store a moment after its last use.
  private func remove(_ profileID: UUID) async throws {
    for _ in 0..<100 {
      do { return try await WebKitStores.removeStore(forProfile: profileID) } catch {
        try await Task.sleep(for: .milliseconds(50))
      }
    }
    try await WebKitStores.removeStore(forProfile: profileID)
  }

  @Test func aPrivateWindowSharesOneStore() async throws {
    let stores = WebKitStores()
    let store = stores.privateStore(forWindow: "one")
    #expect(!store.isPersistent)
    #expect(store.identifier == nil)
    #expect(stores.privateStore(forWindow: "one") === store)
    #expect(stores.privateStore(forWindow: "two") !== store)
    await store.httpCookieStore.setCookie(try cookie("private"))
    #expect(await stores.privateStore(forWindow: "two").httpCookieStore.allCookies().isEmpty)
    stores.endPrivateWindow("one")
    #expect(stores.privateStore(forWindow: "one") !== store)
    #expect(await stores.privateStore(forWindow: "one").httpCookieStore.allCookies().isEmpty)
  }

  /// The profile's page proves that the search finds what WebKit writes.
  @Test func aPrivatePageLeavesNothingOnDisk() async throws {
    let start = Date()
    let stores = WebKitStores()
    let profileID = UUID()
    let saved = "saved\(UUID().uuidString.prefix(8))"
    let secret = "secret\(UUID().uuidString.prefix(8))"
    try await { () async throws in
      let privatePage = try await page(in: stores.privateStore(forWindow: "one"), storing: secret)
      let profilePage = try await page(in: stores.store(forProfile: profileID), storing: saved)
      defer {
        privatePage.close()
        profilePage.close()
      }
      var written = false
      for _ in 0..<100 where !written {
        try await Task.sleep(for: .milliseconds(100))
        written = await Self.isOnDisk(saved, since: start)
      }
      #expect(written)
      #expect(await !Self.isOnDisk(secret, since: start))
    }()
    try await remove(profileID)
    #expect(await !Self.isOnDisk(saved, since: start))
    #expect(await !Self.isOnDisk(secret, since: start))
  }

  private func page(in store: WKWebsiteDataStore, storing text: String) async throws -> WebKitPage {
    let address = try #require(URL(string: "https://player.example/"))
    let page = WebKitPage(
      tabID: UUID(), profileID: UUID(), address: address,
      configuration: WebKitPageSetup.configuration(store: store, secureConnectionsOnly: true))
    page.view.loadSimulatedRequest(
      URLRequest(url: address), responseHTML: "<script>localStorage.film = '\(text)'</script>")
    try await waitUntil("The page loads") { !page.view.isLoading }
    let stored = try await page.view.evaluateJavaScript("localStorage.film") as? String
    #expect(stored == text)
    return page
  }

  /// Looks through what WebKit wrote for this process since the test began.
  @concurrent private nonisolated static func isOnDisk(
    _ text: String, since start: Date
  ) async -> Bool {
    let process = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
    let folders = [URL.libraryDirectory.appending(path: "WebKit"), .cachesDirectory].map {
      $0.appending(path: process)
    }
    let patterns = [text.data(using: .utf8), text.data(using: .utf16LittleEndian)].compactMap(
      \.self)
    return folders.flatMap { recentFiles(in: $0, since: start) }.contains { file in
      guard let content = try? Data(contentsOf: file) else { return false }
      return patterns.contains { content.range(of: $0) != nil }
    }
  }

  private nonisolated static func recentFiles(in folder: URL, since start: Date) -> [URL] {
    let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
    let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys))
    return (files?.compactMap { $0 as? URL } ?? []).filter { file in
      let values = try? file.resourceValues(forKeys: keys)
      return values?.isRegularFile == true
        && values?.contentModificationDate ?? .distantPast >= start
    }
  }
}
