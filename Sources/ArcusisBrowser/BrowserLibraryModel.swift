// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Observation

struct LibraryKey: Hashable {
  let profileID: UUID
  let section: LibrarySection
}

enum LibraryMutation {
  case bookmark([String: Any])
  case bookmarks([[String: Any]])
  case deleteHistory(String)
  case importHistory(source: BrowserImportSource, rows: [[String: Any]])

  var section: LibrarySection {
    switch self {
    case .bookmark, .bookmarks: .bookmarks
    case .deleteHistory, .importHistory: .history
    }
  }
}

enum LibraryHistoryRows {
  static func parse(profileID: UUID, rows: [[String: Any]]) throws -> [BrowserHistoryEntry] {
    var entries: [BrowserHistoryEntry] = []
    entries.reserveCapacity(rows.count)
    var addresses: Set<String> = []
    addresses.reserveCapacity(rows.count)
    for row in rows {
      let entry = try BrowserHistoryEntry(profileID: profileID, payload: row)
      guard addresses.insert(entry.id).inserted else { throw LibraryDataError.invalidHistory }
      entries.append(entry)
    }
    entries.sort { $0.lastVisit > $1.lastVisit }
    return entries
  }
}

/// The bridge hands over a fresh, immutable Foundation JSON object.
struct BookmarkReply: @unchecked Sendable {
  let payload: [AnyHashable: Any]

  @concurrent func decode(for profile: UUID) async throws -> BookmarkTree {
    guard let object = payload as? [String: Any] else { throw LibraryDataError.invalidBookmarks }
    return try BookmarkTree(profileID: profile, payload: object)
  }
}

@MainActor @Observable
final class BrowserLibraryModel {
  /// The most addresses that the engine lists in one answer.
  static let historyLimit = 5_000

  private(set) var bookmarkRevisions: [UUID: UUID] = [:]
  private(set) var bookmarks: [UUID: BookmarkTree] = [:]
  private(set) var history: [UUID: [BrowserHistoryEntry]] = [:]
  private(set) var notices: [LibraryKey: String] = [:]
  private(set) var watchNotices: [LibraryKey: String] = [:]
  private(set) var loading: Set<LibraryKey> = []
  private(set) var mutating: Set<LibraryKey> = []
  private(set) var historyLimits: [UUID: Int] = [:]
  let historySearch = HistorySearch()
  @ObservationIgnored var onLoad:
    ((LibraryKey, Int, @escaping @MainActor (Result<Any, Error>) -> Void) -> Void)?
  @ObservationIgnored var onMutation:
    ((UUID, LibraryMutation, @escaping @MainActor (String?) -> Void) -> Void)?
  @ObservationIgnored private var generations: [LibraryKey: UUID] = [:]
  @ObservationIgnored private var pendingRefresh: [LibraryKey: Task<Void, Never>] = [:]
  @ObservationIgnored private var dirty: Set<LibraryKey> = []
  @ObservationIgnored private var deferredDirty: Set<LibraryKey> = []

  static func loadFailure(
    _ error: Error, language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    switch error {
    case CocoaError.fileReadTooLarge:
      return BrowserLocalization.string(
        "This bookmark collection is too large to display.", language: language)
    case LibraryDataError.invalidBookmarks:
      return BrowserLocalization.string(
        "The engine returned invalid bookmark data.", language: language)
    case LibraryDataError.invalidHistory:
      return BrowserLocalization.string(
        "The engine returned invalid history data.", language: language)
    default:
      return BrowserLocalization.string(
        "Could not load this Library section. Try again.", language: language)
    }
  }

  static func noRoomForBookmarks(
    language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    PanelsL10n.string(
      "This profile has no room for more bookmarks, so nothing was saved.", language: language)
  }

  func notice(_ profile: UUID, section: LibrarySection) -> String? {
    let key = LibraryKey(profileID: profile, section: section)
    return notices[key] ?? watchNotices[key]
  }

