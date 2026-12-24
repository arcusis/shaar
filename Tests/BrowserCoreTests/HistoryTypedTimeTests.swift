// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

/// Today is Thursday, 24 December 2026.
@Suite struct HistoryTypedTimeTests {
  private func calendar(_ region: String = "IL") -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Jerusalem")!
    calendar.locale = Locale(identifier: "en_\(region)")
    calendar.firstWeekday = 1
    return calendar
  }

  private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
    calendar().date(from: DateComponents(year: year, month: month, day: day))!
  }

  private func read(_ text: String, region: String = "IL", now: Date? = nil) -> HistoryTypedTime? {
    HistoryTypedTime(
      text, now: now ?? day(2026, 12, 24).addingTimeInterval(15 * 3600),
      calendar: calendar(region))
  }

  @Test(arguments: [
    ("today", 2026, 12, 24), ("Yesterday", 2026, 12, 23), ("thursday", 2026, 12, 24),
    ("last Thursday", 2026, 12, 17), ("Mon", 2026, 12, 21), ("12 April", 2026, 4, 12),
    ("April 12th", 2026, 4, 12), ("12 apr 2025", 2025, 4, 12), ("April 12, 2025", 2025, 4, 12),
    ("28 december", 2025, 12, 28), ("12.4", 2026, 4, 12), ("2025-04-12", 2025, 4, 12),
    ("12/4/25", 2025, 4, 12), ("היום", 2026, 12, 24), ("אתמול", 2026, 12, 23),
    ("יום שני", 2026, 12, 21), ("יום חמישי שעבר", 2026, 12, 17), ("12 באפריל", 2026, 4, 12),
  ])
  func aDay(_ text: String, _ year: Int, _ month: Int, _ number: Int) {
    let start = day(year, month, number)
    #expect(read(text)?.name == .day(start))
    #expect(read(text)?.times == start..<calendar().date(byAdding: .day, value: 1, to: start)!)
  }

  @Test func monthsWeeksAndYears() {
    #expect(read("April")?.times == day(2026, 4, 1)..<day(2026, 5, 1))
    #expect(read("אפריל 2025")?.times == day(2025, 4, 1)..<day(2025, 5, 1))
    #expect(read("last april")?.name == .month(day(2025, 4, 1)))
    #expect(read("last month")?.name == .month(day(2026, 11, 1)))
    #expect(read("שבוע שעבר")?.times == day(2026, 12, 13)..<day(2026, 12, 20))
    #expect(read("2025")?.name == .year(2025))
    #expect(read("last year")?.times == day(2025, 1, 1)..<day(2026, 1, 1))
  }

  @Test func seasonsFollowTheSideOfTheEquator() {
    #expect(read("last spring")?.name == .season(.spring, year: 2026))
    #expect(read("last spring")?.times == day(2026, 3, 1)..<day(2026, 6, 1))
    #expect(read("אביב 2025")?.times == day(2025, 3, 1)..<day(2025, 6, 1))
    #expect(read("winter")?.times == day(2026, 12, 1)..<day(2027, 3, 1))
    #expect(read("last winter")?.times == day(2025, 12, 1)..<day(2026, 3, 1))
    #expect(read("spring", region: "AU")?.times == day(2026, 9, 1)..<day(2026, 12, 1))
    #expect(read("winter", region: "NZ")?.times == day(2026, 6, 1)..<day(2026, 9, 1))
  }

  @Test func slashesFollowTheRegion() {
    #expect(read("4/12", region: "US")?.name == .day(day(2026, 4, 12)))
    #expect(read("4/12", region: "GB")?.name == .day(day(2026, 12, 4)))
  }

  @Test(arguments: [
    "", "last", "week", "invoice", "april invoice", "12", "31 february", "2027", "april 2027",
    "may the fourth be with you", "spring sale", "3/4/5/6", "99.99",
  ])
  func otherTextIsNoTime(_ text: String) {
    #expect(read(text) == nil)
  }

  @Test func aMonthThatHasNotComeYetIsTheOneOfLastYear() {
    #expect(read("December", now: day(2026, 1, 5))?.times == day(2025, 12, 1)..<day(2026, 1, 1))
  }
}
