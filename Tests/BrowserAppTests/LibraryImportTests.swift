// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@testable import ArcusisBrowser

@MainActor struct LibraryImportTests {
  private struct NotLoaded: Error {}

  private let profile = UUID()
  private var parts: [LibraryImportPart] { [.init(profileID: profile, batch: Self.batch)] }

  @Test func bookmarksAndHistoryArriveInTheProfileThatWasLoaded() async {
    let engine = EngineLibrary()
    var loaded: [UUID] = []
    let step = LibraryImport(library: engine.model) { loaded.append($0) }

    let result = await step.add(parts)

    #expect(loaded == [profile])
    #expect(result.failed.isEmpty)
    #expect(result.bookmarks == 2)
    #expect(result.historyPages == 1)
    #expect(engine.titles == ["Own", "Trip", "Hotel", "News"])
    #expect(engine.visitedPages == ["https://visited.example/"])
    #expect(engine.owners == [profile])
  }

  @Test func theImportGetsNumbersAndCanTryAgainAndUndo() async {
    let engine = EngineLibrary()
    engine.unavailableProfiles = [profile]
    let added = EngineBrowserImportLibrary(
      LibraryImport(library: engine.model) {
        if engine.unavailableProfiles.contains($0) { throw NotLoaded() }
      })
    #expect(await added.addWhatIsMissing() == BrowserImportDelivery())
    #expect(await added.undoBookmarks())

    let first = await added.add([(profileID: profile, batch: Self.batch)])
    #expect(first == BrowserImportDelivery(failed: [.bookmarks, .history]))
    engine.unavailableProfiles.removeAll()
    let second = await added.addWhatIsMissing()
    #expect(second == BrowserImportDelivery(bookmarks: 2, historyPages: 1))
    #expect(await added.undoBookmarks())
    #expect(engine.titles == ["Own"])
  }

  @Test func theBookmarksBarStaysTheBookmarksBar() async {
    let engine = EngineLibrary()
    let batch = BrowserImportBatch(
      source: .firefox,
      items: [
        BrowserImportItem(title: "Mail", address: "https://mail.example/", isInBar: true),
        BrowserImportItem(
          title: "Hotel", address: "https://hotel.example/", folderComponents: ["Trip"],
          isInBar: true),
        BrowserImportItem(
          title: "Train", address: "https://train.example/", folderComponents: ["Trip"]),
      ])
    let step = LibraryImport(library: engine.model) { _ in }

    let result = await step.add([LibraryImportPart(profileID: profile, batch: batch)])

    #expect(result.failed.isEmpty)
    #expect(engine.titlesInBar == ["Own", "Mail", "Trip"])
    #expect(engine.titles == ["Own", "Mail", "Trip", "Hotel", "Trip", "Train"])
  }

  @Test func whatHasNoRoomStaysOutAndTheBarComesFirst() async {
    let engine = EngineLibrary()
    let items = (0..<10_050).map {
      BrowserImportItem(title: "", address: "https://a.b/", isInBar: $0 >= 10_000)
    }
    let batch = BrowserImportBatch(source: .chrome, items: items)
    let step = LibraryImport(library: engine.model) { _ in }

    let result = await step.add([LibraryImportPart(profileID: profile, batch: batch)])

    #expect(result.failed.isEmpty)
    #expect(result.bookmarksWithoutRoom > 200)
    #expect(result.bookmarks < 10_000)
    #expect(result.bookmarks + result.bookmarksWithoutRoom == items.count)
    #expect(engine.titlesInBar.count == 51)
    #expect(await step.addWhatIsMissing(in: result).bookmarks == result.bookmarks)
    #expect(await step.undoBookmarks(of: result))
    #expect(engine.titles == ["Own"])
  }

  @Test func undoTakesTheAddedBookmarksOutAndLeavesTheRest() async {
    let engine = EngineLibrary()
    let step = LibraryImport(library: engine.model) { _ in }
    let result = await step.add(parts)
    engine.rename("News", to: "My news")

    #expect(await step.undoBookmarks(of: result))

    #expect(engine.titles == ["Own", "My news"])
    #expect(engine.visitedPages == ["https://visited.example/"])
    #expect(await step.undoBookmarks(of: result))
    engine.answers = false
    #expect(await !step.undoBookmarks(of: result))
  }

  @Test func bookmarksThatFailedHalfWayAreCompletedWithoutDoubles() async {
    let engine = EngineLibrary()
    engine.operationsUntilFailure = 2
    let step = LibraryImport(library: engine.model) { _ in }

    let result = await step.add(parts)

    #expect(result.failed == [.bookmarks])
    #expect(result.bookmarks == 1)
    #expect(result.historyPages == 1)
    #expect(engine.titles == ["Own", "Trip", "Hotel"])

    engine.operationsUntilFailure = nil
    let second = await step.addWhatIsMissing(in: result)

    #expect(second.failed.isEmpty)
    #expect(second.bookmarks == 2)
    #expect(engine.titles == ["Own", "Trip", "Hotel", "News"])
    #expect(engine.visitedPages == ["https://visited.example/"])
    #expect(await step.undoBookmarks(of: second))
    #expect(engine.titles == ["Own"])
  }

