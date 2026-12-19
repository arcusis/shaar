// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Testing

private func makeCandidate(
  id: UUID = UUID(),
  name: String,
  accounts: [AgentConnectedAccountCandidate] = [],
  isPrivate: Bool = false,
  agentEnabled: Bool = true
) -> AgentProfileCandidate {
  AgentProfileCandidate(
    id: id,
    name: name,
    accounts: accounts,
    isPrivate: isPrivate,
    agentEnabled: agentEnabled
  )
}

private let workProfileID = UUID(uuidString: "11111111-2222-4333-8444-555555555551")!
private let personalProfileID = UUID(uuidString: "11111111-2222-4333-8444-555555555552")!
private let spacelessProfileID = UUID(uuidString: "11111111-2222-4333-8444-555555555553")!
private let privateOnlyProfileID = UUID(uuidString: "11111111-2222-4333-8444-555555555554")!

private let verifiedPeer = AgentPeerKey.verifiedCode(
  teamID: "TEAM123456",
  signingID: "org.example.agent-client",
  requirementHashHex: String(repeating: "ab", count: 32)
)

private let secondVerifiedPeer = AgentPeerKey.verifiedCode(
  teamID: "TEAM654321",
  signingID: "org.example.second-client",
  requirementHashHex: String(repeating: "cd", count: 32)
)

// MARK: - 1. Profile Selector Ambiguity, Private Refusal & Concurrent Two-Profile Isolation

@Suite("Red Team: Profile Selector & Two-Profile Isolation")
struct RedTeamProfileSelectorAttackTests {

  @Test func concurrentInterleavedTwoProfileAndPrivateResolutionRemainsIsolated() async {
    let work = makeCandidate(
      id: workProfileID,
      name: "Work",
      accounts: [AgentConnectedAccountCandidate(provider: "google", email: "work@example.com")],
      isPrivate: false,
      agentEnabled: true
    )
    let personal = makeCandidate(
      id: personalProfileID,
      name: "Personal",
      accounts: [AgentConnectedAccountCandidate(provider: "google", email: "personal@example.com")],
      isPrivate: false,
      agentEnabled: false
    )
    let privateProfile = makeCandidate(
      id: privateOnlyProfileID,
      name: "Private",
      accounts: [AgentConnectedAccountCandidate(provider: "google", email: "private@example.com")],
      isPrivate: true,
      agentEnabled: false
    )
    let profiles = [work, personal, privateProfile]

    await withTaskGroup(of: (Int, AgentProfileResolution).self) { group in
      for iteration in 0..<90 {
        group.addTask {
          switch iteration % 3 {
          case 0:
            let selector = iteration % 2 == 0 ? workProfileID.uuidString.lowercased() : "Work"
            return (0, AgentProfileSelector.resolve(selector, in: profiles))
          case 1:
            let selector = iteration % 2 == 0 ? "google:personal@example.com" : "Personal"
            return (1, AgentProfileSelector.resolve(selector, in: profiles))
          default:
            let selector =
              iteration % 2 == 0 ? privateOnlyProfileID.uuidString : "private@example.com"
            return (2, AgentProfileSelector.resolve(selector, in: profiles))
          }
        }
      }

      for await (bucket, resolution) in group {
        switch bucket {
        case 0:
          #expect(resolution == .resolved(work))
        case 1:
          // Disabled profiles are pre-filtered to .notFound (anti-enumeration).
          #expect(resolution.wireError == AgentProfileSelectionError.profileUnavailableWireError)
          if case .notFound = resolution {
            // Expected anti-enumeration outcome.
          } else {
            Issue.record("Expected .notFound for disabled profile, got \(resolution)")
          }
        default:
          // Private profiles are pre-filtered to .notFound (anti-enumeration).
          #expect(resolution.wireError == AgentProfileSelectionError.profileUnavailableWireError)
          if case .notFound = resolution {
            // Expected anti-enumeration outcome.
          } else {
            Issue.record("Expected .notFound for private target, got \(resolution)")
          }
        }
      }
    }
  }

  @Test func ambiguousProfileNamesAndInvisibleCharactersAreRefused() {
    let workUpper = makeCandidate(name: "Work")
    let workLower = makeCandidate(name: "work")
    let mixedCaseProfiles = [workUpper, workLower]

    // Exact case-sensitive match wins for "Work" and "work", while mismatched case is ambiguous.
    #expect(AgentProfileSelector.resolve("Work", in: mixedCaseProfiles) == .resolved(workUpper))
    #expect(AgentProfileSelector.resolve("work", in: mixedCaseProfiles) == .resolved(workLower))
    #expect(
      AgentProfileSelector.resolve("WORK", in: mixedCaseProfiles)
        == .ambiguous(selector: "WORK", candidates: mixedCaseProfiles)
    )