  func refresh(_ profile: UUID, section: LibrarySection) {
    let key = LibraryKey(profileID: profile, section: section)
    guard !mutating.contains(key) else {
      dirty.insert(key)
      return
    }
    pendingRefresh.removeValue(forKey: key)?.cancel()
    dirty.remove(key)
    deferredDirty.remove(key)
    let token = UUID()
    generations[key] = token
    loading.insert(key)
    notices[key] = nil
    if section == .history { historySearch.repeatSearch(in: profile) }
    let limit = historyLimits[profile] ?? 500
    guard let onLoad else {
      loading.remove(key)
      notices[key] = PanelsL10n.string("The browser engine is unavailable.")
      return
    }
    onLoad(key, limit) { [weak self] result in
      guard let self, self.generations[key] == token else { return }
      self.loading.remove(key)
      do {
        let payload = try result.get()
        switch section {
        case .bookmarks:
          self.bookmarks[profile] = try Self.tree(payload, for: profile)
          self.bookmarkRevisions[profile] = token
        case .history:
          guard let rows = payload as? [[String: Any]] else {
            throw LibraryDataError.invalidHistory
          }
          self.history[profile] = try LibraryHistoryRows.parse(profileID: profile, rows: rows)
        }
      } catch { self.notices[key] = Self.loadFailure(error) }
      if self.dirty.remove(key) != nil { self.invalidate(profile, section: section) }
    }
  }

  private static func tree(_ payload: Any, for profile: UUID) throws -> BookmarkTree {
    if let tree = payload as? BookmarkTree, tree.profileID == profile { return tree }
    // Preview and test loaders supply the unencoded object.
    guard let object = payload as? [String: Any] else { throw LibraryDataError.invalidBookmarks }
    return try BookmarkTree(profileID: profile, payload: object)
  }

  /// Asks the engine, because the loaded bookmarks can be older than the last change.
  func currentBookmarks(_ profile: UUID) async throws -> BookmarkTree {
    guard let onLoad else { throw LibraryDataError.invalidBookmarks }
    return try await withCheckedThrowingContinuation { continuation in
      onLoad(LibraryKey(profileID: profile, section: .bookmarks), 0) { answer in
        continuation.resume(
          with: Result {
            try Self.tree(answer.get(), for: profile)
          })
      }
    }
  }

