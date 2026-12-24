// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation

struct HistoryQuestion: Equatable, Sendable {
  var filter: HistoryFilter
  var after: Date?
  var before: Date?
  /// The list ends with the day in which it reaches this number. The count always goes on.
  var enoughVisits = 500
  /// A new question ends the last one with the same name, which then throws `CancellationError`.
  var asker: String

  /// As the engine reads it.
  var payload: [String: Any] {
    var payload: [String: Any] = ["searcher": asker]
    let search = filter.search.trimmingCharacters(in: .whitespacesAndNewlines)
    if !search.isEmpty { payload["search"] = search }
    if let website = filter.website { payload["website"] = website }
    if let after { payload["after"] = Self.milliseconds(after) }
    if let before { payload["before"] = Self.milliseconds(before) }
    return payload
  }

  private static func milliseconds(_ date: Date) -> Double {
    (date.timeIntervalSince1970 * 1000).rounded(.down)
  }
}

/// Visits in whole days, the newest first.
struct HistoryAnswer: Equatable, Sendable {
  var visits: [HistoryVisit]
  /// Where the next question goes on. Nil if there is nothing older.
  var olderBefore: Date?
  /// The first visit of the whole history, whatever was asked for.
  var oldest: Date?

  init(visits: [HistoryVisit], olderBefore: Date? = nil, oldest: Date? = nil) {
    self.visits = visits
    self.olderBefore = olderBefore
    self.oldest = oldest
  }

  init(_ payload: [String: Any]) throws {
    guard let rows = payload["visits"] as? [[String: Any]] else {
      throw LibraryDataError.invalidHistory
    }
    visits = try rows.map { row in
      guard let address = row["url"] as? String, let title = row["title"] as? String,
        let date = Self.date(row["time"])
      else { throw LibraryDataError.invalidHistory }
      return HistoryVisit(
        address: address, title: title.trimmingCharacters(in: .whitespacesAndNewlines), date: date)
    }
    olderBefore = Self.date(payload["nextBefore"])
    oldest = Self.date(payload["oldest"])
  }

  static func date(_ value: Any?) -> Date? {
    (value as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
  }

  /// The number of pages by the first moment of each day.
  static func pagesOfDays(_ payload: [String: Any]) throws -> [Date: Int] {
    guard let rows = payload["days"] as? [[String: Any]] else {
      throw LibraryDataError.invalidHistory
    }
    var pages: [Date: Int] = [:]
    for row in rows {
      guard let start = date(row["start"]), let count = row["pages"] as? Int else {
        throw LibraryDataError.invalidHistory
      }
      pages[start] = count
    }
    return pages
  }
}

enum HistoryDeletion: Equatable, Sendable {
  /// Every visit to this address, whenever it was.
  case page(String)
  case day(Range<Date>)
  case website(String)

  func includes(_ visit: HistoryVisit) -> Bool { includes(visit.address, at: visit.date) }
  func includes(_ page: HistoryDayPage) -> Bool { includes(page.id.address, at: page.id.day) }
  func includes(_ tab: ArchivedTab) -> Bool {
    includes(tab.closed.tab.url.absoluteString, at: tab.closedAt)
  }

  private func includes(_ address: String, at date: Date) -> Bool {
    switch self {
    case .page(let deleted): address == deleted
    case .day(let times): times.contains(date)
    case .website(let website): HistoryDays.website(of: address) == website
    }
  }
}

/// Where the History page gets its pages, and where it deletes them.
@MainActor
protocol HistorySource: AnyObject {
  func answer(_ question: HistoryQuestion) async throws -> HistoryAnswer
  func pagesOfDays(_ question: HistoryQuestion) async throws -> [Date: Int]
  func closedTabs() async throws -> [ArchivedTab]
  var openTabIDs: Set<UUID> { get }
  func delete(_ deletion: HistoryDeletion, ofProfile profileID: UUID) async throws
}

@MainActor
final class EngineHistorySource: HistorySource {
  private let events: BrowserRuntimeEvents
  private let workspace: BrowserWorkspaceStore
  private var runtime: ARCChromiumRuntime { events.runtime }

  /// Nil with an engine that does not know history by day.
  init?(events: BrowserRuntimeEvents, workspace: BrowserWorkspaceStore) {
    guard events.runtime.knowsHistoryByDay else { return nil }
    self.events = events
    self.workspace = workspace
  }

  func answer(_ question: HistoryQuestion) async throws -> HistoryAnswer {
    var payload = question.payload
    payload["enoughVisits"] = question.enoughVisits
    let profileID = question.filter.profileID.uuidString
    // Only the profiles of the open Spaces are loaded, but the page can show every one.
    try await runtime.loadProfileID(profileID)
    return try await withCheckedThrowingContinuation { answer in
      runtime.historyDays(forProfileID: profileID, question: payload) { value, error in
        answer.resume(with: Self.read(value, error, HistoryAnswer.init))
      }
    }
  }

  func pagesOfDays(_ question: HistoryQuestion) async throws -> [Date: Int] {
    let profileID = question.filter.profileID.uuidString
    return try await withCheckedThrowingContinuation { answer in
      runtime.countHistoryDays(forProfileID: profileID, question: question.payload) {
        value, error in
        answer.resume(with: Self.read(value, error, HistoryAnswer.pagesOfDays))
      }
    }
  }

  private static func read<Answer>(
    _ value: [String: Any]?, _ error: Error?, _ read: ([String: Any]) throws -> Answer
  ) -> Result<Answer, Error> {
    if let error {
      return .failure((error as? CocoaError)?.code == .userCancelled ? CancellationError() : error)
    }
    return Result { try read(value ?? [:]) }
  }

  func closedTabs() async throws -> [ArchivedTab] {
    try await workspace.closedTabArchive?.tabs() ?? []
  }

  var openTabIDs: Set<UUID> { workspace.openTabIDs }

  /// The closed tabs stay if the engine refuses. At a quit its answer may never come, so then they do not wait.
  func delete(_ deletion: HistoryDeletion, ofProfile profileID: UUID) async throws {
    events.historyClearing(profileID: profileID)
    guard events.router.isQuitting else {
      try await deletePages(deletion, ofProfile: profileID.uuidString)
      return try await forgetClosedTabs(deletion, ofProfile: profileID)
    }
    async let closedTabs: Void = forgetClosedTabs(deletion, ofProfile: profileID)
    try await deletePages(deletion, ofProfile: profileID.uuidString)
    try await closedTabs
  }

  private func deletePages(_ deletion: HistoryDeletion, ofProfile profile: String) async throws {
    switch deletion {
    case .page(let address):
      try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
        events.deleteHistoryURL(address, profileID: profile) { error in
          if let error { done.resume(throwing: error) } else { done.resume() }
        }
      }
    case .day(let times):
      try await runtime.deleteHistory(
        forProfileID: profile, from: times.lowerBound, to: times.upperBound)
    case .website(let website):
      try await runtime.deleteHistory(forProfileID: profile, website: website)
    }
  }

  private func forgetClosedTabs(_ deletion: HistoryDeletion, ofProfile profileID: UUID) async throws
  {
    let closed = try await closedTabs().filter {
      $0.closed.profileID == profileID && deletion.includes($0)
    }
    try await workspace.forgetClosedTabs(Set(closed.map(\.id)))
  }
}
