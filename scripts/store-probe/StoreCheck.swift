// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Foundation
import WebKit

@main @MainActor struct StoreCheck {
  static let fm = FileManager.default
  static func files(_ id: UUID, _ label: String) {
    let key = id.uuidString.lowercased()
    let process = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
    let roots = [
      URL.libraryDirectory.appending(path: "WebKit"), URL.cachesDirectory,
      URL.libraryDirectory.appending(path: "Cookies"),
      URL.libraryDirectory.appending(path: "HTTPStorages"),
    ].map { $0.appending(path: process) }
    var files = 0
    var matches = 0
    for root in roots {
      guard let urls = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
      else { continue }
      for case let url as URL in urls {
        guard url.path.lowercased().contains(key),
          (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        else { continue }
        files += 1
        guard let data = try? Data(contentsOf: url) else {
          print("unreadable")
          continue
        }
        if data.range(of: Data(("sample" + key).utf8)) != nil
          || data.range(of: ("sample" + key).data(using: .utf16LittleEndian)!) != nil
        {
          matches += 1
        }
        if label == "control" || label.hasPrefix("failure") || label == "restart"
          || label == "immediate" || label == "after30"
        {
          print(url.lastPathComponent, data.count)
        }
      }
    }
    print(label, "files", files, "markers", matches)
    fflush(stdout)
  }
  static func seed(_ id: UUID) async throws {
    let store = WebKitStores().store(forProfile: id)
    let cookie = HTTPCookie(properties: [
      .name: "session", .value: "sample" + id.uuidString.lowercased(), .domain: "player.example",
      .path: "/", .expires: Date(timeIntervalSinceNow: 3600),
    ])!
    await store.httpCookieStore.setCookie(cookie)
    let items = await store.httpCookieStore.allCookies()
    precondition(items.count == 1 && items[0].value == cookie.value)
  }
  static func remove(_ id: UUID) async throws {
    for attempt in 1...100 {
      do {
        try await WebKitStores.removeStore(forProfile: id)
        print("attempts", attempt)
        return
      } catch { try await Task.sleep(for: .milliseconds(50)) }
    }
    try await WebKitStores.removeStore(forProfile: id)
    print("attempts", 101)
  }
  static func check(_ id: UUID) async {
    let store = WebKitStores().store(forProfile: id)
    let count = await store.httpCookieStore.allCookies().count
    print("reopen", count)
  }
  static func main() async throws {
    let _ = NSApplication.shared.setActivationPolicy(.prohibited)
    let args = CommandLine.arguments
    let id = UUID(uuidString: args[2])!
    if args[1] == "round" {
      let other = UUID()
      let stores = WebKitStores()
      try await { () async throws in
        let one = stores.store(forProfile: id)
        let two = stores.store(forProfile: other)
        precondition(
          one.isPersistent && two.isPersistent && one.identifier == id && two.identifier == other)
        let cookie = HTTPCookie(properties: [
          .name: "session", .value: "sample" + id.uuidString.lowercased(),
          .domain: "player.example", .path: "/", .expires: Date(timeIntervalSinceNow: 3600),
        ])!
        await one.httpCookieStore.setCookie(cookie)
        let values = await one.httpCookieStore.allCookies()
        let control = await two.httpCookieStore.allCookies()
        precondition(values.map(\.value) == [cookie.value] && control.isEmpty)
      }()
      try await remove(id)
      files(id, "immediate")
      try await remove(other)
      print("listed", await WKWebsiteDataStore.allDataStoreIdentifiers.contains(id))
      let count = await stores.store(forProfile: id).httpCookieStore.allCookies().count
      print("reopen", count)
      if count > 0 {
        files(id, "failure")
        try await Task.sleep(for: .seconds(30))
        files(id, "failure30")
        return
      }
      try await remove(id)
      return
    }
    if args[1] == "seed" {
      try await seed(id)
      try await Task.sleep(for: .seconds(3))
      files(id, "control")
      return
    }
    if args[1] == "remove" {
      files(id, "control")
      try await remove(id)
      files(id, "immediate")
      print("listed", await WKWebsiteDataStore.allDataStoreIdentifiers.contains(id))
      try await Task.sleep(for: .seconds(30))
      files(id, "after30")
      return
    }
    files(id, "restart")
    await check(id)
    try await remove(id)
  }
}
