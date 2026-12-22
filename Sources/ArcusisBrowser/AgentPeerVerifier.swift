// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import Darwin
  import Foundation
  import ShaarAgentProtocol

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
    static let csAdHocFlag: UInt32 = 0x0000_0002
    static let csGetTaskAllowFlag: UInt32 = 0x0000_0004
    static let csInvalidAllowedFlag: UInt32 = 0x0000_0020
    static let csRuntimeFlag: UInt32 = 0x0001_0000
    static let csLinkerSignedFlag: UInt32 = 0x0002_0000
    static let csPlatformBinaryFlag: UInt32 = 0x0400_0000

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

    static let versionedInterpreterPrefixes: [String] = [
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

    static let intermediateShellNames: Set<String> = [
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

    /// Deterministic per-host-launch ephemeral UUID assigned to the local ad-hoc dev sibling CLI
    /// (`<ownBundle>/Contents/MacOS/shaar` when `expectedCLITeamID == nil`). Never equals any
    /// shared CLI bucket ID so `.always` persistence remains forbidden, while consecutive CLI
    /// invocations within one dev host launch share their `.untilQuit` session grant.
    private let adHocDevSiblingKey: UUID

    /// True only when `expectedCLITeamID` is `nil` AND the running host itself is genuinely
    /// unsigned or ad-hoc signed (never on a signed host or code-signature lookup failure).
    /// Note: Release CI builds `Shaar Verification.app` and its sibling `shaar` with ad-hoc
    /// signing (`bundle-app.sh --configuration release --with-engine --verification`), so this
    /// check distinguishes `.unsignedOrAdHoc` from `.lookupFailed`/`.signed` instead of gating
    /// solely on `#if DEBUG`.
    private let allowAdHocDevSibling: Bool

    /// Result of inspecting the running host process's own code signature.
    public enum SelfTeamIDResolution: Equatable, Sendable {
      case signed(teamID: String)
      case unsignedOrAdHoc
      case lookupFailed
    }

    public init(
      expectedCLITeamID: String? = AgentPeerVerifier.currentProcessTeamID(),
      channel: AgentReleaseChannel = AgentPeerVerifier.currentProcessChannel(),
      ownBundlePath: String? = AgentPeerVerifier.currentProcessBundlePath()
    ) {
      self.expectedCLITeamID = expectedCLITeamID
      self.channel = channel
      self.ownBundlePath = ownBundlePath
      let selfResolution = Self.currentProcessTeamIDResolution()
      self.allowAdHocDevSibling = expectedCLITeamID == nil && selfResolution == .unsignedOrAdHoc
      var generated = UUID()
      while Self.sharedCLIBucketIDs.contains(generated) {
        generated = UUID()
      }
      self.adHocDevSiblingKey = generated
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

    /// Instance classification using this verifier's configured `expectedCLITeamID`, `channel`,
    /// `ownBundlePath`, and per-host-launch `adHocDevSiblingKey`.
    public func classify(
      _ snapshot: AgentPeerCodeSignatureSnapshot,
      reportedHint: String? = nil
    ) -> VerifiedAgentPeer {
      Self.classify(
        snapshot,
        expectedCLITeamID: expectedCLITeamID,
        channel: channel,
        ownBundlePath: ownBundlePath,
        adHocDevSiblingKey: adHocDevSiblingKey,
        reportedHint: reportedHint,
        allowAdHocDevSibling: allowAdHocDevSibling
      )
    }

    /// Pure classification logic mapping a verified signature snapshot to a `VerifiedAgentPeer`.
    ///
    /// Authorization identities (`peerKey`) are strictly isolated across trust tiers:
    /// - `.verifiedTeamApp` receives `.verifiedCode(teamID:signingID:requirementHashHex:)`
    /// - Authenticated Shaar CLI wrappers matching this host's `channel` and `expectedCLITeamID`
    ///   receive their channel's dedicated shared CLI bucket
    /// - Local ad-hoc dev sibling `<ownBundle>/Contents/MacOS/shaar` (when `expectedCLITeamID == nil`)
    ///   receives `.cliWrapper` with a non-shared ephemeral `.pairedGrant(grantID: UUID())`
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
      adHocDevSiblingKey: UUID? = nil,
      reportedHint: String? = nil,
      allowAdHocDevSibling: Bool = true
    ) -> VerifiedAgentPeer {
      let sanitizedHint = sanitizeOptionalHint(reportedHint)
      let sanitizedLauncher = sanitizeOptionalDisplayName(snapshot.launcherDisplayName)
      let sanitizedBundleName = sanitizeOptionalDisplayName(snapshot.bundleDisplayName)
      let rawBasename = snapshot.executablePath.map {
        URL(fileURLWithPath: $0).lastPathComponent
      }
      let sanitizedBasename = sanitizeOptionalDisplayName(
        snapshot.executablePath.map(programName(forExecutablePath:)))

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
        allowAdHocDevSibling
        && !hasExpectedTeam
        && !snapshot.isDebugged
        && (!snapshot.isSigned || snapshot.isAdHoc || snapshot.teamID == nil)
        && isLocalDevSiblingCLI(
          executablePath: snapshot.executablePath, ownBundlePath: ownBundlePath)

      if isLocalAdHocDevSibling {
        let ephemeralKey: UUID
        if let adHocDevSiblingKey, !sharedCLIBucketIDs.contains(adHocDevSiblingKey) {
          ephemeralKey = adHocDevSiblingKey
        } else {
          ephemeralKey = UUID()
        }
        return VerifiedAgentPeer(
          peerKey: .pairedGrant(grantID: ephemeralKey),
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

    /// The file name of a program, or the nearest named folder when the file is only a version
    /// number, as in `agent/versions/2.1.0`.
    static func programName(forExecutablePath path: String) -> String {
      let components = URL(fileURLWithPath: path).pathComponents
      let named = components.last { component in
        !component.allSatisfy { $0.isNumber || $0 == "." }
          && !["/", "versions", "bin"].contains(component.lowercased())
      }
      return named ?? URL(fileURLWithPath: path).lastPathComponent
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

    static func matchesVersionedInterpreterName(_ basename: String) -> Bool {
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
  }
#endif