    // Duplicate enabled exact names must be refused as ambiguous; disabled twins are pre-filtered
    // so disabled profiles never leak existence via ambiguity.
    let dupEnabled = makeCandidate(name: "Work", agentEnabled: true)
    let dupEnabledTwo = makeCandidate(name: "Work", agentEnabled: true)
    let dupDisabled = makeCandidate(name: "Work", agentEnabled: false)
    let enabledDuplicates = [dupEnabled, dupEnabledTwo]
    #expect(
      AgentProfileSelector.resolve("Work", in: enabledDuplicates)
        == .ambiguous(selector: "Work", candidates: enabledDuplicates)
    )
    #expect(
      AgentProfileSelector.resolve("Work", in: [dupEnabled, dupDisabled]) == .resolved(dupEnabled)
    )

    // Zero-width space, BOM, bidi override, and NFKC fullwidth collisions must be ambiguous.
    let workZeroWidth = makeCandidate(name: "Work\u{200B}")
    let zeroWidthSet = [workUpper, workZeroWidth]
    #expect(
      AgentProfileSelector.resolve("Work", in: zeroWidthSet)
        == .ambiguous(selector: "Work", candidates: zeroWidthSet)
    )
    #expect(
      AgentProfileSelector.resolve("Work\u{200B}", in: zeroWidthSet)
        == .ambiguous(selector: "Work", candidates: zeroWidthSet)
    )

    let workFullwidth = makeCandidate(name: "\u{FF37}\u{FF4F}\u{FF52}\u{FF4B}")
    let nfkcSet = [workUpper, workFullwidth]
    #expect(
      AgentProfileSelector.resolve("Work", in: nfkcSet)
        == .ambiguous(selector: "Work", candidates: nfkcSet)
    )

    let workBidi = makeCandidate(name: "Work\u{202E}")
    let bidiSet = [workUpper, workBidi]
    #expect(
      AgentProfileSelector.resolve("Work", in: bidiSet)
        == .ambiguous(selector: "Work", candidates: bidiSet)
    )
  }

  @Test func duplicateConnectedEmailsAreAmbiguousAcrossProfiles() {
    let profileA = makeCandidate(
      id: workProfileID,
      name: "Work",
      accounts: [
        AgentConnectedAccountCandidate(provider: "google", email: "shared@example.com"),
        AgentConnectedAccountCandidate(provider: "github", email: "shared@example.com"),
      ]
    )
    let profileB = makeCandidate(
      id: personalProfileID,
      name: "Personal",
      accounts: [
        AgentConnectedAccountCandidate(provider: "google", email: "SHARED@example.com")
      ]
    )
    let profiles = [profileA, profileB]

    #expect(
      AgentProfileSelector.resolve("shared@example.com", in: profiles)
        == .ambiguous(selector: "shared@example.com", candidates: profiles)
    )
    #expect(
      AgentProfileSelector.resolve("google:shared@example.com", in: profiles)
        == .ambiguous(selector: "google:shared@example.com", candidates: profiles)
    )
    #expect(
      AgentProfileSelector.resolve("github:shared@example.com", in: profiles)
        == .resolved(profileA)
    )
  }

  @Test func spaceNameNeverMatchesProfileNameAndSpacelessProfileStillResolves() {
    // Space names (e.g. "Client Sprint") are distinct from profile names ("Work").
    let work = makeCandidate(id: workProfileID, name: "Work")
    let spaceless = makeCandidate(
      id: spacelessProfileID,
      name: "Automation Sandbox",
      accounts: [AgentConnectedAccountCandidate(provider: "microsoft", email: "bot@example.com")]
    )
    let profiles = [work, spaceless]

    #expect(
      AgentProfileSelector.resolve("Client Sprint", in: profiles)
        == .notFound(selector: "Client Sprint")
    )
    #expect(
      AgentProfileSelector.resolve("Automation Sandbox", in: profiles) == .resolved(spaceless)
    )
    #expect(
      AgentProfileSelector.resolve(spacelessProfileID.uuidString, in: profiles)
        == .resolved(spaceless)
    )
    #expect(
      AgentProfileSelector.resolve("microsoft:bot@example.com", in: profiles)
        == .resolved(spaceless)
    )
  }

  @Test func privateProfileUUIDEmailAndNameArePreFilteredAsNotFound() {
    let work = makeCandidate(id: workProfileID, name: "Work")
    let privateCandidate = makeCandidate(
      id: privateOnlyProfileID,
      name: "Private",
      accounts: [AgentConnectedAccountCandidate(provider: "google", email: "secret@example.com")],
      isPrivate: true,
      agentEnabled: true
    )
    let profiles = [work, privateCandidate]

    #expect(
      AgentProfileSelector.resolve(privateOnlyProfileID.uuidString, in: profiles)
        == .notFound(selector: privateOnlyProfileID.uuidString)
    )
    #expect(
      AgentProfileSelector.resolve("secret@example.com", in: profiles)
        == .notFound(selector: "secret@example.com")
    )
    #expect(
      AgentProfileSelector.resolve("google:secret@example.com", in: profiles)
        == .notFound(selector: "google:secret@example.com")
    )
    #expect(
      AgentProfileSelector.resolve("Private", in: profiles)
        == .notFound(selector: "Private")
    )
    #expect(
      AgentProfileSelector.resolve("private\u{200B}", in: profiles)
        == .notFound(selector: "private")
    )
  }

  @Test func privateWindowSharingSourceProfileUUIDNeverResolvesToPrivateCandidate() {
    // Models BrowserSession.privateWindow(sourceProfileID:firstTabID:) reusing the regular UUID.
    let regular = makeCandidate(id: workProfileID, name: "Work", isPrivate: false)
    let privateClone = makeCandidate(id: workProfileID, name: "Private", isPrivate: true)

    // Private candidates are pre-filtered, so only the regular profile can ever resolve.
    let resolution = AgentProfileSelector.resolve(
      workProfileID.uuidString,
      in: [privateClone, regular]
    )
    #expect(resolution == .resolved(regular))
    if case .resolved(let chosen) = resolution {
      #expect(!chosen.isPrivate)
    }

    // If only the private candidate is present, UUID selection returns .notFound (anti-enumeration).
    #expect(
      AgentProfileSelector.resolve(workProfileID.uuidString, in: [privateClone])
        == .notFound(selector: workProfileID.uuidString)
    )
  }

  @Test func emptyAndInvisibleOnlySelectorsReturnEmptyOrInvalidWithoutSilentFallback() {
    let profiles = [makeCandidate(id: workProfileID, name: "Work")]

    #expect(AgentProfileSelector.resolve(nil, in: profiles) == .emptySelector)
    #expect(AgentProfileSelector.resolve("", in: profiles) == .emptySelector)
    #expect(AgentProfileSelector.resolve("   ", in: profiles) == .emptySelector)
    #expect(AgentProfileSelector.resolve("\u{200B}\u{FEFF}", in: profiles) == .emptySelector)
    if case .invalidSelector = AgentProfileSelector.resolve("   \t\n  ", in: profiles) {
      // Expected strict control-character rejection.
    } else {
      Issue.record("Expected invalidSelector for tab/newline control characters")
    }
    if case .invalidSelector = AgentProfileSelector.resolve(
      "\u{200B}\u{FEFF}\u{202E}", in: profiles)
    {
      // Expected strict BiDi override rejection.
    } else {
      Issue.record("Expected invalidSelector for BiDi override character")
    }
  }
}