  @Test func whatArrivedBeforeAFailureCanBeTakenOut() async {
    let engine = EngineLibrary()
    engine.operationsUntilFailure = 2
    let step = LibraryImport(library: engine.model) { _ in }
    let result = await step.add(parts)
    engine.operationsUntilFailure = nil

    #expect(await step.undoBookmarks(of: result))
    #expect(engine.titles == ["Own"])
  }

  @Test func cancellationStopsAtTheCurrentBatchAndPreservesBookmarkUndo() async {
    let engine = EngineLibrary()
    let step = LibraryImport(library: engine.model) { _ in }
    let many = (0..<5_001).map {
      BrowserImportItem(
        kind: .history, title: "Page", address: "https://page.example/\($0)",
        visitTimes: [Date(timeIntervalSince1970: 1_700_000_000 + TimeInterval($0))])
    }
    let batch = BrowserImportBatch(source: .chrome, items: Self.batch.bookmarks + many)
    engine.onHistory = { withUnsafeCurrentTask { $0?.cancel() } }
    let task = Task { @MainActor in
      let result = await step.add([LibraryImportPart(profileID: profile, batch: batch)] + parts)
      #expect(result.historyPages == 5_000 && result.bookmarks == 2)
      #expect(engine.visitedPages.count == 5_000)
      #expect(await step.undoBookmarks(of: result))
      #expect(engine.titles == ["Own"])
    }
    await task.value
  }

  @Test func historyThatFailedGoesOnWhereItStopped() async {
    let engine = EngineLibrary()
    let many = (0..<5_001).map {
      BrowserImportItem(
        kind: .history, title: "Page", address: "https://page.example/\($0)",
        visitTimes: [Date(timeIntervalSince1970: 1_700_000_000 + TimeInterval($0))])
    }
    let batch = BrowserImportBatch(source: .edge, items: many)
    engine.historyRequestsUntilFailure = 1
    let step = LibraryImport(library: engine.model) { _ in }

    let result = await step.add([LibraryImportPart(profileID: profile, batch: batch)])
    #expect(result.failed == [.history])
    #expect(result.historyPages == 5_000)
    #expect(engine.visitedPages.first == "https://page.example/5000")

    engine.historyRequestsUntilFailure = nil
    let second = await step.addWhatIsMissing(in: result)
    #expect(second.failed.isEmpty)
    #expect(second.historyPages == 5_001)
    // Only the part that was missing was sent: the oldest page.
    #expect(engine.visitedPages.count == 5_001)
    #expect(engine.visitedPages.last == "https://page.example/0")
  }

  @Test func aProfileThatDoesNotLoadDoesNotStopTheOthers() async {
    let engine = EngineLibrary()
    let closed = UUID()
    engine.unavailableProfiles = [closed]
    let step = LibraryImport(library: engine.model) {
      if engine.unavailableProfiles.contains($0) { throw NotLoaded() }
    }

    let result = await step.add([.init(profileID: closed, batch: Self.batch)] + parts)

    #expect(result.failed == [.bookmarks, .history])
    #expect(result.bookmarks == 2)
    #expect(engine.owners == [profile])

    engine.unavailableProfiles.removeAll()
    let second = await step.addWhatIsMissing(in: result)
    #expect(second.failed.isEmpty)
    #expect(second.bookmarks == 4)
    #expect(second.historyPages == 2)
    #expect(engine.owners == [profile, closed])
  }

  @Test func bookmarksThatCannotBeCheckedAreNotAddedTwice() async {
    let engine = EngineLibrary()
    engine.stopsAnsweringAfterAChange = true
    let step = LibraryImport(library: engine.model) { _ in }

    let result = await step.add(parts)
    #expect(result.failed == [.bookmarks])

    engine.stopsAnsweringAfterAChange = false
    engine.answers = true
    let second = await step.addWhatIsMissing(in: result)
    #expect(second.failed.isEmpty)
    #expect(engine.titles == ["Own", "Trip", "Hotel", "News"])
  }

  @Test func aProfileThatWasNeverOpenedIsCountedBeforeAnythingIsAdded() async {
    let engine = EngineLibrary(own: 9_900)
    engine.answers = false
    let step = LibraryImport(library: engine.model) { _ in }

    let early = await step.add(parts)
    #expect(early.failed == [.bookmarks])
    #expect(engine.titles.count == 9_900)

    engine.answers = true
    let result = await step.addWhatIsMissing(in: early)
    #expect(result.failed.isEmpty)
    #expect(result.bookmarks == 0 && result.bookmarksWithoutRoom == 2)
    #expect(engine.titles.count == 9_900)
  }

