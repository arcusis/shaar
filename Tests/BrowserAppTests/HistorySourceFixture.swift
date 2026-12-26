// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

@testable import ArcusisBrowser

/// Answers as the engine does: whole days, the newest first. Now is 24 December 2026, 15:00.
@MainActor
final class HistorySourceFixture: HistorySource {
  static let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Jerusalem")!
    calendar.locale = Locale(identifier: "en_IL")
    return calendar
  }()
  static let now = calendar.date(
    from: DateComponents(year: 2026, month: 12, day: 24, hour: 15))!

  static func day(ago days: Int) -> Date {
    calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now))!
  }

  var visits: [HistoryVisit] = []
  var closed: [ArchivedTab] = []
  /// Counted, but not listed.
  var pagesOfOtherDays: [Date: Int] = [:]
  var openTabIDs: Set<UUID> = []
  /// How many visits end an answer, instead of what the question says.
  var visitsOfAnAnswer: Int?
  var failure: Error?
  var deletionFailure: Error?
  /// Holds the answers back until it is false again.
  var isWaiting = false
  var holdsCounts = false
  private(set) var questions: [HistoryQuestion] = []
  private(set) var counts: [HistoryQuestion] = []
  private(set) var deletions: [HistoryDeletion] = []
  private(set) var deletedFrom: [UUID] = []

  func visit(_ address: String, _ title: String = "Page", daysAgo: Int, minute: Int = 600) {
    let date = Self.day(ago: daysAgo).addingTimeInterval(Double(minute) * 60)
    visits.append(HistoryVisit(address: address, title: title, date: date))
    visits.sort { $0.date > $1.date }
  }

  func answer(_ question: HistoryQuestion) async throws -> HistoryAnswer {
    questions.append(question)
    while isWaiting { try await Task.sleep(for: .milliseconds(2)) }
    if let failure { throw failure }
    let found = matching(question)
    let enough = visitsOfAnAnswer ?? question.enoughVisits
    guard found.count > enough else {
      return HistoryAnswer(visits: found, oldest: visits.last?.date)
    }
    let end = Self.calendar.startOfDay(for: found[enough - 1].date)
    let listed = found.filter { $0.date >= end }
    return HistoryAnswer(
      visits: listed, olderBefore: listed.count < found.count ? end : nil,
      oldest: visits.last?.date)
  }

  func pagesOfDays(_ question: HistoryQuestion) async throws -> [Date: Int] {
    counts.append(question)
    while holdsCounts { try await Task.sleep(for: .milliseconds(2)) }
    if let failure { throw failure }
    let counted = Dictionary(grouping: matching(question)) {
      Self.calendar.startOfDay(for: $0.date)
    }.mapValues { Set($0.map(\.address)).count }
    guard question.filter.search.isEmpty else { return counted }
    let times = (question.after ?? .distantPast)..<(question.before ?? .distantFuture)
    return counted.merging(pagesOfOtherDays.filter { times.contains($0.key) }) { max($0, $1) }
  }

  func closedTabs() async throws -> [ArchivedTab] { closed }

  func delete(_ deletion: HistoryDeletion, ofProfile profileID: UUID) async throws {
    if let deletionFailure { throw deletionFailure }
    deletions.append(deletion)
    deletedFrom.append(profileID)
    visits.removeAll(where: deletion.includes)
  }

  private func matching(_ question: HistoryQuestion) -> [HistoryVisit] {
    let search = question.filter.search.trimmingCharacters(in: .whitespaces).lowercased()
    return visits.filter { visit in
      visit.date >= question.after ?? .distantPast && visit.date < question.before ?? .distantFuture
        && (question.filter.website == nil
          || HistoryDays.website(of: visit.address) == question.filter.website)
        && (search.isEmpty || "\(visit.title) \(visit.address)".lowercased().contains(search))
    }
  }
}
