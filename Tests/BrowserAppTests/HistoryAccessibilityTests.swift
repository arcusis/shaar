// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import XCTest

@testable import ArcusisBrowser

/// Exercises the actual AppKit accessibility elements without showing a window or opening a menu.
@MainActor
final class HistoryAccessibilityTests: XCTestCase {
  private var text: HistoryDateText {
    HistoryDateText(
      calendar: HistorySourceFixture.calendar, today: HistorySourceFixture.day(ago: 0))
  }

  func testDaysAndActionsAreReachableWithoutHover() async throws {
    let (page, model) = try await open(width: 1200)
    defer { page.close() }
    let elements = page.elements
    let rows = elements.filter { $0.role == .button && $0.text.contains("again.example") }
    XCTAssertEqual(rows.count, 2)
    for (index, row) in rows.enumerated() {
      XCTAssertTrue(row.text.contains(text.dayAndMonth(HistorySourceFixture.day(ago: index))))
      XCTAssertTrue(
        row.customActions.map(\.name).contains(PanelsL10n.string("Delete from History")))
    }
    let previous = try XCTUnwrap(page.button(PanelsL10n.string("Previous month")))
    XCTAssertFalse(try XCTUnwrap(page.button(PanelsL10n.string("Next month"))).isEnabled)
    page.press(previous)
    let next = try XCTUnwrap(page.button(PanelsL10n.string("Next month")))
    XCTAssertTrue(next.isEnabled)
    page.press(next)
    let yesterday = HistorySourceFixture.day(ago: 1)
    let day = try XCTUnwrap(page.button(text.spokenDay(yesterday, pages: 1)))
    page.press(day)
    // The list reload runs on the main actor. Let that task finish before reading the new tree.
    for _ in 0..<500 where model.shownDay != yesterday {
      try await Task.sleep(for: .milliseconds(10))
    }
    page.settle()
    XCTAssertEqual(model.shownDay, yesterday)
    let delete = try XCTUnwrap(page.element("history.delete-day"))
    XCTAssertTrue(delete.text.contains(text.dayAndMonth(yesterday)))
    page.press(delete, until: { model.undoable != nil })
    XCTAssertTrue(model.pages.isEmpty)
    let undo = try XCTUnwrap(page.button(PanelsL10n.string("Undo")))
    page.press(undo, until: { model.undoable == nil })
    XCTAssertEqual(model.pages.map(\.id.day), [yesterday])
  }

  func testSearchAndFiltersAcrossLayouts() async throws {
    for width: CGFloat in [540, 1200] {
      let (page, model) = try await open(width: width)
      defer { page.close() }
      XCTAssertEqual(page.element("history.search")?.text, PanelsL10n.string("Search History"))
      XCTAssertEqual(page.element("history.bars")?.text, PanelsL10n.string("Days"))
      let profile = BrowserLanguage.currentLaunchLanguage == .hebrew ? "סטודיו" : "Studio"
      for (id, label, value) in [
        ("profile", "Profile", profile), ("space", "Space", PanelsL10n.string("All Spaces")),
        ("website", "Website", PanelsL10n.string("All Websites")),
      ] {
        let menu = try XCTUnwrap(page.element("history." + id))
        // AppKit can expose the name as AXTitle rather than AXDescription.
        let names = page.menuNames
        XCTAssertTrue(names.contains([PanelsL10n.string(label) + ", " + value]), "\(names)")
        XCTAssertTrue(menu.isEnabled)
      }
      if width < 860 { XCTAssertNotNil(page.button(PanelsL10n.string("Calendar"))) }
      page.type("again")
      XCTAssertEqual(model.filter.search, "again")
      page.press(try XCTUnwrap(page.button(PanelsL10n.string("Clear Search"))))
      XCTAssertTrue(model.filter.search.isEmpty)
    }
  }

  private func open(width: CGFloat) async throws -> (UnseenPage, HistoryPageModel) {
    let hebrew = BrowserLanguage.currentLaunchLanguage == .hebrew
    let store = try HistoryExample.make(inHebrew: hebrew).store
    let source = HistorySourceFixture()
    for day in 0...1 {
      source.visit("https://again.example/", hebrew ? "חדשות" : "News", daysAgo: day)
    }
    let model = HistoryPageModel(
      source: source, profileID: store.session.selectedSpace.profileID,
      calendar: text.calendar, delays: .init(typing: .zero, undo: .seconds(60)),
      now: { HistorySourceFixture.now })
    model.open()
    model.countBars(since: HistorySourceFixture.day(ago: 40))
    for _ in 0..<500 where model.pagesOfDays.count != 2 {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(model.pagesOfDays.count, 2)
    let view = HistoryPageView(store: store, model: model).shellLocalization()
    return (UnseenPage(view, size: NSSize(width: width, height: 800)), model)
  }
}
