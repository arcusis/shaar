// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A visit as the engine lists it by day: each address once a day, with its last visit on it.
public struct HistoryVisit: Equatable, Sendable {
  public let address: String
  public let title: String
  public let date: Date

  public init(address: String, title: String, date: Date) {
    self.address = address
    self.title = title
    self.date = date
  }
}

/// A page on one day: visited, closed as a tab, or both.
public struct HistoryDayPage: Identifiable, Equatable, Sendable {
  public struct ID: Hashable, Sendable {
    public let day: Date
    public let address: String
  }

  public let id: ID
  public let title: String
  /// The last visit or the last close on this day, whichever is later.
  public let date: Date
  public let wasVisited: Bool
  /// The tab that Reopen puts back into its Space.
  public let closedTab: ArchivedTab?

  public var website: String? { HistoryDays.website(of: id.address) }

  init(day: Date, address: String, visit: HistoryVisit?, closedTab: ArchivedTab?) {
    id = ID(day: day, address: address)
    wasVisited = visit != nil
    self.closedTab = closedTab
    let titles = [closedTab?.closed.recoveryTitle, visit?.title]
    title = titles.lazy.compactMap { $0 }.first { !$0.isEmpty } ?? address
    date = max(visit?.date ?? .distantPast, closedTab?.closedAt ?? .distantPast)
  }
}

public struct HistoryDay: Identifiable, Equatable, Sendable {
  /// The first moment of the day.
  public let id: Date
  public let pages: [HistoryDayPage]

  public init(id: Date, pages: [HistoryDayPage]) {
    self.id = id
    self.pages = pages
  }
}

/// What the History page shows. The engine applies all but the Space, which it does not know.
public struct HistoryFilter: Equatable, Sendable {
  public var profileID: UUID
  /// The closed tabs of this Space and the visited pages of its profile. Nil means all Spaces.
  public var spaceID: UUID?
  public var website: String?
  public var search: String

  public init(
    profileID: UUID, spaceID: UUID? = nil, website: String? = nil, search: String = ""
  ) {
    self.profileID = profileID
    self.spaceID = spaceID
    self.website = website
    self.search = search
  }

  func includes(_ tab: ArchivedTab) -> Bool {
    let address = tab.closed.tab.url.absoluteString
    return tab.closed.profileID == profileID
      && (spaceID == nil || tab.closed.spaceID == spaceID)
      && (website == nil || HistoryDays.website(of: address) == website)
      && HistoryDays.contains(search, in: tab.closed.recoveryTitle ?? "", address: address)
  }
}

/// Visited pages and closed tabs, day by day.
public enum HistoryDays {
  /// - Parameters:
  ///   - visits: What the engine answered for the filter.
  ///   - openTabIDs: A tab that is open again, such as in a window that came back, is not closed.
  ///   - times: What the visits cover. Closed tabs of other times would be alone on their day.
  public static func list(
    visits: [HistoryVisit], closedTabs: [ArchivedTab], openTabIDs: Set<UUID>,
    filter: HistoryFilter, times: Range<Date>, calendar: Calendar = .current
  ) -> [HistoryDay] {
    var days = DaysOfDates(calendar: calendar)
    var visited: [HistoryDayPage.ID: HistoryVisit] = [:]
    for visit in visits {
      let id = HistoryDayPage.ID(day: days.start(of: visit.date), address: visit.address)
      if let known = visited[id], known.date >= visit.date { continue }
      visited[id] = visit
    }
    var closed: [HistoryDayPage.ID: ArchivedTab] = [:]
    for tab in closedTabs
    where times.contains(tab.closedAt) && !openTabIDs.contains(tab.id) && filter.includes(tab) {
      let id = HistoryDayPage.ID(
        day: days.start(of: tab.closedAt), address: tab.closed.tab.url.absoluteString)
      if let known = closed[id], known.closedAt >= tab.closedAt { continue }
      closed[id] = tab
    }
    let pages = Set(visited.keys).union(closed.keys).map { id in
      HistoryDayPage(
        day: id.day, address: id.address, visit: visited[id], closedTab: closed[id])
    }
    return Dictionary(grouping: pages, by: \.id.day)
      .map { day, pages in HistoryDay(id: day, pages: pages.sorted(by: isEarlierInTheList)) }
      .sorted { $0.id > $1.id }
  }

  private static func isEarlierInTheList(_ one: HistoryDayPage, _ other: HistoryDayPage) -> Bool {
    one.date != other.date ? one.date > other.date : one.id.address < other.id.address
  }

  /// The host in lower case and without "www.", as the engine compares it.
  public static func website(of address: String) -> String? {
    guard let host = URL(string: address)?.host()?.lowercased(), !host.isEmpty else { return nil }
    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
  }

  /// Every word has to be somewhere in the title or the address.
  static func contains(_ search: String, in title: String, address: String) -> Bool {
    let words = search.split(whereSeparator: \.isWhitespace)
    guard !words.isEmpty else { return true }
    let text = "\(title) \(address) \(address.removingPercentEncoding ?? "")"
    return words.allSatisfy { text.localizedStandardContains($0) }
  }
}

/// Asks the calendar once for each day, not for each date. The dates come in order, more or less.
private struct DaysOfDates {
  let calendar: Calendar
  private var day: DateInterval?

  init(calendar: Calendar) { self.calendar = calendar }

  mutating func start(of date: Date) -> Date {
    if let day, day.start <= date, date < day.end { return day.start }
    day = calendar.dateInterval(of: .day, for: date)
    return day?.start ?? calendar.startOfDay(for: date)
  }
}
