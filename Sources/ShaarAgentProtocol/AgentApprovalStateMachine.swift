// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

public enum AgentTrustTier: String, Codable, Equatable, Sendable {
  case verifiedTeamApp
  case applePlatformBinary
  case cliWrapper
  case interpreterOrShell
  case terminalApp
  case adHocOrUnsigned

  public var allowsPersistentCodeIdentityTrust: Bool {
    self == .verifiedTeamApp
  }

  /// Whether this trust tier may ever hold a persisted `.always` approval (when paired with a
  /// verified code identity or an authenticated shared CLI bucket peer key). Apple platform
  /// binaries, interpreters/shells, terminal apps, and ad-hoc/unsigned peers are strictly
  /// `.untilQuit`-only.
  public var allowsPersistentAlwaysLifetime: Bool {
    self == .verifiedTeamApp || self == .cliWrapper
  }
}

public enum AgentPeerKey: Codable, Equatable, Hashable, Sendable {
  case verifiedCode(teamID: String, signingID: String, requirementHashHex: String)
  case pairedGrant(grantID: UUID)

  /// Dedicated shared bucket UUID for authenticated stable Shaar CLI wrapper processes.
  public static let stableSharedCLIBucketID = UUID(
    uuidString: "00000000-0000-4000-8000-000000000001")!
  /// Dedicated shared bucket UUID for authenticated preview Shaar CLI wrapper processes.
  public static let previewSharedCLIBucketID = UUID(
    uuidString: "00000000-0000-4000-8000-000000000002")!
  /// Authenticated Shaar CLI shared bucket grant IDs permitted to opt into `.always` persistence.
  public static let sharedCLIBucketIDs: Set<UUID> = [
    stableSharedCLIBucketID,
    previewSharedCLIBucketID,
  ]

  public var isVerifiedCodeIdentity: Bool {
    if case .verifiedCode = self { return true }
    return false
  }

  public var isSharedCLIBucket: Bool {
    if case .pairedGrant(let grantID) = self {
      return Self.sharedCLIBucketIDs.contains(grantID)
    }
    return false
  }

  /// Returns `true` when this peer key is eligible for `.always` grant persistence
  /// (verified code identity or authenticated Shaar CLI shared bucket).
  public var isEligibleForAlwaysLifetime: Bool {
    isVerifiedCodeIdentity || isSharedCLIBucket
  }
}

/// Rate-limit / denial-cooldown bucket key, decoupled from authorization `AgentPeerKey` so shared
/// CLI cooldown buckets never collide with distinct per-grant authorization records, while default
/// per-peer cooldowns are scoped to `(peerKey, profileID)`.
public enum AgentCooldownBucket: Codable, Equatable, Hashable, Sendable {
  case peer(AgentPeerKey)
  case peerProfile(AgentPeerKey, profileID: UUID)
  case shared(String)
}

/// Snapshot of an approved grant's permission level and persistence lifetime.
public struct AgentApprovalGrant: Codable, Equatable, Sendable {
  public let level: AgentPermissionLevel
  public let lifetime: AgentApprovalLifetime

  public init(level: AgentPermissionLevel, lifetime: AgentApprovalLifetime) {
    self.level = level
    self.lifetime = lifetime
  }
}

public enum AgentPauseReason: String, Codable, Equatable, Sendable {
  case userStopped
  case consecutiveDenials
  case profileDisabled
  case policyViolation
  case consentConflict
}

public enum AgentGrantState: Codable, Equatable, Sendable {
  case profileDisabled
  case unapproved
  case awaitingInitialApproval(requestID: UUID)
  case approved(level: AgentPermissionLevel)
  case paused(reason: AgentPauseReason, resumeAt: Date?)
  case revoked
}

public enum AgentActionDecision: Equatable, Sendable {
  case allow
  case requireInitialApproval
  case requireActionConfirmation(reason: String)
  case deny(code: AgentErrorCode, message: String)
}

public struct AgentPendingConfirmation: Equatable, Identifiable, Sendable {
  public let id: UUID
  public let peerKey: AgentPeerKey
  public let profileID: UUID
  public let tabID: UUID?
  public let origin: String?
  public let documentGeneration: Int
  public let actionDigestHex: String
  public let category: String
  public let summary: String
  public let createdAt: Date
  public let expiresAt: Date
  public let armedAt: Date

  public init(
    id: UUID,
    peerKey: AgentPeerKey,
    profileID: UUID,
    tabID: UUID?,
    origin: String?,
    documentGeneration: Int,
    actionDigestHex: String,
    category: String,
    summary: String,
    createdAt: Date,
    expiresAt: Date,
    armedAt: Date? = nil
  ) {
    self.id = id
    self.peerKey = peerKey
    self.profileID = profileID
    self.tabID = tabID
    self.origin = origin
    self.documentGeneration = documentGeneration
    self.actionDigestHex = actionDigestHex
    self.category = category
    self.summary = summary
    self.createdAt = createdAt
    self.expiresAt = expiresAt
    self.armedAt =
      armedAt ?? createdAt.addingTimeInterval(AgentApprovalStateMachine.armingDelaySeconds)
  }

  public func isArmed(at now: Date) -> Bool {
    now >= armedAt
  }

  public func isExpired(at now: Date) -> Bool {
    now >= expiresAt
  }
}

public enum AgentEnqueueResult: Equatable, Sendable {
  case enqueued(AgentPendingConfirmation)
  case coalesced(AgentPendingConfirmation)
  case rejected(code: AgentErrorCode, message: String)
}

public enum AgentConfirmationUserDecision: Equatable, Sendable {
  case approve(level: AgentPermissionLevel? = nil, lifetime: AgentApprovalLifetime? = nil)
  case deny
}

public enum AgentConfirmationResolution: Equatable, Sendable {
  case approvedInitial(level: AgentPermissionLevel)
  case approvedAction(AgentPendingConfirmation)
  case denied(cooldownUntil: Date?, autoPaused: Bool)
  case notArmedYet(armedAt: Date)
  case expired
  case toctouMismatch(code: AgentErrorCode, message: String)
  case notFoundOrCancelled
}

public struct AgentApprovalStateMachine: Equatable, Sendable {
  public static let armingDelaySeconds: TimeInterval =
    AgentProtocolConstants.approvalArmingDelaySeconds
  public static let defaultConfirmationTTLSeconds: TimeInterval =
    AgentProtocolConstants.confirmationTTLSeconds
  public static let minConfirmationTTLSeconds: TimeInterval = 5.0
  public static let maxConfirmationTTLSeconds: TimeInterval = 300.0
  public static let globalPendingQueueCap: Int = 8
  public static let unverifiedPendingQueueCap: Int = 2
  public static let consecutiveDenialsAutoPauseThreshold: Int = 3
  public static let denialCooldownSchedule: [TimeInterval] = [15, 60, 300]
  public static let abandonmentCooldownSchedule: [TimeInterval] = [5, 15, 60, 300]

  /// Returns the default grant lifetime for `trustTier`: `.always` exclusively for verified team
  /// apps, `.untilQuit` for Apple platform binaries, CLI wrappers, interpreters/shells, terminal
  /// apps, and ad-hoc/unsigned binaries.
  public static func defaultLifetime(for trustTier: AgentTrustTier) -> AgentApprovalLifetime {
    switch trustTier {
    case .verifiedTeamApp:
      return .always
    case .applePlatformBinary, .cliWrapper, .interpreterOrShell, .terminalApp, .adHocOrUnsigned:
      return .untilQuit
    }
  }

  private struct PeerProfileKey: Hashable, Sendable {
    let peerKey: AgentPeerKey
    let profileID: UUID
  }

  private struct SharedBucketProfileKey: Hashable, Sendable {
    let bucketName: String
    let profileID: UUID
  }

  private struct PeerDenialState: Equatable, Sendable {
    var consecutiveDenials: Int
    var cooldownUntil: Date?
  }

  private struct PeerAbandonmentState: Equatable, Sendable {
    var consecutiveAbandonments: Int
    var cooldownUntil: Date?
  }