// MARK: - 2. Approval State Machine Races, Cross-Profile Isolation & TOCTOU Attacks

@Suite("Red Team: Approval State Machine Races & TOCTOU")
struct RedTeamApprovalStateMachineRaceTests {

  private func denyCode(of decision: AgentActionDecision) -> AgentErrorCode? {
    if case .deny(let code, _) = decision { return code }
    return nil
  }

  @Test func privateWindowIsAlwaysHardDeniedEvenAtFullControl() {
    var machine = AgentApprovalStateMachine()
    let now = Date(timeIntervalSince1970: 1_750_000_000)

    _ = machine.setLevel(peerKey: verifiedPeer, profileID: workProfileID, level: .full)

    // Same sourceProfileID UUID as the regular profile, but isPrivate == true.
    let readDecision = machine.authorize(
      peerKey: verifiedPeer,
      trustTier: .verifiedTeamApp,
      profileID: workProfileID,
      profileEnabled: true,
      isPrivate: true,
      method: .snapshot,
      isSensitiveAction: false,
      now: now
    )
    let writeDecision = machine.authorize(
      peerKey: verifiedPeer,
      trustTier: .verifiedTeamApp,
      profileID: workProfileID,
      profileEnabled: true,
      isPrivate: true,
      method: .click,
      isSensitiveAction: true,
      now: now
    )

    #expect(denyCode(of: readDecision) == .privateWindowRefused)
    #expect(denyCode(of: writeDecision) == .privateWindowRefused)
  }

