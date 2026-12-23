// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridgeVerification
import Testing

/// A quit ends the app hard when nothing happens for a while, and only then. While Chromium asks the
/// pages it reports nothing, so that time grows with their number.
@Suite @MainActor
struct QuitFailSafeTests {
  /// Two pages: 5.5 seconds to ask them.
  private let probe = ARCQuitFailSafeProbe(pages: 2)

  @Test(arguments: [(0, 3.5), (1, 4.5), (5, 8.5), (26, 29.5), (27, 30), (300, 30)])
  func everyPageGetsTimeToAsk(pages: UInt, seconds: Double) {
    let probe = ARCQuitFailSafeProbe(pages: pages)
    probe.quit()
    probe.passSeconds(seconds - 0.1)
    #expect(probe.endCount == 0)
    probe.passSeconds(0.2)
    #expect(probe.endCount == 1)
  }

  @Test(arguments: [UInt(5), 300])
  func fromTheFirstTabThatEndsTheTimeIsShort(pages: UInt) {
    let probe = ARCQuitFailSafeProbe(pages: pages)
    probe.quit()
    probe.passSeconds(2)
    for _ in 0..<3 {
      probe.endTab()
      probe.passSeconds(3.4)
      #expect(probe.endCount == 0)
    }
    probe.passSeconds(0.2)
    #expect(probe.endCount == 1)
  }

  /// A tab can end by itself while the others are still asked.
  @Test func aQuestionAfterATabEndedGivesTheOtherPagesTheirTimeAgain() {
    let probe = ARCQuitFailSafeProbe(pages: 6)
    probe.quit()
    probe.endTab()
    probe.ask(toLeave: "first")
    probe.answer("first", leave: true)
    probe.passSeconds(8.4)
    #expect(probe.endCount == 0)
    probe.passSeconds(0.2)
    #expect(probe.endCount == 1)
  }

  @Test func theNextQuitAsksThePagesAgain() {
    probe.quit()
    probe.endTab()
    probe.cancelQuit()
    probe.quit()
    probe.passSeconds(4.4)
    #expect(probe.endCount == 0)
  }

  @Test func aTabThatEndsWithoutAQuitStartsNoTime() {
    probe.endTab()
    probe.passSeconds(60)
    #expect(probe.endCount == 0)
  }

  @Test func anOpenQuestionHoldsTheQuit() {
    probe.quit()
    probe.ask(toLeave: "first")
    probe.passSeconds(60)
    #expect(probe.endCount == 0)
  }

  /// The engine reports the cancelled quit only a moment after the answer.
  @Test func stayKeepsTheAppBeforeTheEngineReportsIt() {
    probe.quit()
    probe.ask(toLeave: "first")
    probe.passSeconds(5.4)
    probe.answer("first", leave: false)
    probe.passSeconds(60)
    #expect(probe.endCount == 0)
    probe.cancelQuit()
    probe.passSeconds(60)
    #expect(probe.endCount == 0)
  }

  @Test(arguments: [true, false])
  func aLateLeaveGivesTheNextPageTimeToAsk(answeredInTheApp: Bool) {
    probe.quit()
    probe.ask(toLeave: "first")
    probe.passSeconds(5.4)
    leaveFirst(inTheApp: answeredInTheApp)
    probe.passSeconds(5.4)
    #expect(probe.endCount == 0)
    probe.ask(toLeave: "second")
    probe.passSeconds(60)
    probe.answer("second", leave: false)
    probe.passSeconds(60)
    #expect(probe.endCount == 0)
  }

  @Test(arguments: [true, false])
  func aQuitThatStallsAfterLeaveEnds(answeredInTheApp: Bool) {
    probe.quit()
    probe.ask(toLeave: "first")
    probe.passSeconds(60)
    leaveFirst(inTheApp: answeredInTheApp)
    probe.passSeconds(5.6)
    #expect(probe.endCount == 1)
  }

  @Test func aTabThatEndsWithItsQuestionDoesNotCancelTheQuit() {
    probe.quit()
    probe.ask(toLeave: "first")
    probe.passSeconds(60)
    probe.endTab()
    probe.passSeconds(3.4)
    #expect(probe.endCount == 0)
    probe.passSeconds(0.2)
    #expect(probe.endCount == 1)
  }

  private func leaveFirst(inTheApp: Bool) {
    if inTheApp { probe.answer("first", leave: true) } else { probe.dismiss("first") }
  }
}
