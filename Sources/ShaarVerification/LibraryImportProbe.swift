// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation

@testable import ArcusisBrowser

/// Exercises a collection larger than the original engine listing limits.
@MainActor struct LibraryImportProbe {
  private struct Failure: LocalizedError {
    let errorDescription: String?
  }

  let library: BrowserLibraryModel
  let runtime: ARCChromiumRuntime

  func run(in profileID: UUID, bookmarks: Int = 12_000) async throws -> [String] {
    let step = LibraryImport(library: library) { try await load($0) }
    let before = try await tree(of: profileID)
    let batch = Self.batch(of: bookmarks)
    var room = BookmarkRoom(in: before)
    let operations = BrowserImport.operations(
      for: batch.items.filter(\.isInBar) + batch.items.filter { !$0.isInBar },
      otherFolderID: before.otherID, barID: before.barID)
    let expected = BookmarkRoom.bookmarks(in: room.fitting(operations))
    let start = ContinuousClock.now

    let result = await step.add([
      LibraryImportPart(profileID: profileID, batch: batch)
    ])
    let added = start.duration(to: .now)
    let filled = try await tree(of: profileID)
    try expect(
      result.failed.isEmpty && result.bookmarks + result.bookmarksWithoutRoom == bookmarks,
      "the import step adds every bookmark that has room")
    let present = Set(filled.items.map(\.id))
    try expect(
      result.bookmarks == expected && before.items.allSatisfy { present.contains($0.id) },
      "the bookmarks from before stay in the list of the engine")
    let inBar = filled.items.filter {
      !$0.isFolder && filled.contains(filled.barID, inPathTo: $0.id)
    }
    let inBarBefore = before.items.filter {
      !$0.isFolder && before.contains(before.barID, inPathTo: $0.id)
    }
    try expect(
      inBar.count - inBarBefore.count == bookmarks / 2,
      "bookmarks of the bar arrive in the bookmarks bar")

    let again = await step.addWhatIsMissing(in: result)
    let same = try await tree(of: profileID)
    try expect(
      again.failed.isEmpty && same.items.count == filled.items.count,
      "a second try adds nothing twice")

    let undoStart = ContinuousClock.now
    let undone = await step.undoBookmarks(of: again)
    let removed = undoStart.duration(to: .now)
    let after = try await tree(of: profileID)
    try expect(
      undone && after.items.map(\.id) == before.items.map(\.id),
      "Undo leaves the bookmarks as they were before")
    print("libraryImportProbe: \(result.bookmarks) bookmarks in \(added), out in \(removed)")
    return [
      "import step stops before the limit, keeps the bar, adds nothing twice and undoes itself"
    ]
  }

  /// Ten folders. Every second bookmark was in the bar.
  private static func batch(of bookmarks: Int) -> BrowserImportBatch {
    BrowserImportBatch(
      source: .chrome,
      items: (0..<bookmarks).map {
        BrowserImportItem(
          title: "Page \($0)", address: "https://import.example.test/\($0)",
          folderComponents: ["Folder \($0 % 10)"], isInBar: $0.isMultiple(of: 2))
      })
  }

  private func load(_ profileID: UUID) async throws {
    let _: Void = try await withCheckedThrowingContinuation { continuation in
      runtime.loadProfileID(profileID.uuidString) { error in
        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
      }
    }
  }

  private func tree(of profileID: UUID) async throws -> BookmarkTree {
    try await library.currentBookmarks(profileID)
  }

  private func expect(_ condition: Bool, _ label: String) throws {
    guard condition else { throw Failure(errorDescription: "Import step: \(label)") }
  }
}
