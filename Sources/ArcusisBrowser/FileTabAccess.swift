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
          resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
          relativeTo: nil,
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

  /// Resolve before checking readability. Only the resolved URL carries the sandbox extension.
  /// Never substitute the old path for a failed bookmark. Another file may now occupy it.
  func prepare(_ tab: BrowserTab) -> (url: URL, bookmark: Data?)? {
    guard let data = tab.fileBookmark else {
      release(tab.id)
      guard IncomingFileOpenPolicy.readableFileURL(tab.url) != nil else { return nil }
      // A legacy tab has no grant to renew. Only a confirmed navigation can bookmark it.
      return (tab.url, nil)
    }
    guard let resolved = bookmarking.resolve(data), NavigationInput.isLocalFileURL(resolved.url)
    else {
      release(tab.id)
      return nil
    }
    let url = resolved.url
    if scopes[tab.id] != url {
      release(tab.id)
      guard bookmarking.startAccess(url) else { return nil }
      scopes[tab.id] = url
    }
    guard IncomingFileOpenPolicy.readableFileURL(url) != nil else {
      release(tab.id)
      return nil
    }
    // If renewal fails the old bookmark is still usable. Retry on the next restore.
    return (url, resolved.isStale ? bookmark(for: url) ?? data : data)
  }

  func release(_ id: UUID) {
    if let url = scopes.removeValue(forKey: id) { bookmarking.stopAccess(url) }
  }

  func release(keeping liveTabIDs: Set<UUID>) {
    for id in scopes.keys where !liveTabIDs.contains(id) { release(id) }
  }

  func holdsScope(for id: UUID) -> Bool { scopes[id] != nil }

  var heldScopeCount: Int { scopes.count }
}
