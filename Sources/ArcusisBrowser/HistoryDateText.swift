// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

/// The names of days and times on the History page.
struct HistoryDateText {
  var calendar: Calendar
  var today: Date
  var locale = PanelsL10n.formattingLocale()

  init(calendar: Calendar, today: Date, locale: Locale = PanelsL10n.formattingLocale()) {
    self.calendar = calendar
    self.today = today
    self.locale = locale
    self.calendar.locale = locale
  }

  /// "Today", "Yesterday" or the weekday.
  func title(_ day: Date) -> String { relativeName(day) ?? weekday(day) }

  /// What the title does not say: "Thursday, 24 December" or "12 April".
  func date(_ day: Date) -> String {
    relativeName(day) == nil
      ? dayAndMonth(day) : format(day, .dateTime.weekday(.wide).day().month(.wide))
  }

  /// "Thursday, 22 pages" under Today, and "22 pages" under a weekday.
  func summary(_ day: Date, pages: Int) -> String {
    let pages = PanelsL10n.plural("%d pages", count: pages)
    return relativeName(day) == nil ? pages : "\(weekday(day)), \(pages)"
  }

  /// A day can be reached directly, without first hearing the month or a section heading.
  func spokenDay(_ day: Date, pages: Int? = nil, isMatch: Bool = false) -> String {
    var parts = [title(day), date(day)]
    if let pages { parts.append(PanelsL10n.plural("%d pages", count: pages)) }
    if isMatch { parts.append(PanelsL10n.string("Search result")) }
    return parts.joined(separator: ", ")
  }

  func dayAndMonth(_ day: Date) -> String {
    calendar.isDate(day, equalTo: today, toGranularity: .year)
      ? format(day, .dateTime.day().month(.wide))
      : format(day, .dateTime.day().month(.wide).year())
  }

  func number(_ day: Date) -> String { calendar.component(.day, from: day).formatted() }
  func month(_ day: Date) -> String { format(day, .dateTime.month(.wide).year()) }
  func time(_ date: Date) -> String { format(date, .dateTime.hour().minute()) }

  /// Under the bars, with the year where it begins.
  func shortMonth(_ day: Date) -> String {
    let isJanuary = calendar.component(.month, from: day) == 1
    return format(
      day, isJanuary ? .dateTime.month(.abbreviated).year() : .dateTime.month(.abbreviated))
  }

  func name(_ time: HistoryTypedTime) -> String {
    switch time.name {
    case .day(let day): "\(title(day)), \(dayAndMonth(day))"
    case .week: PanelsL10n.string("Last week")
    case .month(let month): self.month(month)
    case .season(let season, let year): "\(name(season)) \(yearName(year))"
    case .year(let year): yearName(year)
    }
  }

  private func yearName(_ year: Int) -> String { year.formatted(.number.grouping(.never)) }

  private func name(_ season: HistoryTypedTime.Season) -> String {
    switch season {
    case .spring: PanelsL10n.string("Spring")
    case .summer: PanelsL10n.string("Summer")
    case .autumn: PanelsL10n.string("Autumn")
    case .winter: PanelsL10n.string("Winter")
    }
  }

  private func relativeName(_ day: Date) -> String? {
    switch calendar.dateComponents([.day], from: day, to: today).day {
    case 0: PanelsL10n.string("Today")
    case 1: PanelsL10n.string("Yesterday")
    default: nil
    }
  }

  private func weekday(_ day: Date) -> String { format(day, .dateTime.weekday(.wide)) }

  private func format(_ date: Date, _ style: Date.FormatStyle) -> String {
    var style = style.locale(locale)
    style.calendar = calendar
    style.timeZone = calendar.timeZone
    return date.formatted(style)
  }
}
