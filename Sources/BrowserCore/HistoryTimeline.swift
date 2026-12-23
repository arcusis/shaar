// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// One page in the timeline: visited, closed, or both.
public struct HistoryTimelineItem: Identifiable, Equatable, Sendable {
  public struct ID: Hashable, Sendable {
    public let profileID: UUID
    public let address: String
  }

  public let id: ID
  public let title: String
  /// The last visit or the last close, whichever is later.
  public let date: Date
  public let visit: BrowserHistoryEntry?
  /// The tab that a click puts back into its Space.
  public let closedTab: ArchivedTab?

  init(id: ID, visit: BrowserHistoryEntry?, closedTab: ArchivedTab?) {
    self.id = id
    self.visit = visit
    self.closedTab = closedTab
    title = closedTab?.closed.recoveryTitle ?? visit?.title ?? id.address
    date = max(visit?.lastVisit ?? .distantPast, closedTab?.closedAt ?? .distantPast)
  }

  public var website: String? { Self.website(of: id.address) }

  static func website(of address: String) -> String? {
    guard let host = URL(string: address)?.host()?.lowercased(), !host.isEmpty else { return nil }
    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
  }

  /// Every word has to be somewhere in the title or the address.
  func contains(_ words: [Substring]) -> Bool {
    guard !words.isEmpty else { return true }
    let address = id.address.removingPercentEncoding ?? id.address
    let text = "\(title) \(visit?.title ?? "") \(address)"
    return words.allSatisfy { text.localizedStandardContains($0) }
  }
}

public struct HistoryTimelineFilter: Equatable, Sendable {
  /// The closed tabs of this Space and the visited pages of its profile. Nil means all Spaces.
  public var spaceID: UUID?
  public var website: String?
  public var dates: Range<Date>?
  public var query: String

  public init(
    spaceID: UUID? = nil, website: String? = nil, dates: Range<Date>? = nil, query: String = ""
  ) {
    self.spaceID = spaceID
    self.website = website
    self.dates = dates
    self.query = query
  }
}

public enum HistoryTimelinePeriod: Hashable, Sendable {
  case today, yesterday
  /// The start of a day two to six days ago.
  case day(Date)
  case lastWeek
  case weeksAgo(Int)
  /// The start of the month.
  case month(Date)

  /// The period of a date and the first moment that belongs to it.
  static func containing(
    _ date: Date, now: Date, calendar: Calendar
  ) -> (period: HistoryTimelinePeriod, start: Date) {
    let today = calendar.startOfDay(for: now)
    let day = calendar.startOfDay(for: date)
    let daysAgo = calendar.dateComponents([.day], from: day, to: today).day ?? 0
    func start(daysAgo: Int) -> Date {
      calendar.date(byAdding: .day, value: -daysAgo, to: today) ?? day
    }
    switch daysAgo {
    case ..<1: return (.today, today)
    case 1: return (.yesterday, day)
    case 2..<7: return (.day(day), day)
    case 7..<14: return (.lastWeek, start(daysAgo: 13))
    case 14..<42:
      let weeks = daysAgo / 7
      return (.weeksAgo(weeks), start(daysAgo: weeks * 7 + 6))
    default:
      let month = calendar.dateInterval(of: .month, for: date)?.start ?? day
      return (.month(month), month)
    }
  }

  public func title(
    language: BrowserLanguage = .currentLaunchLanguage, calendar: Calendar = .current
  ) -> String {
    switch self {
    case .today: BrowserLocalization.string("Today", language: language)
    case .yesterday: BrowserLocalization.string("Yesterday", language: language)
    case .day(let date):
      Self.format(date, .dateTime.weekday(.wide), language: language, calendar: calendar)
    case .lastWeek: BrowserLocalization.string("Last week", language: language)
    case .weeksAgo(let count):
      BrowserLocalization.plural("%d weeks ago", count: count, language: language)
    case .month(let date):
      Self.format(date, .dateTime.month(.wide).year(), language: language, calendar: calendar)
    }
  }

  private static func format(
    _ date: Date, _ style: Date.FormatStyle, language: BrowserLanguage, calendar: Calendar
  ) -> String {
    var style = style.locale(Locale(identifier: language.resolved.localeIdentifier))
    style.calendar = calendar
    style.timeZone = calendar.timeZone
    return date.formatted(style)
  }
}

