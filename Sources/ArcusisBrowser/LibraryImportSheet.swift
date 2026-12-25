// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// What was found in the file or folder that the person chose, or why nothing came of it. It is one
/// value, so the sheet never shows without it.
struct LibraryImportOffer: Identifiable {
  let id = UUID()
  let source: BrowserImportSource
  let items: [BrowserImportItem]
  let warnings: [BrowserImportWarning]
  let error: String?

  init(_ batch: BrowserImportBatch, language: BrowserLanguage = .currentLaunchLanguage) {
    source = batch.source
    items = batch.items
    warnings = batch.warnings
    error =
      batch.bookmarks.isEmpty && batch.history.isEmpty
      ? BrowserLocalization.string(
        "No bookmarks or history were found there. Choose the folder of a profile or a file with bookmarks.",
        table: "Panels", language: language) : nil
  }

  init(failure: String, source: BrowserImportSource) {
    self.source = source
    items = []
    warnings = []
    error = failure
  }
}

/// Shows the offer and imports it. What changes while it is open, such as the bookmarks of the
/// profile that are still loading, it reads itself.
struct LibraryImportSheet: View {
  let store: BrowserStore
  let profileID: UUID
  let offer: LibraryImportOffer
  let close: () -> Void

  private var tree: BookmarkTree? { store.library.bookmarks[profileID] }

  private var canImport: Bool {
    let bookmarks = LibraryKey(profileID: profileID, section: .bookmarks)
    let history = LibraryKey(profileID: profileID, section: .history)
    return LibraryPanel.canImportPreview(
      items: offer.items, hasBookmarkTree: tree != nil,
      busy: !store.library.mutating.isDisjoint(with: [bookmarks, history]),
      loading: store.library.loading.contains(bookmarks))
  }

  var body: some View {
    BrowserImportPreviewView(
      items: offer.items, warnings: offer.warnings,
      bookmarksWithoutRoom: store.library.bookmarksWithoutRoom(offer.items, profile: profileID),
      source: offer.source, profileName: store.profileName, error: offer.error,
      canImport: canImport, onCancel: close, onImport: bringIn)
  }

  private func bringIn() {
    guard store.session.selectedSpace.profileID == profileID, canImport else { return }
    store.library.importBrowserData(
      offer.items, profile: profileID, otherFolderID: tree?.otherID ?? UUID(),
      completion: { if $0 { close() } })
  }
}
