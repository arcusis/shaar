// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

/// Bookmarks and history of another browser, and the profile that they go to.
struct LibraryImportPart {
  let profileID: UUID
  let batch: BrowserImportBatch
}

/// What became of the bookmarks and the history of all profiles together.
struct LibraryImportResult {
  fileprivate var profiles: [LibraryImportProgress]

  /// How many arrived, without folders.
  var bookmarks: Int { profiles.reduce(0) { $0 + $1.receipt.bookmarks } }
  /// How many did not come, because the profile cannot take more. They do not count as failed,
  /// because another try does not help them.
  var bookmarksWithoutRoom: Int { profiles.reduce(0) { $0 + $1.bookmarksWithoutRoom } }
  /// How many pages arrived with their visits.
  var historyPages: Int { profiles.reduce(0) { $0 + $1.pages.count } }
  /// What failed, in whole or in part, in at least one profile, and can be tried again.
  var failed: Set<LibrarySection> { profiles.reduce(into: []) { $0.formUnion($1.missing) } }
}

/// How far the import of one profile has come. What is missing can be tried again.
private struct LibraryImportProgress {
  let part: LibraryImportPart
  /// Nil until the engine said where the bookmarks of the profile begin.
  var additions: [[String: Any]]?
  var bookmarksAreComplete: Bool
  var bookmarksWithoutRoom = 0
  var receipt = BookmarkImportReceipt.nothing
  var historyLeft: ArraySlice<[[String: Any]]>
  var pages: Set<String> = []

  init(_ part: LibraryImportPart) {
    self.part = part
    bookmarksAreComplete = part.batch.items.allSatisfy { $0.kind == .history }
    historyLeft = BrowserImport.historyParts(for: part.batch.items)[...]
  }

  var missing: Set<LibrarySection> {
    var missing: Set<LibrarySection> = []
    if !bookmarksAreComplete { missing.insert(.bookmarks) }
    if !historyLeft.isEmpty { missing.insert(.history) }
    return missing
  }
}

/// Puts bookmarks and history of another browser into profiles, which can be new ones.
@MainActor struct LibraryImport {
  let library: BrowserLibraryModel
  /// The engine only takes data for a profile that it has loaded.
  let loadProfile: @MainActor (UUID) async throws -> Void

  func add(_ parts: [LibraryImportPart]) async -> LibraryImportResult {
    await addWhatIsMissing(in: LibraryImportResult(profiles: parts.map(LibraryImportProgress.init)))
  }

  /// Adds only what did not arrive yet, so nothing comes twice. Bookmarks and history do not depend
  /// on each other, and no profile on another one.
  func addWhatIsMissing(in result: LibraryImportResult) async -> LibraryImportResult {
    var result = result
    for index in result.profiles.indices where !result.profiles[index].missing.isEmpty {
      guard !Task.isCancelled else { break }
      let profileID = result.profiles[index].part.profileID
      guard (try? await loadProfile(profileID)) != nil else { continue }
      guard !Task.isCancelled else { break }
      if !result.profiles[index].bookmarksAreComplete {
        await addBookmarks(&result.profiles[index])
      }
      await addHistory(&result.profiles[index])
    }
    return result
  }

  /// Takes the bookmarks out that are still as they arrived. The history stays.
  func undoBookmarks(of result: LibraryImportResult) async -> Bool {
    var isComplete = true
    for profile in result.profiles where !profile.receipt.isEmpty {
      if !(await undo(profile.receipt, in: profile.part.profileID)) { isComplete = false }
    }
    return isComplete
  }

  private func undo(_ receipt: BookmarkImportReceipt, in profileID: UUID) async -> Bool {
    guard let tree = await bookmarkTree(of: profileID) else { return false }
    let removals = receipt.undoOperations(in: tree)
    return removals.isEmpty ? true : await change(.bookmarks(removals), in: profileID)
  }

  /// The engine stops at the first failure. The bookmarks themselves then say what arrived.
  private func addBookmarks(_ progress: inout LibraryImportProgress) async {
    let part = progress.part
    guard let before = await bookmarkTree(of: part.profileID), !Task.isCancelled else { return }
    let additions =
      progress.additions
      ?? BrowserImport.operations(
        for: part.batch.barFirst, otherFolderID: before.otherID, barID: before.barID)
    progress.additions = additions
    let missing = Self.additions(additions, missingIn: before)
    var room = BookmarkRoom(in: before)
    let fitting = room.fitting(missing)
    progress.bookmarksWithoutRoom =
      BookmarkRoom.bookmarks(in: missing) - BookmarkRoom.bookmarks(in: fitting)
    if !fitting.isEmpty { _ = await change(.bookmarks(fitting), in: part.profileID) }
    // Even a cancelled task must record the bookmarks that the engine accepted.
    guard let after = await bookmarkTree(of: part.profileID) else { return }
    progress.receipt = BookmarkImportReceipt(
      added: Set(additions.compactMap(Self.identity)), tree: after)
    progress.bookmarksAreComplete = Self.additions(fitting, missingIn: after).isEmpty
  }

  private func addHistory(_ progress: inout LibraryImportProgress) async {
    while !Task.isCancelled, let rows = progress.historyLeft.first {
      let mutation = LibraryMutation.importHistory(source: progress.part.batch.source, rows: rows)
      guard await change(mutation, in: progress.part.profileID) else { return }
      progress.historyLeft.removeFirst()
      progress.pages.formUnion(rows.compactMap { $0["u"] as? String })
    }
  }

  private static func additions(_ additions: [[String: Any]], missingIn tree: BookmarkTree)
    -> [[String: Any]]
  {
    let present = Set(tree.items.map(\.id))
    return additions.filter { !(identity($0).map(present.contains) ?? false) }
  }

  private static func identity(_ addition: [String: Any]) -> UUID? {
    (addition["id"] as? String).flatMap(UUID.init)
  }

  private func change(_ mutation: LibraryMutation, in profileID: UUID) async -> Bool {
    await withCheckedContinuation { continuation in
      let accepted = library.mutate(mutation, profile: profileID) {
        continuation.resume(returning: $0)
      }
      if !accepted { continuation.resume(returning: false) }
    }
  }

  private func bookmarkTree(of profileID: UUID) async -> BookmarkTree? {
    guard let onLoad = library.onLoad else { return nil }
    let key = LibraryKey(profileID: profileID, section: .bookmarks)
    return await withCheckedContinuation { continuation in
      onLoad(key, 0) { answer in
        let payload = (try? answer.get()) as? [String: Any]
        continuation.resume(
          returning: payload.flatMap { try? BookmarkTree(profileID: profileID, payload: $0) })
      }
    }
  }
}

extension BrowserImportBatch {
  /// When there is not room for all, the bookmarks bar matters most.
  fileprivate var barFirst: [BrowserImportItem] {
    items.filter(\.isInBar) + items.filter { !$0.isInBar }
  }
}
