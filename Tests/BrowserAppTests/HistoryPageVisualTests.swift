// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import XCTest

@testable import ArcusisBrowser

/// Draws the whole window with the History page. No window comes on screen.
@MainActor
final class HistoryPageVisualTests: XCTestCase {
  private var language: BrowserLanguage { BrowserLanguage.currentLaunchLanguage }
  private var output: URL {
    URL(
      fileURLWithPath: "build/Verification/history-page/\(language.localeIdentifier)",
      isDirectory: true)
  }

  func testDrawsTheDay() async throws {
    try await draw("day") { model, _ in
      model.select(by: 1)
      model.select(by: 1)
    }
  }

  func testDrawsASearch() async throws {
    try await draw("search") { model, isHebrew in
      model.search(isHebrew ? "המזרחי" : "eastbridge")
      try await self.waitUntil { model.found != nil }
    }
  }

  func testDrawsTheNameOfAnotherDay() async throws {
    for (name, daysAgo) in [("jump", 256), ("yesterday", 1)] {
      try await draw(name, themes: [.light]) { model, _ in
        model.show(day: HistorySourceFixture.day(ago: daysAgo))
        try await self.waitUntil { model.shownDay == HistorySourceFixture.day(ago: daysAgo) }
      }
    }
  }

  func testDrawsTheNoteAfterDeleting() async throws {
    try await draw("deleted", themes: [.light]) { model, _ in
      model.select(by: 1)
      model.select(by: 1)
      model.deletePage(try XCTUnwrap(model.selectedPage))
    }
  }

  func testDrawsOneSpace() async throws {
    try await draw("space", themes: [.light]) { model, _ in
      let tab = try XCTUnwrap(HistoryExample.pages.first { $0.closedIn == .research })
      model.show(
        spaceID: model.pages.first { $0.id.address == tab.url.absoluteString }?
          .closedTab?.closed.spaceID)
    }
  }

  func testDrawsAnEmptyHistory() async throws {
    try await draw("empty", isEmpty: true) { _, _ in }
  }

  func testDrawsNarrowWindows() async throws {
    for width in [900, 700] {
      try await draw("narrow-\(width)", width: CGFloat(width)) { model, _ in model.select(by: 1) }
    }
  }

  private func draw(
    _ name: String, width: CGFloat = 1440, themes: [ColorScheme] = [.light, .dark],
    isEmpty: Bool = false, prepare: (HistoryPageModel, Bool) async throws -> Void
  ) async throws {
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    for theme in themes {
      let example = try HistoryExample.make(inHebrew: language.isRightToLeft)
      if isEmpty {
        example.source.visits = []
        example.source.closed = []
        example.source.pagesOfOtherDays = [:]
      }
      let model = HistoryPageModel(
        source: example.source, profileID: example.store.session.selectedSpace.profileID,
        calendar: HistorySourceFixture.calendar,
        delays: .init(typing: .zero, counting: .zero, undo: .seconds(60), changes: .zero),
        now: { HistorySourceFixture.now })
      example.store.historyPage = model
      example.store.showsHistoryPage = true
      model.countBars(since: HistorySourceFixture.day(ago: 364))
      model.open()
      try await waitUntil {
        isEmpty ? model.hasAnswer : model.pagesOfDays.count == HistoryPageLayout.daysOfAYear
      }
      try await prepare(model, language.isRightToLeft)
      let capture = TitledWindowCapture(
        BrowserWindow(store: example.store)
          .shellLocalization()
          .transaction {
            $0.animation = nil
            $0.disablesAnimations = true
          },
        size: NSSize(width: width, height: 900), appearance: theme == .dark ? .darkAqua : .aqua)
      defer { capture.close() }
      let file = output.appending(path: "\(name)-\(theme == .dark ? "dark" : "light").png")
      let bitmap = try capture.render(to: file)
      XCTAssertFalse(capture.window.isVisible)
      XCTAssertEqual(bitmap.pixelsWide, Int(width) * 2)
    }
  }

  private func waitUntil(_ isTrue: () -> Bool) async throws {
    for _ in 0..<500 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(isTrue())
  }
}
