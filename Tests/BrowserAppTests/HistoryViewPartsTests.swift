// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import Foundation
import SwiftUI
import Testing

@testable import ArcusisBrowser

@MainActor @Suite struct HistoryViewPartsTests {
  private let calendar = HistorySourceFixture.calendar
  private let today = HistorySourceFixture.day(ago: 0)

  /// At the edge of the window it would be cut off.
  @Test func theNameOfADayStaysOverTheBars() {
    #expect(HistoryBars.start(of: 100, around: 300, within: 600) == 250)
    #expect(HistoryBars.start(of: 100, around: 599, within: 600) == 500)
    #expect(HistoryBars.start(of: 100, around: 2, within: 600) == 0)
  }

  @Test(arguments: [
    (1224, 365, true), (1500, 365, true), (900, 257, true), (684, 212, false), (484, 145, false),
  ])
  func aNarrowPageShowsFewerDays(_ width: CGFloat, _ days: Int, _ isWide: Bool) {
    let layout = HistoryPageLayout(width: width)
    #expect(layout.barDays == days && layout.isWide == isWide)
    #expect(CGFloat(layout.barDays) * layout.barPitch <= width - 2 * layout.inset + 0.01)
  }

  @Test func theBarsEndWithTodayOrGoBackByWholePages() {
    let now = HistoryBarDays(
      count: 365, showing: today, today: today, pages: [:], calendar: calendar)
    #expect(now.days.last == today && now.days.first == HistorySourceFixture.day(ago: 364))

    let old = HistorySourceFixture.day(ago: 800)
    let past = HistoryBarDays(
      count: 365, showing: old, today: today, pages: [:], calendar: calendar)
    #expect(past.days.last == HistorySourceFixture.day(ago: 730) && past.days.contains(old))
  }

  @Test func oneDayWithManyPagesDoesNotFlattenTheOthers() {
    var pages = Dictionary(
      uniqueKeysWithValues: (0..<100).map { (HistorySourceFixture.day(ago: $0), 40) })
    pages[today] = 9000
    let bars = HistoryBarDays(
      count: 100, showing: today, today: today, pages: pages, calendar: calendar)
    #expect(bars.shares.allSatisfy { $0 == 1 })
  }

  /// Any colour that somebody chose for a Space has to be readable on the page.
  @Test(arguments: [
    (0, 0, 0), (255, 255, 255), (255, 255, 0), (0, 0, 255), (112, 166, 133), (207, 135, 156),
  ])
  func theAccentIsReadable(_ red: UInt8, _ green: UInt8, _ blue: UInt8) {
    let rgb = SpaceRGBColor(red: red, green: green, blue: blue)
    for page in [1, 0x1E / 255.0] {
      let card = NSColor(srgbRed: page, green: page, blue: page, alpha: 1)
      #expect(
        HistoryColors.contrast(HistoryColors.readable(rgb, on: page), card)
          >= HistoryColors.contrast - 0.01)
    }
  }

  @Test func daysHaveTheirNames() {
    let text = HistoryDateText(
      calendar: calendar, today: today, locale: Locale(identifier: "en_GB"))
    #expect(text.date(today) == "Thursday 24 December")
    let day = HistorySourceFixture.day(ago: 12)
    #expect(text.title(day) == "Saturday" && text.date(day) == "12 December")
    #expect(text.date(HistorySourceFixture.day(ago: 400)) == "19 November 2025")
    #expect(text.shortMonth(HistorySourceFixture.day(ago: 357)) == "Jan 2026")
  }

  /// A selected row shows the same buttons as the row under the pointer. A click on Reopen must not
  /// hit the trash because it came there.
  @Test func reopenStaysInItsPlaceWhenTheOtherButtonsAppear() async throws {
    let example = try HistoryExample.make(inHebrew: false)
    let model = HistoryPageModel(
      source: example.source, profileID: example.store.session.selectedSpace.profileID,
      calendar: calendar, now: { HistorySourceFixture.now })
    model.open()
    #expect(await eventually { model.hasAnswer })
    let page = try #require(model.pages.first { $0.closedTab != nil })
    let colors = HistoryColors(space: example.store.session.selectedSpace, scheme: .light)

    func buttons(isSelected: Bool) throws -> (reopen: NSRect, hasTrash: Bool) {
      let row = HistoryRow(
        page: page, icon: nil, spaceName: "Work", search: "", isSelected: isSelected,
        isCompact: false, text: HistoryDateText(calendar: calendar, today: today), colors: colors,
        actions: HistoryRowActions(
          open: { _ in }, openInBackground: { _ in }, reopen: { _ in }, delete: { _ in },
          deleteWebsite: { _ in }, showWebsite: { _ in }, copyLink: { _ in }))
      let unseen = UnseenPage(row, size: NSSize(width: 760, height: HistoryRow.height))
      defer { unseen.close() }
      return (
        try #require(unseen.button(PanelsL10n.string("Reopen"))).frame,
        unseen.button(PanelsL10n.string("Delete from History")) != nil
      )
    }
    let (resting, active) = (try buttons(isSelected: false), try buttons(isSelected: true))
    #expect(!resting.hasTrash && active.hasTrash)
    #expect(resting.reopen == active.reopen)
  }

  @Test func everyWordOfTheSearchIsMarked() {
    let title = HistoryMarks.marked("Café Menu, menu", search: "MENU cafe", color: .green)
    let marked = title.runs.filter { $0.backgroundColor != nil }
      .map { String(title[$0.range].characters) }
    #expect(marked == ["Café", "Menu", "menu"])
  }
}
