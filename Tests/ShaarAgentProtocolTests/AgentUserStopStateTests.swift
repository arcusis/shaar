// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Testing

/// A stop by the user holds until the user allows the agent again.
@Suite("AgentUserStopState")
struct AgentUserStopStateTests {
  private static let baseTime = Date(timeIntervalSince1970: 1_770_000_000)
  private static let later = baseTime.addingTimeInterval(86_400)
  private static let sharedBucket = AgentCooldownBucket.shared("cli:wrapper")
  private static let stopped = AgentGrantState.paused(reason: .userStopped, resumeAt: nil)

  /// One program that was approved and then stopped, with a second program in the same bucket.
  private struct Stopped {
    var machine = AgentApprovalStateMachine()
    let peer = AgentPeerKey.pairedGrant(grantID: UUID())
    let other = AgentPeerKey.pairedGrant(grantID: UUID())
    let profileID = UUID()
    /// The question that was open when the user stopped the program.
    let openRequestID = UUID()

    init(level: AgentPermissionLevel = .full) {
      machine.setLevel(
        peerKey: peer, profileID: profileID, level: level, lifetime: .untilQuit,
        cooldownBucket: sharedBucket, trustTier: .cliWrapper)
      _ = enqueueAction(requestID: openRequestID)
      machine.stop(peerKey: peer, profileID: profileID)
    }

    var state: AgentGrantState { machine.grantState(for: peer, profileID: profileID) }

    func decision(now: Date = later) -> AgentActionDecision {
      machine.authorize(
        peerKey: peer, trustTier: .cliWrapper, profileID: profileID, profileEnabled: true,
        isPrivate: false, method: .tabs, isSensitiveAction: false, now: now,
        cooldownBucket: sharedBucket)
    }

    mutating func enqueueInitial(_ peerKey: AgentPeerKey, requestID: UUID = UUID(), now: Date)
      -> AgentEnqueueResult
    {
      machine.enqueueInitialApproval(
        requestID: requestID, peerKey: peerKey, trustTier: .cliWrapper, profileID: profileID,
        summary: "Question", now: now, cooldownBucket: sharedBucket)
    }

    mutating func enqueueAction(requestID: UUID = UUID()) -> AgentEnqueueResult {
      machine.enqueueActionConfirmation(
        requestID: requestID, peerKey: peer, trustTier: .cliWrapper, profileID: profileID,
        tabID: nil, origin: nil, documentGeneration: 1, actionDigestHex: "ab",
        category: "click", summary: "Click", now: baseTime, cooldownBucket: sharedBucket)
    }

    mutating func allowAgain(_ peerKey: AgentPeerKey) {
      let isLifted = machine.resume(peerKey: peerKey, profileID: profileID)
      #expect(isLifted)
    }