  private struct PendingEntry: Equatable, Sendable {
    var confirmation: AgentPendingConfirmation
    let isInitialApproval: Bool
    let trustTier: AgentTrustTier
    let cooldownBucket: AgentCooldownBucket
    let allowsPersistentAlwaysLifetime: Bool
  }

  public private(set) var generation: UInt64
  private var grants: [PeerProfileKey: AgentGrantState]
  private var grantLifetimes: [PeerProfileKey: AgentApprovalLifetime]
  private var grantTrustTiers: [PeerProfileKey: AgentTrustTier]
  private var alwaysEligiblePeers: Set<PeerProfileKey>
  private var peerBuckets: [PeerProfileKey: AgentCooldownBucket]
  private var peerAssociatedBuckets: [PeerProfileKey: Set<AgentCooldownBucket>]
  private var prePauseGrants: [PeerProfileKey: AgentGrantState]
  private var disabledProfiles: Set<UUID>
  private var denialStates: [AgentCooldownBucket: PeerDenialState]
  private var abandonmentStates: [AgentCooldownBucket: PeerAbandonmentState]
  private var pausedSharedBuckets: Set<SharedBucketProfileKey>
  private var pendingEntries: [PendingEntry]
  private var taintedSessions: Set<PeerProfileKey>
  private var allowedSessionOriginsBySession: [PeerProfileKey: Set<String>]

  public init(initialGeneration: UInt64 = 0) {
    self.generation = initialGeneration
    self.grants = [:]
    self.grantLifetimes = [:]
    self.grantTrustTiers = [:]
    self.alwaysEligiblePeers = []
    self.peerBuckets = [:]
    self.peerAssociatedBuckets = [:]
    self.prePauseGrants = [:]
    self.disabledProfiles = []
    self.denialStates = [:]
    self.abandonmentStates = [:]
    self.pausedSharedBuckets = []
    self.pendingEntries = []
    self.taintedSessions = []
    self.allowedSessionOriginsBySession = [:]
  }

  // MARK: - Queries

  public func validateNoRollback(expectedGeneration: UInt64) -> Bool {
    generation >= expectedGeneration
  }

  public func grantState(for peerKey: AgentPeerKey, profileID: UUID) -> AgentGrantState {
    if disabledProfiles.contains(profileID) {
      return .profileDisabled
    }
    let key = PeerProfileKey(peerKey: peerKey, profileID: profileID)
    return grants[key] ?? .unapproved
  }

  /// Returns the approved `(level, lifetime)` grant for `(peerKey, profileID)`, or `nil` when not
  /// currently approved.
  public func grant(for peerKey: AgentPeerKey, profileID: UUID) -> AgentApprovalGrant? {
    guard case .approved(let level) = grantState(for: peerKey, profileID: profileID) else {
      return nil
    }
    let key = PeerProfileKey(peerKey: peerKey, profileID: profileID)
    let fallback: AgentApprovalLifetime =
      (peerKey.isVerifiedCodeIdentity
        && canPersistAlways(
          peerKey: peerKey,
          trustTier: grantTrustTiers[key],
          explicitlyEligible: alwaysEligiblePeers.contains(key)
        )) ? .always : .untilQuit
    let lifetime = grantLifetimes[key] ?? fallback
    return AgentApprovalGrant(level: level, lifetime: lifetime)
  }

  /// Returns the recorded lifetime for `(peerKey, profileID)` if present.
  public func grantLifetime(for peerKey: AgentPeerKey, profileID: UUID) -> AgentApprovalLifetime? {
    guard !disabledProfiles.contains(profileID) else { return nil }
    return grantLifetimes[PeerProfileKey(peerKey: peerKey, profileID: profileID)]
  }

  public func denialStreak(for peerKey: AgentPeerKey, profileID: UUID) -> Int {
    let key = PeerProfileKey(peerKey: peerKey, profileID: profileID)
    var best = 0
    for bucket in relevantCooldownBuckets(for: key, requestedBucket: nil) {
      best = max(best, denialStreak(for: bucket))
    }
    return best
  }

  public func denialStreak(for peerKey: AgentPeerKey) -> Int {
    var best = denialStates[.peer(peerKey)]?.consecutiveDenials ?? 0
    for (bucket, state) in denialStates {
      if case .peerProfile(let bucketPeer, _) = bucket, bucketPeer == peerKey {
        best = max(best, state.consecutiveDenials)
      }
    }
    return best
  }

  public func denialStreak(for bucket: AgentCooldownBucket) -> Int {
    denialStates[bucket]?.consecutiveDenials ?? 0
  }

  public func cooldownUntil(for peerKey: AgentPeerKey, profileID: UUID) -> Date? {
    let key = PeerProfileKey(peerKey: peerKey, profileID: profileID)
    var latest: Date?
    for bucket in relevantCooldownBuckets(for: key, requestedBucket: nil) {
      if let candidate = cooldownUntil(for: bucket) {
        latest = latest.map { max($0, candidate) } ?? candidate
      }
    }
    return latest
  }

  public func cooldownUntil(for peerKey: AgentPeerKey) -> Date? {
    var latest = cooldownUntil(for: .peer(peerKey))
    for (bucket, state) in denialStates {
      if case .peerProfile(let bucketPeer, _) = bucket, bucketPeer == peerKey,
        let candidate = state.cooldownUntil
      {
        latest = latest.map { max($0, candidate) } ?? candidate
      }
    }
    for (bucket, state) in abandonmentStates {
      if case .peerProfile(let bucketPeer, _) = bucket, bucketPeer == peerKey,
        let candidate = state.cooldownUntil
      {
        latest = latest.map { max($0, candidate) } ?? candidate
      }
    }
    return latest
  }

  public func cooldownUntil(for bucket: AgentCooldownBucket) -> Date? {
    let denial = denialStates[bucket]?.cooldownUntil
    let abandonment = abandonmentStates[bucket]?.cooldownUntil
    switch (denial, abandonment) {
    case (let a?, let b?):
      return max(a, b)
    case (let a?, nil):
      return a
    case (nil, let b?):
      return b
    case (nil, nil):
      return nil
    }
  }

  public func pendingConfirmations(at now: Date) -> [AgentPendingConfirmation] {
    pendingEntries
      .filter { !$0.confirmation.isExpired(at: now) }
      .map(\.confirmation)
  }

  /// Marks `(peerKey, profileID)` as having read untrusted web/email content during this session.
  /// Untrusted `sourceOrigin` is intentionally NOT added to `allowedSessionOriginsBySession` so
  /// tainted cross-origin navigations back to an untrusted origin still trigger taint checks;
  /// callers must explicitly call `registerAllowedSessionOrigin` for approved navigation targets.
  public mutating func markReadUntrustedContent(
    peerKey: AgentPeerKey,
    profileID: UUID,
    sourceOrigin _: String? = nil
  ) {
    let key = PeerProfileKey(peerKey: peerKey, profileID: profileID)
    taintedSessions.insert(key)
  }

  /// Registers an origin explicitly opened or approved for `(peerKey, profileID)` in this session.
  public mutating func registerAllowedSessionOrigin(
    _ origin: String,
    peerKey: AgentPeerKey,
    profileID: UUID
  ) {
    let normalized = origin.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !normalized.isEmpty else { return }
    let key = PeerProfileKey(peerKey: peerKey, profileID: profileID)
    allowedSessionOriginsBySession[key, default: []].insert(normalized)
  }

  public func hasReadUntrustedContent(peerKey: AgentPeerKey, profileID: UUID) -> Bool {
    taintedSessions.contains(PeerProfileKey(peerKey: peerKey, profileID: profileID))
  }

  public func allowedSessionOrigins(peerKey: AgentPeerKey, profileID: UUID) -> Set<String> {
    allowedSessionOriginsBySession[PeerProfileKey(peerKey: peerKey, profileID: profileID)] ?? []
  }

