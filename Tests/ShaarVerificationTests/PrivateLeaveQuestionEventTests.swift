// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridgeVerification
import Foundation
import Testing

/// Questions of the engine whether to leave a page of a private window.
@Suite @MainActor
struct PrivateLeaveQuestionEventTests {
  private let probe = ARCPrivateTabEventProbe()

  private func send(
    _ fields: [String: Any] = [:], tab: String? = nil, window: String? = nil,
    context: String? = nil
  ) {
    let payload: [String: Any] = [
      "kind": "javascriptDialogRequested", "schemaVersion": 1, "id": "question",
      "dialogType": "beforeUnload",
    ]
    probe.sendDialogEvent(
      payload.merging(fields) { $1 }, tabID: tab ?? probe.tabID,
      windowID: window ?? probe.windowID, contextID: context ?? probe.contextID)
  }

  @Test func theQuestionOfAClosingTabReachesItsWindow() throws {
    probe.startClosingTab()
    send()
    let question = try #require(probe.leaveQuestions.first)
    #expect(question["tabID"] as? String == probe.tabID)
    #expect(question["windowID"] as? String == probe.windowID)
    #expect(question["profileID"] as? String == probe.profileID)
    #expect(probe.openQuestionCount == 1)
    #expect(probe.regularEventCount == 0)
    send()
    #expect(probe.leaveQuestions.count == 1)
  }

  @Test func otherQuestionsAndPagesAreIgnored() {
    send(["dialogType": "alert"])
    send(["schemaVersion": 2])
    send(["id": ""])
    send(tab: UUID().uuidString)
    send(window: UUID().uuidString)
    send(context: UUID().uuidString)
    #expect(probe.leaveQuestions.isEmpty)
    #expect(probe.openQuestionCount == 0)
  }

  @Test func afterStayTheTabCanCloseAgainAtOnce() {
    probe.startClosingTab()
    send()
    probe.answerQuestion("question", leave: false)
    #expect(probe.answers.first?["accepted"] as? Bool == false)
    #expect(probe.answers.first?["tabID"] as? String == probe.tabID)
    #expect(!probe.tabIsClosing)
    #expect(probe.closeResults == [false])
    #expect(probe.openQuestionCount == 0)
    probe.answerQuestion("question", leave: true)
    #expect(probe.answers.count == 1)
  }

  @Test func aPageStaysInViewUntilItEnded() {
    #expect(probe.tabIsInView)
    probe.startClosingTab()
    send()
    #expect(probe.tabIsInView)
    #expect(probe.selectTab())
    probe.answerQuestion("question", leave: true)
    #expect(probe.tabIsInView)
    endTab()
    #expect(!probe.tabIsInView)
    #expect(!probe.selectTab())
  }

  @Test func aPageStaysInViewWhileTheAppQuits() {
    probe.quits = true
    #expect(probe.windowIsInView)
    #expect(probe.tabIsInView)
    #expect(probe.selectTab())
    #expect(!probe.navigateTab())
    endTab()
    #expect(!probe.tabIsInView)
    #expect(!open())
  }

  @Test(arguments: [true, false])
  func aPageReportsItsStateWhileAQuestionIsOpen(quits: Bool) {
    if quits { probe.quits = true } else { probe.startClosingTab() }
    send()
    sendPageReports()
    let reports = ["https://example.com/next loaded", "no fullscreen", "active", "no camera"]
    #expect(probe.pageReports == reports)
    endTab()
    sendPageReports()
    #expect(probe.pageReports == reports)
  }

  @Test func afterLeaveTheTabGoesOnClosing() {
    probe.startClosingTab()
    send()
    probe.answerQuestion("question", leave: true)
    #expect(probe.answers.first?["accepted"] as? Bool == true)
    #expect(probe.tabIsClosing)
    #expect(probe.closeResults.isEmpty)
  }