  @Test func withoutAnEngineEverythingFails() async {
    let step = LibraryImport(library: BrowserLibraryModel()) { _ in }
    #expect(await step.add(parts).failed == [.bookmarks, .history])
  }

  @Test func anEmptyLibraryIsNoFailureAndLoadsNothing() async {
    let step = LibraryImport(library: EngineLibrary().model) { _ in throw NotLoaded() }
    let empty = BrowserImportBatch(source: .edge, items: [])
    let result = await step.add([LibraryImportPart(profileID: profile, batch: empty)])
    #expect(result.failed.isEmpty && result.bookmarks == 0 && result.historyPages == 0)
    #expect(await step.undoBookmarks(of: result))
  }

  /// New identities each time, as from reading another profile.
  private static var batch: BrowserImportBatch {
    BrowserImportBatch(
      source: .chrome,
      items: [
        BrowserImportItem(
          title: "Hotel", address: "https://hotel.example/", folderComponents: ["Trip"]),
        BrowserImportItem(title: "News", address: "https://news.example/"),
        BrowserImportItem(
          kind: .history, title: "Visited", address: "https://visited.example/",
          visitTimes: [Date(timeIntervalSince1970: 1_700_000_000)]),
      ])
  }
}

/// Keeps bookmarks and history in memory, in the shapes that the engine takes and gives.
@MainActor private final class EngineLibrary {
  private struct Node {
    let id: String
    let parent: String
    let kind: String
    var title: String
    let address: String?
  }

  let model = BrowserLibraryModel()
  var unavailableProfiles: Set<UUID> = []
  var operationsUntilFailure: Int?
  var historyRequestsUntilFailure: Int?
  var onHistory: (() -> Void)?
  var answers = true
  var stopsAnsweringAfterAChange = false
  private(set) var visitedPages: [String] = []
  private(set) var owners: Set<UUID> = []
  private let bar = UUID().uuidString.lowercased()
  private let other = UUID().uuidString.lowercased()
  private var nodes: [Node] = []

  var titles: [String] { nodes.map(\.title) }
  var titlesInBar: [String] { nodes.filter { $0.parent == bar }.map(\.title) }

  init(own: Int = 1) {
    nodes = (0..<own).map { _ in
      Node(
        id: UUID().uuidString.lowercased(), parent: bar, kind: "u", title: "Own",
        address: "https://own.example/")
    }
    model.onLoad = { [self] key, _, completion in
      guard answers else { return completion(.failure(LibraryDataError.invalidBookmarks)) }
      completion(
        .success(
          key.section == .history
            ? [[String: Any]]() : ["bar": folder(bar, "Bar"), "other": folder(other, "Other")]))
    }
    model.onMutation = { [self] profile, mutation, completion in
      owners.insert(profile)
      switch mutation {
      case .bookmarks(let operations):
        let succeeded = apply(operations)
        if stopsAnsweringAfterAChange { answers = false }
        completion(succeeded ? nil : "failed")
      case .importHistory(_, let rows):
        guard historyRequestsUntilFailure != 0 else { return completion("failed") }
        historyRequestsUntilFailure = historyRequestsUntilFailure.map { $0 - 1 }
        onHistory?()
        visitedPages += rows.compactMap { $0["u"] as? String }
        completion(nil)
      case .bookmark, .deleteHistory: completion("unexpected")
      }
    }
  }

  func rename(_ title: String, to name: String) {
    for index in nodes.indices where nodes[index].title == title { nodes[index].title = name }
  }

  private func apply(_ operations: [[String: Any]]) -> Bool {
    var removed: Set<String> = []
    defer { remove(removed) }
    for operation in operations {
      if operationsUntilFailure == 0 { return false }
      operationsUntilFailure = operationsUntilFailure.map { $0 - 1 }
      guard let id = operation["id"] as? String else { return false }
      if operation["op"] as? String == "remove" {
        removed.insert(id)
      } else {
        nodes.append(
          Node(
            id: id, parent: operation["parent"] as? String ?? "",
            kind: operation["k"] as? String ?? "", title: operation["t"] as? String ?? "",
            address: operation["u"] as? String))
      }
    }
    return true
  }

  /// A folder comes before its content, so one pass finds everything inside.
  private func remove(_ ids: Set<String>) {
    guard !ids.isEmpty else { return }
    var gone = ids
    nodes.removeAll { node in
      guard gone.contains(node.id) || gone.contains(node.parent) else { return false }
      gone.insert(node.id)
      return true
    }
  }

  private func folder(_ id: String, _ title: String) -> [String: Any] {
    let content = nodes.filter { $0.parent == id }.map { node -> [String: Any] in
      if node.kind == "f" { return folder(node.id, node.title) }
      return ["id": node.id, "k": "u", "t": node.title, "u": node.address ?? ""]
    }
    return ["id": id, "k": "f", "t": title, "c": content]
  }
}
