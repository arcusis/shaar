// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

/// What the History page says to the engine, and how it reads the answers.
@Suite @MainActor
struct EngineHistorySourceTests {
  private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private let runtime = HistoryByDayRuntime()
  private let events: BrowserRuntimeEvents

  init() { events = BrowserRuntimeEvents(runtime: runtime) }

  private func opened(ofDaysAgo days: [Int] = []) throws -> (
    source: EngineHistorySource, workspace: BrowserWorkspaceStore, archive: ClosedTabArchive
  ) {
    let (workspace, archive) = try BrowserWorkspaceStore.withClosedTabs(ofDaysAgo: days, in: folder)
    let source = try #require(EngineHistorySource(events: events, workspace: workspace))
    return (source, workspace, archive)
  }

  private func question() -> HistoryQuestion {
    HistoryQuestion(
      filter: HistoryFilter(profileID: UUID(), website: "a.test", search: " harbour "),
      after: Date(timeIntervalSince1970: 1), before: Date(timeIntervalSince1970: 2.0005),
      asker: "page")
  }

  @Test func anOlderEngineHasNoSource() throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, workspace, _) = try opened()
    #expect(
      EngineHistorySource(
        events: BrowserRuntimeEvents(runtime: ARCChromiumRuntime()), workspace: workspace) == nil)
  }

  @Test func aQuestionReachesTheEngineAndTheAnswerIsRead() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = try opened().source
    runtime.answer = [
      "visits": [["url": "https://a.test/", "title": " A ", "time": 5000.0]], "nextBefore": 4000.0,
      "oldest": 1000.0,
    ]
    let answer = try await source.answer(question())
    #expect(
      runtime.question
        == [
          "searcher": "page", "search": "harbour", "website": "a.test", "after": 1000.0,
          "before": 2000.0, "enoughVisits": 500,
        ] as NSDictionary)
    #expect(
      answer
        == HistoryAnswer(
          visits: [
            HistoryVisit(
              address: "https://a.test/", title: "A", date: Date(timeIntervalSince1970: 5))
          ],
          olderBefore: Date(timeIntervalSince1970: 4), oldest: Date(timeIntervalSince1970: 1)))

    runtime.answer = ["days": [["start": 86_400_000.0, "pages": 7 as Int] as [String: Any]]]
    let pages = try await source.pagesOfDays(question())
    #expect(pages == [Date(timeIntervalSince1970: 86_400): 7])
    #expect(runtime.question?["enoughVisits"] == nil)
  }

  @Test func aNewerQuestionAndABrokenAnswerAreDifferentErrors() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = try opened().source
    runtime.failure = CocoaError(.userCancelled)
    await #expect(throws: CancellationError.self) { try await source.answer(question()) }
    runtime.failure = nil
    runtime.answer = ["visits": [["url": 1]]]
    await #expect(throws: LibraryDataError.self) { try await source.answer(question()) }
  }

  @Test func aDeletedDayTakesItsClosedTabs() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let (source, workspace, archive) = try opened(ofDaysAgo: [3, 0])
    let profile = try #require(workspace.stores.values.first).session.selectedSpace.profileID
    let day = Date(timeIntervalSinceNow: -4 * 86_400)..<Date(timeIntervalSinceNow: -2 * 86_400)
    try await source.delete(.day(day), ofProfile: profile)
    #expect(runtime.deletedTimes == [day])
    #expect(try await archive.pages() == ["0"])
  }

  @Test func theClosedTabsStayWhenTheEngineRefuses() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let (source, workspace, archive) = try opened(ofDaysAgo: [3, 0])
    let profile = try #require(workspace.stores.values.first).session.selectedSpace.profileID
    runtime.failure = LibraryDataError.invalidHistory
    let everything = Date.distantPast..<Date.distantFuture
    await #expect(throws: LibraryDataError.self) {
      try await source.delete(.day(everything), ofProfile: profile)
    }
    #expect(Set(try await archive.pages()) == ["3", "0"])
  }

  /// Its answer may never come then.
  @Test func atAQuitTheClosedTabsDoNotWaitForTheEngine() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let (source, workspace, archive) = try opened(ofDaysAgo: [3, 0])
    let profile = try #require(workspace.stores.values.first).session.selectedSpace.profileID
    let day = Date(timeIntervalSinceNow: -4 * 86_400)..<Date(timeIntervalSinceNow: -2 * 86_400)
    runtime.holdsDeletions = true
    events.router.prepareForQuit()
    let deletion = Task { try await source.delete(.day(day), ofProfile: profile) }
    var left: [String] = []
    for _ in 0..<500 where left != ["0"] {
      left = try await archive.pages()
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(left == ["0"])
    #expect(runtime.deletedTimes == [day] && runtime.heldDeletions.count == 1)
    for done in runtime.heldDeletions { done(nil) }
    try await deletion.value
  }
}

@MainActor
private final class HistoryByDayRuntime: ARCChromiumRuntime {
  var answer: [String: Any] = [:]
  var failure: Error?
  private(set) var question: NSDictionary?
  private(set) var deletedTimes: [Range<Date>] = []
  var holdsDeletions = false
  private(set) var heldDeletions: [@MainActor @Sendable (Error?) -> Void] = []

  override var knowsHistoryByDay: Bool { true }

  nonisolated override func loadProfileID(
    _ profileID: String, completion: @escaping (Error?) -> Void
  ) { completion(nil) }

  override func historyDays(
    forProfileID profileID: String, question: [String: Any],
    completion: @escaping @MainActor @Sendable ([String: Any]?, Error?) -> Void
  ) { reply(question, completion) }

  override func countHistoryDays(
    forProfileID profileID: String, question: [String: Any],
    completion: @escaping @MainActor @Sendable ([String: Any]?, Error?) -> Void
  ) { reply(question, completion) }

  private func reply(
    _ question: [String: Any], _ completion: ([String: Any]?, Error?) -> Void
  ) {
    self.question = question as NSDictionary
    completion(failure == nil ? answer : nil, failure)
  }

  override func deleteHistory(
    forProfileID profileID: String, from start: Date, to end: Date,
    completion: @escaping @MainActor @Sendable (Error?) -> Void
  ) {
    deletedTimes.append(start..<end)
    if holdsDeletions { heldDeletions.append(completion) } else { completion(failure) }
  }
}
