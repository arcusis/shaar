// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Reads a time that somebody typed into the search of the history, such as "yesterday",
/// "12 April", "last spring" or "אפריל 2025".
public struct HistoryTypedTime: Equatable, Sendable {
  public enum Name: Equatable, Sendable {
    case day(Date)
    case week
    case month(Date)
    case season(Season, year: Int)
    case year(Int)
  }
  public enum Season: Int, CaseIterable, Sendable { case spring, summer, autumn, winter }

  public let name: Name
  public let times: Range<Date>

  /// Nil if the text is not a time, or is one that has not begun yet.
  public init?(_ text: String, now: Date = Date(), calendar: Calendar = .current) {
    var words = Self.words(in: text)
    guard !words.isEmpty, words.count <= 4 else { return nil }
    let isLast = Self.takeAny(of: Self.lastWords, from: &words)
    let reader = Reader(words: words, isLast: isLast, now: now, calendar: calendar)
    guard let found = reader.read(), found.times.lowerBound <= now else { return nil }
    self = found
  }

  private init(name: Name, times: Range<Date>) {
    self.name = name
    self.times = times
  }

  private static let lastWords: Set<String> = ["last", "שעבר", "שעברה", "האחרון", "האחרונה"]

  private static func words(in text: String) -> [String] {
    text.lowercased()
      .replacing(/(\d)(?:st|nd|rd|th)\b/) { String($0.output.1) }
      .split { $0.isWhitespace || $0 == "," }
      .map(String.init)
      .filter { !["in", "on", "the", "of", "יום"].contains($0) }
  }

  private static func takeAny(of known: Set<String>, from words: inout [String]) -> Bool {
    guard let index = words.firstIndex(where: known.contains) else { return false }
    words.remove(at: index)
    return true
  }

  private struct Reader {
    let words: [String]
    let isLast: Bool
    let now: Date
    let calendar: Calendar

    private var thisYear: Int { calendar.component(.year, from: now) }

    func read() -> HistoryTypedTime? {
      if words.count == 1, let time = singleWord(words[0]) { return time }
      return season() ?? dayOrMonth()
    }

    private func singleWord(_ word: String) -> HistoryTypedTime? {
      switch word {
      case "today", "היום": return day(now)
      case "yesterday", "אתמול": return day(daysAgo: 1)
      case "week", "שבוע", "השבוע": return isLast ? period(.weekOfYear) { _ in .week } : nil
      case "month", "חודש", "החודש": return isLast ? period(.month) { .month($0) } : nil
      case "year", "שנה", "השנה": return isLast ? year(thisYear - 1) : nil
      default: break
      }
      if let weekday = index(of: word, in: \.standaloneWeekdaySymbols, \.shortWeekdaySymbols) {
        let today = calendar.component(.weekday, from: now)
        let distance = (today - (weekday + 1) + 7) % 7
        return day(daysAgo: distance == 0 && isLast ? 7 : distance)
      }
      return number(word).flatMap { $0 >= 1000 ? year($0) : nil }
    }

    private func season() -> HistoryTypedTime? {
      guard let first = words.first, let season = Self.seasons[first], words.count <= 2 else {
        return nil
      }
      if words.count == 2 {
        guard let year = number(words[1]), year >= 1000 else { return nil }
        return self.season(season, year: year)
      }
      // The newest one that has begun, or with "last" the newest one that is over.
      return (0...2).lazy
        .compactMap { self.season(season, year: self.thisYear - $0) }
        .first { isLast ? $0.times.upperBound <= now : $0.times.lowerBound <= now }
    }

    /// The meteorological seasons. South of the equator they are half a year apart, and the one
    /// over New Year has the name of the year in which it begins.
    private func season(_ season: Season, year: Int) -> HistoryTypedTime? {
      let isSouthern = Self.southernRegions.contains(calendar.locale?.region?.identifier ?? "")
      let firstMonth = (2 + season.rawValue * 3 + (isSouthern ? 6 : 0)) % 12 + 1
      guard let start = date(year: year, month: firstMonth, day: 1),
        let end = calendar.date(byAdding: .month, value: 3, to: start)
      else { return nil }
      return HistoryTypedTime(name: .season(season, year: year), times: start..<end)
    }

    /// "April", "April 2025", "12 April", "April 12 2025", "12.4", "12/4/2025".
    private func dayOrMonth() -> HistoryTypedTime? {
      if words.count == 1, let time = numericDate(words[0]) { return time }
      guard
        let monthAt = words.firstIndex(where: { month($0) != nil }),
        let month = month(words[monthAt])
      else { return nil }
      var numbers: [Int] = []
      for (index, word) in words.enumerated() where index != monthAt {
        guard let number = number(word) else { return nil }
        numbers.append(number)
      }
      let year = numbers.first { $0 >= 1000 }
      let days = numbers.filter { $0 < 1000 }
      guard days.count <= 1, days.count + (year == nil ? 0 : 1) == numbers.count else { return nil }
      if let day = days.first { return self.day(day, month: month, year: year) }
      return newest(year: year) { year in
        guard let start = date(year: year, month: month, day: 1),
          let times = calendar.dateInterval(of: .month, for: start)
        else { return nil }
        return HistoryTypedTime(name: .month(start), times: times.start..<times.end)
      }
    }

