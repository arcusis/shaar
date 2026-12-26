// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

/// What became of the bookmarks and the history of all profiles.
struct BrowserImportDelivery: Equatable {
  var bookmarks = 0
  var historyPages = 0
  /// Bookmarks beyond what the engine lists for a profile. They are not lost, but trying again
  /// cannot help them.
  var bookmarksWithoutRoom = 0
  /// What is missing, in whole or in part.
  var failed: Set<LibrarySection> = []
}

/// Bookmarks and history go through the engine, after the Spaces are there.
@MainActor
protocol BrowserImportLibrary {
  func add(_ parts: [(profileID: UUID, batch: BrowserImportBatch)]) async -> BrowserImportDelivery
  /// Tries only what failed. Nothing comes twice.
  func addWhatIsMissing() async -> BrowserImportDelivery
  /// Takes the bookmarks out that are still as they arrived. The history stays.
  func undoBookmarks() async -> Bool
}

/// The real one: `LibraryImport` with the result of the import that is on the screen.
@MainActor
final class EngineBrowserImportLibrary: BrowserImportLibrary {
  private let step: LibraryImport
  private var result: LibraryImportResult?

  init(_ step: LibraryImport) { self.step = step }

  func add(_ parts: [(profileID: UUID, batch: BrowserImportBatch)]) async -> BrowserImportDelivery {
    let result = await step.add(
      parts.map { LibraryImportPart(profileID: $0.profileID, batch: $0.batch) })
    return keep(result)
  }

  func addWhatIsMissing() async -> BrowserImportDelivery {
    guard let result else { return BrowserImportDelivery() }
    return keep(await step.addWhatIsMissing(in: result))
  }

  func undoBookmarks() async -> Bool {
    guard let result else { return true }
    return await step.undoBookmarks(of: result)
  }

  private func keep(_ result: LibraryImportResult) -> BrowserImportDelivery {
    self.result = result
    return BrowserImportDelivery(
      bookmarks: result.bookmarks, historyPages: result.historyPages,
      bookmarksWithoutRoom: result.bookmarksWithoutRoom, failed: result.failed)
  }
}
