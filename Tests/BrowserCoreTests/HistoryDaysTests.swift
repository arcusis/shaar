// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

@Suite struct HistoryDaysTests {
  private let work = UUID()
  private let home = UUID()
  private let profile = UUID()
  private let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Jerusalem")!
    return calendar
  }()

  private func date(_ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
    calendar.date(
      from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
  }

  private func visit(_ address: String, _ date: Date, _ title: String = "Page") -> HistoryVisit {
    HistoryVisit(address: address, title: title, date: date)
  }

  private func closed(
    _ address: String, _ date: Date, _ title: String = "Tab", space: UUID? = nil,
    profile: UUID? = nil
  ) -> ArchivedTab {
    ArchivedTab(
      closed: ClosedBrowserTab(
        tab: BrowserTab(url: URL(string: address)!, title: title), spaceID: space ?? work,
        profileID: profile ?? self.profile, index: 0),
      closedAt: date)
  }

  private func days(
    _ visits: [HistoryVisit], _ closedTabs: [ArchivedTab] = [], open: Set<UUID> = [],
    space: UUID? = nil, website: String? = nil, search: String = "",
    times: Range<Date> = .distantPast..<Date.distantFuture
  ) -> [HistoryDay] {
    HistoryDays.list(
      visits: visits, closedTabs: closedTabs, openTabIDs: open,
      filter: HistoryFilter(
        profileID: profile, spaceID: space, website: website, search: search),
      times: times, calendar: calendar)
  }

  private func addresses(_ days: [HistoryDay]) -> [[String]] {
    days.map { $0.pages.map(\.id.address) }
  }

  @Test func daysBeginAtMidnightAndTheNewestIsFirst() {
    let list = days([
      visit("https://a.test/", date(23, 23, 59)), visit("https://b.test/", date(24, 0)),
      visit("https://a.test/", date(24, 9)),
    ])
    #expect(list.map(\.id) == [date(24, 0), date(23, 0)])
    #expect(addresses(list) == [["https://a.test/", "https://b.test/"], ["https://a.test/"]])
  }

  @Test func aPageThatWasVisitedAndClosedOnOneDayIsOneRow() throws {
    let tab = closed("https://a.test/", date(24, 14), "Closed title")
    let list = days(
      [visit("https://a.test/", date(24, 10)), visit("https://a.test/", date(23))], [tab])

    #expect(addresses(list) == [["https://a.test/"], ["https://a.test/"]])
    let today = try #require(list.first?.pages.first)
    #expect(today.closedTab == tab && today.wasVisited)
    #expect(today.date == date(24, 14) && today.title == "Closed title")
    #expect(list.last?.pages.first?.closedTab == nil)
  }

  @Test func onlyTheTabThatWasClosedLastIsOffered() {
    let first = closed("https://a.test/", date(24, 10))
    let last = closed("https://a.test/", date(24, 11))
    #expect(days([], [last, first]).flatMap(\.pages).map(\.closedTab) == [last])
  }

  @Test func aSpaceShowsItsOwnClosedTabsAndEveryVisit() {
    let list = days(
      [visit("https://visited.test/", date(24, 8))],
      [
        closed("https://work.test/", date(24, 10)),
        closed("https://home.test/", date(24, 9), space: home),
        closed("https://other.test/", date(24, 11), profile: UUID()),
      ], space: work)
    #expect(addresses(list) == [["https://work.test/", "https://visited.test/"]])
  }

  @Test func aTabThatIsOpenAgainIsNotAClosedTab() {
    let tab = closed("https://a.test/", date(24))
    #expect(days([], [tab], open: [tab.id]).isEmpty)
  }

  /// The older visits are not loaded yet, so an older closed tab would stand alone on its day.
  @Test func closedTabsOfOtherTimesWait() {
    let tabs = [closed("https://new.test/", date(24)), closed("https://old.test/", date(20))]
    #expect(addresses(days([], tabs, times: date(23, 0)..<date(25, 0))) == [["https://new.test/"]])
  }

  @Test func theFiltersReachClosedTabs() {
    let tabs = [
      closed("https://www.a.test/caf%C3%A9", date(24, 12), "Menu"),
      closed("https://b.a.test/", date(24, 11), "Invoice 22"),
      closed("https://b.test/", date(24, 10), "חשבונית"),
    ]
    #expect(addresses(days([], tabs, website: "a.test")) == [["https://www.a.test/caf%C3%A9"]])
    #expect(addresses(days([], tabs, search: " CAFE menu")) == [["https://www.a.test/caf%C3%A9"]])
    #expect(addresses(days([], tabs, search: "22 voice")) == [["https://b.a.test/"]])
    #expect(addresses(days([], tabs, search: "חשבו")) == [["https://b.test/"]])
    #expect(days([], tabs, search: "nothing").isEmpty)
  }

  @Test func aPageWithoutATitleShowsItsAddress() {
    #expect(
      days([visit("https://a.test/", date(24), "")]).first?.pages.first?.title == "https://a.test/")
  }
}
