// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import CryptoKit
  import Darwin
  import Foundation
  import Security
  import ShaarAgentProtocol

  // Note: Package.swift must add `.linkedLibrary("bsm")` to `ArcusisBrowser`'s `linkerSettings`
  // so `audit_token_to_euid`, `audit_token_to_ruid`, `audit_token_to_pid`, and
  // `audit_token_to_pidversion` link cleanly.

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

  /// Injectable peer verification boundary so socket server tests can mock peers deterministically.
  public protocol PeerVerifierProtocol: Sendable {
    func verify(fileDescriptor: Int32) throws -> VerifiedAgentPeer
  }

  /// Pure snapshot of extracted peer metadata used to classify trust tiers deterministically.
  public struct AgentPeerCodeSignatureSnapshot: Equatable, Sendable {
    public let pid: pid_t
    public let pidVersion: Int32
    public let executablePath: String?
    public let signingID: String?
    public let teamID: String?
    public let cdHashHex: String?
    public let requirementHashHex: String?
    public let isSigned: Bool
    public let isSignatureValid: Bool
    public let isDynamicValid: Bool
    public let isDebugged: Bool
    public let isAdHoc: Bool
    public let isLinkerSigned: Bool
    public let isApplePlatformBinary: Bool
    public let hasHardenedRuntime: Bool
    public let hasAppleGenericAnchor: Bool
    public let dangerousEntitlements: Set<String>
    public let bundleDisplayName: String?
    public let bundlePackageType: String?
    public let launcherDisplayName: String?

    public init(
      pid: pid_t,
      pidVersion: Int32,
      executablePath: String? = nil,
      signingID: String? = nil,
      teamID: String? = nil,
      cdHashHex: String? = nil,
      requirementHashHex: String? = nil,
      isSigned: Bool,
      isSignatureValid: Bool,
      isDynamicValid: Bool,
      isDebugged: Bool = false,
      isAdHoc: Bool = false,
      isLinkerSigned: Bool = false,
      isApplePlatformBinary: Bool = false,
      hasHardenedRuntime: Bool = false,
      hasAppleGenericAnchor: Bool = false,
      dangerousEntitlements: Set<String> = [],
      bundleDisplayName: String? = nil,
      bundlePackageType: String? = nil,
      launcherDisplayName: String? = nil
    ) {
      self.pid = pid
      self.pidVersion = pidVersion
      self.executablePath = executablePath
      self.signingID = signingID
      self.teamID = teamID
      self.cdHashHex = cdHashHex
      self.requirementHashHex = requirementHashHex
      self.isSigned = isSigned
      self.isSignatureValid = isSignatureValid
      self.isDynamicValid = isDynamicValid
      self.isDebugged = isDebugged
      self.isAdHoc = isAdHoc
      self.isLinkerSigned = isLinkerSigned
      self.isApplePlatformBinary = isApplePlatformBinary
      self.hasHardenedRuntime = hasHardenedRuntime
      self.hasAppleGenericAnchor = hasAppleGenericAnchor
      self.dangerousEntitlements = dangerousEntitlements
      self.bundleDisplayName = bundleDisplayName
      self.bundlePackageType = bundlePackageType
      self.launcherDisplayName = launcherDisplayName
    }
  }

  /// Authenticates local Unix socket peers strictly via `LOCAL_PEERTOKEN`, BSM audit tokens,
  /// `proc_pidpath_audittoken`, and offline `Security.framework` code-signing verification.
  public struct AgentPeerVerifier: PeerVerifierProtocol, Sendable {
    public static let cliWrapperSigningID = "com.arcusis.browser.cli"
    public static let previewCLIWrapperSigningID = "com.arcusis.browser.engine-preview.cli"
    public static let cliWrapperSigningIDs: Set<String> = [
      cliWrapperSigningID,
      previewCLIWrapperSigningID,
    ]
    public static let cliWrapperExecutableSuffix = "/Contents/MacOS/shaar"
    public static let fallbackDisplayName = "Local CLI / Terminal"

    /// Dedicated shared bucket UUID for authenticated stable Shaar CLI wrapper processes.
    /// Never assigned to interpreters, terminals, platform binaries, or arbitrary unsigned tools.
    public static let sharedCLIBucketID = UUID(
      uuidString: "00000000-0000-4000-8000-000000000001")!
    /// Dedicated shared bucket UUID for authenticated preview Shaar CLI wrapper processes.
    public static let previewCLIBucketID = UUID(
      uuidString: "00000000-0000-4000-8000-000000000002")!
    public static let sharedCLIBucketIDs: Set<UUID> = [
      sharedCLIBucketID,
      previewCLIBucketID,
    ]

    public static let maxAncestorHops = 8
    public static let maxDisplayNameBytes = 80
    public static let maxReportedHintBytes = 120

    // Kernel code-signing status bits from <Security/CSCommon.h> and <kern/cs_blobs.h>.
    private static let csAdHocFlag: UInt32 = 0x0000_0002
    private static let csGetTaskAllowFlag: UInt32 = 0x0000_0004
    private static let csRuntimeFlag: UInt32 = 0x0001_0000
    private static let csLinkerSignedFlag: UInt32 = 0x0002_0000
    private static let csPlatformBinaryFlag: UInt32 = 0x0400_0000

    public static let dangerousEntitlementKeys: Set<String> = [
      "com.apple.security.get-task-allow",
      "com.apple.security.cs.allow-dyld-environment-variables",
      "com.apple.security.cs.disable-library-validation",
      "com.apple.security.cs.debugger",
      "com.apple.security.cs.disable-executable-page-protection",
      "com.apple.security.cs.allow-unsigned-executable-memory",
    ]

    public static let interpreterAndShellNames: Set<String> = [
      "sh", "bash", "zsh", "dash", "fish", "csh", "tcsh", "ksh", "pwsh", "env",
      "python", "node", "bun", "deno", "ruby", "perl", "java", "jshell",
      "tclsh", "expect", "awk", "gawk", "mawk", "nawk", "lua", "luajit", "php",
      "osascript", "swift", "curl", "nc", "socat",
    ]

    private static let versionedInterpreterPrefixes: [String] = [
      "python", "ruby", "perl", "php", "lua", "node", "bun", "deno",
      "tclsh", "pwsh", "bash", "zsh", "ksh", "csh", "tcsh", "fish",
      "awk", "gawk", "java", "jshell", "swift",
    ]

    public static let interpreterSigningIDs: Set<String> = [
      "com.apple.sh",
      "com.apple.bash",
      "com.apple.zsh",
      "com.apple.dash",
      "com.apple.csh",
      "com.apple.tcsh",
      "com.apple.ksh",
      "com.apple.env",
      "com.apple.osascript",
      "com.apple.curl",
      "com.apple.nc",
      "com.apple.ruby",
      "com.apple.perl",
      "com.apple.python3",
      "com.apple.tclsh",
      "com.apple.expect",
      "com.apple.awk",
      "com.apple.php",
      "com.apple.swift",
      "com.apple.java",
      "com.apple.jshell",
      "org.python.python",
      "org.python.python3",
      "org.nodejs.node",
      "com.microsoft.powershell",
    ]

    public static let terminalSigningIDs: Set<String> = [
      "com.apple.Terminal",
      "com.googlecode.iterm2",
      "dev.warp.Warp-Stable",
      "dev.warp.Warp-Preview",
      "com.mitchellh.ghostty",
      "net.kovidgoyal.kitty",
      "org.alacritty",
      "io.alacritty",
      "com.github.wez.wezterm",
      "co.zeit.hyper",
      "org.tabby",
      "com.raphaelamorim.rio",
      "com.waveterm.app",
      "com.cmuxterm.app",
      "com.termius-dmg.mac",
    ]

    private static let intermediateShellNames: Set<String> = [
      "sh", "bash", "zsh", "dash", "fish", "csh", "tcsh", "ksh", "pwsh", "env", "login",
    ]

    /// Team ID expected for authenticated Shaar CLI wrapper binaries. Defaults to the running
    /// host process's own Team ID when signed, preventing third-party Developer IDs from claiming
    /// `com.arcusis.browser.cli` to enter the shared CLI bucket.
    public let expectedCLITeamID: String?

    /// Release channel used to pin the shared CLI bucket strictly to this channel's CLI signing ID.
    public let channel: AgentReleaseChannel

    /// Canonical `.app` bundle path of the running host process, used strictly to recognize the
    /// exact sibling `<ownBundle>/Contents/MacOS/shaar` binary in unsigned/ad-hoc local dev builds.
    public let ownBundlePath: String?

    /// Process-ephemeral key assigned to this verifier instance's local ad-hoc dev sibling CLI
    /// (`<ownBundle>/Contents/MacOS/shaar` when `expectedCLITeamID == nil`). Stable across CLI
    /// invocations within one host launch so `.untilQuit` approvals work in local dev builds,
    /// while never equal to `sharedCLIBucketID`/`previewCLIBucketID` so `.always` stays forbidden.
    private let adHocDevSiblingKey = UUID()

    public init(
      expectedCLITeamID: String? = AgentPeerVerifier.currentProcessTeamID(),
      channel: AgentReleaseChannel = AgentPeerVerifier.currentProcessChannel(),
      ownBundlePath: String? = AgentPeerVerifier.currentProcessBundlePath()
    ) {
      self.expectedCLITeamID = expectedCLITeamID
      self.channel = channel
      self.ownBundlePath = ownBundlePath
    }

    /// Returns the CLI signing identifier pinned to `channel`.
    public static func expectedCLISigningID(for channel: AgentReleaseChannel) -> String {
      switch channel {
      case .stable:
        return cliWrapperSigningID
      case .preview:
        return previewCLIWrapperSigningID
      }
    }

    /// Returns the shared CLI bucket UUID pinned to `channel`.
    public static func cliBucketID(for channel: AgentReleaseChannel) -> UUID {
      switch channel {
      case .stable:
        return sharedCLIBucketID
      case .preview:
        return previewCLIBucketID
      }
    }

    /// Returns the release channel for the current host process.
    public static func currentProcessChannel() -> AgentReleaseChannel {
      ProductIdentity.isEnginePreviewBundle ? .preview : .stable
    }

    /// Returns the current host `.app` bundle path when running from an app bundle, or `nil`.
    public static func currentProcessBundlePath() -> String? {
      let bundleURL = Bundle.main.bundleURL
      guard bundleURL.pathExtension.lowercased() == "app" else { return nil }
      return bundleURL.standardizedFileURL.path
    }

    /// Returns `true` when `peerKey` is one of the dedicated Shaar CLI shared bucket keys.
    public static func isSharedCLIBucketKey(_ peerKey: AgentPeerKey) -> Bool {
      if case .pairedGrant(let grantID) = peerKey {
        return sharedCLIBucketIDs.contains(grantID)
      }
      return false
    }

    /// Verifies a connected Unix socket descriptor. Fails closed on any missing or invalid
    /// audit token, UID mismatch, tampered code signature, invalid dynamic status, or debugger.
    public func verify(fileDescriptor: Int32) throws -> VerifiedAgentPeer {
      guard fileDescriptor >= 0 else {
        throw AgentPeerVerificationError.invalidFileDescriptor
      }

      // Retrieve the kernel-minted audit token strictly via LOCAL_PEERTOKEN.
      // Never fall back to LOCAL_PEERPID or LOCAL_PEERCRED.
      var token = audit_token_t()
      let expectedLength = MemoryLayout<audit_token_t>.size
      var tokenLength = socklen_t(expectedLength)
      let (optResult, optErrno): (Int32, Int32) = withUnsafeMutablePointer(to: &token) { pointer in
        let rc = getsockopt(fileDescriptor, SOL_LOCAL, LOCAL_PEERTOKEN, pointer, &tokenLength)
        return (rc, errno)
      }
      guard optResult == 0 else {
        throw AgentPeerVerificationError.peerTokenUnavailable(errno: optErrno)
      }
      guard Int(tokenLength) == expectedLength else {
        throw AgentPeerVerificationError.peerTokenSizeMismatch(
          expected: expectedLength, actual: Int(tokenLength))
      }

      let euid = audit_token_to_euid(token)
      let ruid = audit_token_to_ruid(token)
      let pid = audit_token_to_pid(token)
      let pidVersion = audit_token_to_pidversion(token)

      let expectedEUID = geteuid()
      let expectedRUID = getuid()
      guard euid == expectedEUID && ruid == expectedRUID else {
        throw AgentPeerVerificationError.uidMismatch(
          expectedEUID: expectedEUID,
          actualEUID: euid,
          expectedRUID: expectedRUID,
          actualRUID: ruid
        )
      }
      guard pid > 0 else {
        throw AgentPeerVerificationError.invalidPID(pid)
      }

      let executablePath = Self.executablePath(for: token)
      let snapshot = try Self.inspectCodeSignature(
        token: token,
        pid: pid,
        pidVersion: pidVersion,
        expectedEUID: expectedEUID,
        expectedRUID: expectedRUID,
        executablePath: executablePath,
        ownBundlePath: ownBundlePath
      )
      return classify(snapshot)
    }

    /// Classifies a verified signature snapshot using this verifier instance's channel, expected
    /// CLI team ID, own bundle path, and per-launch ephemeral `adHocDevSiblingKey`.
    public func classify(
      _ snapshot: AgentPeerCodeSignatureSnapshot,
      reportedHint: String? = nil
    ) -> VerifiedAgentPeer {
      Self.classify(
        snapshot,
        expectedCLITeamID: expectedCLITeamID,
        channel: channel,
        ownBundlePath: ownBundlePath,
        reportedHint: reportedHint,
        adHocDevSiblingKey: adHocDevSiblingKey
      )
    }

    /// Pure classification logic mapping a verified signature snapshot to a `VerifiedAgentPeer`.
    ///
    /// Authorization identities (`peerKey`) are strictly isolated across trust tiers:
    /// - `.verifiedTeamApp` receives `.verifiedCode(teamID:signingID:requirementHashHex:)`
    /// - Authenticated Shaar CLI wrappers matching this host's `channel` and `expectedCLITeamID`
    ///   receive their channel's dedicated shared CLI bucket
    /// - Local ad-hoc dev sibling `<ownBundle>/Contents/MacOS/shaar` (when `expectedCLITeamID == nil`)
    ///   receives `.cliWrapper` with the verifier's per-launch ephemeral `adHocDevSiblingKey`
    ///   (never equal to `sharedCLIBucketID`/`previewCLIBucketID`, so `.always` stays forbidden)
    /// - Foreign-team impostors, cross-channel CLI binaries, and arbitrary path lookalikes NEVER
    ///   receive `.cliWrapper`, `"Shaar CLI"`, or `.verifiedTeamApp`; impostors claiming Shaar's
    ///   CLI signing ID fall directly to `.adHocOrUnsigned`
    /// - Every other unverified peer (`.applePlatformBinary`, `.interpreterOrShell`,
    ///   `.terminalApp`, `.adHocOrUnsigned`) receives a unique ephemeral `.pairedGrant(grantID: UUID())`
    ///   so approving one peer or tier NEVER silently grants ambient access to unrelated local processes.
    ///
    /// All non-verified tiers share `rateLimitBucket = .localUnverifiedBucket` so spawning new
    /// short-lived processes cannot bypass per-profile denial backoff or auto-pause limits.
    public static func classify(
      _ snapshot: AgentPeerCodeSignatureSnapshot,
      expectedCLITeamID: String? = nil,
      channel: AgentReleaseChannel = .stable,
      ownBundlePath: String? = nil,
      reportedHint: String? = nil,
      adHocDevSiblingKey: UUID = UUID()
    ) -> VerifiedAgentPeer {
      let sanitizedHint = sanitizeOptionalHint(reportedHint)
      let sanitizedLauncher = sanitizeOptionalDisplayName(snapshot.launcherDisplayName)
      let sanitizedBundleName = sanitizeOptionalDisplayName(snapshot.bundleDisplayName)
      let rawBasename = snapshot.executablePath.map {
        URL(fileURLWithPath: $0).lastPathComponent
      }
      let sanitizedBasename = sanitizeOptionalDisplayName(rawBasename)

      // 1. Shaar's own `shaar` CLI wrapper: never eligible for persistent code-identity trust.
      // Only cryptographically authenticated Shaar CLI binaries pinned to this host's `channel`
      // and `expectedCLITeamID` enter the dedicated shared CLI bucket. For local unsigned/ad-hoc
      // dev builds (`expectedCLITeamID == nil`), only the exact sibling `<ownBundle>/Contents/MacOS/shaar`
      // is labeled `"Shaar CLI"` (with an ephemeral, non-shared key). Foreign-team impostors or
      // cross-channel binaries claiming Shaar's CLI signing ID fall directly to `.adHocOrUnsigned`
      // (never `.cliWrapper` and never `.verifiedTeamApp`).
      let claimsAnyCLISigningID =
        snapshot.signingID.map { cliWrapperSigningIDs.contains($0) } ?? false
      let expectedSigningID = expectedCLISigningID(for: channel)
      let claimsChannelCLISigningID = snapshot.signingID == expectedSigningID
      let hasExpectedTeam = expectedCLITeamID.map { !$0.isEmpty } ?? false
      let teamMatchesExpected = hasExpectedTeam && snapshot.teamID == expectedCLITeamID

      let isAuthenticatedCLI =
        claimsChannelCLISigningID
        && snapshot.isSigned
        && snapshot.isSignatureValid
        && snapshot.isDynamicValid
        && !snapshot.isDebugged
        && !snapshot.isAdHoc
        && !snapshot.isLinkerSigned
        && snapshot.hasHardenedRuntime
        && snapshot.hasAppleGenericAnchor
        && snapshot.dangerousEntitlements.isEmpty
        && (snapshot.teamID.map { !$0.isEmpty } ?? false)
        && teamMatchesExpected

      if isAuthenticatedCLI {
        return VerifiedAgentPeer(
          peerKey: .pairedGrant(grantID: cliBucketID(for: channel)),
          trustTier: .cliWrapper,
          rateLimitBucket: .localUnverifiedBucket,
          displayName: "Shaar CLI",
          signingID: snapshot.signingID,
          teamID: snapshot.teamID,
          cdHashHex: snapshot.cdHashHex,
          executablePath: snapshot.executablePath,
          pid: snapshot.pid,
          pidVersion: snapshot.pidVersion,
          reportedHint: sanitizedHint,
          launcherDisplayName: sanitizedLauncher
        )
      }

      let isLocalAdHocDevSibling =
        !hasExpectedTeam
        && !snapshot.isDebugged
        && (!snapshot.isSigned || snapshot.isAdHoc || snapshot.teamID == nil)
        && isLocalDevSiblingCLI(
          executablePath: snapshot.executablePath, ownBundlePath: ownBundlePath)

      if isLocalAdHocDevSibling {
        let ephemeralSiblingKey =
          sharedCLIBucketIDs.contains(adHocDevSiblingKey) ? UUID() : adHocDevSiblingKey
        return VerifiedAgentPeer(
          peerKey: .pairedGrant(grantID: ephemeralSiblingKey),
          trustTier: .cliWrapper,
          rateLimitBucket: .localUnverifiedBucket,
          displayName: "Shaar CLI",
          signingID: snapshot.signingID,
          teamID: snapshot.teamID,
          cdHashHex: snapshot.cdHashHex,
          executablePath: snapshot.executablePath,
          pid: snapshot.pid,
          pidVersion: snapshot.pidVersion,
          reportedHint: sanitizedHint,
          launcherDisplayName: sanitizedLauncher
        )
      }

      if claimsAnyCLISigningID {
        return VerifiedAgentPeer(
          peerKey: .pairedGrant(grantID: UUID()),
          trustTier: .adHocOrUnsigned,
          rateLimitBucket: .localUnverifiedBucket,
          displayName: sanitizedBasename ?? fallbackDisplayName,
          signingID: snapshot.signingID,
          teamID: snapshot.teamID,
          cdHashHex: snapshot.cdHashHex,
          executablePath: snapshot.executablePath,
          pid: snapshot.pid,
          pidVersion: snapshot.pidVersion,
          reportedHint: sanitizedHint,
          launcherDisplayName: sanitizedLauncher
        )
      }

      // 2. Shells, interpreters, and script runtimes: isolated ephemeral key + shared cooldown.
      if isInterpreterOrShell(
        signingID: snapshot.signingID, executableBasename: rawBasename)
      {
        return VerifiedAgentPeer(
          peerKey: .pairedGrant(grantID: UUID()),
          trustTier: .interpreterOrShell,
          rateLimitBucket: .localUnverifiedBucket,
          displayName: sanitizedBasename ?? fallbackDisplayName,
          signingID: snapshot.signingID,
          teamID: snapshot.teamID,
          cdHashHex: snapshot.cdHashHex,
          executablePath: snapshot.executablePath,
          pid: snapshot.pid,
          pidVersion: snapshot.pidVersion,
          reportedHint: sanitizedHint,
          launcherDisplayName: sanitizedLauncher
        )
      }

      // 3. Terminal emulators: isolated ephemeral key + shared cooldown because arbitrary scripts
      // run inside them.
      if isTerminalApp(signingID: snapshot.signingID) {
        return VerifiedAgentPeer(
          peerKey: .pairedGrant(grantID: UUID()),
          trustTier: .terminalApp,
          rateLimitBucket: .localUnverifiedBucket,
          displayName: sanitizedBundleName ?? sanitizedBasename ?? fallbackDisplayName,
          signingID: snapshot.signingID,
          teamID: snapshot.teamID,
          cdHashHex: snapshot.cdHashHex,
          executablePath: snapshot.executablePath,
          pid: snapshot.pid,
          pidVersion: snapshot.pidVersion,
          reportedHint: sanitizedHint,
          launcherDisplayName: sanitizedLauncher
        )
      }

      // 4. Apple platform binaries: isolated ephemeral key + shared cooldown; never treated as
      // third-party verified desktop apps.
      if snapshot.isApplePlatformBinary {
        return VerifiedAgentPeer(
          peerKey: .pairedGrant(grantID: UUID()),
          trustTier: .applePlatformBinary,
          rateLimitBucket: .localUnverifiedBucket,
          displayName: sanitizedBundleName ?? sanitizedBasename ?? fallbackDisplayName,
          signingID: snapshot.signingID,
          teamID: snapshot.teamID,
          cdHashHex: snapshot.cdHashHex,
          executablePath: snapshot.executablePath,
          pid: snapshot.pid,
          pidVersion: snapshot.pidVersion,
          reportedHint: sanitizedHint,
          launcherDisplayName: sanitizedLauncher
        )
      }

      // 5. Hardened, non-ad-hoc, non-linker-signed, Apple-anchored team-signed desktop `.app`
      // bundles (`CFBundlePackageType == "APPL"` and `.app/Contents/MacOS/` executable path)
      // without dangerous entitlements.
      if snapshot.isSigned,
        snapshot.isSignatureValid,
        snapshot.isDynamicValid,
        !snapshot.isDebugged,
        !snapshot.isAdHoc,
        !snapshot.isLinkerSigned,
        snapshot.hasHardenedRuntime,
        snapshot.hasAppleGenericAnchor,
        snapshot.dangerousEntitlements.isEmpty,
        snapshot.bundlePackageType == "APPL",
        isAppBundleExecutablePath(snapshot.executablePath),
        let teamID = snapshot.teamID, !teamID.isEmpty,
        let signingID = snapshot.signingID, !signingID.isEmpty,
        let requirementHashHex = snapshot.requirementHashHex, !requirementHashHex.isEmpty
      {
        let verifiedKey = AgentPeerKey.verifiedCode(
          teamID: teamID,
          signingID: signingID,
          requirementHashHex: requirementHashHex
        )
        let display =
          sanitizedBundleName ?? sanitizedBasename ?? sanitizeOptionalDisplayName(signingID)
          ?? fallbackDisplayName
        return VerifiedAgentPeer(
          peerKey: verifiedKey,
          trustTier: .verifiedTeamApp,
          rateLimitBucket: .verifiedCode(
            teamID: teamID, signingID: signingID, requirementHashHex: requirementHashHex),
          displayName: display,
          signingID: signingID,
          teamID: teamID,
          cdHashHex: snapshot.cdHashHex,
          executablePath: snapshot.executablePath,
          pid: snapshot.pid,
          pidVersion: snapshot.pidVersion,
          reportedHint: sanitizedHint,
          launcherDisplayName: sanitizedLauncher
        )
      }

      // 6. Ad-hoc, linker-signed, unsigned, non-bundle, non-hardened, or dangerously entitled
      // binaries: isolated ephemeral key + shared unverified cooldown bucket.
      return VerifiedAgentPeer(
        peerKey: .pairedGrant(grantID: UUID()),
        trustTier: .adHocOrUnsigned,
        rateLimitBucket: .localUnverifiedBucket,
        displayName: sanitizedBasename ?? fallbackDisplayName,
        signingID: snapshot.signingID,
        teamID: snapshot.teamID,
        cdHashHex: snapshot.cdHashHex,
        executablePath: snapshot.executablePath,
        pid: snapshot.pid,
        pidVersion: snapshot.pidVersion,
        reportedHint: sanitizedHint,
        launcherDisplayName: sanitizedLauncher
      )
    }

    static func isLocalDevSiblingCLI(executablePath: String?, ownBundlePath: String?) -> Bool {
      guard let executablePath, !executablePath.isEmpty,
        let ownBundlePath, !ownBundlePath.isEmpty
      else {
        return false
      }
      let normalizedBundle = URL(fileURLWithPath: ownBundlePath).standardizedFileURL.path
      guard normalizedBundle.lowercased().hasSuffix(".app") else { return false }
      let normalizedExec = URL(fileURLWithPath: executablePath).standardizedFileURL.path
      let expectedSibling = normalizedBundle + cliWrapperExecutableSuffix
      return normalizedExec == expectedSibling
    }

    static func isCLIWrapperCandidate(
      signingID: String?,
      executablePath: String?,
      ownBundlePath: String?
    ) -> Bool {
      if let signingID, cliWrapperSigningIDs.contains(signingID) { return true }
      return isLocalDevSiblingCLI(executablePath: executablePath, ownBundlePath: ownBundlePath)
    }

    static func isAppBundleExecutablePath(_ path: String?) -> Bool {
      guard let path, !path.isEmpty else { return false }
      guard let range = path.range(of: ".app/Contents/MacOS/") else { return false }
      let prefix = path[..<range.lowerBound]
      let suffix = path[range.upperBound...]
      return !prefix.isEmpty && !suffix.isEmpty && !suffix.contains("/")
        && suffix != "." && suffix != ".."
    }

    static func isInterpreterOrShell(signingID: String?, executableBasename: String?) -> Bool {
      if let signingID, interpreterSigningIDs.contains(signingID) {
        return true
      }
      guard let basename = executableBasename?.lowercased(), !basename.isEmpty else {
        return false
      }
      if interpreterAndShellNames.contains(basename) {
        return true
      }
      if matchesVersionedInterpreterName(basename) {
        return true
      }
      return false
    }

    private static func matchesVersionedInterpreterName(_ basename: String) -> Bool {
      for prefix in versionedInterpreterPrefixes {
        guard basename.hasPrefix(prefix), basename.count > prefix.count else { continue }
        var suffix = basename.dropFirst(prefix.count)
        if suffix.first == "-" || suffix.first == "." {
          suffix = suffix.dropFirst()
        }
        guard let first = suffix.first, first.isASCII, first.isNumber else { continue }
        if suffix.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }) {
          return true
        }
      }
      return false
    }

    static func isTerminalApp(signingID: String?) -> Bool {
      guard let signingID, !signingID.isEmpty else { return false }
      return terminalSigningIDs.contains(signingID)
    }

    static func sanitizeOptionalHint(_ raw: String?) -> String? {
      guard let raw else { return nil }
      let cleaned = AgentStringSanitizer.sanitizeIdentifier(
        raw, maxUTF8Bytes: maxReportedHintBytes)
      return cleaned.isEmpty ? nil : cleaned
    }

    static func sanitizeOptionalDisplayName(_ raw: String?) -> String? {
      guard let raw else { return nil }
      let cleaned = AgentStringSanitizer.sanitizeLabel(raw, maxUTF8Bytes: maxDisplayNameBytes)
      return cleaned.isEmpty ? nil : cleaned
    }

    /// Reads the current host process's Team ID from its own code signature, or `nil` when
    /// running unsigned (for example, in local unit tests).
    public static func currentProcessTeamID() -> String? {
      var selfCode: SecCode?
      guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let selfCode else { return nil }
      var staticCode: SecStaticCode?
      guard SecCodeCopyStaticCode(selfCode, [], &staticCode) == errSecSuccess, let staticCode else {
        return nil
      }
      var infoCF: CFDictionary?
      guard
        SecCodeCopySigningInformation(
          staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF) == errSecSuccess,
        let info = infoCF as? [String: Any],
        let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String,
        !teamID.isEmpty
      else {
        return nil
      }
      return teamID
    }

    // MARK: - Live macOS Inspection

    private static func executablePath(for token: audit_token_t) -> String? {
      var tokenCopy = token
      var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
      let length = buffer.withUnsafeMutableBytes { rawBuffer -> Int32 in
        guard let base = rawBuffer.baseAddress else { return 0 }
        return proc_pidpath_audittoken(&tokenCopy, base, UInt32(rawBuffer.count))
      }
      guard length > 0 else { return nil }
      let clamped = min(Int(length), buffer.count)
      return String(decoding: buffer[..<clamped], as: UTF8.self)
    }

    private static func inspectCodeSignature(
      token: audit_token_t,
      pid: pid_t,
      pidVersion: Int32,
      expectedEUID: uid_t,
      expectedRUID: uid_t,
      executablePath: String?,
      ownBundlePath: String?
    ) throws -> AgentPeerCodeSignatureSnapshot {
      // Reject actively traced/debugged processes (including unsigned ones) via kernel flags.
      if isProcessTraced(pid: pid) {
        throw AgentPeerVerificationError.peerDebugged
      }

      let tokenData = withUnsafeBytes(of: token) { Data($0) }
      let attributes: [CFString: Any] = [kSecGuestAttributeAudit: tokenData]

      var guestCode: SecCode?
      let guestStatus = SecCodeCopyGuestWithAttributes(
        nil, attributes as CFDictionary, [], &guestCode)
      guard guestStatus == errSecSuccess, let guestCode else {
        throw AgentPeerVerificationError.codeSignatureQueryFailed(guestStatus)
      }

      // Check `anchor apple generic` FIRST (strictly offline: no network OCSP/CRL fetches).
      var hasAppleGenericAnchor = false
      let anchorRequirement = makeAppleGenericAnchorRequirement()
      let validityStatus: OSStatus
      if let anchorRequirement {
        let anchorStatus = SecCodeCheckValidity(guestCode, [.noNetworkAccess], anchorRequirement)
        if anchorStatus == errSecSuccess {
          hasAppleGenericAnchor = true
          validityStatus = errSecSuccess
        } else if anchorStatus == errSecCSReqFailed {
          validityStatus = SecCodeCheckValidity(guestCode, [.noNetworkAccess], nil)
        } else {
          validityStatus = anchorStatus
        }
      } else {
        validityStatus = SecCodeCheckValidity(guestCode, [.noNetworkAccess], nil)
      }

      if validityStatus == errSecCSUnsigned {
        if let dynamicStatus = try? readDynamicStatus(of: guestCode),
          dynamicStatus.contains(.debugged)
        {
          throw AgentPeerVerificationError.peerDebugged
        }
        let launcherName =
          isCLIWrapperCandidate(
            signingID: nil, executablePath: executablePath, ownBundlePath: ownBundlePath)
          ? resolveLauncherDisplayName(
            startingAt: pid, expectedEUID: expectedEUID, expectedRUID: expectedRUID)
          : nil
        return AgentPeerCodeSignatureSnapshot(
          pid: pid,
          pidVersion: pidVersion,
          executablePath: executablePath,
          isSigned: false,
          isSignatureValid: false,
          isDynamicValid: false,
          isDebugged: false,
          isAdHoc: true,
          isLinkerSigned: false,
          isApplePlatformBinary: false,
          hasHardenedRuntime: false,
          hasAppleGenericAnchor: false,
          launcherDisplayName: launcherName
        )
      }
      guard validityStatus == errSecSuccess else {
        throw AgentPeerVerificationError.codeSignatureInvalid(validityStatus)
      }

      // Dynamic status must be checked on the live SecCode (not SecStaticCode).
      let dynamicStatus = try readDynamicStatus(of: guestCode)
      if dynamicStatus.contains(.debugged) {
        throw AgentPeerVerificationError.peerDebugged
      }
      guard dynamicStatus.contains(.valid) else {
        throw AgentPeerVerificationError.dynamicStatusInvalid(dynamicStatus.rawValue)
      }

      let liveRaw = dynamicStatus.rawValue
      let liveHasRuntime = (liveRaw & csRuntimeFlag) != 0
      let liveHasGetTaskAllow = (liveRaw & csGetTaskAllowFlag) != 0
      let liveIsAdHoc = (liveRaw & csAdHocFlag) != 0
      let liveIsLinkerSigned = (liveRaw & csLinkerSignedFlag) != 0
      let isApplePlatformBinary = (liveRaw & csPlatformBinaryFlag) != 0

      var staticCode: SecStaticCode?
      let staticStatus = SecCodeCopyStaticCode(guestCode, [], &staticCode)
      guard staticStatus == errSecSuccess, let staticCode else {
        throw AgentPeerVerificationError.codeSignatureQueryFailed(staticStatus)
      }

      var infoCF: CFDictionary?
      let infoFlags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation)
      let infoStatus = SecCodeCopySigningInformation(staticCode, infoFlags, &infoCF)
      guard infoStatus == errSecSuccess, let info = infoCF as? [String: Any] else {
        throw AgentPeerVerificationError.codeSignatureQueryFailed(infoStatus)
      }

      let signingID = info[kSecCodeInfoIdentifier as String] as? String
      let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String
      let cdHashHex = (info[kSecCodeInfoUnique as String] as? Data).map(hexEncode)
      let requirementHashHex = extractRequirementHashHex(from: info)

      let flagsRaw = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
      let signatureFlags = SecCodeSignatureFlags(rawValue: flagsRaw)
      let isAdHoc = signatureFlags.contains(.adhoc) || liveIsAdHoc
      let isLinkerSigned = ((flagsRaw & csLinkerSignedFlag) != 0) || liveIsLinkerSigned
      // Require BOTH static CS_RUNTIME and live process CS_RUNTIME flags.
      let hasHardenedRuntime = signatureFlags.contains(.runtime) && liveHasRuntime
      let effectiveAppleGenericAnchor = hasAppleGenericAnchor && !isAdHoc && !isLinkerSigned

      var dangerous = Set<String>()
      if liveHasGetTaskAllow {
        dangerous.insert("com.apple.security.get-task-allow")
      }
      if let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any] {
        for key in dangerousEntitlementKeys {
          if let value = entitlements[key], isTruthyEntitlement(value) {
            dangerous.insert(key)
          }
        }
      } else if info[kSecCodeInfoEntitlements as String] != nil {
        // Entitlements blob exists but could not be decoded as a dictionary; refuse persistent trust.
        dangerous.insert("unparsed-entitlements")
      }

      let plist = info[kSecCodeInfoPList as String] as? [String: Any]
      let bundleDisplayName =
        (plist?["CFBundleDisplayName"] as? String) ?? (plist?["CFBundleName"] as? String)
      let bundlePackageType = plist?["CFBundlePackageType"] as? String

      let launcherDisplayName =
        isCLIWrapperCandidate(
          signingID: signingID, executablePath: executablePath, ownBundlePath: ownBundlePath)
        ? resolveLauncherDisplayName(
          startingAt: pid, expectedEUID: expectedEUID, expectedRUID: expectedRUID)
        : nil

      return AgentPeerCodeSignatureSnapshot(
        pid: pid,
        pidVersion: pidVersion,
        executablePath: executablePath,
        signingID: signingID,
        teamID: teamID,
        cdHashHex: cdHashHex,
        requirementHashHex: requirementHashHex,
        isSigned: signingID != nil,
        isSignatureValid: true,
        isDynamicValid: true,
        isDebugged: false,
        isAdHoc: isAdHoc,
        isLinkerSigned: isLinkerSigned,
        isApplePlatformBinary: isApplePlatformBinary,
        hasHardenedRuntime: hasHardenedRuntime,
        hasAppleGenericAnchor: effectiveAppleGenericAnchor,
        dangerousEntitlements: dangerous,
        bundleDisplayName: bundleDisplayName,
        bundlePackageType: bundlePackageType,
        launcherDisplayName: launcherDisplayName
      )
    }

    private static func readDynamicStatus(of code: SecCode) throws -> SecCodeStatus {
      var dynamicCF: CFDictionary?
      // Per Security/SecCode.h, kSecCSDynamicInformation requires passing the running SecCode
      // handle through SecCodeCopySigningInformation.
      let status = SecCodeCopySigningInformation(
        unsafeBitCast(code, to: SecStaticCode.self),
        SecCSFlags(rawValue: kSecCSDynamicInformation),
        &dynamicCF
      )
      guard status == errSecSuccess,
        let info = dynamicCF as? [String: Any],
        let statusRaw = (info[kSecCodeInfoStatus as String] as? NSNumber)?.uint32Value
      else {
        throw AgentPeerVerificationError.dynamicStatusUnavailable(status)
      }
      return SecCodeStatus(rawValue: statusRaw)
    }

    private static func makeAppleGenericAnchorRequirement() -> SecRequirement? {
      var requirement: SecRequirement?
      let status = SecRequirementCreateWithString(
        "anchor apple generic" as CFString, [], &requirement)
      guard status == errSecSuccess else { return nil }
      return requirement
    }

    private static func extractRequirementHashHex(from info: [String: Any]) -> String? {
      if let rawRequirement = info[kSecCodeInfoDesignatedRequirement as String],
        CFGetTypeID(rawRequirement as CFTypeRef) == SecRequirementGetTypeID()
      {
        let requirement = unsafeBitCast(rawRequirement as CFTypeRef, to: SecRequirement.self)
        var dataCF: CFData?
        if SecRequirementCopyData(requirement, [], &dataCF) == errSecSuccess,
          let data = dataCF as Data?, !data.isEmpty
        {
          return sha256Hex(data)
        }
      }
      if let text = info[kSecCodeInfoRequirements as String] as? String, !text.isEmpty {
        return sha256Hex(Data(text.utf8))
      }
      return nil
    }

    private static func isTruthyEntitlement(_ value: Any) -> Bool {
      if let boolValue = value as? Bool { return boolValue }
      if let numberValue = value as? NSNumber { return numberValue.boolValue }
      return true
    }

    /// Returns `true` if the kernel reports the process is currently traced/debugged.
    private static func isProcessTraced(pid: pid_t) -> Bool {
      if let bsdInfo = readBSDInfo(pid: pid) {
        if (bsdInfo.pbi_flags & UInt32(PROC_FLAG_TRACED)) != 0 {
          return true
        }
      }
      var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
      var procInfo = kinfo_proc()
      var size = MemoryLayout<kinfo_proc>.size
      let rc = mib.withUnsafeMutableBufferPointer { mibPtr in
        Darwin.sysctl(mibPtr.baseAddress, UInt32(mibPtr.count), &procInfo, &size, nil, 0)
      }
      guard rc == 0, size == MemoryLayout<kinfo_proc>.size else { return false }
      return (procInfo.kp_proc.p_flag & P_TRACED) != 0
    }

    /// Walks process ancestry purely for informational launcher display context on `.cliWrapper`.
    /// This value is NEVER used as an authorization primitive or peer identity key.
    private static func resolveLauncherDisplayName(
      startingAt childPID: pid_t,
      expectedEUID: uid_t,
      expectedRUID: uid_t
    ) -> String? {
      guard var childInfo = readBSDInfo(pid: childPID),
        childInfo.pbi_uid == expectedEUID,
        childInfo.pbi_ruid == expectedRUID
      else {
        return nil
      }
      var currentPID = childPID
      var visited: Set<pid_t> = [childPID]
      var firstParentBasename: String?

      for _ in 0..<maxAncestorHops {
        let parentPID = pid_t(childInfo.pbi_ppid)
        guard parentPID > 1, parentPID != currentPID, !visited.contains(parentPID) else {
          break
        }
        guard let parentInfo = readBSDInfo(pid: parentPID) else { break }

        // Require same-user ownership and non-exiting state to avoid crossing privilege boundaries.
        guard parentInfo.pbi_uid == expectedEUID,
          parentInfo.pbi_ruid == expectedRUID,
          (parentInfo.pbi_flags & UInt32(PROC_FLAG_INEXIT)) == 0
        else {
          break
        }

        // Guard against PID reuse: parent must have started no later than its child.
        guard
          parentInfo.pbi_start_tvsec < childInfo.pbi_start_tvsec
            || (parentInfo.pbi_start_tvsec == childInfo.pbi_start_tvsec
              && parentInfo.pbi_start_tvusec <= childInfo.pbi_start_tvusec)
        else {
          break
        }

        visited.insert(parentPID)
        if let path = executablePath(forPID: parentPID) {
          // Re-verify parent metadata after proc_pidpath to close PID-reuse TOCTOU windows.
          guard let verifiedParent = readBSDInfo(pid: parentPID),
            verifiedParent.pbi_uid == parentInfo.pbi_uid,
            verifiedParent.pbi_ruid == parentInfo.pbi_ruid,
            verifiedParent.pbi_start_tvsec == parentInfo.pbi_start_tvsec,
            verifiedParent.pbi_start_tvusec == parentInfo.pbi_start_tvusec,
            verifiedParent.pbi_ppid == parentInfo.pbi_ppid
          else {
            break
          }

          let basename = URL(fileURLWithPath: path).lastPathComponent
          if let sanitized = sanitizeOptionalDisplayName(basename) {
            if firstParentBasename == nil {
              firstParentBasename = sanitized
            }
            if !intermediateShellNames.contains(basename.lowercased()) {
              return sanitized
            }
          }
        }

        currentPID = parentPID
        childInfo = parentInfo
      }

      return firstParentBasename
    }

    private static func readBSDInfo(pid: pid_t) -> proc_bsdinfo? {
      var info = proc_bsdinfo()
      let expectedSize = Int32(MemoryLayout<proc_bsdinfo>.size)
      let actualSize = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, expectedSize)
      guard actualSize == expectedSize else { return nil }
      return info
    }

    private static func executablePath(forPID pid: pid_t) -> String? {
      var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
      let length = buffer.withUnsafeMutableBytes { rawBuffer -> Int32 in
        guard let base = rawBuffer.baseAddress else { return 0 }
        return proc_pidpath(pid, base, UInt32(rawBuffer.count))
      }
      guard length > 0 else { return nil }
      let clamped = min(Int(length), buffer.count)
      return String(decoding: buffer[..<clamped], as: UTF8.self)
    }

    private static func sha256Hex(_ data: Data) -> String {
      let digest = SHA256.hash(data: data)
      return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func hexEncode(_ data: Data) -> String {
      data.map { String(format: "%02x", $0) }.joined()
    }
  }
#endif
