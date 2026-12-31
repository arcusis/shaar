// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct BrowserLibraryTests {
  @Test func unexpectedLoadErrorsUseHebrewRecoveryCopy() {
    let expected = "לא ניתן לטעון את החלק הזה בספרייה. כדאי לנסות שוב."
    #expect(
      BrowserLibraryModel.loadFailure(
        NSError(domain: "Library", code: 7), language: .hebrew) == expected)
    #expect(
      BrowserLibraryModel.loadFailure(
        LibraryDataError.invalidBookmarks, language: .hebrew)
        == "מנוע הדפדפן החזיר נתוני סימנייה לא תקינים.")
  }

  @Test func runtimeLoadFailureShowsLocalizedLibraryRecoveryNotice() {
    let model = BrowserLibraryModel()
    let profile = UUID()
    let failure = NSError(
      domain: "LibraryRefreshTest", code: 1,
      userInfo: [NSLocalizedDescriptionKey: "Raw bookmark read error."])
    model.onLoad = { _, _, done in done(.failure(failure)) }

    model.refresh(profile, section: .bookmarks)

    #expect(model.notice(profile, section: .bookmarks) == BrowserLibraryModel.loadFailure(failure))
    #expect(model.notice(profile, section: .bookmarks) != "Raw bookmark read error.")
  }

  @Test func bookmarkAndHistorySearchFindsTitlesWithoutTypingAccents() {
    #expect(LibraryPanelSearch.matches("Résumé https://example.test", query: "resume"))
    #expect(LibraryPanelSearch.matches("Café https://example.test", query: "cafe"))
    #expect(!LibraryPanelSearch.matches("Café https://example.test", query: "resume"))
  }

  @Test func bookmarkSearchKeepsPreviousRowsWhileTypingNextLetterOnSameRevision() async throws {
    let profile = UUID()
    let revision1 = UUID()
    let revision2 = UUID()
    let bookmarkTree = try BookmarkTree(
      profileID: profile,
      payload: [
        "bar": [
          "id": UUID().uuidString, "k": "f", "t": "Bookmarks bar",
          "c": [
            ["id": UUID().uuidString, "k": "u", "t": "Zebra", "u": "https://example.test/1"],
            ["id": UUID().uuidString, "k": "u", "t": "Zoo", "u": "https://example.test/2"],
            ["id": UUID().uuidString, "k": "u", "t": "Beta", "u": "https://example.test/3"],
          ],
        ],
        "other": ["id": UUID().uuidString, "k": "f", "t": "Other bookmarks", "c": []],
      ])

    var state = LibraryBookmarkSearchState()
    let firstLetter = LibraryBookmarkSearch(revision: revision1, query: "z")
    #expect(state.isLoading(for: firstLetter, hasTree: true))
    #expect(state.rows(for: firstLetter) == nil)

    let firstRows = await LibraryPanelSearch.search(bookmarkTree.items, query: firstLetter.query)
    state.record(firstRows, for: firstLetter)
    #expect(!state.isLoading(for: firstLetter, hasTree: true))
    #expect(state.rows(for: firstLetter)?.map(\.title) == ["Zebra", "Zoo"])

    // Typing a second letter keeps the previous results visible until the second answer arrives.
    let secondLetter = LibraryBookmarkSearch(revision: revision1, query: "zo")
    #expect(!state.isLoading(for: secondLetter, hasTree: true))
    #expect(state.rows(for: secondLetter)?.map(\.title) == ["Zebra", "Zoo"])

    let secondRows = await LibraryPanelSearch.search(bookmarkTree.items, query: secondLetter.query)
    state.record(secondRows, for: secondLetter)
    #expect(!state.isLoading(for: secondLetter, hasTree: true))
    #expect(state.rows(for: secondLetter)?.map(\.title) == ["Zoo"])

    // A new bookmark revision invalidates previous search results and shows the loading wheel.
    let newRevision = LibraryBookmarkSearch(revision: revision2, query: "zo")
    #expect(state.isLoading(for: newRevision, hasTree: true))
    #expect(state.rows(for: newRevision) == nil)
  }

  @Test func aLargeCollectionCanBeListedSearchedEditedAndExported() async throws {
    let profile = UUID()
    func folder(_ title: String, _ children: [[String: Any]]) -> [String: Any] {
      ["id": UUID().uuidString, "k": "f", "t": title, "c": children]
    }
    let folders = (0..<100).map { group in
      folder(
        "Group \(group)",
        (0..<500).map { index in
          let number = group * 500 + index
          return [
            "id": UUID().uuidString, "k": "u", "t": "Page \(number)",
            "u": "https://example.test/\(number)",
          ]
        })
    }
    let reply = BookmarkReply(payload: [
      "maxTreeNodes": 100_000, "maxTreeBytes": 32 << 20,
      "bar": folder("Bar", [folder("Top", folders)]), "other": folder("Other", []),
    ])
    let tree = try await reply.decode(for: profile)
    let rows = LibraryPanelSearch.bookmarkRows(items: tree.items, collapsed: [], query: "")
    #expect(rows.count == 50_103)
    let found = await LibraryPanelSearch.search(rows, query: "Page 49999")
    #expect(found.count == 1)
    let last = try #require(found.first)
    #expect(last.address == "https://example.test/49999")
    #expect(
      BookmarkRoom.takes(["op": "update", "id": last.id.uuidString, "t": "Longer title"], in: tree))
    var room = BookmarkRoom(in: tree)
    #expect(
      room.fitting(Array(repeating: ["t": "More", "u": "https://example.test/"], count: 12_000))
        .count == 12_000)
    let file = await Task.detached { BookmarkFile(tree) }.value
    #expect(file.leftOutCount == 0)
    #expect(file.html.contains("https://example.test/49999"))
  }

  @Test func anOversizeTreeHasASpecificMessage() {
    let model = BrowserLibraryModel()
    let profile = UUID()
    model.onLoad = { _, _, done in done(.failure(CocoaError(.fileReadTooLarge))) }
    model.refresh(profile, section: .bookmarks)
    #expect(
      model.notice(profile, section: .bookmarks)
        == BrowserLocalization.string("This bookmark collection is too large to display."))
    #expect(model.bookmarks[profile] == nil)
  }

  @Test func libraryBookmarkFilterReuseFocusedBenchmark() throws {
    let profileID = UUID()
    let children = (0..<10_000).map { index in
      [
        "id": UUID().uuidString, "k": "u", "t": "Needle page \(index)",
        "u": "https://example.test/page-\(index)",
      ] as [String: Any]
    }
    let tree = try BookmarkTree(
      profileID: profileID,
      payload: [
        "bar": ["id": UUID().uuidString, "k": "f", "t": "Bookmarks Bar", "c": children],
        "other": ["id": UUID().uuidString, "k": "f", "t": "Other Bookmarks", "c": []],
      ])
    let items = tree.items

    let beforeStart = ContinuousClock.now
    var beforeCount = 0
    for _ in 0..<10 {
      beforeCount +=
        items.filter {
          LibraryPanelSearch.matches("\($0.title) \($0.address ?? "") \($0.path)", query: "Needle")
        }.count
      beforeCount +=
        items.filter {
          LibraryPanelSearch.matches("\($0.title) \($0.address ?? "") \($0.path)", query: "Needle")
        }.count
    }
    let before = beforeStart.duration(to: .now)

    let afterStart = ContinuousClock.now
    var afterCount = 0
    for _ in 0..<10 {
      let filtered = items.filter {
        LibraryPanelSearch.matches("\($0.title) \($0.address ?? "") \($0.path)", query: "Needle")
      }
      afterCount += filtered.count * 2
    }
    let after = afterStart.duration(to: .now)
    print("libraryBookmarkFilterReuseFocusedBenchmark: before=\(before), after=\(after)")
    #expect(beforeCount == afterCount && afterCount == 200_000)
  }

  @Test func libraryHistoryFilterReuseFocusedBenchmark() throws {
    let profileID = UUID()
    let entries = try (0..<10_000).map { index in
      try BrowserHistoryEntry(
        profileID: profileID,
        payload: [
          "u": "https://example.test/page-\(index)", "t": "Needle page \(index)", "n": 1,
          "v": [1_000.0 + Double(index)],
        ])
    }

    let beforeStart = ContinuousClock.now
    var beforeCount = 0
    for _ in 0..<10 {
      beforeCount += LibraryPanelSearch.history(entries, query: "Needle").count
      beforeCount += LibraryPanelSearch.history(entries, query: "Needle").count
    }
    let before = beforeStart.duration(to: .now)

    let afterStart = ContinuousClock.now
    var afterCount = 0
    for _ in 0..<10 {
      let filtered = LibraryPanelSearch.history(entries, query: "Needle")
      afterCount += filtered.count * 2
    }
    let after = afterStart.duration(to: .now)
    print("libraryHistoryFilterReuseFocusedBenchmark: before=\(before), after=\(after)")
    #expect(beforeCount == afterCount && afterCount == 200_000)
  }

  @Test func newerReadsWinAndMalformedRepliesKeepLastGoodProfileSnapshot() throws {
    let model = BrowserLibraryModel()
    let a = UUID()
    let b = UUID()
    var replies: [@MainActor (Result<Any, Error>) -> Void] = []
    model.onLoad = { _, _, done in replies.append(done) }
    model.refresh(a, section: .bookmarks)
    model.refresh(a, section: .bookmarks)
    replies[1](.success(tree(title: "New")))
    replies[0](.success(tree(title: "Old")))
    #expect(model.bookmarks[a]?.items.contains { $0.title == "New" } == true)
    model.refresh(b, section: .bookmarks)
    replies[2](.failure(LibraryDataError.invalidBookmarks))
    #expect(
      model.notice(b, section: .bookmarks) != nil && model.notice(a, section: .bookmarks) == nil)
    let before = model.bookmarks[a]
    model.refresh(a, section: .bookmarks)
    replies[3](.success(["bar": "bad"]))
    #expect(model.bookmarks[a] == before && model.notice(a, section: .bookmarks) != nil)
  }

  @Test func writesRejectOldReadsAndRefreshExplicitlyAfterNativeAcknowledgement() throws {
    let model = BrowserLibraryModel()
    let profile = UUID()
    var reads: [@MainActor (Result<Any, Error>) -> Void] = []
    var writes: [@MainActor (String?) -> Void] = []
    model.onLoad = { _, _, done in reads.append(done) }
    model.onMutation = { _, _, done in writes.append(done) }
    model.refresh(profile, section: .bookmarks)
    let accepted = model.mutate(.bookmark(["op": "remove"]), profile: profile) { _ in }
    #expect(accepted)
    #expect(!model.mutate(.bookmark([:]), profile: profile) { _ in })
    reads[0](.success(tree(title: "Stale")))
    #expect(model.bookmarks[profile] == nil)
    writes[0](nil)
    #expect(reads.count == 2)
    reads[1](.success(tree(title: "Confirmed")))
    #expect(model.bookmarks[profile]?.items.contains { $0.title == "Confirmed" } == true)
  }

  @Test func duplicateMutationReplyDoesNotRefreshOrCompleteTwice() {
    let model = BrowserLibraryModel()
    let profile = UUID()
    var writeReply: (@MainActor (String?) -> Void)?
    var refreshCount = 0
    var completionCount = 0
    model.onMutation = { _, _, done in writeReply = done }
    model.onLoad = { _, _, done in
      refreshCount += 1
      done(.success(tree(title: "Saved")))
    }

    let accepted = model.mutate(.bookmark(["op": "remove"]), profile: profile) { succeeded in
      #expect(succeeded)
      completionCount += 1
    }
    #expect(accepted)
    writeReply?(nil)
    writeReply?(nil)

    #expect(refreshCount == 1)
    #expect(completionCount == 1)
  }

  @Test func importedBookmarkBatchRefreshesOnlyAfterEveryOperationIsAcknowledged() {
    let model = BrowserLibraryModel()
    let profile = UUID()
    let rootID = UUID()
    let items = [
      BrowserImportItem(title: "Imported", address: "https://import.example", folder: "Work")
    ]
    var applied: [[String: Any]] = []
    var refreshed = false
    model.onMutation = { owner, mutation, done in
      #expect(owner == profile)
      if case .bookmarks(let batch) = mutation { applied = batch }
      done(nil)
    }
    model.onLoad = { _, _, done in
      refreshed = true
      done(.success(tree(title: "Imported")))
    }
    var completed: Bool?
    let accepted = model.importBookmarks(items, profile: profile, otherFolderID: rootID) {
      completed = $0
    }
    #expect(accepted && completed == true && refreshed && applied.count == 2)
    #expect(applied[0]["parent"] as? String == rootID.uuidString.lowercased())
    #expect(model.bookmarks[profile]?.items.contains { $0.title == "Imported" } == true)
    #expect(!model.importBookmarks([], profile: profile, otherFolderID: rootID) { _ in })
  }

  @Test(.timeLimit(.minutes(1)))
  func eventsDuringReadCoalesceIntoFollowupAndWatchErrorsRemainProfileBound() async throws {
    let model = BrowserLibraryModel()
    let profile = UUID()
    var replies: [@MainActor (Result<Any, Error>) -> Void] = []
    let (reads, continuation) = AsyncStream<Int>.makeStream()
    defer { continuation.finish() }
    var events = reads.makeAsyncIterator()
    model.onLoad = { _, _, done in
      replies.append(done)
      continuation.yield(replies.count)
    }
    model.refresh(profile, section: .bookmarks)
    let initialRead = await events.next()
    try #require(initialRead == 1)
    for _ in 0..<20 { model.invalidate(profile, section: .bookmarks) }
    #expect(replies.count == 1)
    replies[0](.success(tree(title: "First")))
    let followupRead = await events.next()
    try #require(followupRead == 2)
    try #require(replies.count == 2)
    model.serviceFailed(profile, section: .bookmarks, message: "Updates unavailable")
    replies[1](.success(tree(title: "Updated")))
    #expect(model.notice(profile, section: .bookmarks) == "Updates unavailable")
    #expect(model.notice(UUID(), section: .bookmarks) == nil)
  }

  @Test(.timeLimit(.minutes(1)))
  func invalidationCanScheduleAnotherRefreshAfterDebounceCompletes() async throws {
    let model = BrowserLibraryModel()
    let profile = UUID()
    let (reads, continuation) = AsyncStream<Int>.makeStream()
    defer { continuation.finish() }
    var events = reads.makeAsyncIterator()
    model.onLoad = { _, _, done in
      continuation.yield(1)
      done(.success(tree(title: "Loaded")))
    }

    model.invalidate(profile, section: .bookmarks)
    try #require(await events.next() == 1)
    model.invalidate(profile, section: .bookmarks)
    try #require(await events.next() == 1)
  }

  @Test func historyLoadMoreUsesLargerBoundAndNeverDuplicatesRows() throws {
    let model = BrowserLibraryModel()
    let profile = UUID()
    var requested: [Int] = []
    model.onLoad = { key, limit, done in
      #expect(key.profileID == profile && key.section == .history)
      requested.append(limit)
      done(
        .success(
          (0..<limit).map { index in
            [
              "u": "https://example.com/\(index)", "t": "Page \(index)", "n": 1,
              "v": [1000 + index],
            ] as [String: Any]
          }))
    }
    model.refresh(profile, section: .history)
    #expect(model.hasMoreHistory(profile))
    model.loadMoreHistory(profile)
    #expect(requested == [500, 1000] && model.history[profile]?.count == 1000)
    model.onLoad = { _, _, done in
      done(
        .success([
          ["u": "https://example.com", "t": "Duplicate", "n": 1, "v": [1000]],
          ["u": "https://example.com", "t": "Duplicate", "n": 1, "v": [2000]],
        ]))
    }
    model.refresh(profile, section: .history)
    #expect(
      model.history[profile]?.count == 1000 && model.notice(profile, section: .history) != nil)
  }

  @Test func libraryHistoryRefreshFocusedBenchmark() {
    let model = BrowserLibraryModel()
    let profile = UUID()
    let rows = (0..<5_000).map { index in
      [
        "u": "https://history.example/page-\(index)", "t": "History page \(index)",
        "n": 1, "v": [NSNumber(value: 1_700_000_000_000 + index * 1_000)],
      ] as [String: Any]
    }
    model.onLoad = { _, _, done in done(.success(rows)) }

    let start = ContinuousClock.now
    for _ in 0..<10 { model.refresh(profile, section: .history) }
    print("libraryHistoryRefreshFocusedBenchmark: \(start.duration(to: .now))")
    #expect(model.history[profile]?.count == rows.count)
    #expect(model.history[profile]?.first?.address == "https://history.example/page-4999")
  }

  @Test func staleLibraryActionsCannotCrossProfilesOrReplaceConsent() throws {
    let store = BrowserStore()
    let a = store.session.selectedSpace.profileID
    let id = UUID()
    store.library.onLoad = { _, _, done in done(.success(tree(title: "Alpha", id: id))) }
    store.library.refresh(a, section: .bookmarks)
    store.showLibrary(.bookmarks)
    store.cycleSpace(by: 1)
    #expect(store.sheet == nil)
    let before = store.session
    store.perform(.bookmark(profile: a, id: id))
    #expect(store.session == before)
    #expect(!store.moveBookmark(id, profileID: a, to: UUID()))
    #expect(!store.deleteBookmark(id, profileID: a))
    store.perform(.space(store.session.spaces[0].id))
    store.perform(.open(URL(string: "https://example.com")!))
    let page = store.session.selectedSpace.selectedTab!
    let consent = try #require(
      WebsitePermissionRequest(
        id: "library-media", profileID: a, tabID: page.id,
        pageURL: page.url, requestingOrigin: page.url, kinds: [.camera]))
    #expect(store.requestWebsitePermission(consent))
    store.showLibrary(.history)
    store.bookmarkCurrentPage()
    #expect(store.sheet?.id == "permission-library-media")
    #expect(!store.deleteBookmark(id, profileID: a) && !store.openBookmark(id, profileID: a))
  }

  @Test func sharedSpacesUseSameLibraryButOpenIntoTheirCurrentSpace() throws {
    let store = BrowserStore()
    let id = UUID()
    let profile = store.session.selectedSpace.profileID
    store.library.onLoad = { _, _, done in done(.success(tree(title: "Shared", id: id))) }
    store.library.refresh(profile, section: .bookmarks)
    #expect(store.createSpace(name: "Shared", sharingProfile: profile, tint: .ocean))
    let space = store.session.selectedSpaceID
    #expect(store.openBookmark(id, profileID: profile))
    #expect(
      store.session.selectedSpaceID == space
        && store.session.selectedSpace.selectedTab?.url.host() == "example.com")
    #expect(store.session.spaces[0].tabs.isEmpty)
  }

  @Test func bookmarkSaveUsesStableIDAndLateSuccessCannotDismissAnotherProfileSheet() throws {
    let store = BrowserStore()
    let profile = store.session.selectedSpace.profileID
    store.library.onLoad = { _, _, done in done(.success(tree(title: "Existing"))) }
    store.library.refresh(profile, section: .bookmarks)
    var callbacks: [@MainActor (String?) -> Void] = []
    var operations: [[String: Any]] = []
    store.library.onMutation = { owner, mutation, done in
      #expect(owner == profile)
      if case .bookmark(let operation) = mutation { operations.append(operation) }
      callbacks.append(done)
    }
    let route = BookmarkEditorRoute(
      profileID: profile,
      mode: .newBookmark(parent: nil, title: "New", address: "https://new.example.com"))
    store.showBookmarkEditor(route)
    #expect(!store.saveBookmark(route, title: "Bad", address: "javascript:alert(1)", parentID: nil))
    #expect(
      store.saveBookmark(route, title: "New", address: "https://new.example.com", parentID: nil))
    #expect(operations.first?["id"] as? String == route.id.uuidString.lowercased())
    store.cycleSpace(by: 1)
    store.showRecentlyClosed()
    let other = store.sheet?.id
    callbacks[0](nil)
    #expect(store.sheet?.id == other)
    #expect(
      !store.saveBookmark(route, title: "Stale", address: "https://new.example.com", parentID: nil))
  }
}

