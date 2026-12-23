// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridgeVerification
import Testing

/// A quit ends the app hard when nothing happens for a while, and only then.
@Suite @MainActor
struct QuitFailSafeTests {
  private let probe = ARCQuitFailSafeProbe()

  @Test func aQuitThatStallsEnds() {
    probe.quit()
    probe.passTime()
    #expect(probe.endCount == 1)
  }

  @Test func anOpenQuestionHoldsTheQuit() {
    probe.quit()
    probe.ask(toLeave: "first")
    probe.passTime()
    #expect(probe.endCount == 0)
  }

  /// The engine reports the cancelled quit only a moment after the answer.
  @Test func stayKeepsTheAppBeforeTheEngineReportsIt() {
    probe.quit()
    probe.ask(toLeave: "first")
    probe.answer("first", leave: false)
    probe.passTime()
    #expect(probe.endCount == 0)
    probe.cancelQuit()
    probe.passTime()
    #expect(probe.endCount == 0)
  }

  @Test func theNextQuitAfterStayHasItsOwnTime() {
    probe.quit()
    probe.ask(toLeave: "first")
    probe.answer("first", leave: false)
    probe.cancelQuit()
    probe.quit()
    probe.passTime()
    #expect(probe.endCount == 1)
  }

  @Test(arguments: [true, false])
  func aLateLeaveGivesTheNextPageTimeToAsk(answeredInTheApp: Bool) {
    probe.quit()
    probe.ask(toLeave: "first")
    let passFirstTimer = probe.holdTimers()
    leaveFirst(inTheApp: answeredInTheApp)
    passFirstTimer()
    #expect(probe.endCount == 0)
    probe.ask(toLeave: "second")
    probe.passTime()
    #expect(probe.endCount == 0)
    probe.answer("second", leave: false)
    probe.passTime()
    #expect(probe.endCount == 0)
  }

  @Test(arguments: [true, false])
  func aQuitThatStallsAfterLeaveEnds(answeredInTheApp: Bool) {
    probe.quit()
    probe.ask(toLeave: "first")
    probe.passTime()
    leaveFirst(inTheApp: answeredInTheApp)
    probe.passTime()
    #expect(probe.endCount == 1)
  }

  @Test func aTabThatEndsWithItsQuestionDoesNotCancelTheQuit() {
    probe.quit()
    probe.ask(toLeave: "first")
    probe.passTime()
    probe.endTab()
    #expect(probe.endCount == 0)
    probe.passTime()
    #expect(probe.endCount == 1)
  }

  private func leaveFirst(inTheApp: Bool) {
    if inTheApp { probe.answer("first", leave: true) } else { probe.dismiss("first") }
  }
}
