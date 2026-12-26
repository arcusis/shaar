// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

/// A bookmark that was resolved to a file, possibly at a new location.
struct ResolvedFileBookmark: Equatable, Sendable {
  let url: URL
  let isStale: Bool
}

/// Creates and resolves security-scoped bookmarks. Injected so tests need no sandbox.
struct FileBookmarking: Sendable {
  let make: @Sendable (URL) -> Data?
  let resolve: @Sendable (Data) -> ResolvedFileBookmark?
  let startAccess: @Sendable (URL) -> Bool
  let stopAccess: @Sendable (URL) -> Void

  static let system = FileBookmarking(
    make: {
      try? $0.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess])
    },
    resolve: { data in
      var isStale = false
      guard
        let url = try? URL(
          resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil,
          bookmarkDataIsStale: &isStale)
      else { return nil }
      return ResolvedFileBookmark(url: url, isStale: isStale)
    },
    startAccess: { $0.startAccessingSecurityScopedResource() },
    stopAccess: { $0.stopAccessingSecurityScopedResource() })
}

/// Keeps the access a local-file tab needs after relaunch. Scope is held per tab and released
/// when the tab leaves the session.
@MainActor
final class FileTabAccess {
  private let bookmarking: FileBookmarking
  private var scopes: [UUID: URL] = [:]
  private var staleTabs: Set<UUID> = []

  init(bookmarking: FileBookmarking = .system) {
    self.bookmarking = bookmarking
  }

  isolated deinit {
    for url in scopes.values { bookmarking.stopAccess(url) }
  }

  /// A bookmark for a file the user just chose; nil for any other URL.
  func bookmark(for url: URL) -> Data? {
    guard NavigationInput.isLocalFileURL(url) else { return nil }
    return bookmarking.make(url)
  }

  /// The URL to load for a tab. A restored file tab resolves its bookmark and opens its scope
  /// first; every other tab loads its own address.
  func launchURL(for tab: BrowserTab) -> URL {
    guard NavigationInput.isLocalFileURL(tab.url), let data = tab.fileBookmark,
      let resolved = bookmarking.resolve(data), NavigationInput.isLocalFileURL(resolved.url)
    else { return tab.url }
    if scopes[tab.id] != resolved.url {
      scopes[tab.id].map(bookmarking.stopAccess)
      scopes[tab.id] = bookmarking.startAccess(resolved.url) ? resolved.url : nil
    }
    if resolved.isStale { staleTabs.insert(tab.id) }
    return resolved.url
  }

  /// True once when the system reported the tab's bookmark as outdated.
  func takeStale(_ tabID: UUID) -> Bool {
    staleTabs.remove(tabID) != nil
  }

  func release(keeping liveTabIDs: Set<UUID>) {
    for (id, url) in scopes where !liveTabIDs.contains(id) {
      bookmarking.stopAccess(url)
      scopes[id] = nil
    }
    staleTabs.formIntersection(liveTabIDs)
  }

  var heldScopeCount: Int { scopes.count }
}