  @Test func theEngineCanEndAQuestion() {
    send()
    send(["kind": "javascriptDialogDismissed", "id": "another"])
    #expect(probe.dismissedQuestions.isEmpty)
    send(["kind": "javascriptDialogDismissed"])
    #expect(probe.dismissedQuestions == ["question"])
    #expect(probe.openQuestionCount == 0)
  }

  @Test func anotherTabCannotEndTheQuestion() {
    let other = UUID().uuidString
    probe.sendTabEvent(
      [
        "kind": "opened", "schemaVersion": 1, "url": "https://example.com/",
        "openerTabID": probe.tabID, "foreground": true,
      ], tabID: other, windowID: probe.windowID, contextID: probe.contextID,
      profileID: probe.profileID)
    #expect(probe.openedTabs.count == 1)
    send()
    send(["kind": "javascriptDialogDismissed"], tab: other)
    #expect(probe.dismissedQuestions.isEmpty)
    #expect(probe.openQuestionCount == 1)
  }

  @Test func aQuitDoesNotWaitForAPageThatIsGone() {
    send()
    endTab()
    #expect(probe.openQuestionCount == 0)
  }

  @Test func onlyStayStopsTheTimeOfAQuit() {
    send()
    probe.answerQuestion("question", leave: false)
    #expect(probe.quitTimeStops == 1)
    #expect(probe.quitTimeStarts == 0)
    send()
    probe.answerQuestion("question", leave: true)
    #expect(probe.quitTimeStarts == 1)
    send()
    send(["kind": "javascriptDialogDismissed"])
    #expect(probe.quitTimeStarts == 2)
    send()
    endTab()
    #expect(probe.quitTimeStarts == 3)
    #expect(probe.quitTimeStops == 1)
  }

  @Test func thePageGetsItsTimeToAsk() {
    #expect(probe.quitDelay == 4.5)
    probe.quits = true
    probe.sendTabEvent(
      ["kind": "closed"], tabID: UUID().uuidString, windowID: probe.windowID,
      contextID: probe.contextID, profileID: probe.profileID)
    #expect(probe.quitDelay == 3.5)
    send()
    #expect(probe.quitDelay == 4.5)
  }

  @Test func aTabThatEndedOpensAgainInTheWindowThatStays() {
    #expect(!open())
    endTab()
    #expect(!open(window: UUID().uuidString))
    #expect(!open(context: UUID().uuidString))
    #expect(open())
    #expect(!open())
    endTab()
    #expect(open())
  }

  @Test func theEngineCannotReuseATabThatEnded() {
    endTab()
    probe.sendTabEvent(
      ["kind": "opened", "schemaVersion": 1, "url": "https://example.com/", "foreground": true],
      tabID: probe.tabID, windowID: probe.windowID, contextID: probe.contextID,
      profileID: probe.profileID)
    #expect(probe.openedTabs.isEmpty)
  }

  private func sendPageReports() {
    probe.sendNavigationEvent(
      ["phase": "finished", "url": "https://example.com/next", "loading": false],
      tabID: probe.tabID)
    for payload: [String: Any] in [
      ["kind": "fullscreen", "schemaVersion": 1, "active": false],
      ["kind": "lifecycle", "schemaVersion": 1, "state": "active"],
    ] {
      probe.sendTabEvent(
        payload, tabID: probe.tabID, windowID: probe.windowID, contextID: probe.contextID,
        profileID: probe.profileID)
    }
    probe.sendMediaEvent(
      [
        "kind": "capture_changed", "schemaVersion": 1, "camera": false, "microphone": false,
        "screen": false,
      ], tabID: probe.tabID)
  }

  private func open(window: String? = nil, context: String? = nil) -> Bool {
    probe.openTab(
      probe.tabID, windowID: window ?? probe.windowID, contextID: context ?? probe.contextID)
  }

  private func endTab() {
    probe.sendTabEvent(
      ["kind": "closed", "schemaVersion": 1], tabID: probe.tabID, windowID: probe.windowID,
      contextID: probe.contextID, profileID: probe.profileID)
  }
}