  public func authorize(
    peerKey: AgentPeerKey,
    trustTier: AgentTrustTier,
    profileID: UUID,
    profileEnabled: Bool,
    isPrivate: Bool,
    method: AgentMethod,
    isSensitiveAction: Bool,
    now: Date,
    cooldownBucket: AgentCooldownBucket? = nil
  ) -> AgentActionDecision {
    // Hard invariant: private windows are always blocked, even at full permission.
    if isPrivate {
      return .deny(
        code: .privateWindowRefused,
        message: "Private windows are never accessible to agents."
      )
    }

    // Hard invariant: persistent code-identity trust is only valid for verified team apps.
    if peerKey.isVerifiedCodeIdentity && !trustTier.allowsPersistentCodeIdentityTrust {
      return .deny(
        code: .peerVerificationFailed,
        message: "Persistent code-identity trust is only permitted for verified team apps."
      )
    }

    // Hard invariant: shared CLI bucket identities are only valid for trust tiers permitted to
    // persist `.always` approvals (verified team apps and authenticated CLI wrappers).
    if peerKey.isSharedCLIBucket && !trustTier.allowsPersistentAlwaysLifetime {
      return .deny(
        code: .peerVerificationFailed,
        message:
          "Shared CLI bucket identity is only permitted for verified team apps or CLI wrappers."
      )
    }

    // Profile-independent metadata methods require no profile grant.
    guard let requiredLevel = method.minimumLevel else {
      return .allow
    }

    if !profileEnabled || disabledProfiles.contains(profileID) {
      return .deny(
        code: .profileNotFound,
        message: AgentProfileSelectionError.profileUnavailableWireError.message
      )
    }

    let key = PeerProfileKey(peerKey: peerKey, profileID: profileID)
    let relevantBuckets = relevantCooldownBuckets(for: key, requestedBucket: cooldownBucket)
    let effectiveState = effectiveGrantState(for: key, now: now)

    switch effectiveState {
    case .profileDisabled:
      return .deny(
        code: .profileNotFound,
        message: AgentProfileSelectionError.profileUnavailableWireError.message
      )

    case .revoked:
      return .deny(
        code: .agentRevoked,
        message: "Agent access has been revoked for this profile."
      )

    case .paused(let reason, _):
      return .deny(
        code: .agentPaused,
        message: "Agent access is paused (\(reason.rawValue))."
      )

    case .awaitingInitialApproval:
      if isAnyBucketPaused(relevantBuckets, profileID: profileID) {
        return .deny(
          code: .agentPaused,
          message: "Agent access is paused (\(AgentPauseReason.consecutiveDenials.rawValue))."
        )
      }
      return .requireInitialApproval

    case .unapproved:
      if isAnyBucketPaused(relevantBuckets, profileID: profileID) {
        return .deny(
          code: .agentPaused,
          message: "Agent access is paused (\(AgentPauseReason.consecutiveDenials.rawValue))."
        )
      }
      if activeCooldownUntil(for: relevantBuckets, now: now) != nil {
        return .deny(
          code: .approvalCooldown,
          message: "Agent approval requests are in cooldown after denial or cancellation."
        )
      }
      if let capacityError = queueCapacityError(for: peerKey, trustTier: trustTier, now: now) {
        return capacityError
      }
      return .requireInitialApproval

    case .approved(let grantedLevel):
      if isAnyBucketPaused(relevantBuckets, profileID: profileID) {
        return .deny(
          code: .agentPaused,
          message: "Agent access is paused (\(AgentPauseReason.consecutiveDenials.rawValue))."
        )
      }
      if levelRank(grantedLevel) < levelRank(requiredLevel) {
        return .deny(
          code: .permissionDenied,
          message:
            "Method requires \(requiredLevel) permission, but agent has \(grantedLevel)."
        )
      }

      if grantedLevel == .ask && isSensitiveAction {
        if activeCooldownUntil(for: relevantBuckets, now: now) != nil {
          return .deny(
            code: .approvalCooldown,
            message: "Agent confirmation requests are in cooldown after denial or cancellation."
          )
        }
        if let capacityError = queueCapacityError(for: peerKey, trustTier: trustTier, now: now) {
          return capacityError
        }
        return .requireActionConfirmation(
          reason: "Sensitive action requires confirmation under ask permission level."
        )
      }

      return .allow
    }
  }

  // MARK: - Enqueue & Resolution

  public mutating func enqueueInitialApproval(
    requestID: UUID = UUID(),
    peerKey: AgentPeerKey,
    trustTier: AgentTrustTier,
    profileID: UUID,
    summary: String,
    now: Date,
    ttl: TimeInterval = AgentApprovalStateMachine.defaultConfirmationTTLSeconds,
    cooldownBucket: AgentCooldownBucket? = nil,
    allowsPersistentAlwaysLifetime: Bool = false
  ) -> AgentEnqueueResult {
    _ = purgeExpired(now: now)

    if peerKey.isVerifiedCodeIdentity && !trustTier.allowsPersistentCodeIdentityTrust {
      return .rejected(
        code: .peerVerificationFailed,
        message: "Persistent code-identity trust is only permitted for verified team apps."
      )
    }

    if peerKey.isSharedCLIBucket && !trustTier.allowsPersistentAlwaysLifetime {
      return .rejected(
        code: .peerVerificationFailed,
        message:
          "Shared CLI bucket identity is only permitted for verified team apps or CLI wrappers."
      )
    }

    if disabledProfiles.contains(profileID) {
      return .rejected(
        code: .profileNotFound,
        message: AgentProfileSelectionError.profileUnavailableWireError.message
      )
    }

    let key = PeerProfileKey(peerKey: peerKey, profileID: profileID)
    let bucket = cooldownBucket ?? peerBuckets[key] ?? .peerProfile(peerKey, profileID: profileID)
    let relevantBuckets = relevantCooldownBuckets(for: key, requestedBucket: cooldownBucket)
    let effectiveState = effectiveGrantState(for: key, now: now)
    switch effectiveState {
    case .profileDisabled:
      return .rejected(
        code: .profileNotFound,
        message: AgentProfileSelectionError.profileUnavailableWireError.message
      )
    case .revoked:
      return .rejected(code: .agentRevoked, message: "Agent access is revoked.")
    case .paused(let reason, _):
      return .rejected(
        code: .agentPaused,
        message: "Agent access is paused (\(reason.rawValue))."
      )
    case .approved:
      return .rejected(
        code: .invalidRequest,
        message: "Agent is already approved for this profile."
      )
    case .unapproved, .awaitingInitialApproval:
      break
    }

    if isAnyBucketPaused(relevantBuckets, profileID: profileID) {
      return .rejected(
        code: .agentPaused,
        message: "Agent access is paused (\(AgentPauseReason.consecutiveDenials.rawValue))."
      )
    }

    // Coalesce: at most one pending confirmation per peer.
    if let existing = pendingEntries.first(where: { $0.confirmation.peerKey == peerKey }) {
      if existing.isInitialApproval && existing.confirmation.profileID == profileID {
        return .coalesced(existing.confirmation)
      }
      return .rejected(
        code: .busy,
        message: "Peer already has a pending confirmation request."
      )
    }

    if activeCooldownUntil(for: relevantBuckets, now: now) != nil {
      return .rejected(
        code: .approvalCooldown,
        message: "Agent approval requests are in cooldown after denial or cancellation."
      )
    }

    if let rejection = prepareCapacityForEnqueue(trustTier: trustTier) {
      return rejection
    }

    let safeTTL = clampedTTL(ttl)
    let confirmation = AgentPendingConfirmation(
      id: requestID,
      peerKey: peerKey,
      profileID: profileID,
      tabID: nil,
      origin: nil,
      documentGeneration: 0,
      actionDigestHex: "",
      category: "initial_approval",
      summary: summary,
      createdAt: now,
      expiresAt: now.addingTimeInterval(safeTTL),
      armedAt: now.addingTimeInterval(Self.armingDelaySeconds)
    )

    pendingEntries.append(
      PendingEntry(
        confirmation: confirmation,
        isInitialApproval: true,
        trustTier: trustTier,
        cooldownBucket: bucket,
        allowsPersistentAlwaysLifetime: allowsPersistentAlwaysLifetime
      )
    )
    grants[key] = .awaitingInitialApproval(requestID: requestID)
    grantTrustTiers[key] = trustTier
    // Never insert into `alwaysEligiblePeers` before `.approve`; clear stale eligibility if this
    // request does not qualify.
    if !allowsPersistentAlwaysLifetime || !trustTier.allowsPersistentAlwaysLifetime {
      alwaysEligiblePeers.remove(key)
    }
    recordPeerBucket(bucket, for: key, profileID: profileID)
    prePauseGrants.removeValue(forKey: key)
    advanceGeneration()
    return .enqueued(confirmation)
  }

