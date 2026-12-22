// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Testing

@Suite("AgentApprovalStateMachine")
struct AgentApprovalStateMachineTests {
  private let baseTime = Date(timeIntervalSince1970: 1_770_000_000)

  private func verifiedPeer(_ index: Int = 1) -> AgentPeerKey {
    .verifiedCode(
      teamID: "TEAM00000\(index)",
      signingID: "com.example.agent\(index)",
      requirementHashHex: String(repeating: "\(index % 10)", count: 64)
    )
  }

  private func pairedPeer() -> AgentPeerKey {
    .pairedGrant(grantID: UUID())
  }

  @Test func trustTierPersistentCodeIdentityRule() {
    #expect(AgentTrustTier.verifiedTeamApp.allowsPersistentCodeIdentityTrust == true)
    #expect(AgentTrustTier.applePlatformBinary.allowsPersistentCodeIdentityTrust == false)
    #expect(AgentTrustTier.cliWrapper.allowsPersistentCodeIdentityTrust == false)
    #expect(AgentTrustTier.interpreterOrShell.allowsPersistentCodeIdentityTrust == false)
    #expect(AgentTrustTier.terminalApp.allowsPersistentCodeIdentityTrust == false)
    #expect(AgentTrustTier.adHocOrUnsigned.allowsPersistentCodeIdentityTrust == false)
  }

  @Test func nonVerifiedTierCannotUseVerifiedCodePeerKey() {
    let machine = AgentApprovalStateMachine()
    let profileID = UUID()
    let key = verifiedPeer()

    for tier in [
      AgentTrustTier.applePlatformBinary,
      .cliWrapper,
      .interpreterOrShell,
      .terminalApp,
      .adHocOrUnsigned,
    ] {
      let decision = machine.authorize(
        peerKey: key,
        trustTier: tier,
        profileID: profileID,
        profileEnabled: true,
        isPrivate: false,
        method: .tabs,
        isSensitiveAction: false,
        now: baseTime
      )
      guard case .deny(let code, _) = decision else {
        Issue.record("Expected peerVerificationFailed for tier \(tier)")
        continue
      }
      #expect(code == .peerVerificationFailed)
    }
  }

  @Test func privateWindowsAlwaysBlockedEvenAtFullPermission() {
    var machine = AgentApprovalStateMachine()
    let peer = verifiedPeer()
    let profileID = UUID()
    machine.setLevel(peerKey: peer, profileID: profileID, level: .full)

    for method in [AgentMethod.status, .profiles, .tabs, .snapshot, .click, .fill, .open] {
      let decision = machine.authorize(
        peerKey: peer,
        trustTier: .verifiedTeamApp,
        profileID: profileID,
        profileEnabled: true,
        isPrivate: true,
        method: method,
        isSensitiveAction: false,
        now: baseTime
      )
      guard case .deny(let code, _) = decision else {
        Issue.record("Expected privateWindowRefused for method \(method)")
        continue
      }
      #expect(code == .privateWindowRefused)
    }
  }

  @Test func metadataMethodsAllowedWithoutProfileGrant() {
    let machine = AgentApprovalStateMachine()
    let peer = pairedPeer()
    let profileID = UUID()

    for method in [AgentMethod.status, .profiles] {
      let decision = machine.authorize(
        peerKey: peer,
        trustTier: .cliWrapper,
        profileID: profileID,
        profileEnabled: false,
        isPrivate: false,
        method: method,
        isSensitiveAction: false,
        now: baseTime
      )
      #expect(decision == .allow)
    }
  }

  @Test func permissionLevelEnforcementAcrossReadAskFull() {
    var machine = AgentApprovalStateMachine()
    let peer = verifiedPeer()
    let profileID = UUID()

    let unapprovedDecision = machine.authorize(
      peerKey: peer,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      profileEnabled: true,
      isPrivate: false,
      method: .tabs,
      isSensitiveAction: false,
      now: baseTime
    )
    #expect(unapprovedDecision == .requireInitialApproval)

    // Read level allows .read methods and denies .ask methods.
    machine.setLevel(peerKey: peer, profileID: profileID, level: .read)
    #expect(
      machine.authorize(
        peerKey: peer,
        trustTier: .verifiedTeamApp,
        profileID: profileID,
        profileEnabled: true,
        isPrivate: false,
        method: .snapshot,
        isSensitiveAction: false,
        now: baseTime
      ) == .allow
    )
    if case .deny(let code, _) = machine.authorize(
      peerKey: peer,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      profileEnabled: true,
      isPrivate: false,
      method: .click,
      isSensitiveAction: false,
      now: baseTime
    ) {
      #expect(code == .permissionDenied)
    } else {
      Issue.record("Expected permissionDenied for .click at .read level")
    }

    // Read-only peer cannot enqueue an action confirmation.
    if case .rejected(let code, _) = machine.enqueueActionConfirmation(
      peerKey: peer,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      tabID: UUID(),
      origin: "https://example.com",
      documentGeneration: 1,
      actionDigestHex: "deadbeef",
      category: "send",
      summary: "Send",
      now: baseTime
    ) {
      #expect(code == .permissionDenied)
    } else {
      Issue.record("Expected read-only peer to be rejected from action confirmation enqueue")
    }

