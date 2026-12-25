// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct BrowserLibraryModelTests {
  @Test func anImportNeverHidesTheBookmarksThatWereThereBefore() {
    let (model, profile, other) = library(withBookmarks: 8_000)
    var added = 0
    model.onMutation = { _, mutation, completion in
      if case .bookmarks(let operations) = mutation { added += operations.count }
      completion(nil)
    }
    let items = (0..<2_000).map { BrowserImportItem(title: "\($0)", address: "https://a.b/") }

    let withoutRoom = model.bookmarksWithoutRoom(items, profile: profile)
    #expect(model.importBookmarks(items, profile: profile, otherFolderID: other) { _ in })

    #expect(added > 0 && withoutRoom > 0)
    #expect(added + withoutRoom == items.count)
    #expect(model.bookmarksWithoutRoom(items, profile: UUID()) == 0)
  }

  @Test func aFullProfileStillTakesHistory() {
    let (model, profile, other) = library(withBookmarks: 9_900)
    var sections: [LibrarySection] = []
    model.onMutation = { _, mutation, completion in
      sections.append(mutation.section)
      completion(nil)
    }
    let bookmark = BrowserImportItem(title: "Saved", address: "https://saved.example")
    let visit = BrowserImportItem(
      kind: .history, title: "Visited", address: "https://visited.example",
      visitTimes: [Date(timeIntervalSince1970: 1_700_000_000)])
    var succeeded: Bool?

    #expect(!model.importBookmarks([bookmark], profile: profile, otherFolderID: other) { _ in })
    #expect(
      model.importBrowserData([bookmark, visit], profile: profile, otherFolderID: other) {
        succeeded = $0
      })

    #expect(sections == [.history])
    #expect(succeeded == true)
  }

  private func library(withBookmarks count: Int) -> (BrowserLibraryModel, UUID, other: UUID) {
    let model = BrowserLibraryModel()
    let (profile, other) = (UUID(), UUID())
    let own = (0..<count).map {
      ["id": UUID().uuidString, "k": "u", "t": "\($0)", "u": "https://a.b/"]
    }
    func folder(_ id: UUID, _ content: [[String: String]]) -> [String: Any] {
      ["id": id.uuidString, "k": "f", "t": "", "c": content]
    }
    model.onLoad = { _, _, completion in
      completion(.success(["bar": folder(UUID(), own), "other": folder(other, [])]))
    }
    model.refresh(profile, section: .bookmarks)
    #expect(model.bookmarks[profile]?.items.count == count + 2)
    return (model, profile, other)
  }

  @Test func failedBookmarkImportDoesNotContinueToHistory() {
    let model = BrowserLibraryModel()
    var bookmarkMutations = 0
    var historyMutations = 0
    var result: Bool?
    model.onMutation = { _, mutation, completion in
      switch mutation {
      case .bookmark, .bookmarks: bookmarkMutations += 1
      case .deleteHistory, .importHistory: historyMutations += 1
      }
      completion("Bookmarks could not be imported")
    }
    let items = [
      BrowserImportItem(
        kind: .bookmark, source: .edge, title: "Saved", address: "https://saved.example"),
      BrowserImportItem(
        kind: .history, source: .edge, title: "Visited", address: "https://visited.example",
        visitTimes: [Date()]),
    ]

    let accepted = model.importBrowserData(items, profile: UUID(), otherFolderID: UUID()) {
      result = $0
    }

    #expect(accepted)
    #expect(result == false)
    #expect(bookmarkMutations == 1)
    #expect(historyMutations == 0)
  }

  /// Without an engine the bridge still says which requests it would never send.
  @Test(arguments: BrowserImportSource.allCases)
  func aLongHistoryIsSentInPartsThatTheBridgeTakes(source: BrowserImportSource) throws {
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let often = BrowserImportItem(
      kind: .history, source: source, title: "Often", address: "https://often.example/",
      visitTimes: (0..<2_500).map { start.addingTimeInterval(Double($0)) })
    let once = (0..<5_001).map {
      BrowserImportItem(
        kind: .history, source: source, title: "Once", address: "https://once.example/\($0)",
        visitTimes: [start])
    }
    let bridge = ARCShaarRuntime()
    let model = BrowserLibraryModel()
    var visits: [String: Int] = [:]
    model.onMutation = { _, mutation, completion in
      guard case .importHistory(let source, let rows) = mutation else { return completion(nil) }
      for row in rows {
        let times = row["v"] as? [Double] ?? []
        #expect(times.count <= 1_000)
        visits[row["u"] as? String ?? "", default: 0] += times.count
      }
      bridge.importHistoryRows(rows, source: source.engineName, profileID: UUID().uuidString) {
        #expect($0?.localizedDescription == "Shaar profile operation is unavailable.")
      }
      completion(nil)
    }

    var succeeded: Bool?
    let accepted = model.importBrowserData(
      [often] + once, profile: UUID(), otherFolderID: UUID()
    ) { succeeded = $0 }

    #expect(accepted && succeeded == true)
    #expect(visits.count == 5_002 && visits["https://often.example/"] == 2_500)
  }
}
