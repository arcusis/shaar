// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

@testable import ArcusisBrowser

/// A year of invented history, for the pictures of the History page.
@MainActor
enum HistoryExample {
  enum Place: Int { case work, research, home }

  @MainActor struct Page {
    let daysAgo: Int
    let minute: Int
    let host: String
    let title: String
    let hebrewTitle: String
    let closedIn: Place?

    init(
      _ daysAgo: Int, _ minute: Int, _ host: String, _ title: String, _ hebrewTitle: String,
      closedIn: Place? = nil
    ) {
      self.daysAgo = daysAgo
      self.minute = minute
      self.host = host
      self.title = title
      self.hebrewTitle = hebrewTitle
      self.closedIn = closedIn
    }

    var url: URL { URL(string: "https://\(host)/\(daysAgo)-\(minute)")! }
    var date: Date {
      HistorySourceFixture.day(ago: daysAgo).addingTimeInterval(Double(minute) * 60)
    }
  }

  /// One window with three Spaces, and a source with the visits and the closed tabs.
  static func make(inHebrew: Bool) throws -> (store: BrowserStore, source: HistorySourceFixture) {
    let profile = BrowserProfile(name: inHebrew ? "סטודיו" : "Studio", tint: .forest)
    func tab(_ title: String, _ hebrewTitle: String, _ host: String, pinned: Bool = false)
      -> BrowserTab
    {
      BrowserTab(
        url: URL(string: "https://\(host)/")!, title: inHebrew ? hebrewTitle : title,
        isPinned: pinned)
    }
    let spaces = [
      BrowserSpace(
        profileID: profile.id, name: inHebrew ? "עבודה" : "Work", symbol: "briefcase",
        tint: .forest,
        tabs: [
          tab("Sprint 48 board", "לוח ספרינט 48", "tracker.example", pinned: true),
          tab("Release checklist 2.4", "רשימת בדיקות לגרסה 2.4", "docs.example", pinned: true),
          tab("Reader toolbar", "סרגל הקריאה", "palette.example", pinned: true),
          tab("Keep the reading position", "שמירת מקום הקריאה", "code.example"),
          tab("Inbox", "דואר נכנס", "mail.example"),
          tab("Viewport and layout", "אזור התצוגה", "almanac.example"),
        ]),
      BrowserSpace(
        profileID: profile.id, name: inHebrew ? "מחקר" : "Research", symbol: "book", tint: .ocean),
      BrowserSpace(
        profileID: profile.id, name: inHebrew ? "בית" : "Home", symbol: "house", tint: .rose),
    ]
    let source = HistorySourceFixture()
    for page in pages {
      let title = inHebrew ? page.hebrewTitle : page.title
      source.visits.append(
        HistoryVisit(address: page.url.absoluteString, title: title, date: page.date))
      guard let place = page.closedIn else { continue }
      source.closed.append(
        ArchivedTab(
          closed: ClosedBrowserTab(
            tab: BrowserTab(url: page.url, title: title), spaceID: spaces[place.rawValue].id,
            profileID: profile.id, index: 0),
          closedAt: page.date))
    }
    source.visits.sort { $0.date > $1.date }
    for daysAgo in 1..<HistoryPageLayout.daysOfAYear {
      source.pagesOfOtherDays[HistorySourceFixture.day(ago: daysAgo)] = pagesOfOtherDay(daysAgo)
    }
    let store = BrowserStore(
      session: try BrowserSession(
        profiles: [profile], spaces: spaces, selectedSpaceID: spaces[0].id,
        favorites: ["mail", "docs", "tracker", "atlasmaps"].map { (name: String) in
          BrowserFavorite(
            profileID: profile.id, originalURL: URL(string: "https://\(name).example")!,
            title: name)
        }))
    return (store, source)
  }

  /// Quiet weekends, two weeks away in August, and the same number every time.
  private static func pagesOfOtherDay(_ daysAgo: Int) -> Int {
    let calendar = HistorySourceFixture.calendar
    let day = HistorySourceFixture.day(ago: daysAgo)
    func some(_ kind: Double) -> Double {
      let value = sin(Double(daysAgo) * 12.9898 + kind * 78.233) * 43758.5453
      return value - value.rounded(.down)
    }
    let parts = calendar.dateComponents([.month, .day], from: day)
    if parts.month == 8, (3...16).contains(parts.day ?? 0) { return some(1) < 0.7 ? 0 : 2 }
    let isWeekend = [1, 7].contains(calendar.component(.weekday, from: day))
    return Int(30 * (isWeekend ? 0.06 + 0.28 * some(2) : 0.42 + 0.5 * some(3)))
  }