    // Ask level allows non-sensitive .ask methods, requires confirmation for sensitive actions.
    machine.setLevel(peerKey: peer, profileID: profileID, level: .ask)
    #expect(
      machine.authorize(
        peerKey: peer,
        trustTier: .verifiedTeamApp,
        profileID: profileID,
        profileEnabled: true,
        isPrivate: false,
        method: .scroll,
        isSensitiveAction: false,
        now: baseTime
      ) == .allow
    )
    if case .requireActionConfirmation = machine.authorize(
      peerKey: peer,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      profileEnabled: true,
      isPrivate: false,
      method: .click,
      isSensitiveAction: true,
      now: baseTime
    ) {
      // Expected
    } else {
      Issue.record("Expected requireActionConfirmation for sensitive click at .ask level")
    }

    // Full level allows sensitive actions without per-action prompt (hard refusals stay external / isPrivate).
    machine.setLevel(peerKey: peer, profileID: profileID, level: .full)
    #expect(
      machine.authorize(
        peerKey: peer,
        trustTier: .verifiedTeamApp,
        profileID: profileID,
        profileEnabled: true,
        isPrivate: false,
        method: .click,
        isSensitiveAction: true,
        now: baseTime
      ) == .allow
    )
  }

  @Test func armingDelayAndTTLClamping() {
    var machine = AgentApprovalStateMachine()
    let peer = verifiedPeer()
    let profileID = UUID()
    let requestID = UUID()

    // Default TTL is 120s; non-finite TTL falls back to 120s.
    #expect(AgentApprovalStateMachine.defaultConfirmationTTLSeconds == 120.0)
    let enqueueResult = machine.enqueueInitialApproval(
      requestID: requestID,
      peerKey: peer,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      summary: "Allow agent on Work profile",
      now: baseTime,
      ttl: .nan
    )
    guard case .enqueued(let pending) = enqueueResult else {
      Issue.record("Expected enqueued result")
      return
    }
    #expect(pending.armedAt == baseTime.addingTimeInterval(0.6))
    #expect(pending.expiresAt == baseTime.addingTimeInterval(120.0))

    // Reject approve at 599ms.
    let genBeforeEarly = machine.generation
    let early = machine.resolveConfirmation(
      requestID: requestID,
      decision: .approve(level: nil),
      now: baseTime.addingTimeInterval(0.599)
    )
    #expect(early == .notArmedYet(armedAt: pending.armedAt))
    #expect(machine.generation == genBeforeEarly)

    // Succeed at +600ms with defaultForNewAgent (.ask).
    let approved = machine.resolveConfirmation(
      requestID: requestID,
      decision: .approve(level: nil),
      now: baseTime.addingTimeInterval(0.6)
    )
    #expect(approved == .approvedInitial(level: .ask))

    // Verify TTL clamping to 5...300s (low, high, and infinity).
    let peerLow = verifiedPeer(2)
    if case .enqueued(let lowPending) = machine.enqueueInitialApproval(
      peerKey: peerLow,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      summary: "Low TTL",
      now: baseTime,
      ttl: 0.1
    ) {
      #expect(lowPending.expiresAt == baseTime.addingTimeInterval(5.0))
    } else {
      Issue.record("Expected low TTL enqueue")
    }

    let peerHigh = verifiedPeer(3)
    if case .enqueued(let highPending) = machine.enqueueInitialApproval(
      peerKey: peerHigh,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      summary: "High TTL",
      now: baseTime,
      ttl: 9999.0
    ) {
      #expect(highPending.expiresAt == baseTime.addingTimeInterval(300.0))
    } else {
      Issue.record("Expected high TTL enqueue")
    }

    let peerInf = verifiedPeer(4)
    if case .enqueued(let infPending) = machine.enqueueInitialApproval(
      peerKey: peerInf,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      summary: "Infinite TTL",
      now: baseTime,
      ttl: .infinity
    ) {
      #expect(infPending.expiresAt == baseTime.addingTimeInterval(120.0))
    } else {
      Issue.record("Expected infinite TTL fallback enqueue")
    }

    // Immediate deny at 50ms must succeed without waiting for arming delay.
    let secondPeer = verifiedPeer(5)
    let denyReqID = UUID()
    _ = machine.enqueueInitialApproval(
      requestID: denyReqID,
      peerKey: secondPeer,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      summary: "Allow second agent",
      now: baseTime
    )
    let denied = machine.resolveConfirmation(
      requestID: denyReqID,
      decision: .deny,
      now: baseTime.addingTimeInterval(0.05)
    )
    if case .denied(let until, let autoPaused) = denied {
      #expect(until == baseTime.addingTimeInterval(15.05))
      #expect(autoPaused == false)
    } else {
      Issue.record("Expected immediate deny to succeed")
    }
  }

  @Test func denialStreakExponentialCooldownAndAutoPauseAtThreeDenials() {
    var machine = AgentApprovalStateMachine()
    let peer = verifiedPeer()
    let profileID = UUID()
    machine.setLevel(peerKey: peer, profileID: profileID, level: .ask)

    var now = baseTime

    // Denial 1 -> 15s cooldown, not paused.
    let req1 = UUID()
    _ = machine.enqueueActionConfirmation(
      requestID: req1,
      peerKey: peer,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      tabID: UUID(),
      origin: "https://shop.example.com",
      documentGeneration: 1,
      actionDigestHex: "aaa1",
      category: "purchase",
      summary: "Buy item",
      now: now
    )
    let res1 = machine.resolveConfirmation(requestID: req1, decision: .deny, now: now)
    #expect(res1 == .denied(cooldownUntil: now.addingTimeInterval(15), autoPaused: false))
    #expect(machine.denialStreak(for: peer) == 1)

    // Blocked during 15s cooldown with .approvalCooldown.
    if case .deny(let code, _) = machine.authorize(
      peerKey: peer,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      profileEnabled: true,
      isPrivate: false,
      method: .click,
      isSensitiveAction: true,
      now: now.addingTimeInterval(14)
    ) {
      #expect(code == .approvalCooldown)
    } else {
      Issue.record("Expected approvalCooldown during first cooldown")
    }

    // Advance 15s -> Denial 2 -> 60s cooldown, not paused.
    now = now.addingTimeInterval(15)
    let req2 = UUID()
    _ = machine.enqueueActionConfirmation(
      requestID: req2,
      peerKey: peer,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      tabID: UUID(),
      origin: "https://shop.example.com",
      documentGeneration: 1,
      actionDigestHex: "aaa2",
      category: "purchase",
      summary: "Buy item 2",
      now: now
    )
    let res2 = machine.resolveConfirmation(requestID: req2, decision: .deny, now: now)
    #expect(res2 == .denied(cooldownUntil: now.addingTimeInterval(60), autoPaused: false))
    #expect(machine.denialStreak(for: peer) == 2)

    // Advance 60s -> Denial 3 -> 300s cooldown AND auto-paused.
    now = now.addingTimeInterval(60)
    let req3 = UUID()
    _ = machine.enqueueActionConfirmation(
      requestID: req3,
      peerKey: peer,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      tabID: UUID(),
      origin: "https://shop.example.com",
      documentGeneration: 1,
      actionDigestHex: "aaa3",
      category: "purchase",
      summary: "Buy item 3",
      now: now
    )
    let res3 = machine.resolveConfirmation(requestID: req3, decision: .deny, now: now)
    let expectedCooldownUntil = now.addingTimeInterval(300)
    #expect(res3 == .denied(cooldownUntil: expectedCooldownUntil, autoPaused: true))
    #expect(machine.denialStreak(for: peer) == 3)
    #expect(machine.denialStreak(for: peer, profileID: profileID) == 3)
    #expect(
      machine.grantState(for: peer, profileID: profileID)
        == .paused(reason: .consecutiveDenials, resumeAt: nil)
    )

    // Blocked as agentPaused while inside 300s pause window AND even after 300s (requires explicit resume).
    for checkTime in [now.addingTimeInterval(299), expectedCooldownUntil.addingTimeInterval(600)] {
      if case .deny(let code, _) = machine.authorize(
        peerKey: peer,
        trustTier: .verifiedTeamApp,
        profileID: profileID,
        profileEnabled: true,
        isPrivate: false,
        method: .tabs,
        isSensitiveAction: false,
        now: checkTime
      ) {
        #expect(code == .agentPaused)
      } else {
        Issue.record("Expected agentPaused until explicit user resume")
      }
    }

    // Explicit user resume lifts pause back to prior .ask level.
    #expect(machine.resume(peerKey: peer, profileID: profileID) == true)
    #expect(
      machine.authorize(
        peerKey: peer,
        trustTier: .verifiedTeamApp,
        profileID: profileID,
        profileEnabled: true,
        isPrivate: false,
        method: .tabs,
        isSensitiveAction: false,
        now: expectedCooldownUntil
      ) == .allow
    )
  }

  @Test func queueCapsUnverifiedCapCoalescingAndVerifiedSlotReservation() {
    var machine = AgentApprovalStateMachine()
    let profileID = UUID()

    // Enqueue 2 unverified peers -> succeeds.
    let unverified1 = pairedPeer()
    let unverified2 = pairedPeer()
    let unverified3 = pairedPeer()

    if case .enqueued(let firstPending) = machine.enqueueInitialApproval(
      peerKey: unverified1,
      trustTier: .cliWrapper,
      profileID: profileID,
      summary: "CLI 1",
      now: baseTime
    ) {
      let coalesced = machine.enqueueInitialApproval(
        peerKey: unverified1,
        trustTier: .cliWrapper,
        profileID: profileID,
        summary: "CLI 1 again",
        now: baseTime.addingTimeInterval(0.1)
      )
      #expect(coalesced == .coalesced(firstPending))
    } else {
      Issue.record("Expected unverified1 to enqueue")
    }

    if case .enqueued = machine.enqueueInitialApproval(
      peerKey: unverified2,
      trustTier: .terminalApp,
      profileID: profileID,
      summary: "Terminal 2",
      now: baseTime
    ) {
      // Expected
    } else {
      Issue.record("Expected unverified2 to enqueue")
    }

    // 3rd unverified peer hits unverified cap (max 2) with .approvalQueueFull.
    if case .rejected(let code, _) = machine.enqueueInitialApproval(
      peerKey: unverified3,
      trustTier: .adHocOrUnsigned,
      profileID: profileID,
      summary: "Adhoc 3",
      now: baseTime
    ) {
      #expect(code == .approvalQueueFull)
    } else {
      Issue.record("Expected 3rd unverified peer to be rejected with .approvalQueueFull")
    }

    // Verified peers #1..#8 MUST ALL succeed; #7 and #8 evict the 2 unverified slots rather than starving.
    for i in 1...8 {
      let authDecision = machine.authorize(
        peerKey: verifiedPeer(i),
        trustTier: .verifiedTeamApp,
        profileID: profileID,
        profileEnabled: true,
        isPrivate: false,
        method: .tabs,
        isSensitiveAction: false,
        now: baseTime
      )
      #expect(authDecision == .requireInitialApproval, "Verified peer \(i) must not be starved")

      let result = machine.enqueueInitialApproval(
        peerKey: verifiedPeer(i),
        trustTier: .verifiedTeamApp,
        profileID: profileID,
        summary: "Verified \(i)",
        now: baseTime
      )
      if case .enqueued = result {
        // Expected
      } else {
        Issue.record("Expected verified peer \(i) to enqueue without starvation")
      }
    }

    // Global cap remains strictly 8, and evicted unverified peers reverted cleanly to .unapproved.
    #expect(machine.pendingConfirmations(at: baseTime).count == 8)
    #expect(machine.grantState(for: unverified1, profileID: profileID) == .unapproved)
    #expect(machine.grantState(for: unverified2, profileID: profileID) == .unapproved)
    // They were pushed out through no fault of their own, so they have no wait time.
    #expect(machine.cooldownUntil(for: unverified1, profileID: profileID) == nil)
    #expect(machine.cooldownUntil(for: unverified2, profileID: profileID) == nil)

    // 9th verified peer hits global cap of 8 verified peers with .approvalQueueFull.
    if case .rejected(let code, _) = machine.enqueueInitialApproval(
      peerKey: verifiedPeer(9),
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      summary: "Verified 9",
      now: baseTime
    ) {
      #expect(code == .approvalQueueFull)
    } else {
      Issue.record("Expected 9th verified peer to be rejected with .approvalQueueFull")
    }
  }

  @Test func toctouVerificationRejectsDigestTabOriginGenerationAndInvalidInputs() {
    var machine = AgentApprovalStateMachine()
    let peer = verifiedPeer()
    let profileID = UUID()
    let tabID = UUID()
    machine.setLevel(peerKey: peer, profileID: profileID, level: .ask)

    // Enqueue rejects empty or non-hex actionDigestHex.
    if case .rejected(let code, _) = machine.enqueueActionConfirmation(
      peerKey: peer,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      tabID: tabID,
      origin: "https://mail.example.com",
      documentGeneration: 7,
      actionDigestHex: "",
      category: "send",
      summary: "Empty digest",
      now: baseTime
    ) {
      #expect(code == .invalidArgument)
    } else {
      Issue.record("Expected invalidArgument for empty actionDigestHex")
    }

    if case .rejected(let code, _) = machine.enqueueActionConfirmation(
      peerKey: peer,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      tabID: tabID,
      origin: "https://mail.example.com",
      documentGeneration: 7,
      actionDigestHex: "not-hex!",
      category: "send",
      summary: "Non-hex digest",
      now: baseTime
    ) {
      #expect(code == .invalidArgument)
    } else {
      Issue.record("Expected invalidArgument for non-hex actionDigestHex")
    }

    // Enqueue rejects nil/empty origin when tabID != nil.
    if case .rejected(let code, _) = machine.enqueueActionConfirmation(
      peerKey: peer,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      tabID: tabID,
      origin: "   ",
      documentGeneration: 7,
      actionDigestHex: "deadbeef01",
      category: "send",
      summary: "Missing origin",
      now: baseTime
    ) {
      #expect(code == .invalidArgument)
    } else {
      Issue.record("Expected invalidArgument for blank origin on tab-scoped confirmation")
    }

    func enqueueAndResolve(
      currentTabID: UUID?,
      currentOrigin: String?,
      currentGeneration: Int?,
      currentDigest: String?
    ) -> AgentConfirmationResolution {
      let reqID = UUID()
      _ = machine.enqueueActionConfirmation(
        requestID: reqID,
        peerKey: peer,
        trustTier: .verifiedTeamApp,
        profileID: profileID,
        tabID: tabID,
        origin: "https://mail.example.com",
        documentGeneration: 7,
        actionDigestHex: "deadbeef01",
        category: "send",
        summary: "Send email",
        now: baseTime
      )
      return machine.resolveConfirmation(
        requestID: reqID,
        decision: .approve(level: nil),
        currentTabID: currentTabID,
        currentOrigin: currentOrigin,
        currentDocumentGeneration: currentGeneration,
        currentActionDigestHex: currentDigest,
        now: baseTime.addingTimeInterval(1.0)
      )
    }

    // Digest mismatch or nil/empty digest fails closed.
    for badDigest in [nil, "", "different_digest"] as [String?] {
      if case .toctouMismatch(let code, _) = enqueueAndResolve(
        currentTabID: tabID,
        currentOrigin: "https://mail.example.com",
        currentGeneration: 7,
        currentDigest: badDigest
      ) {
        #expect(code == .targetMutated)
      } else {
        Issue.record("Expected toctouMismatch on invalid/mismatched digest")
      }
    }

    // Tab ID mismatch fails closed.
    if case .toctouMismatch(let code, _) = enqueueAndResolve(
      currentTabID: UUID(),
      currentOrigin: "https://mail.example.com",
      currentGeneration: 7,
      currentDigest: "deadbeef01"
    ) {
      #expect(code == .targetMutated)
    } else {
      Issue.record("Expected toctouMismatch on tabID mismatch")
    }

    // Origin mismatch.
    if case .toctouMismatch(let code, _) = enqueueAndResolve(
      currentTabID: tabID,
      currentOrigin: "https://evil.example.com",
      currentGeneration: 7,
      currentDigest: "deadbeef01"
    ) {
      #expect(code == .targetMutated)
    } else {
      Issue.record("Expected toctouMismatch on origin change")
    }

    // Document generation mismatch or nil.
    for badGen in [nil, 8] as [Int?] {
      if case .toctouMismatch(let code, _) = enqueueAndResolve(
        currentTabID: tabID,
        currentOrigin: "https://mail.example.com",
        currentGeneration: badGen,
        currentDigest: "deadbeef01"
      ) {
        #expect(code == .targetMutated)
      } else {
        Issue.record("Expected toctouMismatch on documentGeneration change")
      }
    }

    // Exact match (case-insensitive origin & hex) succeeds.
    if case .approvedAction(let confirmation) = enqueueAndResolve(
      currentTabID: tabID,
      currentOrigin: "HTTPS://Mail.Example.Com",
      currentGeneration: 7,
      currentDigest: "DEADBEEF01"
    ) {
      #expect(confirmation.tabID == tabID)
      #expect(confirmation.actionDigestHex == "deadbeef01")
      #expect(confirmation.documentGeneration == 7)
    } else {
      Issue.record("Expected exact TOCTOU match to approve")
    }
  }

  @Test func revokedCannotBeUnrevokedByPauseStopOrDisableEnableProfile() {
    var machine = AgentApprovalStateMachine()
    let peer = verifiedPeer()
    let profileID = UUID()
    machine.setLevel(peerKey: peer, profileID: profileID, level: .full)

    machine.revoke(peerKey: peer, profileID: profileID)
    #expect(machine.grantState(for: peer, profileID: profileID) == .revoked)

    // pause() and stop() on a revoked peer must be strict no-ops.
    let genAfterRevoke = machine.generation
    machine.pause(
      peerKey: peer,
      profileID: profileID,
      reason: .consecutiveDenials,
      resumeAt: baseTime.addingTimeInterval(10)
    )
    machine.stop(peerKey: peer, profileID: profileID)
    #expect(machine.grantState(for: peer, profileID: profileID) == .revoked)
    #expect(machine.generation == genAfterRevoke)
    #expect(machine.resume(peerKey: peer, profileID: profileID) == false)

    // While disabled, anti-enumeration reports .profileDisabled (not .revoked);
    // re-enabling the profile MUST still preserve .revoked (never un-revokes).
    machine.disableProfile(profileID)
    #expect(machine.grantState(for: peer, profileID: profileID) == .profileDisabled)
    if case .deny(let disabledCode, _) = machine.authorize(
      peerKey: peer,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      profileEnabled: false,
      isPrivate: false,
      method: .tabs,
      isSensitiveAction: false,
      now: baseTime.addingTimeInterval(600)
    ) {
      #expect(disabledCode == .profileNotFound)
    } else {
      Issue.record("Expected .profileNotFound while profile is disabled")
    }
    machine.enableProfile(profileID)
    #expect(machine.grantState(for: peer, profileID: profileID) == .revoked)
    if case .deny(let code, _) = machine.authorize(
      peerKey: peer,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      profileEnabled: true,
      isPrivate: false,
      method: .tabs,
      isSensitiveAction: false,
      now: baseTime.addingTimeInterval(600)
    ) {
      #expect(code == .agentRevoked)
    } else {
      Issue.record("Expected agentRevoked to persist across disableProfile/enableProfile")
    }

    // pause() on a disabled profile must also be a no-op.
    let otherPeer = verifiedPeer(2)
    machine.setLevel(peerKey: otherPeer, profileID: profileID, level: .ask)
    machine.disableProfile(profileID)
    let genAfterDisable = machine.generation
    machine.pause(peerKey: otherPeer, profileID: profileID, reason: .userStopped)
    #expect(machine.grantState(for: otherPeer, profileID: profileID) == .profileDisabled)
    #expect(machine.generation == genAfterDisable)
  }

  @Test func setLevelClearsPendingActionConfirmationsAndPreventsStaleApproval() {
    var machine = AgentApprovalStateMachine()
    let peer = verifiedPeer()
    let profileID = UUID()
    let tabID = UUID()
    let reqID = UUID()

    machine.setLevel(peerKey: peer, profileID: profileID, level: .ask)
    _ = machine.enqueueActionConfirmation(
      requestID: reqID,
      peerKey: peer,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      tabID: tabID,
      origin: "https://example.com",
      documentGeneration: 1,
      actionDigestHex: "abcdef01",
      category: "delete",
      summary: "Delete item",
      now: baseTime
    )
    #expect(machine.pendingConfirmations(at: baseTime).count == 1)

    // Downgrading to .read via setLevel clears the pending action confirmation.
    machine.setLevel(peerKey: peer, profileID: profileID, level: .read)
    #expect(machine.pendingConfirmations(at: baseTime).isEmpty)

    let lateApproval = machine.resolveConfirmation(
      requestID: reqID,
      decision: .approve(level: nil),
      currentTabID: tabID,
      currentOrigin: "https://example.com",
      currentDocumentGeneration: 1,
      currentActionDigestHex: "abcdef01",
      now: baseTime.addingTimeInterval(1.0)
    )
    #expect(lateApproval == .notFoundOrCancelled)
  }

  @Test func disconnectCancellationMakesLateApproveANoOp() {
    var machine = AgentApprovalStateMachine()
    let peer = verifiedPeer()
    let profileID = UUID()
    let requestID = UUID()

    _ = machine.enqueueInitialApproval(
      requestID: requestID,
      peerKey: peer,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      summary: "Initial approval",
      now: baseTime
    )
    #expect(machine.cancelPending(requestID: requestID) == true)
    #expect(machine.grantState(for: peer, profileID: profileID) == .unapproved)

    let genAfterCancel = machine.generation
    let lateApprove = machine.resolveConfirmation(
      requestID: requestID,
      decision: .approve(level: .full),
      now: baseTime.addingTimeInterval(2.0)
    )
    #expect(lateApprove == .notFoundOrCancelled)
    #expect(machine.generation == genAfterCancel)
    #expect(machine.grantState(for: peer, profileID: profileID) == .unapproved)
  }

  @Test func onlyResumeLiftsAStopByTheUser() {
    var machine = AgentApprovalStateMachine()
    let peer = verifiedPeer()
    let profileID = UUID()
    let stopped = AgentGrantState.paused(reason: .userStopped, resumeAt: nil)

    machine.pause(peerKey: peer, profileID: profileID, reason: .consecutiveDenials)
    machine.stop(peerKey: peer, profileID: profileID)
    #expect(machine.grantState(for: peer, profileID: profileID) == stopped)
    #expect(machine.setLevel(peerKey: peer, profileID: profileID, level: .full) == false)
    #expect(machine.grantState(for: peer, profileID: profileID) == stopped)
    let question = machine.enqueueInitialApproval(
      peerKey: peer, trustTier: .verifiedTeamApp, profileID: profileID, summary: "Again",
      now: baseTime)
    guard case .rejected(let code, _) = question else {
      Issue.record("A stopped agent must not reach the user with a question")
      return
    }
    #expect(code == .agentStoppedByUser)

    #expect(machine.resume(peerKey: peer, profileID: profileID) == true)
    #expect(machine.setLevel(peerKey: peer, profileID: profileID, level: .full) == true)
    machine.stop(peerKey: peer, profileID: profileID, keepsGrant: false)
    #expect(machine.resume(peerKey: peer, profileID: profileID) == true)
    #expect(machine.grantState(for: peer, profileID: profileID) == .unapproved)
  }

  @Test func instantStopRevokeDisableAndDeleteProfile() {
    var machine = AgentApprovalStateMachine()
    let peer = verifiedPeer()
    let profileID = UUID()
    machine.setLevel(peerKey: peer, profileID: profileID, level: .full)

    machine.stop(peerKey: peer, profileID: profileID)
    #expect(
      machine.grantState(for: peer, profileID: profileID)
        == .paused(reason: .userStopped, resumeAt: nil)
    )
    if case .deny(let code, _) = machine.authorize(
      peerKey: peer,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      profileEnabled: true,
      isPrivate: false,
      method: .tabs,
      isSensitiveAction: false,
      now: baseTime.addingTimeInterval(86_400)
    ) {
      #expect(code == .agentStoppedByUser)
    } else {
      Issue.record("Expected userStopped pause to remain active indefinitely")
    }

    #expect(machine.resume(peerKey: peer, profileID: profileID) == true)
    #expect(machine.grantState(for: peer, profileID: profileID) == .approved(level: .full))

    machine.revoke(peerKey: peer, profileID: profileID)
    #expect(machine.grantState(for: peer, profileID: profileID) == .revoked)

    machine.setLevel(peerKey: peer, profileID: profileID, level: .ask)
    machine.disableProfile(profileID)
    #expect(machine.grantState(for: peer, profileID: profileID) == .profileDisabled)

    machine.deleteProfile(profileID)
    #expect(machine.grantState(for: peer, profileID: profileID) == .unapproved)
  }

  @Test func generationGrowsWithEveryChangeAndStopsAtUInt64Max() {
    var machine = AgentApprovalStateMachine()
    let peer = verifiedPeer()
    let profileID = UUID()

    #expect(machine.generation == 0)

    machine.setLevel(peerKey: peer, profileID: profileID, level: .read)
    let g1 = machine.generation
    #expect(g1 == 1)

    machine.setLevel(peerKey: peer, profileID: profileID, level: .ask)
    let g2 = machine.generation
    #expect(g2 == 2)

    machine.revoke(peerKey: peer, profileID: profileID)
    let g3 = machine.generation
    #expect(g3 == 3)

    // Saturates safely at UInt64.max without wrapping to 0 or trapping.
    var maxed = AgentApprovalStateMachine(initialGeneration: UInt64.max)
    maxed.setLevel(peerKey: peer, profileID: profileID, level: .ask)
    #expect(maxed.generation == UInt64.max)
  }

  @Test func stopAndPauseNeverEraseRevokedOrProfileDisabledState() {
    var machine = AgentApprovalStateMachine()
    let peer = verifiedPeer()
    let profileID = UUID()
    #expect(
      AgentApprovalStateMachine.defaultConfirmationTTLSeconds
        == AgentProtocolConstants.confirmationTTLSeconds)

    machine.setLevel(peerKey: peer, profileID: profileID, level: .full)
    machine.revoke(peerKey: peer, profileID: profileID)
    #expect(machine.grantState(for: peer, profileID: profileID) == .revoked)

    // Calling stop() / pause() on a revoked peer MUST NOT overwrite .revoked with .paused.
    machine.stop(peerKey: peer, profileID: profileID)
    #expect(machine.grantState(for: peer, profileID: profileID) == .revoked)
    #expect(machine.resume(peerKey: peer, profileID: profileID) == false)
    #expect(machine.grantState(for: peer, profileID: profileID) == .revoked)

    // Calling stop() / pause() on a disabled profile MUST NOT overwrite .profileDisabled.
    let peer2 = verifiedPeer(2)
    machine.setLevel(peerKey: peer2, profileID: profileID, level: .ask)
    machine.disableProfile(profileID)
    machine.stop(peerKey: peer2, profileID: profileID)
    #expect(machine.grantState(for: peer2, profileID: profileID) == .profileDisabled)
    #expect(machine.resume(peerKey: peer2, profileID: profileID) == false)
  }

  @Test func approvalLifetimeDefaultsOverridesAndExpireUntilQuit() {
    #expect(AgentApprovalStateMachine.defaultLifetime(for: .verifiedTeamApp) == .always)
    #expect(AgentApprovalStateMachine.defaultLifetime(for: .applePlatformBinary) == .untilQuit)
    #expect(AgentApprovalStateMachine.defaultLifetime(for: .cliWrapper) == .untilQuit)
    #expect(AgentApprovalStateMachine.defaultLifetime(for: .interpreterOrShell) == .untilQuit)
    #expect(AgentApprovalStateMachine.defaultLifetime(for: .terminalApp) == .untilQuit)
    #expect(AgentApprovalStateMachine.defaultLifetime(for: .adHocOrUnsigned) == .untilQuit)

    var machine = AgentApprovalStateMachine()
    let profileID = UUID()
    let appPeer = verifiedPeer(1)
    let cliPeer = pairedPeer()

    // Verified team app defaults to .always on initial approval.
    let appReq = UUID()
    _ = machine.enqueueInitialApproval(
      requestID: appReq,
      peerKey: appPeer,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      summary: "Verified app",
      now: baseTime)
    #expect(
      machine.resolveConfirmation(
        requestID: appReq,
        decision: .approve(level: .ask),
        now: baseTime.addingTimeInterval(1.0)
      ) == .approvedInitial(level: .ask))
    #expect(
      machine.grant(for: appPeer, profileID: profileID)
        == AgentApprovalGrant(level: .ask, lifetime: .always))

    // CLI wrapper defaults to .untilQuit on initial approval.
    let cliReq = UUID()
    _ = machine.enqueueInitialApproval(
      requestID: cliReq,
      peerKey: cliPeer,
      trustTier: .cliWrapper,
      profileID: profileID,
      summary: "CLI agent",
      now: baseTime)
    #expect(
      machine.resolveConfirmation(
        requestID: cliReq,
        decision: .approve(level: .read),
        now: baseTime.addingTimeInterval(1.0)
      ) == .approvedInitial(level: .read))
    #expect(
      machine.grant(for: cliPeer, profileID: profileID)
        == AgentApprovalGrant(level: .read, lifetime: .untilQuit))

    // Explicit setLifetime toggles persisted vs session lifetime.
    #expect(machine.setLifetime(.untilQuit, for: appPeer, profileID: profileID) == true)
    #expect(machine.grantLifetime(for: appPeer, profileID: profileID) == .untilQuit)
    #expect(machine.setLifetime(.always, for: appPeer, profileID: profileID) == true)
    #expect(machine.grantLifetime(for: appPeer, profileID: profileID) == .always)

    // expireUntilQuitGrants() removes CLI (.untilQuit) while preserving appPeer (.always).
    #expect(machine.expireUntilQuitGrants() == 1)
    #expect(machine.grantState(for: cliPeer, profileID: profileID) == .unapproved)
    #expect(machine.grant(for: cliPeer, profileID: profileID) == nil)
    #expect(
      machine.grant(for: appPeer, profileID: profileID)
        == AgentApprovalGrant(level: .ask, lifetime: .always))
  }

  @Test func separateCooldownBucketPreventsGrantAndRateLimitCollisions() {
    var machine = AgentApprovalStateMachine()
    let profileID = UUID()
    let cliPeerA = pairedPeer()
    let cliPeerB = pairedPeer()
    let sharedBucket = AgentCooldownBucket.shared("cli:unverified")
    let distinctBucket = AgentCooldownBucket.shared("cli:other")

    let reqA = UUID()
    _ = machine.enqueueInitialApproval(
      requestID: reqA,
      peerKey: cliPeerA,
      trustTier: .cliWrapper,
      profileID: profileID,
      summary: "CLI A",
      now: baseTime,
      cooldownBucket: sharedBucket)
    let denied = machine.resolveConfirmation(
      requestID: reqA, decision: .deny, now: baseTime.addingTimeInterval(0.1))
    if case .denied = denied {
      // Expected.
    } else {
      Issue.record("Expected denial to record cooldown in sharedBucket")
    }

    #expect(machine.denialStreak(for: sharedBucket) == 1)
    #expect(machine.denialStreak(for: cliPeerA) == 0)

    // Peer B sharing the same cooldown bucket is throttled without inheriting peer A's grant key.
    let decisionShared = machine.authorize(
      peerKey: cliPeerB,
      trustTier: .cliWrapper,
      profileID: profileID,
      profileEnabled: true,
      isPrivate: false,
      method: .tabs,
      isSensitiveAction: false,
      now: baseTime.addingTimeInterval(1.0),
      cooldownBucket: sharedBucket)
    if case .deny(let code, _) = decisionShared {
      #expect(code == .approvalCooldown)
    } else {
      Issue.record("Expected sharedBucket cooldown to return approvalCooldown for peer B")
    }

    // Peer B under a distinct cooldown bucket is NOT throttled by sharedBucket.
    let decisionDistinct = machine.authorize(
      peerKey: cliPeerB,
      trustTier: .cliWrapper,
      profileID: profileID,
      profileEnabled: true,
      isPrivate: false,
      method: .tabs,
      isSensitiveAction: false,
      now: baseTime.addingTimeInterval(1.0),
      cooldownBucket: distinctBucket)
    #expect(decisionDistinct == .requireInitialApproval)
  }

  @Test func disabledProfileWireDecisionsUseProfileNotFoundWithoutLeakingDisabledState() {
    var machine = AgentApprovalStateMachine()
    let peer = verifiedPeer(1)
    let profileID = UUID()
    machine.disableProfile(profileID)

    let decision = machine.authorize(
      peerKey: peer,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      profileEnabled: false,
      isPrivate: false,
      method: .tabs,
      isSensitiveAction: false,
      now: baseTime)
    if case .deny(let code, let message) = decision {
      #expect(code == .profileNotFound)
      #expect(message == AgentProfileSelectionError.profileUnavailableWireError.message)
      #expect(!message.contains("profileDisabled"))
    } else {
      Issue.record("Expected .profileNotFound denial for disabled profile")
    }

    let enqueue = machine.enqueueInitialApproval(
      peerKey: peer,
      trustTier: .verifiedTeamApp,
      profileID: profileID,
      summary: "Test",
      now: baseTime)
    if case .rejected(let code, let message) = enqueue {
      #expect(code == .profileNotFound)
      #expect(message == AgentProfileSelectionError.profileUnavailableWireError.message)
    } else {
      Issue.record("Expected .profileNotFound rejection on disabled profile enqueue")
    }

    // Session taint helpers track untrusted content reads without auto-whitelisting the untrusted
    // source origin as an allowed cross-origin navigation target.
    machine.enableProfile(profileID)
    #expect(machine.sessionKnowledge(peerKey: peer, profileID: profileID) == .nothingRead)
    machine.markReadUntrustedContent(
      peerKey: peer, sourceOrigin: "https://mailbox.example.test")
    #expect(
      machine.sessionKnowledge(peerKey: peer, profileID: profileID)
        == AgentSessionKnowledge(readSites: ["https://mailbox.example.test"]))
    machine.registerAllowedSessionOrigin(
      "https://mailbox.example.test", peerKey: peer, profileID: profileID)
    #expect(
      machine.sessionKnowledge(peerKey: peer, profileID: profileID)
        == AgentSessionKnowledge(
          readSites: ["https://mailbox.example.test"],
          allowedSites: ["https://mailbox.example.test"]))

    // Turning a profile off ends what was allowed there, but nobody forgets what was read.
    let onlyRead = AgentSessionKnowledge(readSites: ["https://mailbox.example.test"])
    machine.disableProfile(profileID)
    #expect(machine.sessionKnowledge(peerKey: peer, profileID: profileID) == onlyRead)

    // The same holds for permissions that end when Shaar quits.
    machine.enableProfile(profileID)
    let cliPeer = pairedPeer()
    machine.setLevel(peerKey: cliPeer, profileID: profileID, level: .ask, lifetime: .untilQuit)
    machine.markReadUntrustedContent(
      peerKey: cliPeer, sourceOrigin: "https://mailbox.example.test")
    machine.registerAllowedSessionOrigin(
      "https://mailbox.example.test", peerKey: cliPeer, profileID: profileID)
    _ = machine.enqueueActionConfirmation(
      peerKey: cliPeer,
      trustTier: .cliWrapper,
      profileID: profileID,
      tabID: nil,
      origin: "https://mailbox.example.test",
      documentGeneration: 1,
      actionDigestHex: "abcdef01",
      category: "send",
      summary: "Send",
      now: baseTime)
    #expect(machine.pendingConfirmations(at: baseTime).count == 1)
    #expect(machine.expireUntilQuitGrants() == 1)
    #expect(machine.pendingConfirmations(at: baseTime).isEmpty)
    #expect(machine.sessionKnowledge(peerKey: cliPeer, profileID: profileID) == onlyRead)
  }

  @Test func aSessionRemembersEverySiteThatWasReadUntilOneIsUnknown() {
    var machine = AgentApprovalStateMachine()
    let (peer, other, profileID) = (verifiedPeer(1), verifiedPeer(2), UUID())
    func read(_ site: String?) {
      machine.markReadUntrustedContent(peerKey: peer, sourceOrigin: site)
    }
    var knowledge: AgentSessionKnowledge {
      machine.sessionKnowledge(peerKey: peer, profileID: profileID)
    }
    read("https://a.example")
    read(" HTTPS://B.example ")
    #expect(knowledge.readSites == ["https://a.example", "https://b.example"])
    read(nil)
    #expect(knowledge.readSites == nil)
    read("https://a.example")
    #expect(knowledge.readSites == nil)
    #expect(machine.sessionKnowledge(peerKey: other, profileID: profileID) == .nothingRead)
  }

  @Test func whatWasReadInOneProfileIsKnownInEveryOther() {
    var machine = AgentApprovalStateMachine()
    let (peer, profileID, otherProfile) = (verifiedPeer(1), UUID(), UUID())
    machine.markReadUntrustedContent(peerKey: peer, sourceOrigin: "https://mail.example")
    machine.registerAllowedSessionOrigin(
      "https://a.example", peerKey: peer, profileID: profileID)
    let knowledge = machine.sessionKnowledge(peerKey: peer, profileID: otherProfile)
    #expect(knowledge == AgentSessionKnowledge(readSites: ["https://mail.example"]))
  }

  @Test func noEndOfAPermissionRemovesWhatWasRead() {
    let (peer, profileID) = (verifiedPeer(1), UUID())
    let changes: [(inout AgentApprovalStateMachine) -> Void] = [
      { $0.revoke(peerKey: peer, profileID: profileID) },
      {
        $0.revoke(peerKey: peer, profileID: profileID)
        $0.setLevel(peerKey: peer, profileID: profileID, level: .full)
      },
      { $0.disableProfile(profileID) },
      {
        $0.disableProfile(profileID)
        $0.enableProfile(profileID)
      },
      { $0.deleteProfile(profileID) }, { _ = $0.expireUntilQuitGrants() },
    ]
    for site in ["https://mail.example", nil] {
      for change in changes {
        var machine = AgentApprovalStateMachine()
        machine.setLevel(peerKey: peer, profileID: profileID, level: .ask, lifetime: .untilQuit)
        machine.markReadUntrustedContent(peerKey: peer, sourceOrigin: site)
        machine.registerAllowedSessionOrigin(
          "https://a.example", peerKey: peer, profileID: profileID)
        machine.registerAllowedList(
          AgentListItems(site: "https://a.example", kind: .row), peerKey: peer, profileID: profileID
        )
        change(&machine)
        #expect(
          machine.sessionKnowledge(peerKey: peer, profileID: profileID)
            == AgentSessionKnowledge(readSites: site.map { [$0] }))
      }
    }
  }

  @Test func aListStaysAllowedOnlyForThisSessionAndProfile() {
    var machine = AgentApprovalStateMachine()
    let (peer, profileID) = (verifiedPeer(1), UUID())
    let mails = AgentListItems(site: "https://mail.example", kind: .row, listName: "Inbox")
    machine.registerAllowedList(mails, peerKey: peer, profileID: profileID)
    #expect(
      machine.sessionKnowledge(peerKey: peer, profileID: profileID)
        == AgentSessionKnowledge(readSites: [], allowedLists: [mails]))
    #expect(machine.sessionKnowledge(peerKey: peer, profileID: UUID()) == .nothingRead)
    machine.revoke(peerKey: peer, profileID: profileID)
    #expect(machine.sessionKnowledge(peerKey: peer, profileID: profileID) == .nothingRead)
  }

  @Test func refusesAlwaysLifetimeForNonVerifiedAndApplePlatformBinaryTiers() {
    var machine = AgentApprovalStateMachine()
    let profileID = UUID()
    let applePeer = pairedPeer()
    let cliPeer = pairedPeer()

    // Approving .applePlatformBinary with explicit lifetime: .always MUST clamp to .untilQuit.
    let appleReq = UUID()
    _ = machine.enqueueInitialApproval(
      requestID: appleReq,
      peerKey: applePeer,
      trustTier: .applePlatformBinary,
      profileID: profileID,
      summary: "Apple platform tool",
      now: baseTime)
    #expect(
      machine.resolveConfirmation(
        requestID: appleReq,
        decision: .approve(level: .ask, lifetime: .always),
        now: baseTime.addingTimeInterval(1.0)
      ) == .approvedInitial(level: .ask))
    #expect(
      machine.grant(for: applePeer, profileID: profileID)
        == AgentApprovalGrant(level: .ask, lifetime: .untilQuit))

    // setLifetime(.always) and setLevel(..., lifetime: .always) MUST be refused for paired/non-verified peers.
    #expect(machine.setLifetime(.always, for: applePeer, profileID: profileID) == false)
    #expect(machine.grantLifetime(for: applePeer, profileID: profileID) == .untilQuit)
    #expect(
      machine.setLevel(peerKey: cliPeer, profileID: profileID, level: .ask, lifetime: .always)
        == false)
    #expect(machine.grantState(for: cliPeer, profileID: profileID) == .unapproved)
  }

  @Test func thirdDenialAutoPausesSiblingPeersInSharedWrapperBucketAndRequiresExplicitResume() {
    var machine = AgentApprovalStateMachine()
    let profileID = UUID()
    let siblingApproved = pairedPeer()
    let attackerPeer = pairedPeer()
    let freshSibling = pairedPeer()
    let sharedBucket = AgentCooldownBucket.shared("cli:wrapper")

    // Approve siblingApproved in the shared wrapper bucket first.
    let sibReq = UUID()
    _ = machine.enqueueInitialApproval(
      requestID: sibReq,
      peerKey: siblingApproved,
      trustTier: .cliWrapper,
      profileID: profileID,
      summary: "Sibling",
      now: baseTime,
      cooldownBucket: sharedBucket)
    #expect(
      machine.resolveConfirmation(
        requestID: sibReq,
        decision: .approve(level: .ask),
        now: baseTime.addingTimeInterval(1.0)
      ) == .approvedInitial(level: .ask))

    // Drive 3 consecutive denials through attackerPeer in the same shared wrapper bucket.
    var now = baseTime.addingTimeInterval(10)
    for i in 1...3 {
      let reqID = UUID()
      guard
        case .enqueued = machine.enqueueInitialApproval(
          requestID: reqID,
          peerKey: attackerPeer,
          trustTier: .cliWrapper,
          profileID: profileID,
          summary: "Attempt \(i)",
          now: now,
          cooldownBucket: sharedBucket)
      else {
        Issue.record("Expected attempt \(i) to enqueue")
        return
      }
      let res = machine.resolveConfirmation(requestID: reqID, decision: .deny, now: now)
      if case .denied(let until, let autoPaused) = res, let until {
        #expect(autoPaused == (i == 3))
        now = until
      } else {
        Issue.record("Expected denial at attempt \(i)")
      }
    }

    // Both siblingApproved AND freshSibling in the shared wrapper bucket MUST be paused even well past 300s!
    let farFuture = now.addingTimeInterval(3600)
    #expect(
      machine.grantState(for: siblingApproved, profileID: profileID)
        == .paused(reason: .consecutiveDenials, resumeAt: nil))
    for peer in [attackerPeer, siblingApproved, freshSibling] {
      if case .deny(let code, _) = machine.authorize(
        peerKey: peer,
        trustTier: .cliWrapper,
        profileID: profileID,
        profileEnabled: true,
        isPrivate: false,
        method: .tabs,
        isSensitiveAction: false,
        now: farFuture,
        cooldownBucket: sharedBucket)
      {
        #expect(code == .agentPaused)
      } else {
        Issue.record("Expected .agentPaused for sibling peer in shared wrapper bucket")
      }
    }

    // Explicit user resume lifts the pause for the bucket and restores siblingApproved to .ask.
    #expect(
      machine.resume(peerKey: attackerPeer, profileID: profileID, cooldownBucket: sharedBucket)
        == true)
    #expect(
      machine.grantState(for: siblingApproved, profileID: profileID) == .approved(level: .ask))
    #expect(
      machine.authorize(
        peerKey: siblingApproved,
        trustTier: .cliWrapper,
        profileID: profileID,
        profileEnabled: true,
        isPrivate: false,
        method: .tabs,
        isSensitiveAction: false,
        now: farFuture,
        cooldownBucket: sharedBucket
      ) == .allow)
  }

  @Test func defaultCooldownBucketIsScopedPerProfile() {
    var machine = AgentApprovalStateMachine()
    let peer = verifiedPeer(7)
    let profileA = UUID()
    let profileB = UUID()

    // Two denials on Profile A build streak=2 on Profile A only.
    var now = baseTime
    for _ in 1...2 {
      let reqA = UUID()
      _ = machine.enqueueInitialApproval(
        requestID: reqA,
        peerKey: peer,
        trustTier: .verifiedTeamApp,
        profileID: profileA,
        summary: "Profile A",
        now: now)
      if case .denied(let until, _) = machine.resolveConfirmation(
        requestID: reqA, decision: .deny, now: now),
        let until
      {
        now = until
      }
    }
    #expect(machine.denialStreak(for: peer, profileID: profileA) == 2)
    #expect(machine.denialStreak(for: peer, profileID: profileB) == 0)

    // Profile B is NOT in cooldown and can be approved without wiping Profile A's streak.
    let reqB = UUID()
    guard
      case .enqueued = machine.enqueueInitialApproval(
        requestID: reqB,
        peerKey: peer,
        trustTier: .verifiedTeamApp,
        profileID: profileB,
        summary: "Profile B",
        now: baseTime.addingTimeInterval(1.0))
    else {
      Issue.record("Expected Profile B to enqueue unaffected by Profile A cooldown")
      return
    }
    #expect(
      machine.resolveConfirmation(
        requestID: reqB,
        decision: .approve(level: .ask),
        now: baseTime.addingTimeInterval(2.0)
      ) == .approvedInitial(level: .ask))

    // Profile A's denial streak MUST remain 2 (approving B did not wipe A's streak).
    #expect(machine.denialStreak(for: peer, profileID: profileA) == 2)

    // 3rd denial on Profile A pauses Profile A ONLY; Profile B stays .allow!
    let reqA3 = UUID()
    _ = machine.enqueueInitialApproval(
      requestID: reqA3,
      peerKey: peer,
      trustTier: .verifiedTeamApp,
      profileID: profileA,
      summary: "Profile A 3",
      now: now)
    let resA3 = machine.resolveConfirmation(requestID: reqA3, decision: .deny, now: now)
    if case .denied(_, let autoPaused) = resA3 {
      #expect(autoPaused == true)
    } else {
      Issue.record("Expected 3rd denial on Profile A to auto-pause Profile A")
    }
    #expect(
      machine.grantState(for: peer, profileID: profileA)
        == .paused(reason: .consecutiveDenials, resumeAt: nil))
    #expect(
      machine.authorize(
        peerKey: peer,
        trustTier: .verifiedTeamApp,
        profileID: profileB,
        profileEnabled: true,
        isPrivate: false,
        method: .tabs,
        isSensitiveAction: false,
        now: now
      ) == .allow)
  }

  @Test func allowsAlwaysLifetimeForAuthenticatedSharedCLIBucketsWhileBlockingIneligibleTiers() {
    var machine = AgentApprovalStateMachine()
    let profileID = UUID()
    let stableCLIPeer = AgentPeerKey.pairedGrant(grantID: AgentPeerKey.stableSharedCLIBucketID)
    let previewCLIPeer = AgentPeerKey.pairedGrant(grantID: AgentPeerKey.previewSharedCLIBucketID)
    let customAuthenticatedCLIPeer = pairedPeer()
    let unauthenticatedPeer = pairedPeer()
    let sharedBucket = AgentCooldownBucket.shared("cli:wrapper")

    #expect(stableCLIPeer.isSharedCLIBucket)
    #expect(previewCLIPeer.isSharedCLIBucket)
    #expect(stableCLIPeer.isEligibleForAlwaysLifetime)
    #expect(!unauthenticatedPeer.isSharedCLIBucket)
    #expect(!unauthenticatedPeer.isEligibleForAlwaysLifetime)

    // 1. Authenticated stable shared CLI bucket peer defaults to .untilQuit, and can explicitly
    // opt into .always on initial approval, setLifetime, and setLevel even with a .shared bucket.
    let cliReq = UUID()
    _ = machine.enqueueInitialApproval(
      requestID: cliReq,
      peerKey: stableCLIPeer,
      trustTier: .cliWrapper,
      profileID: profileID,
      summary: "Shaar CLI",
      now: baseTime,
      cooldownBucket: sharedBucket)
    #expect(
      machine.resolveConfirmation(
        requestID: cliReq,
        decision: .approve(level: .ask, lifetime: .always),
        now: baseTime.addingTimeInterval(1.0)
      ) == .approvedInitial(level: .ask))
    #expect(
      machine.grant(for: stableCLIPeer, profileID: profileID)
        == AgentApprovalGrant(level: .ask, lifetime: .always))
    #expect(machine.setLifetime(.untilQuit, for: stableCLIPeer, profileID: profileID) == true)
    #expect(machine.setLifetime(.always, for: stableCLIPeer, profileID: profileID) == true)
    #expect(machine.grantLifetime(for: stableCLIPeer, profileID: profileID) == .always)

    // 2. Preview shared CLI bucket peer refuses direct setLevel(..., lifetime: .always) when
    // trustTier == nil and not explicitly eligible, and succeeds when trustTier: .cliWrapper is
    // supplied.
    #expect(
      machine.setLevel(
        peerKey: previewCLIPeer,
        profileID: profileID,
        level: .ask,
        lifetime: .always,
        cooldownBucket: .shared("cli:preview")
      ) == false)
    #expect(machine.grantState(for: previewCLIPeer, profileID: profileID) == .unapproved)
    #expect(
      machine.setLevel(
        peerKey: previewCLIPeer,
        profileID: profileID,
        level: .ask,
        lifetime: .always,
        cooldownBucket: .shared("cli:preview"),
        trustTier: .cliWrapper
      ) == true)
    #expect(
      machine.grant(for: previewCLIPeer, profileID: profileID)
        == AgentApprovalGrant(level: .ask, lifetime: .always))

    // 3. Non-shared/ephemeral paired peers MUST reject .always even when
    // allowsPersistentAlwaysLifetime is true (Round-3 fail-closed invariant).
    #expect(
      machine.setLevel(
        peerKey: customAuthenticatedCLIPeer,
        profileID: profileID,
        level: .read,
        lifetime: .always,
        allowsPersistentAlwaysLifetime: true
      ) == false)
    #expect(machine.grant(for: customAuthenticatedCLIPeer, profileID: profileID) == nil)

    // 4. Unauthenticated paired peers MUST remain refused for .always.
    #expect(
      machine.setLevel(
        peerKey: unauthenticatedPeer,
        profileID: profileID,
        level: .ask,
        lifetime: .always
      ) == false)
    #expect(machine.grantState(for: unauthenticatedPeer, profileID: profileID) == .unapproved)

    // 5. .applePlatformBinary, .interpreterOrShell, .terminalApp, and .adHocOrUnsigned MUST remain
    // strictly .untilQuit-only even when allowsPersistentAlwaysLifetime: true is passed.
    let ineligibleTiers: [AgentTrustTier] = [
      .applePlatformBinary,
      .interpreterOrShell,
      .terminalApp,
      .adHocOrUnsigned,
    ]
    for tier in ineligibleTiers {
      let peer = pairedPeer()
      let req = UUID()
      _ = machine.enqueueInitialApproval(
        requestID: req,
        peerKey: peer,
        trustTier: tier,
        profileID: profileID,
        summary: "Ineligible \(tier.rawValue)",
        now: baseTime,
        allowsPersistentAlwaysLifetime: true)
      #expect(
        machine.resolveConfirmation(
          requestID: req,
          decision: .approve(level: .ask, lifetime: .always),
          now: baseTime.addingTimeInterval(1.0)
        ) == .approvedInitial(level: .ask))
      #expect(
        machine.grant(for: peer, profileID: profileID)
          == AgentApprovalGrant(level: .ask, lifetime: .untilQuit),
        "Tier \(tier.rawValue) must clamp .always to .untilQuit")
      #expect(
        machine.setLifetime(
          .always, for: peer, profileID: profileID, allowsPersistentAlwaysLifetime: true) == false,
        "Tier \(tier.rawValue) must reject setLifetime(.always)")
      #expect(
        machine.setLevel(
          peerKey: peer,
          profileID: profileID,
          level: .ask,
          lifetime: .always,
          allowsPersistentAlwaysLifetime: true) == false,
        "Tier \(tier.rawValue) must reject setLevel(..., lifetime: .always)")
    }

    // expireUntilQuitGrants removes the 4 ineligible-tier grants and retains the 2 .always grants.
    #expect(machine.expireUntilQuitGrants() == ineligibleTiers.count)
    #expect(
      machine.grant(for: stableCLIPeer, profileID: profileID)
        == AgentApprovalGrant(level: .ask, lifetime: .always))
    #expect(
      machine.grant(for: previewCLIPeer, profileID: profileID)
        == AgentApprovalGrant(level: .ask, lifetime: .always))
    #expect(machine.grant(for: customAuthenticatedCLIPeer, profileID: profileID) == nil)
  }

  @Test func denialStreakAndCooldownQueriesRespectSharedPeerBuckets() {
    var machine = AgentApprovalStateMachine()
    let profileID = UUID()
    let cliPeer = AgentPeerKey.pairedGrant(grantID: AgentPeerKey.stableSharedCLIBucketID)
    let sharedBucket = AgentCooldownBucket.shared("cli:wrapper")

    let reqID = UUID()
    _ = machine.enqueueInitialApproval(
      requestID: reqID,
      peerKey: cliPeer,
      trustTier: .cliWrapper,
      profileID: profileID,
      summary: "Shared bucket CLI",
      now: baseTime,
      cooldownBucket: sharedBucket)

    let res = machine.resolveConfirmation(requestID: reqID, decision: .deny, now: baseTime)
    guard case .denied(let expectedCooldown, let autoPaused) = res else {
      Issue.record("Expected denial result")
      return
    }
    #expect(autoPaused == false)
    #expect(expectedCooldown != nil)

    // Profile-scoped (peerKey, profileID) queries MUST reflect the mapped .shared bucket state,
    // while the peer-only bucket query remains decoupled from shared buckets.
    #expect(machine.denialStreak(for: sharedBucket) == 1)
    #expect(machine.denialStreak(for: cliPeer, profileID: profileID) == 1)
    #expect(machine.denialStreak(for: cliPeer) == 0)
    #expect(machine.cooldownUntil(for: cliPeer, profileID: profileID) == expectedCooldown)
    #expect(machine.cooldownUntil(for: cliPeer) == nil)
  }

  @Test func hardeningEnforcesAlwaysEligibilitySharedCLITierCooldownPreservationAndPopupSpamLimits()
  {
    var machine = AgentApprovalStateMachine()
    let profileID = UUID()

    // 1. alwaysEligiblePeers is ONLY populated on `.approve` (never pre-populated on enqueue,
    // and cleared on cancel / deny / expire / evict or allowsPersistentAlwaysLifetime == false).
    let customPeer = pairedPeer()
    let cancelReq = UUID()
    _ = machine.enqueueInitialApproval(
      requestID: cancelReq,
      peerKey: customPeer,
      trustTier: .cliWrapper,
      profileID: profileID,
      summary: "Cancelled always-eligible request",
      now: baseTime,
      allowsPersistentAlwaysLifetime: true)
    #expect(machine.cancelPending(requestID: cancelReq, now: baseTime) == true)
    // Subsequent setLevel without explicit allowsPersistentAlwaysLifetime MUST NOT inherit stale
    // eligibility from the cancelled enqueue.
    #expect(
      machine.setLevel(
        peerKey: customPeer,
        profileID: profileID,
        level: .ask,
        lifetime: .always
      ) == false)

    // Re-enqueue with allowsPersistentAlwaysLifetime: false after expiry also clamps to .untilQuit.
    let expPeer = pairedPeer()
    let expReq = UUID()
    _ = machine.enqueueInitialApproval(
      requestID: expReq,
      peerKey: expPeer,
      trustTier: .cliWrapper,
      profileID: profileID,
      summary: "Expiring always-eligible request",
      now: baseTime,
      ttl: 10,
      allowsPersistentAlwaysLifetime: true)
    #expect(
      machine.resolveConfirmation(
        requestID: expReq,
        decision: .approve(level: .ask, lifetime: .always),
        now: baseTime.addingTimeInterval(15)
      ) == .expired)
    let secondReq = UUID()
    _ = machine.enqueueInitialApproval(
      requestID: secondReq,
      peerKey: expPeer,
      trustTier: .cliWrapper,
      profileID: profileID,
      summary: "Non-always retry",
      now: baseTime.addingTimeInterval(20),
      allowsPersistentAlwaysLifetime: false)
    #expect(
      machine.resolveConfirmation(
        requestID: secondReq,
        decision: .approve(level: .ask, lifetime: .always),
        now: baseTime.addingTimeInterval(21)
      ) == .approvedInitial(level: .ask))
    #expect(
      machine.grant(for: expPeer, profileID: profileID)
        == AgentApprovalGrant(level: .ask, lifetime: .untilQuit))

    // 2. Shared CLI bucket identity with ineligible trust tier MUST fail with .peerVerificationFailed
    // across authorize, enqueueInitialApproval, and enqueueActionConfirmation.
    let sharedCLIPeer = AgentPeerKey.pairedGrant(grantID: AgentPeerKey.stableSharedCLIBucketID)
    for badTier in [
      AgentTrustTier.applePlatformBinary,
      .interpreterOrShell,
      .terminalApp,
      .adHocOrUnsigned,
    ] {
      if case .deny(let code, _) = machine.authorize(
        peerKey: sharedCLIPeer,
        trustTier: badTier,
        profileID: profileID,
        profileEnabled: true,
        isPrivate: false,
        method: .tabs,
        isSensitiveAction: false,
        now: baseTime)
      {
        #expect(code == .peerVerificationFailed)
      } else {
        Issue.record("Expected .peerVerificationFailed in authorize for \(badTier)")
      }
      if case .rejected(let code, _) = machine.enqueueInitialApproval(
        peerKey: sharedCLIPeer,
        trustTier: badTier,
        profileID: profileID,
        summary: "Spoofed shared CLI",
        now: baseTime)
      {
        #expect(code == .peerVerificationFailed)
      } else {
        Issue.record("Expected .peerVerificationFailed in enqueueInitialApproval for \(badTier)")
      }
      if case .rejected(let code, _) = machine.enqueueActionConfirmation(
        peerKey: sharedCLIPeer,
        trustTier: badTier,
        profileID: profileID,
        tabID: nil,
        origin: "https://example.test",
        documentGeneration: 1,
        actionDigestHex: "abcdef01",
        category: "send",
        summary: "Spoofed action",
        now: baseTime)
      {
        #expect(code == .peerVerificationFailed)
      } else {
        Issue.record(
          "Expected .peerVerificationFailed in enqueueActionConfirmation for \(badTier)")
      }
      #expect(
        machine.setLevel(
          peerKey: sharedCLIPeer,
          profileID: profileID,
          level: .ask,
          lifetime: .always,
          trustTier: badTier
        ) == false)
    }

    // 3. setLevel with trustTier == nil refuses .always unless explicitly eligible (even for
    // verified code identities with no attested grant trust tier).
    let freshVerified = verifiedPeer(42)
    #expect(
      machine.setLevel(
        peerKey: freshVerified,
        profileID: profileID,
        level: .ask,
        lifetime: .always
      ) == false)
    #expect(
      machine.setLevel(
        peerKey: freshVerified,
        profileID: profileID,
        level: .ask,
        lifetime: .always,
        allowsPersistentAlwaysLifetime: true
      ) == false)
    #expect(
      machine.setLevel(
        peerKey: freshVerified,
        profileID: profileID,
        level: .ask,
        lifetime: .always,
        allowsPersistentAlwaysLifetime: true,
        trustTier: .verifiedTeamApp
      ) == true)

    // 4. Switching cooldownBucket or toggling disableProfile/enableProfile MUST NOT clear active
    // denial cooldowns.
    var cooldownMachine = AgentApprovalStateMachine()
    let cdPeer = pairedPeer()
    let bucketA = AgentCooldownBucket.shared("cli:a")
    let bucketB = AgentCooldownBucket.shared("cli:b")
    let denyReq = UUID()
    _ = cooldownMachine.enqueueInitialApproval(
      requestID: denyReq,
      peerKey: cdPeer,
      trustTier: .cliWrapper,
      profileID: profileID,
      summary: "Deny once",
      now: baseTime,
      cooldownBucket: bucketA)
    _ = cooldownMachine.resolveConfirmation(requestID: denyReq, decision: .deny, now: baseTime)

    // Switching to bucketB during cooldown MUST still return .approvalCooldown.
    if case .deny(let code, _) = cooldownMachine.authorize(
      peerKey: cdPeer,
      trustTier: .cliWrapper,
      profileID: profileID,
      profileEnabled: true,
      isPrivate: false,
      method: .tabs,
      isSensitiveAction: false,
      now: baseTime.addingTimeInterval(5),
      cooldownBucket: bucketB)
    {
      #expect(code == .approvalCooldown)
    } else {
      Issue.record("Expected switching cooldownBucket to remain in .approvalCooldown")
    }
    if case .rejected(let code, _) = cooldownMachine.enqueueInitialApproval(
      peerKey: cdPeer,
      trustTier: .cliWrapper,
      profileID: profileID,
      summary: "Switch bucket bypass",
      now: baseTime.addingTimeInterval(5),
      cooldownBucket: bucketB)
    {
      #expect(code == .approvalCooldown)
    } else {
      Issue.record(
        "Expected enqueueInitialApproval on switched bucket to fail with .approvalCooldown")
    }

    // Toggling disableProfile + enableProfile MUST NOT clear active denial cooldown.
    cooldownMachine.disableProfile(profileID)
    cooldownMachine.enableProfile(profileID)
    if case .deny(let code, _) = cooldownMachine.authorize(
      peerKey: cdPeer,
      trustTier: .cliWrapper,
      profileID: profileID,
      profileEnabled: true,
      isPrivate: false,
      method: .tabs,
      isSensitiveAction: false,
      now: baseTime.addingTimeInterval(5))
    {
      #expect(code == .approvalCooldown)
    } else {
      Issue.record("Expected active denial cooldown to survive disableProfile/enableProfile")
    }

    // 5. markReadUntrustedContent does NOT whitelist untrusted sourceOrigin for cross-origin nav.
    var taintMachine = AgentApprovalStateMachine()
    let taintPeer = verifiedPeer(77)
    taintMachine.markReadUntrustedContent(
      peerKey: taintPeer, sourceOrigin: "https://untrusted.example.test")
    #expect(
      taintMachine.sessionKnowledge(peerKey: taintPeer, profileID: profileID)
        == AgentSessionKnowledge(readSites: ["https://untrusted.example.test"]))

    // 6. Repeated disconnect/cancel and expiration popup spam is rate-limited with escalating cooldown.
    var spamMachine = AgentApprovalStateMachine()
    let spamPeer = pairedPeer()
    let r1 = UUID()
    guard
      case .enqueued = spamMachine.enqueueInitialApproval(
        requestID: r1,
        peerKey: spamPeer,
        trustTier: .cliWrapper,
        profileID: profileID,
        summary: "Popup 1",
        now: baseTime)
    else {
      Issue.record("Expected first popup to enqueue")
      return
    }
    #expect(spamMachine.cancelPending(requestID: r1, now: baseTime.addingTimeInterval(0.2)) == true)

    // Immediate re-enqueue 1s later MUST be throttled by the 5s cancel cooldown.
    if case .rejected(let code, _) = spamMachine.enqueueInitialApproval(
      peerKey: spamPeer,
      trustTier: .cliWrapper,
      profileID: profileID,
      summary: "Popup spam immediate",
      now: baseTime.addingTimeInterval(1.0))
    {
      #expect(code == .approvalCooldown)
    } else {
      Issue.record("Expected immediate post-cancel re-enqueue to be throttled")
    }

    // After 5s cooldown passes, a 2nd popup can enqueue; letting it expire triggers 15s cooldown.
    let r2 = UUID()
    let t2 = baseTime.addingTimeInterval(6.0)
    guard
      case .enqueued = spamMachine.enqueueInitialApproval(
        requestID: r2,
        peerKey: spamPeer,
        trustTier: .cliWrapper,
        profileID: profileID,
        summary: "Popup 2",
        now: t2,
        ttl: 10)
    else {
      Issue.record("Expected second popup to enqueue after 5s cooldown")
      return
    }
    // At expiry (t2 + 10s), immediate re-enqueue purges r2 and enforces 15s abandonment cooldown.
    if case .rejected(let code, _) = spamMachine.enqueueInitialApproval(
      peerKey: spamPeer,
      trustTier: .cliWrapper,
      profileID: profileID,
      summary: "Popup spam after expiry",
      now: t2.addingTimeInterval(10.0))
    {
      #expect(code == .approvalCooldown)
    } else {
      Issue.record("Expected immediate post-expiry re-enqueue to be throttled")
    }
    // Still throttled at +14s past expiry, allowed at +15s past expiry.
    if case .rejected(let code, _) = spamMachine.enqueueInitialApproval(
      peerKey: spamPeer,
      trustTier: .cliWrapper,
      profileID: profileID,
      summary: "Still throttled",
      now: t2.addingTimeInterval(24.0))
    {
      #expect(code == .approvalCooldown)
    } else {
      Issue.record("Expected 2nd abandonment to enforce 15s cooldown")
    }
    if case .enqueued = spamMachine.enqueueInitialApproval(
      peerKey: spamPeer,
      trustTier: .cliWrapper,
      profileID: profileID,
      summary: "Allowed after 15s",
      now: t2.addingTimeInterval(25.0))
    {
      // Expected.
    } else {
      Issue.record("Expected enqueue to succeed after 15s abandonment cooldown elapsed")
    }
  }
}
