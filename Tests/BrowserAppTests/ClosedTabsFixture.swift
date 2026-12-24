// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@testable import ArcusisBrowser

extension BrowserWorkspaceStore {
  /// One window with a closed tab for each age. The address of a tab ends with its age.
  static func withClosedTabs(ofDaysAgo ages: [Int], in folder: URL) throws
    -> (workspace: BrowserWorkspaceStore, archive: ClosedTabArchive)
  {
    // The archive makes the folder too, but in the background.
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let archive = ClosedTabArchive(url: folder.appending(path: "closed-tabs.sqlite"))
    let workspace = try BrowserWorkspaceStore(closedTabArchive: archive)
    let store = try #require(workspace.stores.values.first)
    for age in ages {
      store.perform(.open(try #require(URL(string: "https://example.com/\(age)"))))
      store.nativeTabClosed(try #require(store.session.selectedSpace.selectedTabID))
      let closed = try #require(store.session.closedTabs.last)
      archive.record(closed, at: Date(timeIntervalSinceNow: -Double(age) * 86_400))
    }
    return (workspace, archive)
  }
}

extension ClosedTabArchive {
  /// The last part of each address, the last closed first.
  func pages() async throws -> [String] {
    try await tabs().map(\.closed.tab.url.lastPathComponent)
  }
}
