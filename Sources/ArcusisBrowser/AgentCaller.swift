// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Darwin.bsm.libbsm
  import Foundation
  import ShaarAgentProtocol

  /// The process at the other end of a connection, as the system names it now.
  ///
  /// It is compared as a whole. It also holds a number that changes when a process becomes another
  /// program or its process number is used again.
  public struct AgentCallerToken: Equatable, Sendable {
    let bytes: Data

    init(_ token: audit_token_t) {
      bytes = withUnsafeBytes(of: token) { Data($0) }
    }

    /// Several processes can hold the other end. The system names the one that used it last, so
    /// this has to be read again before a request is carried out and before it is answered.
    public init(ofConnection fileDescriptor: Int32) throws {
      guard fileDescriptor >= 0 else { throw AgentPeerVerificationError.invalidFileDescriptor }
      var token = audit_token_t()
      let expectedLength = MemoryLayout<audit_token_t>.size
      var length = socklen_t(expectedLength)
      guard getsockopt(fileDescriptor, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0 else {
        throw AgentPeerVerificationError.peerTokenUnavailable(errno: errno)
      }
      guard Int(length) == expectedLength else {
        throw AgentPeerVerificationError.peerTokenSizeMismatch(
          expected: expectedLength, actual: Int(length))
      }
      self.init(token)
    }

    var auditToken: audit_token_t {
      bytes.withUnsafeBytes { $0.loadUnaligned(as: audit_token_t.self) }
    }
  }

  /// Cooldown and denial-backoff bucket for a verified peer.
  ///
  /// Non-verified peers (`.cliWrapper`, `.applePlatformBinary`, `.terminalApp`,
  /// `.interpreterOrShell`, `.adHocOrUnsigned`) share a single per-profile `.localUnverifiedBucket`
  /// so spawning fresh short-lived processes with new PIDs cannot bypass denial backoff or
  /// auto-pause limits. This bucket is strictly separate from authorization identity (`peerKey`).
  public enum AgentRateLimitBucket: Codable, Equatable, Hashable, Sendable {
    case verifiedCode(teamID: String, signingID: String, requirementHashHex: String)
    case localUnverifiedBucket
  }

  /// Verified kernel- and code-signature-backed identity of a local IPC peer.
  public struct VerifiedAgentPeer: Equatable, Sendable {
    public let peerKey: AgentPeerKey
    public let trustTier: AgentTrustTier
    public let rateLimitBucket: AgentRateLimitBucket
    public let displayName: String
    public let signingID: String?
    public let teamID: String?
    public let cdHashHex: String?
    public let executablePath: String?
    public let pid: pid_t
    public let pidVersion: Int32
    public let reportedHint: String?
    public let launcherDisplayName: String?

    public init(
      peerKey: AgentPeerKey,
      trustTier: AgentTrustTier,
      rateLimitBucket: AgentRateLimitBucket? = nil,
      displayName: String,
      signingID: String? = nil,
      teamID: String? = nil,
      cdHashHex: String? = nil,
      executablePath: String? = nil,
      pid: pid_t,
      pidVersion: Int32,
      reportedHint: String? = nil,
      launcherDisplayName: String? = nil
    ) {
      self.peerKey = peerKey
      self.trustTier = trustTier
      if let rateLimitBucket {
        self.rateLimitBucket = rateLimitBucket
      } else if trustTier == .verifiedTeamApp,
        case .verifiedCode(let team, let signing, let reqHash) = peerKey
      {
        self.rateLimitBucket = .verifiedCode(
          teamID: team, signingID: signing, requirementHashHex: reqHash)
      } else {
        self.rateLimitBucket = .localUnverifiedBucket
      }
      self.displayName = displayName
      self.signingID = signingID
      self.teamID = teamID
      self.cdHashHex = cdHashHex
      self.executablePath = executablePath
      self.pid = pid
      self.pidVersion = pidVersion
      self.reportedHint = reportedHint
      self.launcherDisplayName = launcherDisplayName
    }

    /// Persistent code-identity trust is only permitted for hardened, Apple-anchored team-signed
    /// desktop `.app` bundles without dangerous entitlements.
    public var isEligibleForPersistentTrust: Bool {
      trustTier.allowsPersistentCodeIdentityTrust && peerKey.isVerifiedCodeIdentity
    }

    /// True when this peer is an authenticated Shaar CLI wrapper bound to a dedicated shared CLI
    /// approval bucket (distinct from arbitrary interpreters, terminals, and unsigned binaries).
    public var isSharedCLIBucket: Bool {
      trustTier == .cliWrapper && AgentPeerVerifier.isSharedCLIBucketKey(peerKey)
    }

    /// True when the user may persist an `.always` grant across launches (verified desktop apps
    /// by default, or the authenticated Shaar CLI shared bucket when explicitly selected).
    public var isEligibleForAlwaysApproval: Bool {
      isEligibleForPersistentTrust || isSharedCLIBucket
    }

    /// Default approval lifetime presented to the user: `.always` for verified team-signed `.app`
    /// bundles, and `.untilQuit` for shared CLI buckets and all other local tools.
    public var defaultApprovalLifetime: AgentApprovalLifetime {
      isEligibleForPersistentTrust ? .always : .untilQuit
    }

    /// True for non-verified peers (`.cliWrapper`, `.applePlatformBinary`, `.terminalApp`,
    /// `.interpreterOrShell`, and `.adHocOrUnsigned`) that share the per-profile unverified
    /// cooldown bucket.
    public var isUnverifiedLocalCLI: Bool {
      !isEligibleForPersistentTrust
    }

    /// Deterministic per-profile cooldown key used for denial backoff and auto-pause enforcement.
    /// Never derived from PID so spawning fresh wrapper processes cannot reset cooldowns.
    ///
    /// Privacy invariant: callers must ONLY invoke `cooldownScopeKey(for:)` for profiles where AI
    /// agent control is enabled. Disabled or unknown profiles must fail closed with
    /// `.profileNotFound` before consulting or mutating per-profile cooldown state so disabled
    /// profile existence cannot be inferred via timing or cooldown side channels.
    public func cooldownScopeKey(for profileID: UUID) -> String {
      let profile = profileID.uuidString.lowercased()
      switch rateLimitBucket {
      case .verifiedCode(let team, let signing, let reqHash):
        return "verified:\(profile):\(team):\(signing):\(reqHash)"
      case .localUnverifiedBucket:
        return "unverified-local:\(profile)"
      }
    }

    /// Attaches a client-reported secondary display hint after sanitizing untrusted text.
    /// This never alters `peerKey`, `trustTier`, `rateLimitBucket`, or `displayName`.
    public func withReportedHint(_ rawHint: String?) -> VerifiedAgentPeer {
      let sanitized = AgentPeerVerifier.sanitizeOptionalHint(rawHint)
      return VerifiedAgentPeer(
        peerKey: peerKey,
        trustTier: trustTier,
        rateLimitBucket: rateLimitBucket,
        displayName: displayName,
        signingID: signingID,
        teamID: teamID,
        cdHashHex: cdHashHex,
        executablePath: executablePath,
        pid: pid,
        pidVersion: pidVersion,
        reportedHint: sanitized,
        launcherDisplayName: launcherDisplayName
      )
    }
  }

  /// Failure modes when authenticating a connected Unix domain socket peer.
  public enum AgentPeerVerificationError: Error, Equatable, Sendable {
    case invalidFileDescriptor
    case peerTokenUnavailable(errno: Int32)
    case peerTokenSizeMismatch(expected: Int, actual: Int)
    case uidMismatch(expectedEUID: uid_t, actualEUID: uid_t, expectedRUID: uid_t, actualRUID: uid_t)
    case invalidPID(pid_t)
    case codeSignatureQueryFailed(OSStatus)
    case codeSignatureInvalid(OSStatus)
    case dynamicStatusUnavailable(OSStatus)
    case dynamicStatusInvalid(UInt32)
    case peerDebugged
  }

  /// Says who a caller is. Tests replace it.
  public protocol PeerVerifierProtocol: Sendable {
    func verify(_ caller: AgentCallerToken) throws -> VerifiedAgentPeer
  }
#endif