extension BrowserLibraryTests {
  @Test func bookmarkingABookmarkedPageEditsTheExistingBookmark() {
    let store = BrowserStore()
    let profile = store.session.selectedSpace.profileID
    let id = UUID()
    store.library.onLoad = { _, _, done in done(.success(tree(title: "Example", id: id))) }
    store.library.refresh(profile, section: .bookmarks)
    var operations: [[String: Any]] = []
    store.library.onMutation = { _, mutation, done in
      if case .bookmark(let operation) = mutation { operations.append(operation) }
      done(nil)
    }
    store.perform(.open(URL(string: "https://example.com")!))
    store.bookmarkCurrentPage()
    guard case .bookmarkEditor(let route) = store.sheet else {
      Issue.record("Expected the bookmark editor")
      return
    }
    #expect(route.itemID == id)
    #expect(!store.saveBookmark(route, title: "Renamed", address: "not a url", parentID: nil))
    #expect(
      store.saveBookmark(
        route, title: " Renamed ", address: "https://example.com/new", parentID: nil))
    #expect(operations.first?["op"] as? String == "update")
    #expect(operations.first?["t"] as? String == "Renamed")
    #expect(operations.first?["u"] as? String == "https://example.com/new")
    #expect(store.sheet == nil)
  }

  @Test func deletingTheEditedBookmarkClosesItsEditor() throws {
    let store = BrowserStore()
    let profile = store.session.selectedSpace.profileID
    let id = UUID()
    store.library.onLoad = { _, _, done in done(.success(tree(title: "Example", id: id))) }
    store.library.refresh(profile, section: .bookmarks)
    var removed: [String] = []
    store.library.onMutation = { _, mutation, done in
      if case .bookmark(let operation) = mutation, operation["op"] as? String == "remove" {
        removed.append(operation["id"] as? String ?? "")
      }
      done(nil)
    }
    store.showBookmarkEditor(BookmarkEditorRoute(profileID: profile, mode: .edit(id)))
    #expect(store.deleteBookmark(id, profileID: profile))
    #expect(removed == [id.uuidString.lowercased()])
    #expect(store.sheet == nil)
    let bar = try #require(store.library.bookmarks[profile]?.barID)
    #expect(!store.deleteBookmark(bar, profileID: profile))
  }

  @Test func bookmarksMoveOnlyIntoFoldersAndPermanentFoldersStayPut() throws {
    let store = BrowserStore()
    let profile = store.session.selectedSpace.profileID
    let id = UUID()
    store.library.onLoad = { _, _, done in done(.success(tree(title: "Example", id: id))) }
    store.library.refresh(profile, section: .bookmarks)
    var moves: [String] = []
    store.library.onMutation = { _, mutation, done in
      if case .bookmark(let operation) = mutation {
        moves.append(operation["parent"] as? String ?? "")
      }
      done(nil)
    }
    let other = try #require(store.library.bookmarks[profile]?.otherID)
    #expect(!store.moveBookmark(id, profileID: profile, to: id))
    #expect(!store.moveBookmark(other, profileID: profile, to: other))
    #expect(store.moveBookmark(id, profileID: profile, to: other))
    #expect(moves == [other.uuidString.lowercased()])
  }

  @Test func historyEntriesOpenInTheCurrentSpaceAndCanBeDeleted() {
    let store = BrowserStore()
    let profile = store.session.selectedSpace.profileID
    let address = "https://history.example/page"
    store.library.onLoad = { _, _, done in
      done(.success([["u": address, "t": "Visited", "n": 2, "v": [1000]] as [String: Any]]))
    }
    var deleted: [String] = []
    store.library.onMutation = { _, mutation, done in
      if case .deleteHistory(let value) = mutation { deleted.append(value) }
      done(nil)
    }
    store.showLibrary(.history)
    #expect(!store.deleteHistoryEntry("https://unknown.example/", profileID: profile))
    #expect(store.deleteHistoryEntry(address, profileID: profile))
    #expect(deleted == [address])
    #expect(!store.openHistoryEntry(address, profileID: UUID()))
    #expect(store.openHistoryEntry(address, profileID: profile))
    #expect(store.sheet == nil)
    #expect(store.session.selectedSpace.selectedTab?.url.absoluteString == address)
  }

  @Test func bookmarkEditorParentFolderLookupStaysLinearOnFiftyThousandBookmarks() throws {
    let targetID = UUID()
    let targetIndex = 37_429
    let topFolders = 50
    let subfolders = 10
    let perFolder = 100
    var index = 0
    var topNodes: [[String: Any]] = []
    topNodes.reserveCapacity(topFolders)
    for top in 1...topFolders {
      var subNodes: [[String: Any]] = []
      subNodes.reserveCapacity(subfolders)
      for sub in 1...subfolders {
        var leaves: [[String: Any]] = []
        leaves.reserveCapacity(perFolder)
        for _ in 1...perFolder {
          index += 1
          let id = index == targetIndex ? targetID : UUID()
          leaves.append([
            "id": id.uuidString,
            "k": "u",
            "t": "Bookmark \(index)",
            "u": "https://b.example/\(index)",
          ])
        }
        subNodes.append([
          "id": UUID().uuidString,
          "k": "f",
          "t": "Sub \(top)-\(sub)",
          "c": leaves,
        ])
      }
      topNodes.append([
        "id": UUID().uuidString,
        "k": "f",
        "t": "Folder \(top)",
        "c": subNodes,
      ])
    }
    let payload: [String: Any] = [
      "maxTreeNodes": 100_000,
      "maxTreeBytes": 32 << 20,
      "bar": [
        "id": "00000000-0000-4000-8000-000000000001",
        "k": "f",
        "t": "Bookmarks bar",
        "c": topNodes,
      ],
      "other": [
        "id": "00000000-0000-4000-8000-000000000002",
        "k": "f",
        "t": "Other bookmarks",
        "c": [],
      ],
    ]
    let largeTree = try BookmarkTree(profileID: UUID(), payload: payload)
    #expect(largeTree.items.count == 50_552)

    let currentItem = try #require(largeTree.items.first { $0.id == targetID })
    var visits = 0
    let path = BookmarkEditor.parentFolderPath(in: largeTree, for: currentItem) {
      visits += 1
    }
    #expect(path == "Bookmarks bar / Folder 38 / Sub 38-5")
    #expect(visits <= largeTree.items.count)
    #expect(BookmarkEditor.parentFolderPath(in: largeTree, for: nil) == nil)
  }
}

private func tree(title: String, id: UUID = UUID()) -> [String: Any] {
  [
    "bar": [
      "id": "00000000-0000-4000-8000-000000000001", "k": "f", "t": "Bookmarks bar",
      "c": [
        ["id": id.uuidString, "k": "u", "t": title, "u": "https://example.com"]
      ],
    ],
    "other": [
      "id": "00000000-0000-4000-8000-000000000002", "k": "f", "t": "Other bookmarks", "c": [],
    ],
  ]
}
