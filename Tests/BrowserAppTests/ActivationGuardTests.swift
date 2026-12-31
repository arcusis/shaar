// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ChromiumBridge
import Testing

/// A page may not bring Shaar over the app that the person has gone to.
@Suite @MainActor
struct ActivationGuardTests {
  final class Person {
    var time: TimeInterval = 100
    var isInFront = true
  }

  let person = Person()
  let center = NotificationCenter()
  let activationGuard: ARCActivationGuard

  init() {
    activationGuard = ARCActivationGuard(
      clock: { [person] in person.time }, isInFront: { [person] in person.isInFront })
    activationGuard.watchApplication(with: center)
  }

  func leaveShaar() {
    person.isInFront = false
    center.post(name: NSApplication.didResignActiveNotification, object: nil)
  }

  func useNotification() {
    let delegate = EngineNotificationDelegate()
    activationGuard.watchNotificationDelegateClass(EngineNotificationDelegate.self)
    delegate.receive(center: self, response: self, completion: self)
    #expect(delegate.received == 1)
  }

  @Test func staysBehindForAsLongAsAClickCounts() {
    leaveShaar()
    #expect(activationGuard.keepsShaarBehind)
    person.time += 4.9
    #expect(activationGuard.keepsShaarBehind)
    person.time += 0.1
    #expect(!activationGuard.keepsShaarBehind)
  }

  @Test func changesNothingBeforeThePersonLeaves() {
    #expect(!activationGuard.keepsShaarBehind)
    person.isInFront = false
    #expect(!activationGuard.keepsShaarBehind)
  }

  @Test func changesNothingOnceThePersonIsBack() {
    leaveShaar()
    person.isInFront = true
    #expect(!activationGuard.keepsShaarBehind)
  }

  @Test func comesForwardForANotification() {
    leaveShaar()
    person.time += 1
    useNotification()
    #expect(!activationGuard.keepsShaarBehind)
  }

  @Test func comesForwardWhenMacOSReportsTheNotificationFirst() {
    useNotification()
    leaveShaar()
    #expect(!activationGuard.keepsShaarBehind)
  }

  @Test func anEarlierNotificationDoesNotCount() {
    useNotification()
    person.time += 5
    leaveShaar()
    #expect(activationGuard.keepsShaarBehind)
  }

  @Test func onlyTheHiddenBrowserWindowAnswersDifferently() {
    activationGuard.guardWindowClass(HiddenBrowserWindow.self)
    #expect(!HiddenBrowserWindow().activationIndependence())
    leaveShaar()
    #expect(HiddenBrowserWindow().activationIndependence())
    #expect(!EngineWindow().activationIndependence())
    person.time += 5
    #expect(!HiddenBrowserWindow().activationIndependence())
  }

  @Test func acceptsAnEngineWithoutTheseMethods() {
    activationGuard.guardWindowClass(NSObject.self)
    activationGuard.watchNotificationDelegateClass(NSObject.self)
    #expect(!NSObject().responds(to: NSSelectorFromString("activationIndependence")))
  }

  @Test func agentInputStaysBehindForSixSecondsAndClearsImmediatelyOnPersonInput() {
    leaveShaar()
    person.time += 10
    #expect(!activationGuard.keepsShaarBehind)
    activationGuard.recordAgentInput()
    #expect(activationGuard.keepsShaarBehind)
    person.time += 5.9
    #expect(activationGuard.keepsShaarBehind)
    person.time += 0.1
    #expect(!activationGuard.keepsShaarBehind)

    activationGuard.recordAgentInput()
    #expect(activationGuard.keepsShaarBehind)
    activationGuard.clearAgentInput()
    #expect(!activationGuard.keepsShaarBehind)
  }

  @Test func notificationClickStillComesForwardDuringAgentInput() {
    leaveShaar()
    person.time += 10
    activationGuard.recordAgentInput()
    #expect(activationGuard.keepsShaarBehind)
    useNotification()
    #expect(activationGuard.hasRecentNotificationClick)
    #expect(!activationGuard.keepsShaarBehind)
  }

  @Test func activeAgentTabsKeepShaarBehindPastSixSecondsUntilStoppedOrNotification() {
    leaveShaar()
    person.time += 20
    #expect(!activationGuard.keepsShaarBehind)
    activationGuard.setHasActiveAgentTabs(true)
    #expect(activationGuard.keepsShaarBehind)

    // Notification click still brings Shaar forward immediately.
    useNotification()
    #expect(!activationGuard.keepsShaarBehind)

    // Once the notification window ends, active agent tabs keep Shaar behind again.
    person.time += 6
    #expect(activationGuard.keepsShaarBehind)

    // Returning to Shaar or ending all agent tabs clears the hold.
    person.isInFront = true
    #expect(!activationGuard.keepsShaarBehind)
    person.isInFront = false
    #expect(activationGuard.keepsShaarBehind)
    activationGuard.setHasActiveAgentTabs(false)
    #expect(!activationGuard.keepsShaarBehind)
  }

  @Test func userInitiatedActivationPathsStillBringShaarForwardDuringActiveAgentTabs() {
    activationGuard.guardWindowClass(AgentGuardedHiddenWindow.self)
    leaveShaar()
    person.time += 20
    activationGuard.setHasActiveAgentTabs(true)
    #expect(activationGuard.keepsShaarBehind)
    // Only Chromium's hidden browser window gets activationIndependence; Shaar's own windows
    // (used by Dock reopen, external links from Mail, Handoff, and menu bar) are unaffected.
    #expect(AgentGuardedHiddenWindow().activationIndependence())
    #expect(!EngineWindow().activationIndependence())

    // Notification click brings Shaar forward even while Shaar is still behind.
    useNotification()
    #expect(!activationGuard.keepsShaarBehind)
    person.time += 6
    #expect(activationGuard.keepsShaarBehind)

    // Dock click, link from Mail, Handoff, and menu bar activate Shaar -> guard immediately yields.
    for _ in ["dock-click", "external-link-from-mail", "handoff", "menu-bar"] {
      person.isInFront = true
      #expect(!activationGuard.keepsShaarBehind)
      #expect(!AgentGuardedHiddenWindow().activationIndependence())
      person.isInFront = false
      #expect(activationGuard.keepsShaarBehind)
    }
  }
}

private class EngineWindow: NSObject {
  @objc dynamic func activationIndependence() -> Bool { false }
}

private final class HiddenBrowserWindow: EngineWindow {}

private final class AgentGuardedHiddenWindow: EngineWindow {}

private final class EngineNotificationDelegate: NSObject {
  var received = 0

  @objc(userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:)
  dynamic func receive(center: Any, response: Any, completion: Any) { received += 1 }
}