  @Test func twoProfileGrantsRemainStrictlyIsolatedUnderInterleavedRequests() {
    var machine = AgentApprovalStateMachine()
    let t0 = Date(timeIntervalSince1970: 1_750_000_000)

    // Grant full access ONLY on Work; Personal is ungranted and disabled.
    _ = machine.setLevel(peerKey: verifiedPeer, profileID: workProfileID, level: .full)

    for step in 0..<20 {
      let timestamp = t0.addingTimeInterval(Double(step))

      let workDecision = machine.authorize(
        peerKey: verifiedPeer,
        trustTier: .verifiedTeamApp,
        profileID: workProfileID,
        profileEnabled: true,
        isPrivate: false,
        method: .click,
        isSensitiveAction: false,
        now: timestamp
      )
      #expect(workDecision == .allow)

      let personalDisabledDecision = machine.authorize(
        peerKey: verifiedPeer,
        trustTier: .verifiedTeamApp,
        profileID: personalProfileID,
        profileEnabled: false,
        isPrivate: false,
        method: .snapshot,
        isSensitiveAction: false,
        now: timestamp
      )
      #expect(denyCode(of: personalDisabledDecision) == .profileNotFound)

      let personalUngrantedDecision = machine.authorize(
        peerKey: verifiedPeer,
        trustTier: .verifiedTeamApp,
        profileID: personalProfileID,
        profileEnabled: true,
        isPrivate: false,
        method: .snapshot,
        isSensitiveAction: false,
        now: timestamp
      )
      #expect(personalUngrantedDecision != .allow)

      let privateDecision = machine.authorize(
        peerKey: verifiedPeer,
        trustTier: .verifiedTeamApp,
        profileID: workProfileID,
        profileEnabled: true,
        isPrivate: true,
        method: .snapshot,
        isSensitiveAction: false,
        now: timestamp
      )
      #expect(denyCode(of: privateDecision) == .privateWindowRefused)
    }

    // Grant second peer on Personal, then revoke Work; Personal grant must remain intact.
    _ = machine.setLevel(peerKey: secondVerifiedPeer, profileID: personalProfileID, level: .read)
    machine.revoke(peerKey: verifiedPeer, profileID: workProfileID)

    #expect(
      denyCode(
        of: machine.authorize(
          peerKey: verifiedPeer,
          trustTier: .verifiedTeamApp,
          profileID: workProfileID,
          profileEnabled: true,
          isPrivate: false,
          method: .snapshot,
          isSensitiveAction: false,
          now: t0.addingTimeInterval(32)
        )
      ) == .agentRevoked
    )
    #expect(
      machine.authorize(
        peerKey: secondVerifiedPeer,
        trustTier: .verifiedTeamApp,
        profileID: personalProfileID,
        profileEnabled: true,
        isPrivate: false,
        method: .snapshot,
        isSensitiveAction: false,
        now: t0.addingTimeInterval(32)
      ) == .allow
    )
  }

  @Test func untrustedTiersCannotClaimPersistentCodeIdentityTrust() {
    #expect(AgentTrustTier.verifiedTeamApp.allowsPersistentCodeIdentityTrust)
    #expect(!AgentTrustTier.applePlatformBinary.allowsPersistentCodeIdentityTrust)
    #expect(!AgentTrustTier.cliWrapper.allowsPersistentCodeIdentityTrust)
    #expect(!AgentTrustTier.interpreterOrShell.allowsPersistentCodeIdentityTrust)
    #expect(!AgentTrustTier.terminalApp.allowsPersistentCodeIdentityTrust)
    #expect(!AgentTrustTier.adHocOrUnsigned.allowsPersistentCodeIdentityTrust)
  }

  @Test func revokeDuringPendingConfirmationInvalidatesLateApproval() {
    var machine = AgentApprovalStateMachine()
    let t0 = Date(timeIntervalSince1970: 1_750_000_000)

    _ = machine.setLevel(peerKey: verifiedPeer, profileID: workProfileID, level: .ask)

    let reqID = UUID()
    let digest = String(repeating: "12", count: 32)
    guard
      case .enqueued(let confirmation) = machine.enqueueActionConfirmation(
        requestID: reqID,
        peerKey: verifiedPeer,
        trustTier: .verifiedTeamApp,
        profileID: workProfileID,
        tabID: nil,
        origin: "https://app.example.com",
        documentGeneration: 4,
        actionDigestHex: digest,
        category: "delete",
        summary: "Delete item",
        now: t0,
        ttl: 60
      )
    else {
      Issue.record("Expected confirmation to enqueue")
      return
    }

    // Revoke before the user clicks Approve on the already-displayed sheet.
    machine.revoke(peerKey: verifiedPeer, profileID: workProfileID)

    let lateApprove = machine.resolveConfirmation(
      requestID: confirmation.id,
      decision: .approve(level: nil),
      currentOrigin: confirmation.origin,
      currentDocumentGeneration: confirmation.documentGeneration,
      currentActionDigestHex: confirmation.actionDigestHex,
      now: t0.addingTimeInterval(2)
    )
    #expect(lateApprove == .notFoundOrCancelled)
    #expect(machine.grantState(for: verifiedPeer, profileID: workProfileID) == .revoked)
  }

  @Test func profileDisabledAndDeletedMidSessionInvalidateActiveGrantsAndPreventRollback() {
    var machine = AgentApprovalStateMachine()
    let t0 = Date(timeIntervalSince1970: 1_750_000_000)

    _ = machine.setLevel(peerKey: verifiedPeer, profileID: workProfileID, level: .full)
    let generationAfterGrant = machine.generation

    // Profile disabled mid-session must deny immediately even with an active .full grant.
    let disabledDecision = machine.authorize(
      peerKey: verifiedPeer,
      trustTier: .verifiedTeamApp,
      profileID: workProfileID,
      profileEnabled: false,
      isPrivate: false,
      method: .click,
      isSensitiveAction: false,
      now: t0.addingTimeInterval(1)
    )
    #expect(denyCode(of: disabledDecision) == .profileNotFound)

    // Profile deleted mid-session must purge all grants & bump monotonic generation.
    machine.deleteProfile(workProfileID)
    #expect(machine.generation > generationAfterGrant)
    #expect(!machine.validateNoRollback(expectedGeneration: machine.generation + 1))
    #expect(machine.validateNoRollback(expectedGeneration: generationAfterGrant))

    let postDeleteDecision = machine.authorize(
      peerKey: verifiedPeer,
      trustTier: .verifiedTeamApp,
      profileID: workProfileID,
      profileEnabled: true,
      isPrivate: false,
      method: .snapshot,
      isSensitiveAction: false,
      now: t0.addingTimeInterval(3)
    )
    #expect(postDeleteDecision != .allow)
  }

  @Test func lateApproveAfterDisconnectOrExpiryIsRejected() {
    var machine = AgentApprovalStateMachine()
    let t0 = Date(timeIntervalSince1970: 1_750_000_000)

    _ = machine.setLevel(peerKey: verifiedPeer, profileID: workProfileID, level: .ask)

    let disconnectID = UUID()
    let digest1 = String(repeating: "34", count: 32)
    guard
      case .enqueued(let disconnectConfirmation) = machine.enqueueActionConfirmation(
        requestID: disconnectID,
        peerKey: verifiedPeer,
        trustTier: .verifiedTeamApp,
        profileID: workProfileID,
        tabID: nil,
        origin: "https://mail.example.com",
        documentGeneration: 1,
        actionDigestHex: digest1,
        category: "send",
        summary: "Send email",
        now: t0,
        ttl: 30
      )
    else {
      Issue.record("Expected disconnect confirmation to enqueue")
      return
    }
    _ = machine.cancelAllPending(for: verifiedPeer)

    let afterDisconnect = machine.resolveConfirmation(
      requestID: disconnectConfirmation.id,
      decision: .approve(level: nil),
      currentOrigin: disconnectConfirmation.origin,
      currentDocumentGeneration: disconnectConfirmation.documentGeneration,
      currentActionDigestHex: disconnectConfirmation.actionDigestHex,
      now: t0.addingTimeInterval(2)
    )
    #expect(afterDisconnect == .notFoundOrCancelled)

    // Expiry check.
    let expiringID = UUID()
    let digest2 = String(repeating: "56", count: 32)
    guard
      case .enqueued(let expiringConfirmation) = machine.enqueueActionConfirmation(
        requestID: expiringID,
        peerKey: verifiedPeer,
        trustTier: .verifiedTeamApp,
        profileID: workProfileID,
        tabID: nil,
        origin: "https://mail.example.com",
        documentGeneration: 2,
        actionDigestHex: digest2,
        category: "send",
        summary: "Send email",
        now: t0.addingTimeInterval(10),
        ttl: 15
      )
    else {
      Issue.record("Expected expiring confirmation to enqueue")
      return
    }

    let afterExpiry = machine.resolveConfirmation(
      requestID: expiringConfirmation.id,
      decision: .approve(level: nil),
      currentOrigin: expiringConfirmation.origin,
      currentDocumentGeneration: expiringConfirmation.documentGeneration,
      currentActionDigestHex: expiringConfirmation.actionDigestHex,
      now: t0.addingTimeInterval(26)
    )
    #expect(afterExpiry == .expired)
  }

  @Test func confirmationRejectsPrematureArmingAndTOCTOUSwaps() {
    var machine = AgentApprovalStateMachine()
    let t0 = Date(timeIntervalSince1970: 1_750_000_000)

    _ = machine.setLevel(peerKey: verifiedPeer, profileID: workProfileID, level: .ask)

    func enqueueBillingConfirmation() -> AgentPendingConfirmation? {
      let result = machine.enqueueActionConfirmation(
        requestID: UUID(),
        peerKey: verifiedPeer,
        trustTier: .verifiedTeamApp,
        profileID: workProfileID,
        tabID: nil,
        origin: "https://billing.example.com",
        documentGeneration: 7,
        actionDigestHex: String(repeating: "aa", count: 32),
        category: "purchase",
        summary: "Confirm invoice",
        now: t0,
        ttl: 30
      )
      if case .enqueued(let confirmation) = result { return confirmation }
      Issue.record("Expected confirmation to enqueue, got \(result)")
      return nil
    }

    guard let first = enqueueBillingConfirmation() else { return }
    #expect(first.armedAt == t0.addingTimeInterval(0.6))

    // Clickjacking race: approval attempted before 600ms arming delay must fail.
    let tooEarly = machine.resolveConfirmation(
      requestID: first.id,
      decision: .approve(level: nil),
      currentOrigin: first.origin,
      currentDocumentGeneration: first.documentGeneration,
      currentActionDigestHex: first.actionDigestHex,
      now: t0.addingTimeInterval(0.59)
    )
    #expect(tooEarly == .notArmedYet(armedAt: first.armedAt))

    // TOCTOU 1: actionDigest mismatch (button swapped from "Archive" to "Delete All").
    let wrongDigest = machine.resolveConfirmation(
      requestID: first.id,
      decision: .approve(level: nil),
      currentOrigin: first.origin,
      currentDocumentGeneration: first.documentGeneration,
      currentActionDigestHex: String(repeating: "ff", count: 32),
      now: t0.addingTimeInterval(1.0)
    )
    if case .toctouMismatch(let code, _) = wrongDigest {
      #expect(code == .targetMutated)
    } else {
      Issue.record("Expected toctouMismatch on digest swap, got \(wrongDigest)")
    }

    // TOCTOU 2: cross-origin redirect during confirmation window.
    guard let second = enqueueBillingConfirmation() else { return }
    let wrongOrigin = machine.resolveConfirmation(
      requestID: second.id,
      decision: .approve(level: nil),
      currentOrigin: "https://attacker.test",
      currentDocumentGeneration: second.documentGeneration,
      currentActionDigestHex: second.actionDigestHex,
      now: t0.addingTimeInterval(1.0)
    )
    if case .toctouMismatch(let code, _) = wrongOrigin {
      #expect(code == .targetMutated)
    } else {
      Issue.record("Expected toctouMismatch on origin swap, got \(wrongOrigin)")
    }

    // TOCTOU 3: documentGeneration advanced (navigation/reload invalidated ref).
    guard let third = enqueueBillingConfirmation() else { return }
    let wrongGen = machine.resolveConfirmation(
      requestID: third.id,
      decision: .approve(level: nil),
      currentOrigin: third.origin,
      currentDocumentGeneration: 8,
      currentActionDigestHex: third.actionDigestHex,
      now: t0.addingTimeInterval(1.0)
    )
    if case .toctouMismatch(let code, _) = wrongGen {
      #expect(code == .targetMutated)
    } else {
      Issue.record("Expected toctouMismatch on documentGeneration advance, got \(wrongGen)")
    }
  }

  @Test func threeConsecutiveDenialsTriggerAutoPauseAndExponentialCooldown() {
    var machine = AgentApprovalStateMachine()
    var now = Date(timeIntervalSince1970: 1_750_000_000)

    _ = machine.setLevel(peerKey: verifiedPeer, profileID: workProfileID, level: .ask)

    var cooldownDurations: [TimeInterval] = []
    for index in 1...3 {
      let reqID = UUID()
      guard
        case .enqueued = machine.enqueueActionConfirmation(
          requestID: reqID,
          peerKey: verifiedPeer,
          trustTier: .verifiedTeamApp,
          profileID: workProfileID,
          tabID: nil,
          origin: "https://shop.example.com",
          documentGeneration: 1,
          actionDigestHex: "deadbeef0\(index)",
          category: "purchase",
          summary: "Purchase \(index)",
          now: now
        )
      else {
        Issue.record("Expected denial iteration \(index) to enqueue")
        return
      }
      let result = machine.resolveConfirmation(requestID: reqID, decision: .deny, now: now)
      if case .denied(let until, let autoPaused) = result, let until {
        let duration = until.timeIntervalSince(now)
        cooldownDurations.append(duration)
        #expect(autoPaused == (index == 3))
        now = until
      } else {
        Issue.record("Expected denied result with cooldown at iteration \(index)")
      }
    }

    #expect(cooldownDurations.count == 3)
    #expect(cooldownDurations[0] > 0)
    #expect(cooldownDurations[1] > cooldownDurations[0])
    #expect(cooldownDurations[2] > cooldownDurations[1])

    // During the 3rd cooldown window (1 second before resumeAt), peer must be agentPaused.
    let pausedDecision = machine.authorize(
      peerKey: verifiedPeer,
      trustTier: .verifiedTeamApp,
      profileID: workProfileID,
      profileEnabled: true,
      isPrivate: false,
      method: .click,
      isSensitiveAction: true,
      now: now.addingTimeInterval(-1)
    )
    #expect(denyCode(of: pausedDecision) == .agentPaused)
  }
}