  public mutating func enqueueActionConfirmation(
    requestID: UUID = UUID(),
    peerKey: AgentPeerKey,
    trustTier: AgentTrustTier,
    profileID: UUID,
    tabID: UUID?,
    origin: String?,
    documentGeneration: Int,
    actionDigestHex: String,
    category: String,
    summary: String,
    now: Date,
    ttl: TimeInterval = AgentApprovalStateMachine.defaultConfirmationTTLSeconds,
    cooldownBucket: AgentCooldownBucket? = nil
  ) -> AgentEnqueueResult {
    _ = purgeExpired(now: now)

    if peerKey.isVerifiedCodeIdentity && !trustTier.allowsPersistentCodeIdentityTrust {
      return .rejected(
        code: .peerVerificationFailed,
        message: "Persistent code-identity trust is only permitted for verified team apps."
      )
    }

    if peerKey.isSharedCLIBucket && !trustTier.allowsPersistentAlwaysLifetime {
      return .rejected(
        code: .peerVerificationFailed,
        message:
          "Shared CLI bucket identity is only permitted for verified team apps or CLI wrappers."
      )
    }

    guard isValidNonEmptyHex(actionDigestHex) else {
      return .rejected(
        code: .invalidArgument,
        message: "Action confirmation requires a non-empty hexadecimal actionDigestHex."
      )
    }

    if tabID != nil {
      guard let origin, !origin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return .rejected(
          code: .invalidArgument,
          message: "Tab-scoped action confirmation requires a non-empty origin."
        )
      }
    }

    if disabledProfiles.contains(profileID) {
      return .rejected(
        code: .profileNotFound,
        message: AgentProfileSelectionError.profileUnavailableWireError.message
      )
    }

    let key = PeerProfileKey(peerKey: peerKey, profileID: profileID)
    let bucket = cooldownBucket ?? peerBuckets[key] ?? .peerProfile(peerKey, profileID: profileID)
    let relevantBuckets = relevantCooldownBuckets(for: key, requestedBucket: cooldownBucket)
    let effectiveState = effectiveGrantState(for: key, now: now)
    switch effectiveState {
    case .profileDisabled:
      return .rejected(
        code: .profileNotFound,
        message: AgentProfileSelectionError.profileUnavailableWireError.message
      )
    case .revoked:
      return .rejected(code: .agentRevoked, message: "Agent access is revoked.")
    case .paused(let reason, _):
      return .rejected(
        code: .agentPaused,
        message: "Agent access is paused (\(reason.rawValue))."
      )
    case .unapproved, .awaitingInitialApproval:
      return .rejected(
        code: .permissionDenied,
        message: "Agent requires initial profile approval before action confirmation."
      )
    case .approved(let level):
      if level == .read {
        return .rejected(
          code: .permissionDenied,
          message: "Read-only agents cannot enqueue action confirmations."
        )
      }
      // Persist timed-pause recovery if it transitioned back to approved.
      if case .paused = grants[key] {
        grants[key] = effectiveState
        prePauseGrants.removeValue(forKey: key)
        advanceGeneration()
      }
    }

    if isAnyBucketPaused(relevantBuckets, profileID: profileID) {
      return .rejected(
        code: .agentPaused,
        message: "Agent access is paused (\(AgentPauseReason.consecutiveDenials.rawValue))."
      )
    }

    // Coalesce: at most one pending confirmation per peer.
    if let existing = pendingEntries.first(where: { $0.confirmation.peerKey == peerKey }) {
      let c = existing.confirmation
      if !existing.isInitialApproval && c.profileID == profileID && c.tabID == tabID
        && c.origin?.lowercased() == origin?.lowercased()
        && c.documentGeneration == documentGeneration
        && c.actionDigestHex.lowercased() == actionDigestHex.lowercased()
      {
        return .coalesced(c)
      }
      return .rejected(
        code: .busy,
        message: "Peer already has a pending confirmation request."
      )
    }

    if activeCooldownUntil(for: relevantBuckets, now: now) != nil {
      return .rejected(
        code: .approvalCooldown,
        message: "Agent confirmation requests are in cooldown after denial or cancellation."
      )
    }

    if let rejection = prepareCapacityForEnqueue(trustTier: trustTier) {
      return rejection
    }

    let safeTTL = clampedTTL(ttl)
    let confirmation = AgentPendingConfirmation(
      id: requestID,
      peerKey: peerKey,
      profileID: profileID,
      tabID: tabID,
      origin: origin,
      documentGeneration: documentGeneration,
      actionDigestHex: actionDigestHex,
      category: category,
      summary: summary,
      createdAt: now,
      expiresAt: now.addingTimeInterval(safeTTL),
      armedAt: now.addingTimeInterval(Self.armingDelaySeconds)
    )

