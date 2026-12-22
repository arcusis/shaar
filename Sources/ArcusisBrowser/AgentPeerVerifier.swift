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

  extension AgentPeerCodeSignatureSnapshot {
    /// The signature leads to Apple, names a team and is unchanged, and nothing else can get into
    /// the program.
    fileprivate var isProvenAndClosed: Bool {
      isSigned && isSignatureValid && isDynamicValid && !isDebugged && !isAdHoc && !isLinkerSigned
        && hasHardenedRuntime && hasAppleGenericAnchor && dangerousEntitlements.isEmpty
        && teamID?.isEmpty == false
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

    /// Refuses another user, a changed signature and a program under a debugger. Whatever cannot
    /// be read counts as refused.
    public func verify(_ caller: AgentCallerToken) throws -> VerifiedAgentPeer {
      let token = caller.auditToken
      let (euid, ruid) = (audit_token_to_euid(token), audit_token_to_ruid(token))
      guard euid == geteuid(), ruid == getuid() else {
        throw AgentPeerVerificationError.uidMismatch(
          expectedEUID: geteuid(), actualEUID: euid, expectedRUID: getuid(), actualRUID: ruid)
      }
      let pid = audit_token_to_pid(token)
      guard pid > 0 else { throw AgentPeerVerificationError.invalidPID(pid) }
      return classify(try Self.inspectCodeSignature(of: caller, ownBundlePath: ownBundlePath))
    }

    /// Instance classification using this verifier's configured `expectedCLITeamID`, `channel`,
    /// `ownBundlePath`, and per-host-launch `adHocDevSiblingKey`.
    public func classify(
      _ snapshot: AgentPeerCodeSignatureSnapshot
    ) -> VerifiedAgentPeer {
      Self.classify(
        snapshot,
        expectedCLITeamID: expectedCLITeamID,
        channel: channel,
        ownBundlePath: ownBundlePath,
        adHocDevSiblingKey: adHocDevSiblingKey,
        allowAdHocDevSibling: allowAdHocDevSibling
      )
    }

    /// Says what kind of caller a checked program is, and what it may keep.
    ///
    /// Only an app with a proven team, the hardened runtime and none of the entitlements that let
    /// others in gets a lasting name. Our own tool has one shared name for each release channel.
    /// Every other caller gets a new name for each connection, so a permission for one program is
    /// never a permission for another. All of them share one limit for refused questions, so
    /// starting a new program does not reset it.
    public static func classify(
      _ snapshot: AgentPeerCodeSignatureSnapshot,
      expectedCLITeamID: String? = nil,
      channel: AgentReleaseChannel = .stable,
      ownBundlePath: String? = nil,
      adHocDevSiblingKey: UUID? = nil,
      allowAdHocDevSibling: Bool = true
    ) -> VerifiedAgentPeer {
      let bundleName = sanitizeOptionalDisplayName(snapshot.bundleDisplayName)
      let ownName = sanitizeOptionalDisplayName(
        snapshot.executablePath.map(programName(forExecutablePath:)))
      let signingName = sanitizeOptionalDisplayName(snapshot.signingID)

      func caller(
        _ tier: AgentTrustTier, key: AgentPeerKey = .pairedGrant(grantID: UUID()), name: String?
      ) -> VerifiedAgentPeer {
        VerifiedAgentPeer(
          peerKey: key, trustTier: tier, displayName: name ?? fallbackDisplayName,
          signingID: snapshot.signingID, teamID: snapshot.teamID, cdHashHex: snapshot.cdHashHex,
          executablePath: snapshot.executablePath, pid: snapshot.pid,
          pidVersion: snapshot.pidVersion,
          launcherDisplayName: sanitizeOptionalDisplayName(snapshot.launcherDisplayName))
      }

      let expectedTeam = expectedCLITeamID.flatMap { $0.isEmpty ? nil : $0 }
      if let expectedTeam, snapshot.teamID == expectedTeam, snapshot.isProvenAndClosed,
        snapshot.signingID == expectedCLISigningID(for: channel)
      {
        return caller(
          .cliWrapper, key: .pairedGrant(grantID: cliBucketID(for: channel)), name: "Shaar CLI")
      }
      // The tool beside an app that was built locally and has no team.
      if allowAdHocDevSibling, expectedTeam == nil, !snapshot.isDebugged,
        !snapshot.isSigned || snapshot.isAdHoc || snapshot.teamID == nil,
        isLocalDevSiblingCLI(executablePath: snapshot.executablePath, ownBundlePath: ownBundlePath)
      {
        let key = adHocDevSiblingKey.flatMap { sharedCLIBucketIDs.contains($0) ? nil : $0 }
        return caller(.cliWrapper, key: .pairedGrant(grantID: key ?? UUID()), name: "Shaar CLI")
      }
      // A program that only borrows the name of our tool.
      if let signingID = snapshot.signingID, cliWrapperSigningIDs.contains(signingID) {
        return caller(.adHocOrUnsigned, name: ownName)
      }
      // Whatever runs any script stands for no program of its own, also when it is signed.
      let fileName = snapshot.executablePath.map { URL(fileURLWithPath: $0).lastPathComponent }
      if isInterpreterOrShell(signingID: snapshot.signingID, executableBasename: fileName) {
        return caller(.interpreterOrShell, name: ownName)
      }
      if isTerminalApp(signingID: snapshot.signingID) {
        return caller(.terminalApp, name: bundleName ?? ownName)
      }
      if snapshot.isApplePlatformBinary {
        return caller(.applePlatformBinary, name: bundleName ?? ownName)
      }
      if snapshot.isProvenAndClosed, snapshot.bundlePackageType == "APPL",
        isAppBundleExecutablePath(snapshot.executablePath),
        let teamID = snapshot.teamID, let signingID = snapshot.signingID, !signingID.isEmpty,
        let requirement = snapshot.requirementHashHex, !requirement.isEmpty
      {
        return caller(
          .verifiedTeamApp,
          key: .verifiedCode(
            teamID: teamID, signingID: signingID, requirementHashHex: requirement),
          name: bundleName ?? ownName ?? signingName)
      }
      return caller(.adHocOrUnsigned, name: ownName)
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
