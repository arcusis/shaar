// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// Presses the buttons of the question. Nothing is on screen.
@Suite(.serialized) @MainActor
struct ClearHistoryQuestionTests {
  @Test func theRangeThatDeletesLeastIsChosen() throws {
    let question = Question(ranges: HistoryRange.allCases)
    defer { question.page.close() }
    let menu = try #require(question.page.element("settings.clearHistoryRange"))
    #expect(menu.value as? String == HistoryRange.lastHour.title)

    try question.press("Clear History")
    #expect(question.answers == [.dismissed, .cleared(.lastHour)])
  }

  @Test func cancelClearsNothing() throws {
    let question = Question(ranges: HistoryRange.allCases)
    defer { question.page.close() }
    try question.press("Cancel")
    #expect(question.answers == [.dismissed])
  }

  @Test func anEngineThatOnlyClearsEverythingOffersNoRange() throws {
    let question = Question(ranges: [.everything])
    defer { question.page.close() }
    #expect(question.page.element("settings.clearHistoryRange") == nil)
    try question.press("Clear History")
    #expect(question.answers == [.dismissed, .cleared(.everything)])
  }
}

@MainActor
private final class Question {
  enum Answer: Equatable {
    case dismissed
    case cleared(HistoryRange)
  }

  private final class Answers { var all: [Answer] = [] }

  let page: UnseenPage
  private let given = Answers()
  var answers: [Answer] { given.all }

  init(ranges: [HistoryRange]) {
    page = UnseenPage(
      ClearHistoryQuestion(ranges: ranges) { [given] in
        given.all.append(.cleared($0))
      } onDismiss: { [given] in
        given.all.append(.dismissed)
      },
      size: NSSize(width: 420, height: 240))
  }

  func press(_ title: String) throws {
    page.press(try #require(page.button(SettingsL10n.string(title))))
  }
}