    private func numericDate(_ word: String) -> HistoryTypedTime? {
      let parts = word.split(whereSeparator: { "./-".contains($0) }).map { Int($0) }
      guard (2...3).contains(parts.count), !parts.contains(nil) else { return nil }
      var numbers = parts.compactMap { $0 }
      if numbers[0] >= 1000 { numbers.reverse() }
      // Only a date with slashes is written with the month first, and only in some regions.
      let format = DateFormatter.dateFormat(
        fromTemplate: "dM", options: 0, locale: calendar.locale ?? .current)
      if word.contains("/"), format?.hasPrefix("M") == true { numbers.swapAt(0, 1) }
      let year = numbers.count == 3 ? (numbers[2] < 100 ? 2000 + numbers[2] : numbers[2]) : nil
      return day(numbers[0], month: numbers[1], year: year)
    }

    private func day(_ day: Int, month: Int, year: Int?) -> HistoryTypedTime? {
      newest(year: year) { year in date(year: year, month: month, day: day).flatMap { self.day($0) }
      }
    }

    /// Without a year it is the last time that this was, so "December" in January is over.
    private func newest(
      year: Int?, _ make: (Int) -> HistoryTypedTime?
    ) -> HistoryTypedTime? {
      if let year { return make(year) }
      let years = isLast ? [thisYear - 1] : [thisYear, thisYear - 1]
      return years.lazy.compactMap(make).first { $0.times.lowerBound <= now }
    }

    private func year(_ year: Int) -> HistoryTypedTime? {
      guard let start = date(year: year, month: 1, day: 1),
        let times = calendar.dateInterval(of: .year, for: start)
      else { return nil }
      return HistoryTypedTime(name: .year(year), times: times.start..<times.end)
    }

    /// The week or the month before this one.
    private func period(_ unit: Calendar.Component, name: (Date) -> Name) -> HistoryTypedTime? {
      guard let before = calendar.date(byAdding: unit, value: -1, to: now),
        let times = calendar.dateInterval(of: unit, for: before)
      else { return nil }
      return HistoryTypedTime(name: name(times.start), times: times.start..<times.end)
    }

    private func day(daysAgo: Int) -> HistoryTypedTime? {
      calendar.date(byAdding: .day, value: -daysAgo, to: now).flatMap { day($0) }
    }

    private func day(_ date: Date) -> HistoryTypedTime? {
      calendar.dateInterval(of: .day, for: date).map {
        HistoryTypedTime(name: .day($0.start), times: $0.start..<$0.end)
      }
    }

    /// Nil for a day that the month does not have.
    private func date(year: Int, month: Int, day: Int) -> Date? {
      let parts = DateComponents(year: year, month: month, day: day)
      guard let date = calendar.date(from: parts),
        calendar.component(.month, from: date) == month,
        calendar.component(.day, from: date) == day
      else { return nil }
      return date
    }

    private func number(_ word: String) -> Int? {
      Int(word).flatMap { (1...9999).contains($0) ? $0 : nil }
    }

    private func month(_ word: String) -> Int? {
      index(of: word, in: \.standaloneMonthSymbols, \.shortMonthSymbols).map { $0 + 1 }
    }

    /// In English and in Hebrew, where "in April" is one word.
    private func index(of word: String, in names: KeyPath<Calendar, [String]>...) -> Int? {
      let spellings = [word, word.hasPrefix("ב") ? String(word.dropFirst()) : word]
      for language in ["en_US", "he_IL"] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: language)
        for path in names {
          let found = calendar[keyPath: path].firstIndex { name in
            let name = name.lowercased().replacing("יום ", with: "")
            return spellings.contains(name)
              || spellings.contains(name.trimmingCharacters(in: .punctuationCharacters))
          }
          if let found { return found }
        }
      }
      return nil
    }

    private static let seasons: [String: Season] = [
      "spring": .spring, "אביב": .spring, "באביב": .spring,
      "summer": .summer, "קיץ": .summer, "בקיץ": .summer,
      "autumn": .autumn, "fall": .autumn, "סתיו": .autumn, "בסתיו": .autumn,
      "winter": .winter, "חורף": .winter, "בחורף": .winter,
    ]
    private static let southernRegions: Set<String> = [
      "AR", "AU", "BO", "BR", "BW", "CL", "FJ", "LS", "MG", "MZ", "NA", "NZ", "PE", "PY", "SZ",
      "UY", "ZA", "ZM", "ZW",
    ]
  }
}