    if !trustTier.allowsPersistentAlwaysLifetime {
      alwaysEligiblePeers.remove(key)
    }
    pendingEntries.append(
      PendingEntry(
        confirmation: confirmation,
        isInitialApproval: false,
        trustTier: trustTier,
        cooldownBucket: bucket,
        allowsPersistentAlwaysLifetime: alwaysEligiblePeers.contains(key)
      )
    )
    grantTrustTiers[key] = trustTier
    recordPeerBucket(bucket, for: key, profileID: profileID)
    advanceGeneration()
    return .enqueued(confirmation)
  }

  public mutating func resolveConfirmation(
    requestID: UUID,
    decision: AgentConfirmationUserDecision,
    currentTabID: UUID? = nil,
    currentOrigin: String? = nil,
    currentDocumentGeneration: Int? = nil,
    currentActionDigestHex: String? = nil,
    now: Date
  ) -> AgentConfirmationResolution {
    guard let index = pendingEntries.firstIndex(where: { $0.confirmation.id == requestID }) else {
      return .notFoundOrCancelled
    }

    let entry = pendingEntries[index]
    let confirmation = entry.confirmation
    let key = PeerProfileKey(peerKey: confirmation.peerKey, profileID: confirmation.profileID)

    if confirmation.isExpired(at: now) {
      pendingEntries.remove(at: index)
      if entry.isInitialApproval {
        alwaysEligiblePeers.remove(key)
        if case .awaitingInitialApproval(let pendingID) = grants[key],
          pendingID == requestID
        {
          grants[key] = .unapproved
        }
      }
      recordAbandonment(for: entry, at: confirmation.expiresAt)
      advanceGeneration()
      return .expired
    }

    switch decision {
    case .deny:
      pendingEntries.remove(at: index)
      if entry.isInitialApproval {
        alwaysEligiblePeers.remove(key)
      }
      let bucket = entry.cooldownBucket
      let nextStreak = (denialStates[bucket]?.consecutiveDenials ?? 0) + 1
      let scheduleIndex = min(nextStreak - 1, Self.denialCooldownSchedule.count - 1)
      let cooldownSeconds = Self.denialCooldownSchedule[scheduleIndex]
      let cooldownUntil = now.addingTimeInterval(cooldownSeconds)
      denialStates[bucket] = PeerDenialState(
        consecutiveDenials: nextStreak,
        cooldownUntil: cooldownUntil
      )

      let autoPaused = nextStreak >= Self.consecutiveDenialsAutoPauseThreshold
      if autoPaused {
        let priorState: AgentGrantState
        if entry.isInitialApproval {
          priorState = .unapproved
        } else {
          priorState = effectiveGrantState(for: key, now: now)
        }
        prePauseGrants[key] = priorState
        // 3rd consecutive denial requires explicit user resume (never silently auto-resumes).
        grants[key] = .paused(reason: .consecutiveDenials, resumeAt: nil)

        if case .shared(let bucketName) = bucket {
          pausedSharedBuckets.insert(
            SharedBucketProfileKey(bucketName: bucketName, profileID: confirmation.profileID)
          )
          pauseSiblingPeersSharingBucket(
            bucket,
            on: confirmation.profileID,
            excluding: key,
            now: now
          )
        }
      } else if entry.isInitialApproval,
        case .awaitingInitialApproval(let pendingID) = grants[key],
        pendingID == requestID
      {
        grants[key] = .unapproved
      }

      advanceGeneration()
      return .denied(cooldownUntil: cooldownUntil, autoPaused: autoPaused)

    case .approve(let requestedLevel, let requestedLifetime):
      // Enforce 600ms key-window arming delay before accepting approval.
      if !confirmation.isArmed(at: now) {
        return .notArmedYet(armedAt: confirmation.armedAt)
      }

      // Enforce live grant state and TOCTOU binding on action confirmations.
      if !entry.isInitialApproval {
        let liveState = effectiveGrantState(for: key, now: now)
        switch liveState {
        case .approved(.ask), .approved(.full):
          break
        case .profileDisabled:
          pendingEntries.remove(at: index)
          advanceGeneration()
          return .toctouMismatch(
            code: .profileNotFound,
            message: AgentProfileSelectionError.profileUnavailableWireError.message
          )
        case .revoked:
          pendingEntries.remove(at: index)
          advanceGeneration()
          return .toctouMismatch(
            code: .agentRevoked,
            message: "Agent access was revoked before action confirmation completed."
          )
        case .paused(let reason, _):
          pendingEntries.remove(at: index)
          advanceGeneration()
          return .toctouMismatch(
            code: .agentPaused,
            message: "Agent access was paused (\(reason.rawValue)) before confirmation completed."
          )
        case .approved(.read), .unapproved, .awaitingInitialApproval:
          pendingEntries.remove(at: index)
          advanceGeneration()
          return .toctouMismatch(
            code: .permissionDenied,
            message: "Agent permission level no longer allows this action."
          )
        }

        // Fail closed on empty/nil digest, nil generation, tab mismatch, or origin mismatch.
        let digestMatches: Bool
        if let currentActionDigestHex, !currentActionDigestHex.isEmpty,
          !confirmation.actionDigestHex.isEmpty
        {
          digestMatches =
            currentActionDigestHex.lowercased() == confirmation.actionDigestHex.lowercased()
        } else {
          digestMatches = false
        }

        let generationMatches: Bool
        if let currentDocumentGeneration {
          generationMatches = currentDocumentGeneration == confirmation.documentGeneration
        } else {
          generationMatches = false
        }

        let tabMatches = currentTabID == confirmation.tabID

        let originMatches: Bool
        let expectedOrigin = confirmation.origin?.lowercased()
        let actualOrigin = currentOrigin?.lowercased()
        if confirmation.tabID != nil {
          if let expectedOrigin, !expectedOrigin.isEmpty, let actualOrigin, !actualOrigin.isEmpty {
            originMatches = actualOrigin == expectedOrigin
          } else {
            originMatches = false
          }
        } else {
          originMatches = actualOrigin == expectedOrigin
        }

        if !digestMatches || !generationMatches || !tabMatches || !originMatches {
          pendingEntries.remove(at: index)
          advanceGeneration()
          return .toctouMismatch(
            code: .targetMutated,
            message:
              "Action target changed before confirmation (tabID, origin, documentGeneration, or actionDigest mismatch)."
          )
        }
      }

      pendingEntries.remove(at: index)
      denialStates.removeValue(forKey: entry.cooldownBucket)
      abandonmentStates.removeValue(forKey: entry.cooldownBucket)

      if entry.isInitialApproval {
        let grantedLevel = requestedLevel ?? AgentPermissionLevel.defaultForNewAgent
        let desiredLifetime = requestedLifetime ?? Self.defaultLifetime(for: entry.trustTier)
        let allowAlways = canPersistAlways(
          peerKey: confirmation.peerKey,
          trustTier: entry.trustTier,
          explicitlyEligible: entry.allowsPersistentAlwaysLifetime
        )
        let grantedLifetime: AgentApprovalLifetime =
          (desiredLifetime == .always && !allowAlways) ? .untilQuit : desiredLifetime
        grants[key] = .approved(level: grantedLevel)
        grantLifetimes[key] = grantedLifetime
        grantTrustTiers[key] = entry.trustTier
        if entry.allowsPersistentAlwaysLifetime && allowAlways {
          alwaysEligiblePeers.insert(key)
        } else {
          alwaysEligiblePeers.remove(key)
        }
        recordPeerBucket(entry.cooldownBucket, for: key, profileID: confirmation.profileID)
        prePauseGrants.removeValue(forKey: key)
        advanceGeneration()
        return .approvedInitial(level: grantedLevel)
      } else {
        advanceGeneration()
        return .approvedAction(confirmation)
      }
    }
  }

  public mutating func resetArmingTimers(at now: Date) {
    guard !pendingEntries.isEmpty else { return }
    let rearmedAt = now.addingTimeInterval(Self.armingDelaySeconds)
    for idx in pendingEntries.indices {
      let c = pendingEntries[idx].confirmation
      let updatedArmedAt = max(c.armedAt, rearmedAt)
      pendingEntries[idx].confirmation = AgentPendingConfirmation(
        id: c.id,
        peerKey: c.peerKey,
        profileID: c.profileID,
        tabID: c.tabID,
        origin: c.origin,
        documentGeneration: c.documentGeneration,
        actionDigestHex: c.actionDigestHex,
        category: c.category,
        summary: c.summary,
        createdAt: c.createdAt,
        expiresAt: c.expiresAt,
        armedAt: updatedArmedAt
      )
    }
    advanceGeneration()
  }

  // MARK: - Cancellation & Instant Lifecycle Controls

  @discardableResult
  public mutating func cancelPending(requestID: UUID, now: Date? = nil) -> Bool {
    guard let index = pendingEntries.firstIndex(where: { $0.confirmation.id == requestID }) else {
      return false
    }
    let entry = pendingEntries.remove(at: index)
    let key = PeerProfileKey(
      peerKey: entry.confirmation.peerKey,
      profileID: entry.confirmation.profileID
    )
    if entry.isInitialApproval {
      alwaysEligiblePeers.remove(key)
      if case .awaitingInitialApproval(let pendingID) = grants[key],
        pendingID == requestID
      {
        grants[key] = .unapproved
      }
    }
    recordAbandonment(for: entry, at: now ?? entry.confirmation.createdAt)
    advanceGeneration()
    return true
  }

  @discardableResult
  public mutating func cancelAllPending(for peerKey: AgentPeerKey, now: Date? = nil) -> Int {
    var removedEntries: [PendingEntry] = []
    pendingEntries.removeAll { entry in
      guard entry.confirmation.peerKey == peerKey else { return false }
      removedEntries.append(entry)
      return true
    }
    for entry in removedEntries {
      let key = PeerProfileKey(peerKey: peerKey, profileID: entry.confirmation.profileID)
      if entry.isInitialApproval {
        alwaysEligiblePeers.remove(key)
        if case .awaitingInitialApproval(let pendingID) = grants[key],
          pendingID == entry.confirmation.id
        {
          grants[key] = .unapproved
        }
      }
      recordAbandonment(for: entry, at: now ?? entry.confirmation.createdAt)
    }
    if !removedEntries.isEmpty {
      advanceGeneration()
    }
    return removedEntries.count
  }

  @discardableResult
  public mutating func purgeExpired(now: Date) -> Int {
    var expiredEntries: [PendingEntry] = []
    pendingEntries.removeAll { entry in
      guard entry.confirmation.isExpired(at: now) else { return false }
      expiredEntries.append(entry)
      return true
    }
    for entry in expiredEntries {
      let key = PeerProfileKey(
        peerKey: entry.confirmation.peerKey,
        profileID: entry.confirmation.profileID
      )
      if entry.isInitialApproval {
        alwaysEligiblePeers.remove(key)
        if case .awaitingInitialApproval(let pendingID) = grants[key],
          pendingID == entry.confirmation.id
        {
          grants[key] = .unapproved
        }
      }
      recordAbandonment(for: entry, at: entry.confirmation.expiresAt)
    }
    if !expiredEntries.isEmpty {
      advanceGeneration()
    }
    return expiredEntries.count
  }

  public mutating func stop(peerKey: AgentPeerKey, profileID: UUID) {
    pause(peerKey: peerKey, profileID: profileID, reason: .userStopped, resumeAt: nil)
  }

  public mutating func pause(
    peerKey: AgentPeerKey,
    profileID: UUID,
    reason: AgentPauseReason,
    resumeAt: Date? = nil
  ) {
    guard !disabledProfiles.contains(profileID) else { return }
    let key = PeerProfileKey(peerKey: peerKey, profileID: profileID)
    let current = grants[key] ?? .unapproved
    switch current {
    case .revoked, .profileDisabled:
      return
    case .approved, .unapproved:
      prePauseGrants[key] = current
    case .awaitingInitialApproval:
      prePauseGrants[key] = .unapproved
    case .paused:
      break
    }
    removePendingEntries(peerKey: peerKey, profileID: profileID)
    grants[key] = .paused(reason: reason, resumeAt: resumeAt)
    advanceGeneration()
  }

  @discardableResult
  public mutating func resume(
    peerKey: AgentPeerKey,
    profileID: UUID,
    cooldownBucket: AgentCooldownBucket? = nil
  ) -> Bool {
    guard !disabledProfiles.contains(profileID) else { return false }
    let key = PeerProfileKey(peerKey: peerKey, profileID: profileID)
    let resolvedBucket =
      cooldownBucket ?? peerBuckets[key] ?? .peerProfile(peerKey, profileID: profileID)

    var didResume = false
    if case .paused = grants[key] {
      let restored = prePauseGrants.removeValue(forKey: key) ?? .unapproved
      grants[key] = restored
      didResume = true
    }

    if case .shared(let bucketName) = resolvedBucket {
      let sharedKey = SharedBucketProfileKey(bucketName: bucketName, profileID: profileID)
      if pausedSharedBuckets.remove(sharedKey) != nil {
        didResume = true
      }
      var siblingKeys = Set<PeerProfileKey>()
      for (siblingKey, siblingBucket) in peerBuckets
      where siblingBucket == resolvedBucket && siblingKey.profileID == profileID
        && siblingKey != key
      {
        siblingKeys.insert(siblingKey)
      }
      for (siblingKey, associated) in peerAssociatedBuckets
      where associated.contains(resolvedBucket) && siblingKey.profileID == profileID
        && siblingKey != key
      {
        siblingKeys.insert(siblingKey)
      }
      for siblingKey in siblingKeys {
        if case .paused(reason: .consecutiveDenials, _) = grants[siblingKey] {
          let restored = prePauseGrants.removeValue(forKey: siblingKey) ?? .unapproved
          grants[siblingKey] = restored
          didResume = true
        }
      }
    }

    guard didResume else { return false }
    denialStates.removeValue(forKey: resolvedBucket)
    abandonmentStates.removeValue(forKey: resolvedBucket)
    advanceGeneration()
    return true
  }

  public mutating func revoke(peerKey: AgentPeerKey, profileID: UUID) {
    removePendingEntries(peerKey: peerKey, profileID: profileID)
    let key = PeerProfileKey(peerKey: peerKey, profileID: profileID)
    prePauseGrants.removeValue(forKey: key)
    grantLifetimes.removeValue(forKey: key)
    grantTrustTiers.removeValue(forKey: key)
    alwaysEligiblePeers.remove(key)
    peerBuckets.removeValue(forKey: key)
    peerAssociatedBuckets.removeValue(forKey: key)
    taintedSessions.remove(key)
    allowedSessionOriginsBySession.removeValue(forKey: key)
    grants[key] = .revoked
    advanceGeneration()
  }

  @discardableResult
  public mutating func setLevel(
    peerKey: AgentPeerKey,
    profileID: UUID,
    level: AgentPermissionLevel,
    lifetime: AgentApprovalLifetime? = nil,
    cooldownBucket: AgentCooldownBucket? = nil,
    allowsPersistentAlwaysLifetime: Bool = false,
    trustTier: AgentTrustTier? = nil
  ) -> Bool {
    guard !disabledProfiles.contains(profileID) else { return false }
    if let trustTier {
      if peerKey.isVerifiedCodeIdentity && !trustTier.allowsPersistentCodeIdentityTrust {
        return false
      }
      if peerKey.isSharedCLIBucket && !trustTier.allowsPersistentAlwaysLifetime {
        return false
      }
    }
    let key = PeerProfileKey(peerKey: peerKey, profileID: profileID)
    let effectiveBucket =
      cooldownBucket ?? peerBuckets[key] ?? .peerProfile(peerKey, profileID: profileID)
    let effectiveTrustTier = trustTier ?? grantTrustTiers[key]
    let allowAlways = canPersistAlways(
      peerKey: peerKey,
      trustTier: effectiveTrustTier,
      explicitlyEligible: allowsPersistentAlwaysLifetime || alwaysEligiblePeers.contains(key)
    )
    if lifetime == .always && !allowAlways {
      return false
    }
    removePendingEntries(peerKey: peerKey, profileID: profileID)
    prePauseGrants.removeValue(forKey: key)
    denialStates.removeValue(forKey: effectiveBucket)
    abandonmentStates.removeValue(forKey: effectiveBucket)
    if case .shared(let bucketName) = effectiveBucket {
      pausedSharedBuckets.remove(
        SharedBucketProfileKey(bucketName: bucketName, profileID: profileID)
      )
    }
    if let cooldownBucket {
      recordPeerBucket(cooldownBucket, for: key, profileID: profileID)
    }
    if let trustTier {
      grantTrustTiers[key] = trustTier
    }
    if allowsPersistentAlwaysLifetime && allowAlways {
      alwaysEligiblePeers.insert(key)
    } else if !allowAlways {
      alwaysEligiblePeers.remove(key)
    }
    grants[key] = .approved(level: level)
    if let lifetime {
      grantLifetimes[key] = lifetime
    } else if grantLifetimes[key] == nil {
      grantLifetimes[key] = (peerKey.isVerifiedCodeIdentity && allowAlways) ? .always : .untilQuit
    }
    advanceGeneration()
    return true
  }

  /// Updates the grant lifetime (`untilQuit` vs `always`) for an approved (or paused-from-approved)
  /// peer on `profileID`. Permits `.always` for verified code identities and authenticated shared
  /// CLI bucket peers; refuses `.always` for unauthenticated peers and `.untilQuit`-only tiers
  /// (`.applePlatformBinary`, `.interpreterOrShell`, `.terminalApp`, `.adHocOrUnsigned`).
  @discardableResult
  public mutating func setLifetime(
    _ lifetime: AgentApprovalLifetime,
    for peerKey: AgentPeerKey,
    profileID: UUID,
    allowsPersistentAlwaysLifetime: Bool = false
  ) -> Bool {
    guard !disabledProfiles.contains(profileID) else { return false }
    let key = PeerProfileKey(peerKey: peerKey, profileID: profileID)
    let allowAlways = canPersistAlways(
      peerKey: peerKey,
      trustTier: grantTrustTiers[key],
      explicitlyEligible: allowsPersistentAlwaysLifetime || alwaysEligiblePeers.contains(key)
    )
    if lifetime == .always && !allowAlways {
      return false
    }
    switch grants[key] {
    case .approved:
      if allowsPersistentAlwaysLifetime && allowAlways {
        alwaysEligiblePeers.insert(key)
      }
      grantLifetimes[key] = lifetime
      advanceGeneration()
      return true
    case .paused:
      if case .approved = prePauseGrants[key] {
        if allowsPersistentAlwaysLifetime && allowAlways {
          alwaysEligiblePeers.insert(key)
        }
        grantLifetimes[key] = lifetime
        advanceGeneration()
        return true
      }
      return false
    default:
      return false
    }
  }

  /// Removes all grants whose lifetime is `.untilQuit` (called on host quit/restart so temporary
  /// grants never persist across launches, while `.always` grants remain intact).
  @discardableResult
  public mutating func expireUntilQuitGrants() -> Int {
    var removed = 0
    for (key, lifetime) in grantLifetimes where lifetime == .untilQuit {
      grantLifetimes.removeValue(forKey: key)
      grantTrustTiers.removeValue(forKey: key)
      alwaysEligiblePeers.remove(key)
      peerBuckets.removeValue(forKey: key)
      peerAssociatedBuckets.removeValue(forKey: key)
      prePauseGrants.removeValue(forKey: key)
      taintedSessions.remove(key)
      allowedSessionOriginsBySession.removeValue(forKey: key)
      pendingEntries.removeAll {
        $0.confirmation.peerKey == key.peerKey && $0.confirmation.profileID == key.profileID
      }
      if case .approved = grants[key] {
        grants.removeValue(forKey: key)
        removed += 1
      } else if case .paused = grants[key] {
        grants.removeValue(forKey: key)
        removed += 1
      }
    }
    if removed > 0 {
      advanceGeneration()
    }
    return removed
  }

  public mutating func disableProfile(_ profileID: UUID) {
    disabledProfiles.insert(profileID)
    pendingEntries.removeAll { $0.confirmation.profileID == profileID }
    taintedSessions = taintedSessions.filter { $0.profileID != profileID }
    allowedSessionOriginsBySession = allowedSessionOriginsBySession.filter {
      $0.key.profileID != profileID
    }
    // Preserve active denial/abandonment cooldowns, peer bucket mappings, paused shared buckets,
    // `.revoked`, and `.paused(reason: .consecutiveDenials, ...)` across disable/enable toggles
    // so toggling a profile cannot reset rate limits or consecutive-denial lockouts.
    for key in grants.keys where key.profileID == profileID {
      if grants[key] == .revoked {
        continue
      }
      if case .paused(reason: .consecutiveDenials, _) = grants[key] {
        continue
      }
      grants[key] = .profileDisabled
      grantLifetimes.removeValue(forKey: key)
      grantTrustTiers.removeValue(forKey: key)
      alwaysEligiblePeers.remove(key)
      prePauseGrants.removeValue(forKey: key)
    }
    advanceGeneration()
  }

  public mutating func enableProfile(_ profileID: UUID) {
    disabledProfiles.remove(profileID)
    for key in grants.keys where key.profileID == profileID {
      if grants[key] == .profileDisabled {
        grants[key] = .unapproved
      }
    }
    advanceGeneration()
  }

  public mutating func deleteProfile(_ profileID: UUID) {
    disabledProfiles.remove(profileID)
    pendingEntries.removeAll { $0.confirmation.profileID == profileID }
    grants = grants.filter { $0.key.profileID != profileID }
    grantLifetimes = grantLifetimes.filter { $0.key.profileID != profileID }
    grantTrustTiers = grantTrustTiers.filter { $0.key.profileID != profileID }
    alwaysEligiblePeers = alwaysEligiblePeers.filter { $0.profileID != profileID }
    peerBuckets = peerBuckets.filter { $0.key.profileID != profileID }
    peerAssociatedBuckets = peerAssociatedBuckets.filter { $0.key.profileID != profileID }
    prePauseGrants = prePauseGrants.filter { $0.key.profileID != profileID }
    pausedSharedBuckets = pausedSharedBuckets.filter { $0.profileID != profileID }
    denialStates = denialStates.filter { bucket, _ in
      if case .peerProfile(_, let bucketProfileID) = bucket {
        return bucketProfileID != profileID
      }
      return true
    }
    abandonmentStates = abandonmentStates.filter { bucket, _ in
      if case .peerProfile(_, let bucketProfileID) = bucket {
        return bucketProfileID != profileID
      }
      return true
    }
    taintedSessions = taintedSessions.filter { $0.profileID != profileID }
    allowedSessionOriginsBySession = allowedSessionOriginsBySession.filter {
      $0.key.profileID != profileID
    }
    advanceGeneration()
  }

  // MARK: - Helpers

  private func canPersistAlways(
    peerKey: AgentPeerKey,
    trustTier: AgentTrustTier?,
    explicitlyEligible: Bool
  ) -> Bool {
    if let trustTier {
      guard trustTier.allowsPersistentAlwaysLifetime else {
        return false
      }
      if peerKey.isVerifiedCodeIdentity {
        return trustTier == .verifiedTeamApp
      }
      if peerKey.isSharedCLIBucket || explicitlyEligible {
        return trustTier == .cliWrapper || trustTier == .verifiedTeamApp
      }
      return false
    }
    // Without an attested trust tier, never implicitly allow `.always` unless explicitly eligible.
    return explicitlyEligible
  }

  private func relevantCooldownBuckets(
    for key: PeerProfileKey,
    requestedBucket: AgentCooldownBucket?
  ) -> [AgentCooldownBucket] {
    var buckets: [AgentCooldownBucket] = []
    func appendUniqueBucket(_ bucket: AgentCooldownBucket) {
      if !buckets.contains(bucket) {
        buckets.append(bucket)
      }
    }
    if let requestedBucket {
      appendUniqueBucket(requestedBucket)
    }
    if let mapped = peerBuckets[key] {
      appendUniqueBucket(mapped)
    }
    if let associated = peerAssociatedBuckets[key] {
      for bucket in associated {
        appendUniqueBucket(bucket)
      }
    }
    appendUniqueBucket(.peerProfile(key.peerKey, profileID: key.profileID))
    return buckets
  }

  private func isAnyBucketPaused(_ buckets: [AgentCooldownBucket], profileID: UUID) -> Bool {
    buckets.contains { isSharedBucketPaused($0, profileID: profileID) }
  }

  private func activeCooldownUntil(for buckets: [AgentCooldownBucket], now: Date) -> Date? {
    var latest: Date?
    for bucket in buckets {
      if let until = cooldownUntil(for: bucket), now < until {
        latest = latest.map { max($0, until) } ?? until
      }
    }
    return latest
  }

  private func hasActiveThrottleState(for bucket: AgentCooldownBucket, profileID: UUID) -> Bool {
    if isSharedBucketPaused(bucket, profileID: profileID) {
      return true
    }
    if let denial = denialStates[bucket],
      denial.consecutiveDenials > 0 || denial.cooldownUntil != nil
    {
      return true
    }
    if let abandonment = abandonmentStates[bucket],
      abandonment.consecutiveAbandonments > 0 || abandonment.cooldownUntil != nil
    {
      return true
    }
    return false
  }

  private mutating func recordPeerBucket(
    _ bucket: AgentCooldownBucket,
    for key: PeerProfileKey,
    profileID: UUID
  ) {
    peerAssociatedBuckets[key, default: []].insert(bucket)
    if let existing = peerBuckets[key], existing != bucket,
      hasActiveThrottleState(for: existing, profileID: profileID)
    {
      // Keep the throttled primary bucket intact while recording the new association too.
      return
    }
    peerBuckets[key] = bucket
  }

  private mutating func recordAbandonment(for entry: PendingEntry, at anchorTime: Date) {
    let bucket = entry.cooldownBucket
    let nextCount = (abandonmentStates[bucket]?.consecutiveAbandonments ?? 0) + 1
    let scheduleIndex = min(nextCount - 1, Self.abandonmentCooldownSchedule.count - 1)
    let cooldownSeconds = Self.abandonmentCooldownSchedule[scheduleIndex]
    let effectiveAnchor = max(anchorTime, entry.confirmation.createdAt)
    let candidateUntil = effectiveAnchor.addingTimeInterval(cooldownSeconds)
    let mergedUntil =
      abandonmentStates[bucket]?.cooldownUntil.map { max($0, candidateUntil) }
      ?? candidateUntil
    abandonmentStates[bucket] = PeerAbandonmentState(
      consecutiveAbandonments: nextCount,
      cooldownUntil: mergedUntil
    )
  }

  private func isSharedBucketPaused(_ bucket: AgentCooldownBucket, profileID: UUID) -> Bool {
    guard case .shared(let bucketName) = bucket else { return false }
    return pausedSharedBuckets.contains(
      SharedBucketProfileKey(bucketName: bucketName, profileID: profileID)
    )
  }

  private mutating func pauseSiblingPeersSharingBucket(
    _ bucket: AgentCooldownBucket,
    on profileID: UUID,
    excluding primaryKey: PeerProfileKey,
    now: Date
  ) {
    var siblingKeys = Set<PeerProfileKey>()
    for (candidateKey, candidateBucket) in peerBuckets
    where candidateBucket == bucket && candidateKey.profileID == profileID
      && candidateKey != primaryKey
    {
      siblingKeys.insert(candidateKey)
    }
    for (candidateKey, associated) in peerAssociatedBuckets
    where associated.contains(bucket) && candidateKey.profileID == profileID
      && candidateKey != primaryKey
    {
      siblingKeys.insert(candidateKey)
    }
    for entry in pendingEntries
    where entry.cooldownBucket == bucket && entry.confirmation.profileID == profileID {
      let entryKey = PeerProfileKey(
        peerKey: entry.confirmation.peerKey,
        profileID: entry.confirmation.profileID
      )
      if entryKey != primaryKey {
        siblingKeys.insert(entryKey)
        recordPeerBucket(bucket, for: entryKey, profileID: profileID)
      }
    }

    for siblingKey in siblingKeys {
      let current = effectiveGrantState(for: siblingKey, now: now)
      switch current {
      case .revoked, .profileDisabled:
        continue
      case .approved, .unapproved:
        prePauseGrants[siblingKey] = current
      case .awaitingInitialApproval:
        prePauseGrants[siblingKey] = .unapproved
      case .paused:
        break
      }
      removePendingEntries(peerKey: siblingKey.peerKey, profileID: siblingKey.profileID)
      grants[siblingKey] = .paused(reason: .consecutiveDenials, resumeAt: nil)
    }
  }

  private mutating func advanceGeneration() {
    if generation < UInt64.max {
      generation += 1
    }
  }

  private func clampedTTL(_ ttl: TimeInterval) -> TimeInterval {
    guard ttl.isFinite else { return Self.defaultConfirmationTTLSeconds }
    return min(max(ttl, Self.minConfirmationTTLSeconds), Self.maxConfirmationTTLSeconds)
  }

  private func isValidNonEmptyHex(_ text: String) -> Bool {
    guard !text.isEmpty else { return false }
    return text.unicodeScalars.allSatisfy { scalar in
      let v = scalar.value
      return (v >= 0x30 && v <= 0x39)
        || (v >= 0x41 && v <= 0x46)
        || (v >= 0x61 && v <= 0x66)
    }
  }

  private mutating func removePendingEntries(peerKey: AgentPeerKey, profileID: UUID) {
    pendingEntries.removeAll {
      $0.confirmation.peerKey == peerKey && $0.confirmation.profileID == profileID
    }
  }

  private func effectiveGrantState(for key: PeerProfileKey, now: Date) -> AgentGrantState {
    if disabledProfiles.contains(key.profileID) {
      return .profileDisabled
    }
    guard let stored = grants[key] else {
      return .unapproved
    }
    switch stored {
    case .awaitingInitialApproval(let requestID):
      if let entry = pendingEntries.first(where: { $0.confirmation.id == requestID }),
        !entry.confirmation.isExpired(at: now)
      {
        return stored
      }
      return .unapproved

    case .paused(let reason, let resumeAt):
      if reason != .consecutiveDenials, let resumeAt, now >= resumeAt {
        return prePauseGrants[key] ?? .unapproved
      }
      return stored

    default:
      return stored
    }
  }

  private func queueCapacityError(
    for peerKey: AgentPeerKey,
    trustTier: AgentTrustTier,
    now: Date
  ) -> AgentActionDecision? {
    let activeEntries = pendingEntries.filter { !$0.confirmation.isExpired(at: now) }
    // Existing pending entry for the same peer is coalesced rather than rejected for queue cap.
    if activeEntries.contains(where: { $0.confirmation.peerKey == peerKey }) {
      return nil
    }
    if trustTier.allowsPersistentCodeIdentityTrust {
      // Verified peers can evict unverified entries at global cap; only 8 verified entries fill the queue.
      let verifiedCount = activeEntries.filter {
        $0.trustTier.allowsPersistentCodeIdentityTrust
      }.count
      if verifiedCount >= Self.globalPendingQueueCap {
        return .deny(
          code: .approvalQueueFull,
          message: "Approval queue is full (\(Self.globalPendingQueueCap) pending requests)."
        )
      }
      return nil
    }

    if activeEntries.count >= Self.globalPendingQueueCap {
      return .deny(
        code: .approvalQueueFull,
        message: "Approval queue is full (\(Self.globalPendingQueueCap) pending requests)."
      )
    }
    let unverifiedCount = activeEntries.filter {
      !$0.trustTier.allowsPersistentCodeIdentityTrust
    }.count
    if unverifiedCount >= Self.unverifiedPendingQueueCap {
      return .deny(
        code: .approvalQueueFull,
        message:
          "Unverified peer approval queue is full (\(Self.unverifiedPendingQueueCap) pending requests)."
      )
    }
    return nil
  }

  private mutating func prepareCapacityForEnqueue(trustTier: AgentTrustTier) -> AgentEnqueueResult?
  {
    if trustTier.allowsPersistentCodeIdentityTrust {
      if pendingEntries.count < Self.globalPendingQueueCap {
        return nil
      }
      // Reserve full global capacity for verified peers by evicting the oldest unverified entry.
      if let evictIndex = pendingEntries.firstIndex(where: {
        !$0.trustTier.allowsPersistentCodeIdentityTrust
      }) {
        let evicted = pendingEntries.remove(at: evictIndex)
        let evictedKey = PeerProfileKey(
          peerKey: evicted.confirmation.peerKey,
          profileID: evicted.confirmation.profileID
        )
        if evicted.isInitialApproval {
          alwaysEligiblePeers.remove(evictedKey)
          if case .awaitingInitialApproval(let pendingID) = grants[evictedKey],
            pendingID == evicted.confirmation.id
          {
            grants[evictedKey] = .unapproved
          }
        }
        return nil
      }
      return .rejected(
        code: .approvalQueueFull,
        message: "Approval queue is full (\(Self.globalPendingQueueCap) pending requests)."
      )
    }

    if pendingEntries.count >= Self.globalPendingQueueCap {
      return .rejected(
        code: .approvalQueueFull,
        message: "Approval queue is full (\(Self.globalPendingQueueCap) pending requests)."
      )
    }
    let unverifiedCount = pendingEntries.filter {
      !$0.trustTier.allowsPersistentCodeIdentityTrust
    }.count
    if unverifiedCount >= Self.unverifiedPendingQueueCap {
      return .rejected(
        code: .approvalQueueFull,
        message:
          "Unverified peer approval queue is full (\(Self.unverifiedPendingQueueCap) pending requests)."
      )
    }
    return nil
  }

  private func levelRank(_ level: AgentPermissionLevel) -> Int {
    switch level {
    case .read: return 0
    case .ask: return 1
    case .full: return 2
    }
  }
}