  func invalidate(_ profile: UUID, section: LibrarySection) {
    let key = LibraryKey(profileID: profile, section: section)
    deferredDirty.remove(key)
    if loading.contains(key) || mutating.contains(key) {
      dirty.insert(key)
      return
    }
    guard pendingRefresh[key] == nil else { return }
    pendingRefresh[key] = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
      guard !Task.isCancelled, let self else { return }
      self.pendingRefresh[key] = nil
      self.refresh(profile, section: section)
    }
  }

  /// Marks a section stale without fetching until a surface that displays it opens.
  func markDirty(_ profile: UUID, section: LibrarySection) {
    let key = LibraryKey(profileID: profile, section: section)
    pendingRefresh.removeValue(forKey: key)?.cancel()
    deferredDirty.insert(key)
  }

  func isDirty(_ profile: UUID, section: LibrarySection) -> Bool {
    deferredDirty.contains(LibraryKey(profileID: profile, section: section))
  }

  func refreshIfDirty(_ profile: UUID, section: LibrarySection) {
    let key = LibraryKey(profileID: profile, section: section)
    guard deferredDirty.contains(key) else { return }
    refresh(profile, section: section)
  }

  func serviceFailed(_ profile: UUID, section: LibrarySection, message: String) {
    watchNotices[LibraryKey(profileID: profile, section: section)] = message
  }

  func hasMoreHistory(_ profile: UUID) -> Bool {
    let limit = historyLimits[profile] ?? 500
    return limit < Self.historyLimit && (history[profile]?.count ?? 0) >= limit
  }

  /// A page from the loaded rows or from the current search of the whole history.
  func historyEntry(_ address: String, profile: UUID) -> BrowserHistoryEntry? {
    history[profile]?.first { $0.address == address }
      ?? historySearch.matches(in: profile).first { $0.address == address }
  }

  func loadMoreHistory(_ profile: UUID) {
    let key = LibraryKey(profileID: profile, section: .history)
    guard !loading.contains(key), hasMoreHistory(profile) else { return }
    historyLimits[profile] = min((historyLimits[profile] ?? 500) * 2, Self.historyLimit)
    refresh(profile, section: .history)
  }

  /// How many bookmarks an import would leave out, because the profile cannot take more.
  func bookmarksWithoutRoom(_ items: [BrowserImportItem], profile: UUID) -> Int {
    additions(for: items, profile: profile, otherFolderID: profile).withoutRoom
  }

  private func additions(
    for items: [BrowserImportItem], profile: UUID, otherFolderID: UUID
  ) -> (fitting: [[String: Any]], withoutRoom: Int) {
    let all = BrowserImport.operations(for: items, otherFolderID: otherFolderID)
    var room = BookmarkRoom(in: bookmarks[profile])
    let fitting = room.fitting(all)
    return (fitting, BookmarkRoom.bookmarks(in: all) - BookmarkRoom.bookmarks(in: fitting))
  }

  @discardableResult
  func importBookmarks(
    _ items: [BrowserImportItem], profile: UUID, otherFolderID: UUID,
    completion: @escaping @MainActor (Bool) -> Void
  ) -> Bool {
    let operations = additions(for: items, profile: profile, otherFolderID: otherFolderID).fitting
    guard !operations.isEmpty else { return false }
    return mutate(.bookmarks(operations), profile: profile, completion: completion)
  }

  @discardableResult
  func importBrowserData(
    _ items: [BrowserImportItem], profile: UUID, otherFolderID: UUID,
    completion: @escaping @MainActor (Bool) -> Void
  ) -> Bool {
    guard let source = items.first?.source else { return false }
    var mutations: [LibraryMutation] = []
    let bookmarkOperations = additions(
      for: items, profile: profile, otherFolderID: otherFolderID
    ).fitting
    if !bookmarkOperations.isEmpty { mutations.append(.bookmarks(bookmarkOperations)) }
    mutations += BrowserImport.historyParts(for: items).map {
      .importHistory(source: source, rows: $0)
    }
    guard !mutations.isEmpty else { return false }

    func apply(_ index: Int) {
      guard index < mutations.count else {
        completion(true)
        return
      }
      guard
        mutate(
          mutations[index], profile: profile,
          completion: { succeeded in
            if succeeded { apply(index + 1) } else { completion(false) }
          })
      else {
        completion(false)
        return
      }
    }
    apply(0)
    return true
  }

  @discardableResult
  func mutate(
    _ mutation: LibraryMutation, profile: UUID, completion: @escaping @MainActor (Bool) -> Void
  )
    -> Bool
  {
    let key = LibraryKey(profileID: profile, section: mutation.section)
    guard !mutating.contains(key), let onMutation else { return false }
    if case .bookmark(let change) = mutation, let tree = bookmarks[profile],
      !BookmarkRoom.takes(change, in: tree)
    {
      notices[key] = Self.noRoomForBookmarks()
      return false
    }
    mutating.insert(key)
    pendingRefresh.removeValue(forKey: key)?.cancel()
    dirty.remove(key)
    deferredDirty.remove(key)
    let token = UUID()
    generations[key] = token
    loading.remove(key)
    notices[key] = nil
    onMutation(profile, mutation) { [weak self] error in
      guard let self, self.generations[key] == token else { return }
      self.mutating.remove(key)
      // The pinned bookmark apply endpoint does not emit change events for its own writes.
      self.refresh(profile, section: mutation.section)
      if let error { self.notices[key] = error }
      completion(error == nil)
    }
    return true
  }
}