  static let pages = [
    // 2026-12-24
    Page(0, 1008, "tracker.example", "Release 2.4: open items", "גרסה 2.4: פריטים פתוחים"),
    Page(
      0, 1001, "code.example", "Keep the reading position after a reload",
      "שמירת מקום הקריאה אחרי טעינה מחדש"),
    Page(0, 982, "docs.example", "Release checklist 2.4", "רשימת בדיקות לגרסה 2.4"),
    Page(0, 965, "mail.example", "Inbox", "דואר נכנס"),
    Page(
      0, 958, "docs.example", "Support answers for the new reader", "תשובות תמיכה למצב הקריאה החדש",
      closedIn: .research),
    Page(0, 932, "palette.example", "Reader toolbar, final colours", "סרגל הקריאה, צבעים סופיים"),
    Page(
      0, 846, "coastline.example", "Haven to Eastbridge, 2 January",
      "מנמל האבן לגשר המזרחי, 2 בינואר", closedIn: .home),
    Page(0, 838, "coastline.example", "Timetable from 28 December", "לוח זמנים מ־28 בדצמבר"),
    Page(0, 831, "atlasmaps.example", "Eastbridge Old Harbour", "הנמל הישן, הגשר המזרחי"),
    Page(0, 800, "slowkitchen.example", "Red lentil soup with lemon", "מרק עדשים אדומות עם לימון"),
    Page(
      0, 772, "ledger.example", "Harbour bridge opens a month early", "גשר הנמל נפתח חודש לפני הזמן"
    ),
    Page(
      0, 696, "tracker.example", "Reader jumps to the top after a reload",
      "מצב הקריאה קופץ למעלה אחרי טעינה מחדש"),
    Page(0, 691, "tracker.example", "Issues in release 2.4", "תקלות בגרסה 2.4"),
    Page(0, 684, "tracker.example", "Sprint 48 board", "לוח ספרינט 48"),
    Page(0, 679, "tracker.example", "Reader: all issues", "מצב קריאה: כל התקלות"),
    Page(0, 668, "tracker.example", "My work this week", "העבודה שלי השבוע"),
    Page(
      0, 647, "almanac.example", "How scroll anchoring works", "איך עובד עיגון גלילה",
      closedIn: .research),
    Page(0, 640, "almanac.example", "Viewport and layout", "אזור התצוגה ופריסת הדף"),
    Page(
      0, 612, "makers.example", "Restoring a scroll position without a jump",
      "שחזור מיקום גלילה בלי קפיצה"),
    Page(0, 595, "docs.example", "Meeting notes, 24 December", "סיכום פגישה, 24 בדצמבר"),
    Page(0, 511, "mail.example", "Team newsletter, week 52", "עלון הצוות, שבוע 52"),
    Page(0, 504, "meadowbank.example", "December statement", "דף חשבון לדצמבר"),
    // 2026-12-23
    Page(
      1, 1092, "slowkitchen.example", "Potato pancakes, crisp edges", "לביבות תפוחי אדמה פריכות"),
    Page(1, 1060, "code.example", "Reader position: first version", "מקום הקריאה: גרסה ראשונה"),
    Page(1, 1022, "code.example", "Store the offset with the tab", "שמירת המיקום יחד עם הלשונית"),
    Page(1, 990, "docs.example", "What changes in 2.4", "מה משתנה בגרסה 2.4", closedIn: .work),
    Page(1, 895, "palette.example", "Reader toolbar, second round", "סרגל הקריאה, סבב שני"),
    Page(1, 860, "palette.example", "Icon set, 16 points", "סט אייקונים, 16 נקודות"),
    Page(1, 708, "tracker.example", "Sprint 48 board", "לוח ספרינט 48"),
    Page(1, 670, "makers.example", "Best practice for long lists", "רשימות ארוכות: מה עובד"),
    Page(1, 560, "mail.example", "Inbox", "דואר נכנס"),
    // 2026-12-22
    Page(
      2, 1274, "harbourhouse.example", "Harbour House, Eastbridge: rooms",
      "בית הנמל, הגשר המזרחי: חדרים", closedIn: .home),
    Page(
      2, 1262, "atlasmaps.example", "Eastbridge station to the harbour", "מתחנת הגשר המזרחי אל הנמל"
    ),
    Page(2, 1247, "ledger.example", "A weekend in Eastbridge", "סוף שבוע בגשר המזרחי"),
    Page(2, 978, "docs.example", "Roadmap for the first quarter", "תוכנית לרבעון הראשון"),
    Page(2, 905, "code.example", "Faster start with many tabs", "הפעלה מהירה עם הרבה לשוניות"),
    Page(2, 810, "tracker.example", "Slow start with 400 tabs", "הפעלה איטית עם 400 לשוניות"),
    Page(2, 602, "mail.example", "Inbox", "דואר נכנס"),
    // 2026-12-21
    Page(3, 1046, "palette.example", "Reader toolbar, first round", "סרגל הקריאה, סבב ראשון"),
    Page(
      3, 1004, "docs.example", "Notes from three interviews", "סיכום של שלושה ראיונות",
      closedIn: .research),
    Page(3, 910, "docs.example", "Interview guide", "מדריך לראיון"),
    Page(3, 756, "almanac.example", "Reading speed and line length", "מהירות קריאה ואורך שורה"),
    Page(3, 740, "almanac.example", "Typography for long texts", "טיפוגרפיה לטקסט ארוך"),
    Page(3, 584, "tracker.example", "Sprint 48 planning", "תכנון ספרינט 48"),
    Page(3, 545, "mail.example", "Inbox", "דואר נכנס"),
    // 2026-11-14
    Page(
      40, 631, "coastline.example", "Haven to Eastbridge, weekend fares",
      "מנמל האבן לגשר המזרחי, מחירי סוף שבוע"),
    Page(40, 612, "makers.example", "Eastbridge meetup in January", "מפגש בגשר המזרחי בינואר"),
    // 2026-04-12
    Page(
      256, 1192, "harbourhouse.example", "Harbour House, Eastbridge: your booking",
      "בית הנמל, הגשר המזרחי: ההזמנה שלך", closedIn: .home),
    Page(
      256, 1180, "atlasmaps.example", "Eastbridge: walks along the coast",
      "הגשר המזרחי: מסלולים לאורך החוף"),
    Page(256, 1161, "slowkitchen.example", "Fish stew from Eastbridge", "תבשיל דגים מהגשר המזרחי"),
    Page(
      256, 1138, "almanac.example", "Eastbridge, a short history", "הגשר המזרחי, היסטוריה קצרה",
      closedIn: .research),
    Page(256, 1111, "atlasmaps.example", "Coast path, day two", "שביל החוף, יום שני"),
    Page(256, 1104, "atlasmaps.example", "Coast path, day one", "שביל החוף, יום ראשון"),
    Page(
      256, 1066, "coastline.example", "Haven to Lowmere, 12 June", "מנמל האבן לאגם השפל, 12 ביוני"),
    Page(256, 1050, "coastline.example", "Seats and bicycles", "מושבים ואופניים"),
    Page(256, 682, "slowkitchen.example", "Lemon cake with almonds", "עוגת לימון ושקדים"),
    Page(256, 650, "ledger.example", "Ten quiet villages by the sea", "עשרה כפרים שקטים ליד הים"),
    // 2026-03-03
    Page(296, 795, "ledger.example", "Eastbridge gets a new station", "תחנה חדשה בגשר המזרחי"),
    Page(
      296, 782, "coastline.example", "Eastbridge line: works in spring",
      "קו הגשר המזרחי: עבודות באביב"),
    // 2026-04-11
    Page(257, 962, "makers.example", "What to pack for a week of rain", "מה לארוז לשבוע של גשם"),
    Page(257, 734, "slowkitchen.example", "Bread without kneading", "לחם בלי לישה"),
    Page(257, 575, "meadowbank.example", "Travel card", "כרטיס לנסיעות"),
    // 2026-04-10
    Page(258, 1075, "tracker.example", "Release 2.0: open items", "גרסה 2.0: פריטים פתוחים"),
    Page(258, 1040, "code.example", "Remember the window size", "זכירת גודל החלון"),
    Page(
      258, 912, "docs.example", "Release checklist 2.0", "רשימת בדיקות לגרסה 2.0", closedIn: .work),
    Page(258, 880, "palette.example", "Settings, new icons", "הגדרות, אייקונים חדשים"),
    Page(258, 550, "mail.example", "Inbox", "דואר נכנס"),
  ]
}