// MARK: - 3. Malicious Extension Surfaces, Web Store & Password Vault URL Policy

@Suite("Red Team: Extension Surface & Sensitive Origin URL Policy")
struct RedTeamURLPolicyExtensionAttackTests {

  @Test func blocksExtensionSchemesWebStoreAndUpdateEndpoints() {
    let blockedURLs = [
      "chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/popup.html",
      "chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/options.html",
      "CHROME-EXTENSION://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/background.html",
      "https://chromewebstore.google.com/detail/example/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      "https://chrome.google.com/webstore/detail/example/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      "https://clients2.google.com/service/update2/crx?response=redirect",
      "https://clients2.google.com/service/update2/json",
      "chrome://extensions/",
      "chrome://settings/passwords",
      "devtools://devtools/bundled/inspector.html",
      "file:///etc/hosts",
      "javascript:alert(1)",
      "data:text/html,<script>alert(1)</script>",
    ]

    for raw in blockedURLs {
      #expect(!AgentURLPolicy.validateTabURL(raw).isAllowed, "Expected tab URL refused: \(raw)")
      #expect(
        !AgentURLPolicy.validateOpenURL(raw, blockedLoopbackPorts: [9222, 9229]).isAllowed,
        "Expected open URL refused: \(raw)"
      )
    }
  }

  @Test func blocksRestrictedLoopbackPortsAndIdentifiesPasswordVaults() throws {
    let loopbackTargets = [
      "http://127.0.0.1:9222/json/list",
      "http://[::1]:9222/devtools/browser/abc",
      "http://localhost:9222/",
    ]
    for raw in loopbackTargets {
      #expect(
        !AgentURLPolicy.validateOpenURL(raw, blockedLoopbackPorts: [9222]).isAllowed,
        "Expected loopback port 9222 refused: \(raw)"
      )
    }

    let passwordVaultOrigins = [
      "https://vault.bitwarden.com/#/vault",
      "https://my.1password.com/home",
      "https://passwords.google.com/",
      "https://vault.dashlane.com/",
      "https://lastpass.com/?ac=1",
    ]
    for raw in passwordVaultOrigins {
      let url = try #require(URL(string: raw))
      #expect(
        AgentURLPolicy.isSensitiveOrigin(url),
        "Expected password vault flagged as sensitive origin: \(raw)"
      )
    }

    // Query tokens and embedded credentials must be redacted in snapshot href output.
    let leakyHref = "https://user:secretpass@app.example.com/reset?token=deadbeef&code=123456"
    let redacted = AgentURLPolicy.redactedHrefForSnapshot(leakyHref)
    #expect(!redacted.contains("secretpass"))
    #expect(!redacted.contains("deadbeef"))
    #expect(!redacted.contains("123456"))
  }
}

