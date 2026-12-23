// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

@Suite struct HistoryTimelineTests {
  private let work = UUID()
  private let home = UUID()
  private let workProfile = UUID()
  private let homeProfile = UUID()
  private let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Jerusalem")!
    return calendar
  }()
  /// A Wednesday.
  private var now: Date { date(2026, 12, 23, 15) }

  private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
  }

  private func visit(
    _ address: String, _ date: Date, title: String = "Page", profile: UUID? = nil
  ) throws -> BrowserHistoryEntry {
    try BrowserHistoryEntry(
      profileID: profile ?? workProfile,
      payload: ["u": address, "t": title, "n": 1, "v": [date.timeIntervalSince1970 * 1000]])
  }

  private func closed(
    _ address: String, _ date: Date, title: String = "Tab", space: UUID? = nil,
    profile: UUID? = nil
  ) -> ArchivedTab {
    ArchivedTab(
      closed: ClosedBrowserTab(
        tab: BrowserTab(url: URL(string: address)!, title: title), spaceID: space ?? work,
        profileID: profile ?? workProfile, index: 0),
      closedAt: date)
  }

  private func source(
    _ visits: [BrowserHistoryEntry], _ closedTabs: [ArchivedTab] = [], open: Set<UUID> = []
  ) -> HistoryTimeline.Source {
    HistoryTimeline.Source(
      visits: visits, closedTabs: closedTabs,
      profilesBySpace: [work: workProfile, home: homeProfile], openTabIDs: open)
  }

  private func timeline(
    _ source: HistoryTimeline.Source, _ filter: HistoryTimelineFilter = HistoryTimelineFilter()
  ) -> HistoryTimeline {
    HistoryTimeline(source, filter: filter, now: now, calendar: calendar)
  }

  private func addresses(_ timeline: HistoryTimeline) -> [String] {
    timeline.sections.flatMap(\.items).map(\.id.address)
  }

  @Test func pagesAreGroupedByTimeInBothLanguages() throws {
    let dates = [
      date(2026, 12, 24), now, date(2026, 12, 23, 0), date(2026, 12, 22, 23), date(2026, 12, 21),
      date(2026, 12, 17), date(2026, 12, 16), date(2026, 12, 10), date(2026, 12, 9),
      date(2026, 11, 12), date(2026, 11, 11), date(2026, 11, 1), date(2025, 11, 3),
    ]
    let visits = try dates.enumerated().map { try visit("https://example.com/\($0)", $1) }
    let result = timeline(source(visits.shuffled()))
    #expect(
      result.sections.map(\.period) == [
        .today, .yesterday, .day(date(2026, 12, 21, 0)), .day(date(2026, 12, 17, 0)), .lastWeek,
        .weeksAgo(2), .weeksAgo(5), .month(date(2026, 11, 1, 0)), .month(date(2025, 11, 1, 0)),
      ])
    #expect(result.sections.map(\.items.count) == [3, 1, 1, 1, 2, 1, 1, 2, 1])
    #expect(
      result.sections.map { $0.period.title(language: .english, calendar: calendar) } == [
        "Today", "Yesterday", "Monday", "Thursday", "Last week", "2 weeks ago", "5 weeks ago",
        "November 2026", "November 2025",
      ])
    #expect(
      result.sections.map { $0.period.title(language: .hebrew, calendar: calendar) } == [
        "היום", "אתמול", "יום שני", "יום חמישי", "בשבוע שעבר", "לפני שבועיים", "לפני 5 שבועות",
        "נובמבר 2026", "נובמבר 2025",
      ])
  }

  @Test func daysFollowTheCalendarWhenTheClockChanges() {
    // Clocks go back on 25 October 2026, so that day has 25 hours.
    let result = HistoryTimelinePeriod.containing(
      date(2026, 10, 24, 23), now: date(2026, 10, 25, 23), calendar: calendar)
    #expect(result.period == .yesterday && result.start == date(2026, 10, 24, 0))
  }

  @Test func aPageThatWasVisitedAndClosedAppearsOnce() throws {
    let older = closed("https://example.com/a", date(2026, 12, 1), title: "Older")
    let newer = closed("https://example.com/a", date(2026, 12, 22), title: "Newer")
    let result = timeline(
      source(
        [
          try visit("https://example.com/a", date(2026, 12, 20), title: "Visited"),
          try visit("https://example.com/a", now, title: "Home", profile: homeProfile),
        ], [older, newer]))
    let items = result.sections.flatMap(\.items)
    #expect(items.map(\.title) == ["Home", "Newer"])
    #expect(items.map(\.closedTab) == [nil, newer])
    #expect(items[1].visit?.title == "Visited" && items[1].date == newer.closedAt)
    // The archive lists the tab that was closed last first.
    let newestFirst = timeline(source([], [newer, older]))
    #expect(newestFirst.sections.flatMap(\.items).map(\.closedTab) == [newer])
  }

  @Test func aSpaceShowsItsClosedTabsAndThePagesOfItsProfile() throws {
    let all = source(
      [
        try visit("https://work.example/visited", now),
        try visit("https://home.example/visited", now, profile: homeProfile),
      ],
      [
        closed("https://work.example/closed", now),
        closed("https://home.example/closed", now, space: home, profile: homeProfile),
        closed("https://removed-space.example/", now, space: UUID()),
        closed("https://moved-space.example/", now, space: home),
        closed("https://removed-profile.example/", now, space: UUID(), profile: UUID()),
      ])
    #expect(
      addresses(timeline(all)) == [
        "https://home.example/closed", "https://home.example/visited",
        "https://moved-space.example/", "https://removed-space.example/",
        "https://work.example/closed", "https://work.example/visited",
      ])
    #expect(
      addresses(timeline(all, HistoryTimelineFilter(spaceID: work)))
        == ["https://work.example/closed", "https://work.example/visited"])
    #expect(timeline(all, HistoryTimelineFilter(spaceID: UUID())).sections.isEmpty)
  }

  @Test func aTabThatIsOpenAgainIsNotListedAsClosed() {
    let tab = closed("https://example.com/", now)
    #expect(timeline(source([], [tab])).sections.count == 1)
    #expect(timeline(source([], [tab], open: [tab.id])).sections.isEmpty)
  }

  @Test func filtersByWebsiteDateAndWords() throws {
    let all = source(
      [
        try visit("https://www.example.com/report", now, title: "Annual report"),
        try visit("https://docs.test/%D7%93%D7%95%D7%97", date(2026, 12, 1), title: "Résumé"),
      ], [closed("https://example.com/closed", date(2026, 12, 2), title: "Report for sale")])
    let site = timeline(all, HistoryTimelineFilter(website: "example.com"))
    #expect(
      addresses(site) == ["https://www.example.com/report", "https://example.com/closed"])
    #expect(site.websites == ["docs.test", "example.com"])
    let days = HistoryTimelineFilter(dates: date(2026, 12, 1, 0)..<date(2026, 12, 2, 0))
    #expect(addresses(timeline(all, days)).count == 1)
    func found(_ query: String) -> Int {
      addresses(timeline(all, HistoryTimelineFilter(query: query))).count
    }
    #expect(found("report") == 2 && found("report annual") == 1)
    #expect(found("resume") == 1 && found("דוח") == 1 && found("missing") == 0)
  }

  @Test func pagesWithoutAWebsiteOrAReadableAddressAreFoundToo() throws {
    let all = source(
      [try visit("https://example.com/%FF", now, title: "Old encoding")],
      [closed("file:///Users/Shared/notes.html", now, title: "Notes")])
    #expect(timeline(all).websites == ["example.com"])
    #expect(
      addresses(timeline(all, HistoryTimelineFilter(query: "notes.html")))
        == ["file:///Users/Shared/notes.html"])
    #expect(
      addresses(timeline(all, HistoryTimelineFilter(query: "%ff"))) == ["https://example.com/%FF"])
  }

  @Test func aClosedFileWithoutATitleIsListedWithItsName() {
    let result = timeline(source([], [closed("file:///Users/Shared/notes.html", now, title: " ")]))
    #expect(result.sections.first?.items.first?.title == "notes.html")
  }

  @Test func eachSectionIsKnownByItsPeriod() throws {
    let result = timeline(
      source([
        try visit("https://example.com/a", now),
        try visit("https://example.com/b", date(2026, 12, 22)),
      ]))
    #expect(result.sections.map(\.id) == [.today, .yesterday])
  }

  @Test func tensOfThousandsOfPagesFocusedBenchmark() throws {
    let visits = try (0..<15_000).map {
      try visit(
        "https://site\($0 % 300).example/page-\($0)", now.addingTimeInterval(-300 * Double($0)))
    }
    let tabs = (0..<15_000).map {
      closed(
        "https://site\($0 * 2 % 300).example/page-\($0 * 2)",
        now.addingTimeInterval(-600 * Double($0)))
    }
    let all = source(visits, tabs)
    let clock = ContinuousClock()
    var count = 0
    let whole = clock.measure { count = addresses(timeline(all)).count }
    let search = clock.measure {
      _ = timeline(all, HistoryTimelineFilter(query: "site7 page"))
    }
    print("historyTimeline 30000: whole=\(whole) search=\(search)")
    #expect(count == 22_500)
  }
}