    /// The user refuses the second program three times, which pauses the whole bucket.
    mutating func denyOtherThreeTimes() {
      var now = baseTime
      for _ in 1...3 {
        let requestID = UUID()
        guard case .enqueued = enqueueInitial(other, requestID: requestID, now: now),
          case .denied(let until?, _) = machine.resolveConfirmation(
            requestID: requestID, decision: .deny, now: now)
        else {
          Issue.record("Expected a question that can be refused")
          return
        }
        now = until
      }
      #expect(
        machine.grantState(for: other, profileID: profileID)
          == .paused(reason: .consecutiveDenials, resumeAt: nil))
    }
  }

  private func expectStopped(_ scene: Stopped, _ comment: Comment) {
    #expect(scene.state == Self.stopped, comment)
    guard case .deny(let code, _) = scene.decision() else {
      Issue.record("A stopped agent was not refused: \(comment)")
      return
    }
    #expect(code == .agentStoppedByUser, comment)
  }

  @Test func refusingAnotherProgramOfTheSameBucketKeepsTheStop() {
    var scene = Stopped()
    scene.denyOtherThreeTimes()
    expectStopped(scene, "after the pause of the bucket")

    scene.allowAgain(scene.other)
    expectStopped(scene, "after the other program was allowed again")

    scene.allowAgain(scene.peer)
    #expect(scene.state == .approved(level: .full))
  }

  @Test(arguments: [AgentPauseReason.userStopped, .consecutiveDenials, .profileDisabled])
  func aLaterPauseKeepsTheStop(reason: AgentPauseReason) {
    for resumeAt in [nil, Self.baseTime.addingTimeInterval(10)] {
      var scene = Stopped()
      scene.machine.pause(
        peerKey: scene.peer, profileID: scene.profileID, reason: reason, resumeAt: resumeAt)
      expectStopped(scene, "\(reason), \(String(describing: resumeAt))")
    }
  }

  @Test func aStopNeverEndsByItself() {
    var scene = Stopped()
    scene.allowAgain(scene.peer)
    scene.machine.pause(
      peerKey: scene.peer, profileID: scene.profileID, reason: .userStopped,
      resumeAt: Self.baseTime.addingTimeInterval(10))
    expectStopped(scene, "a stop with an end time")
  }

  @Test func turningTheProfileOffAndOnKeepsTheStopWithoutTheGrant() {
    var scene = Stopped()
    scene.machine.disableProfile(scene.profileID)
    #expect(scene.state == .profileDisabled)
    scene.machine.enableProfile(scene.profileID)
    expectStopped(scene, "after off and on")
    #expect(scene.machine.grantLifetime(for: scene.peer, profileID: scene.profileID) == nil)

    scene.allowAgain(scene.peer)
    #expect(scene.state == .unapproved)
  }

  @Test func allowingAgainWhileTheProfileIsOffCounts() {
    var scene = Stopped()
    scene.machine.disableProfile(scene.profileID)
    scene.allowAgain(scene.peer)
    #expect(scene.state == .profileDisabled)
    let isLiftedTwice = scene.machine.resume(peerKey: scene.peer, profileID: scene.profileID)
    #expect(!isLiftedTwice)
    scene.machine.enableProfile(scene.profileID)
    #expect(scene.state == .unapproved)
  }

  @Test func endingTemporaryGrantsKeepsTheStopWithoutTheGrant() {
    var scene = Stopped()
    let expired = scene.machine.expireUntilQuitGrants()
    #expect(expired == 1)
    expectStopped(scene, "after quit")
    #expect(scene.machine.grantLifetime(for: scene.peer, profileID: scene.profileID) == nil)
    let expiredAgain = scene.machine.expireUntilQuitGrants()
    #expect(expiredAgain == 0)

    scene.allowAgain(scene.peer)
    #expect(scene.state == .unapproved)
  }

  /// Every public function that changes the state machine, called for a stopped program.
  private static let changes:
    [(name: String, leadsOut: Bool, apply: @Sendable (inout Stopped) -> Void)] = [
      (
        "markReadUntrustedContent", false,
        { $0.machine.markReadUntrustedContent(peerKey: $0.peer) }
      ),
      (
        "registerAllowedList", false,
        {
          guard
            let list = AgentListItems(site: "https://a.example", kind: .row, listName: "Inbox")
          else { return }
          $0.machine.registerAllowedList(list, peerKey: $0.peer, profileID: $0.profileID)
        }
      ),
      (
        "registerAllowedSessionOrigin", false,
        {
          $0.machine.registerAllowedSessionOrigin(
            "https://example.com", peerKey: $0.peer, profileID: $0.profileID)
        }
      ),
      ("enqueueInitialApproval", false, { _ = $0.enqueueInitial($0.peer, now: later) }),
      ("enqueueActionConfirmation", false, { _ = $0.enqueueAction() }),
      (
        "resolveConfirmation(approve)", false,
        {
          _ = $0.machine.resolveConfirmation(
            requestID: $0.openRequestID, decision: .approve(level: .full), now: later)
        }
      ),
      (
        "resolveConfirmation(deny)", false,
        {
          _ = $0.machine.resolveConfirmation(
            requestID: $0.openRequestID, decision: .deny, now: later)
        }
      ),
      ("resolveConfirmation(deny) of another program", false, { $0.denyOtherThreeTimes() }),
      ("cancelPending", false, { $0.machine.cancelPending(requestID: $0.openRequestID) }),
      ("purgeExpired", false, { $0.machine.purgeExpired(now: later) }),
      ("stop", false, { $0.machine.stop(peerKey: $0.peer, profileID: $0.profileID) }),
      (
        "stop without the grant", false,
        { $0.machine.stop(peerKey: $0.peer, profileID: $0.profileID, keepsGrant: false) }
      ),
      (
        "pause", false,
        {
          $0.machine.pause(
            peerKey: $0.peer, profileID: $0.profileID, reason: .profileDisabled, resumeAt: baseTime)
        }
      ),
      (
        "setLevel", false,
        { $0.machine.setLevel(peerKey: $0.peer, profileID: $0.profileID, level: .full) }
      ),
      (
        "setLifetime", false,
        { $0.machine.setLifetime(.untilQuit, for: $0.peer, profileID: $0.profileID) }
      ),
      ("expireUntilQuitGrants", false, { $0.machine.expireUntilQuitGrants() }),
      (
        "disableProfile and enableProfile", false,
        {
          $0.machine.disableProfile($0.profileID)
          $0.machine.enableProfile($0.profileID)
        }
      ),
      ("enableProfile", false, { $0.machine.enableProfile($0.profileID) }),
      ("resume", true, { $0.machine.resume(peerKey: $0.peer, profileID: $0.profileID) }),
      ("revoke", true, { $0.machine.revoke(peerKey: $0.peer, profileID: $0.profileID) }),
      ("deleteProfile", true, { $0.machine.deleteProfile($0.profileID) }),
    ]

  @Test(arguments: changes.indices)
  func onlyResumeRevokeAndDeleteProfileLeadOutOfAStop(index: Int) {
    let change = Self.changes[index]
    var scene = Stopped()
    change.apply(&scene)
    guard change.leadsOut else {
      expectStopped(scene, "\(change.name)")
      return
    }
    #expect(scene.state != Self.stopped, "\(change.name)")
  }
}