// MARK: - 4. AgentMCPCore --profile Pinning & --read-only Enforcement

#if canImport(AgentMCPCore)
  import AgentMCPCore

  @Suite("Red Team: AgentMCPCore Profile Pinning & Read-Only Guard")
  struct RedTeamMCPCoreIsolationTests {

    private actor CaptureBox {
      var forwardedRequests: [AgentRPCRequest] = []
      var outboundFrames: [Data] = []

      func recordRequest(_ request: AgentRPCRequest) {
        forwardedRequests.append(request)
      }

      func recordOutbound(_ data: Data) {
        outboundFrames.append(data)
      }
    }

    @Test func pinnedProfileRefusesCrossProfileOverrideFromConfusedAgent() async throws {
      let capture = CaptureBox()
      let core = AgentMCPCore(
        pinnedProfile: "Work",
        readOnly: false,
        send: { data in
          Task { await capture.recordOutbound(data) }
        },
        execute: { request in
          await capture.recordRequest(request)
          return AgentRPCResponse.ok(id: request.id, result: .object([:]))
        }
      )

      // Confused agent attempts to override --profile "Work" with "Personal" or another UUID.
      let overrideByName = try JSONSerialization.data(withJSONObject: [
        "jsonrpc": "2.0",
        "id": 1,
        "method": "tools/call",
        "params": [
          "name": "shaar_list_tabs",
          "arguments": ["profile": "Personal"],
        ],
      ])
      await core.handleIncomingMessage(overrideByName)

      let overrideByUUID = try JSONSerialization.data(withJSONObject: [
        "jsonrpc": "2.0",
        "id": 2,
        "method": "tools/call",
        "params": [
          "name": "shaar_snapshot",
          "arguments": [
            "profile": personalProfileID.uuidString,
            "tabId": UUID().uuidString,
          ],
        ],
      ])
      await core.handleIncomingMessage(overrideByUUID)

      // Neither cross-profile attempt may ever reach the backend execute handler targeting Personal.
      let forwarded = await capture.forwardedRequests
      #expect(forwarded.isEmpty)

      // Omitting profile must inject the pinned "Work" profile automatically.
      let omittedProfile = try JSONSerialization.data(withJSONObject: [
        "jsonrpc": "2.0",
        "id": 3,
        "method": "tools/call",
        "params": [
          "name": "shaar_list_tabs",
          "arguments": [:],
        ],
      ])
      await core.handleIncomingMessage(omittedProfile)

      let afterPinnedCall = await capture.forwardedRequests
      #expect(afterPinnedCall.count == 1)
      #expect(afterPinnedCall.first?.profile == "Work")
    }

    @Test func readOnlyFlagBlocksAllMutatingToolsServerSide() async throws {
      let capture = CaptureBox()
      let core = AgentMCPCore(
        pinnedProfile: "Work",
        readOnly: true,
        send: { data in
          Task { await capture.recordOutbound(data) }
        },
        execute: { request in
          await capture.recordRequest(request)
          return AgentRPCResponse.ok(id: request.id, result: .object([:]))
        }
      )

      let mutatingCalls: [(String, [String: Any])] = [
        ("shaar_click", ["tabId": UUID().uuidString, "ref": "@e1", "snapshotGen": "d1-1"]),
        (
          "shaar_fill",
          ["tabId": UUID().uuidString, "ref": "@e2", "snapshotGen": "d1-1", "value": "hi"]
        ),
        ("shaar_press", ["tabId": UUID().uuidString, "key": "Enter"]),
        ("shaar_scroll", ["tabId": UUID().uuidString, "direction": "down"]),
        (
          "shaar_upload",
          [
            "tabId": UUID().uuidString, "ref": "@e3", "snapshotGen": "d1-1",
            "paths": ["/tmp/sample.txt"],
          ]
        ),
        ("shaar_navigate", ["tabId": UUID().uuidString, "url": "https://example.com"]),
        ("shaar_new_tab", ["url": "https://example.com"]),
        ("shaar_close_tab", ["tabId": UUID().uuidString]),
        ("shaar_wait_download", ["tabId": UUID().uuidString]),
      ]

      for (index, (toolName, arguments)) in mutatingCalls.enumerated() {
        let payload = try JSONSerialization.data(withJSONObject: [
          "jsonrpc": "2.0",
          "id": index + 100,
          "method": "tools/call",
          "params": [
            "name": toolName,
            "arguments": arguments,
          ],
        ])
        await core.handleIncomingMessage(payload)
      }

      // Zero mutating tools may pass through to execute when --read-only is active.
      let forwardedMutations = await capture.forwardedRequests
      #expect(forwardedMutations.isEmpty)

      // Read-only tools must still execute with pinned profile intact.
      let readCall = try JSONSerialization.data(withJSONObject: [
        "jsonrpc": "2.0",
        "id": 200,
        "method": "tools/call",
        "params": [
          "name": "shaar_list_tabs",
          "arguments": [:],
        ],
      ])
      await core.handleIncomingMessage(readCall)

      let forwardedReads = await capture.forwardedRequests
      #expect(forwardedReads.count == 1)
      #expect(forwardedReads.first?.profile == "Work")
    }
  }
#endif
