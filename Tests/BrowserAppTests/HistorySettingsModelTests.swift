// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserTestSupport
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct HistorySettingsModelTests {
  private let model = HistorySettingsModel()

  @Test func aShorterTimeWaitsForAYes() async {
    var applied: [HistoryKeepTime] = []

    model.choose(.threeMonths, insteadOf: .oneYear) { applied.append($0) }
    #expect(model.shorterTime == .threeMonths)
    #expect(applied.isEmpty)

    model.cancelShorterTime()
    #expect(model.shorterTime == nil)
    #expect(applied.isEmpty)
  }

  @Test func aLongerTimeNeedsNoQuestionAndTheSameTimeDoesNothing() async {
    var applied: [HistoryKeepTime] = []

    model.choose(.oneYear, insteadOf: .oneYear) { applied.append($0) }
    model.choose(.forever, insteadOf: .oneYear) { applied.append($0) }
    #expect(model.shorterTime == nil)
    #expect(await eventually { !applied.isEmpty && !model.isChangingTime })
    #expect(applied == [.forever])
  }

  /// The picker is off meanwhile, and a second try removes the message of the first.
  @Test func aTimeThatCouldNotBeAppliedSaysSo() async {
    await model.change(to: .threeMonths) { _ in
      #expect(model.isChangingTime)
      throw CocoaError(.fileWriteUnknown)
    }
    #expect(model.keepTimeError != nil)
    #expect(!model.isChangingTime)

    await model.change(to: .threeMonths) { _ in #expect(model.keepTimeError == nil) }
    #expect(model.keepTimeError == nil)
  }

  @Test func clearingSaysWhetherTheHistoryIsGone() async {
    let profile = UUID()
    await model.clear(.today, of: profile) { cleared, range in
      #expect(cleared == profile)
      #expect(range == .today)
      #expect(model.isClearing)
    }
    let cleared = model.clearMessage
    #expect(!model.isClearing)

    await model.clear(.today, of: profile) { _, _ in throw CocoaError(.fileWriteUnknown) }
    #expect(!model.isClearing)
    #expect(cleared != nil && model.clearMessage != nil && model.clearMessage != cleared)
  }

  @Test func withoutAProfileNothingIsCleared() async {
    await model.clear(.today, of: nil) { _, _ in Issue.record("No profile was chosen") }
    #expect(model.clearMessage == nil)
  }

  /// "Forever" deletes nothing, so there is nothing to ask.
  @Test func eachTimeThatDeletesHasItsOwnQuestion() {
    let questions = HistoryKeepTime.allCases.map(\.deletionQuestion)
    #expect(Set(questions.compactMap(\.self)).count == 2)
    #expect(HistoryKeepTime.forever.deletionQuestion == nil)
    #expect(Set(HistoryKeepTime.allCases.map(\.title)).count == HistoryKeepTime.allCases.count)
  }
}