/// Visited pages and closed tabs in one list, the newest first, in groups by time.
public struct HistoryTimeline: Equatable, Sendable {
  public struct Section: Identifiable, Equatable, Sendable {
    public var id: HistoryTimelinePeriod { period }
    public let period: HistoryTimelinePeriod
    public internal(set) var items: [HistoryTimelineItem]
  }

  /// What the timeline is made of. Private windows save neither visits nor closed tabs.
  public struct Source: Equatable, Sendable {
    public var visits: [BrowserHistoryEntry]
    public var closedTabs: [ArchivedTab]
    /// The Spaces that exist, each with its profile. A closed tab outlives its Space.
    public var profilesBySpace: [UUID: UUID]
    /// A tab that is open again, such as in a window that came back, is not a closed tab.
    public var openTabIDs: Set<UUID>

    public init(
      visits: [BrowserHistoryEntry], closedTabs: [ArchivedTab], profilesBySpace: [UUID: UUID],
      openTabIDs: Set<UUID> = []
    ) {
      self.visits = visits
      self.closedTabs = closedTabs
      self.profilesBySpace = profilesBySpace
      self.openTabIDs = openTabIDs
    }
  }

  public let sections: [Section]
  /// The websites that the filter by website can offer.
  public let websites: [String]

  public init(
    _ source: Source, filter: HistoryTimelineFilter = HistoryTimelineFilter(), now: Date = Date(),
    calendar: Calendar = .current
  ) {
    let words = filter.query.split(whereSeparator: \.isWhitespace)
    let found = Self.pages(of: source, in: filter.spaceID).filter { item in
      filter.dates?.contains(item.date) != false && item.contains(words)
    }
    var websites: Set<String> = []
    var shown: [HistoryTimelineItem] = []
    for item in found {
      let website = item.website
      if let website { websites.insert(website) }
      if filter.website == nil || filter.website == website { shown.append(item) }
    }
    self.websites = websites.sorted()
    sections = Self.sections(of: shown, now: now, calendar: calendar)
  }

  /// Each page once, with its last visit and the tab with it that was closed last.
  private static func pages(of source: Source, in spaceID: UUID?) -> [HistoryTimelineItem] {
    let profile = spaceID.flatMap { source.profilesBySpace[$0] }
    let profiles = Set(source.profilesBySpace.values)
    var visits: [HistoryTimelineItem.ID: BrowserHistoryEntry] = [:]
    for visit in source.visits where spaceID == nil || visit.profileID == profile {
      visits[HistoryTimelineItem.ID(profileID: visit.profileID, address: visit.address)] = visit
    }
    var closed: [HistoryTimelineItem.ID: ArchivedTab] = [:]
    for tab in source.closedTabs {
      let snapshot = tab.closed
      guard spaceID == nil || (snapshot.spaceID == spaceID && snapshot.profileID == profile),
        profiles.contains(snapshot.profileID),
        !source.openTabIDs.contains(tab.id)
      else { continue }
      let id = HistoryTimelineItem.ID(
        profileID: snapshot.profileID, address: snapshot.tab.url.absoluteString)
      if let other = closed[id], other.closedAt >= tab.closedAt { continue }
      closed[id] = tab
    }
    return Set(visits.keys).union(closed.keys).map {
      HistoryTimelineItem(id: $0, visit: visits[$0], closedTab: closed[$0])
    }
  }

  private static func sections(
    of items: [HistoryTimelineItem], now: Date, calendar: Calendar
  ) -> [Section] {
    let sorted = items.sorted {
      $0.date != $1.date ? $0.date > $1.date : $0.id.address < $1.id.address
    }
    var sections: [Section] = []
    var start = Date.distantFuture
    for item in sorted {
      // The items are sorted, so the calendar is asked once per section, not once per item.
      if item.date < start {
        let next = HistoryTimelinePeriod.containing(item.date, now: now, calendar: calendar)
        start = next.start
        sections.append(Section(period: next.period, items: []))
      }
      sections[sections.count - 1].items.append(item)
    }
    return sections
  }
}
