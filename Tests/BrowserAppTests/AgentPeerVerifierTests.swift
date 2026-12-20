// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  @Suite
  struct AgentPeerVerifierTests {
    private static let sampleRequirementHash = String(repeating: "a", count: 64)
    private static let sampleCDHash = String(repeating: "b", count: 40)
    private static let stableCLIBucketKey = AgentPeerKey.pairedGrant(
      grantID: AgentPeerVerifier.sharedCLIBucketID)
    private static let previewCLIBucketKey = AgentPeerKey.pairedGrant(
      grantID: AgentPeerVerifier.previewCLIBucketID)

    @Test func authenticatedShaarCLIWrappersUseDedicatedBucketsAndNeverShareWithUnsignedPaths() {
      let profileID = UUID()
      let firstRun = AgentPeerCodeSignatureSnapshot(
        pid: 4242,
        pidVersion: 7,
        executablePath: "/Applications/Shaar.app/Contents/MacOS/shaar",
        signingID: AgentPeerVerifier.cliWrapperSigningID,
        teamID: "TEAM123456",
        cdHashHex: Self.sampleCDHash,
        requirementHashHex: Self.sampleRequirementHash,
        isSigned: true,
        isSignatureValid: true,
        isDynamicValid: true,
        isAdHoc: false,
        hasHardenedRuntime: true,
        hasAppleGenericAnchor: true,
        launcherDisplayName: "Ghostty"
      )
      let secondRun = AgentPeerCodeSignatureSnapshot(
        pid: 9999,
        pidVersion: 42,
        executablePath: "/Applications/Shaar.app/Contents/MacOS/shaar",
        signingID: AgentPeerVerifier.cliWrapperSigningID,
        teamID: "TEAM123456",
        cdHashHex: Self.sampleCDHash,
        requirementHashHex: Self.sampleRequirementHash,
        isSigned: true,
        isSignatureValid: true,
        isDynamicValid: true,
        isAdHoc: false,
        hasHardenedRuntime: true,
        hasAppleGenericAnchor: true
      )
      let previewRun = AgentPeerCodeSignatureSnapshot(
        pid: 4244,
        pidVersion: 9,
        executablePath: "/Applications/Shaar Preview.app/Contents/MacOS/shaar",
        signingID: AgentPeerVerifier.previewCLIWrapperSigningID,
        teamID: "TEAM123456",
        cdHashHex: Self.sampleCDHash,
        requirementHashHex: Self.sampleRequirementHash,
        isSigned: true,
        isSignatureValid: true,
        isDynamicValid: true,
        isAdHoc: false,
        hasHardenedRuntime: true,
        hasAppleGenericAnchor: true
      )

      let peer1 = AgentPeerVerifier.classify(
        firstRun, expectedCLITeamID: "TEAM123456", channel: .stable)
      let peer2 = AgentPeerVerifier.classify(
        secondRun, expectedCLITeamID: "TEAM123456", channel: .stable)
      let previewPeer = AgentPeerVerifier.classify(
        previewRun, expectedCLITeamID: "TEAM123456", channel: .preview)

      #expect(peer1.trustTier == .cliWrapper)
      #expect(peer1.peerKey == Self.stableCLIBucketKey)
      #expect(peer2.peerKey == Self.stableCLIBucketKey)
      #expect(peer1.isSharedCLIBucket)
      #expect(peer1.isEligibleForAlwaysApproval)
      #expect(peer1.defaultApprovalLifetime == .untilQuit)
      #expect(peer1.rateLimitBucket == .localUnverifiedBucket)
      #expect(peer2.rateLimitBucket == .localUnverifiedBucket)
      #expect(peer1.cooldownScopeKey(for: profileID) == peer2.cooldownScopeKey(for: profileID))
      #expect(!peer1.isEligibleForPersistentTrust)
      #expect(peer1.isUnverifiedLocalCLI)
      #expect(peer1.displayName == "Shaar CLI")
      #expect(peer1.launcherDisplayName == "Ghostty")

      #expect(previewPeer.trustTier == .cliWrapper)
      #expect(previewPeer.peerKey == Self.previewCLIBucketKey)
      #expect(previewPeer.peerKey != peer1.peerKey)
      #expect(previewPeer.isSharedCLIBucket)
      #expect(previewPeer.defaultApprovalLifetime == .untilQuit)

      // Channel-pinning: preview CLI must NOT enter the stable host's shared CLI bucket or spoof
      // "Shaar CLI", and stable CLI must NOT enter the preview host's shared CLI bucket.
      let previewOnStable = AgentPeerVerifier.classify(
        previewRun, expectedCLITeamID: "TEAM123456", channel: .stable)
      #expect(previewOnStable.trustTier == .adHocOrUnsigned)
      #expect(previewOnStable.displayName != "Shaar CLI")
      #expect(previewOnStable.peerKey != Self.stableCLIBucketKey)
      #expect(previewOnStable.peerKey != Self.previewCLIBucketKey)
      #expect(!previewOnStable.isSharedCLIBucket)
      #expect(!previewOnStable.isEligibleForAlwaysApproval)

      let stableOnPreview = AgentPeerVerifier.classify(
        firstRun, expectedCLITeamID: "TEAM123456", channel: .preview)
      #expect(stableOnPreview.trustTier == .adHocOrUnsigned)
      #expect(stableOnPreview.displayName != "Shaar CLI")
      #expect(stableOnPreview.peerKey != Self.stableCLIBucketKey)
      #expect(stableOnPreview.peerKey != Self.previewCLIBucketKey)
      #expect(!stableOnPreview.isSharedCLIBucket)

      // Arbitrary unsigned path-only lookalike must NEVER spoof "Shaar CLI", `.cliWrapper`, or
      // hijack the authenticated Shaar CLI shared bucket.
      let byPathOnly = AgentPeerCodeSignatureSnapshot(
        pid: 4243,
        pidVersion: 8,
        executablePath: "/tmp/Fake.app/Contents/MacOS/shaar",
        signingID: nil,
        teamID: nil,
        isSigned: false,
        isSignatureValid: false,
        isDynamicValid: false,
        isAdHoc: true,
        hasHardenedRuntime: false
      )
      let pathPeer1 = AgentPeerVerifier.classify(
        byPathOnly, expectedCLITeamID: "TEAM123456", channel: .stable,
        ownBundlePath: "/Applications/Shaar.app")
      let pathPeer2 = AgentPeerVerifier.classify(
        byPathOnly, expectedCLITeamID: "TEAM123456", channel: .stable,
        ownBundlePath: "/Applications/Shaar.app")
      #expect(pathPeer1.trustTier == .adHocOrUnsigned)
      #expect(pathPeer1.displayName != "Shaar CLI")
      #expect(pathPeer1.peerKey != Self.stableCLIBucketKey)
      #expect(pathPeer1.peerKey != Self.previewCLIBucketKey)
      #expect(pathPeer1.peerKey != pathPeer2.peerKey)
      #expect(!pathPeer1.isSharedCLIBucket)
      #expect(!pathPeer1.isEligibleForAlwaysApproval)
      #expect(!pathPeer1.isEligibleForPersistentTrust)

      // A third-party team claiming `com.arcusis.browser.cli` MUST fall down to `.adHocOrUnsigned`
      // (NEVER `.verifiedTeamApp` and NEVER `.cliWrapper` / "Shaar CLI").
      let foreignTeamCLI = AgentPeerCodeSignatureSnapshot(
        pid: 4245,
        pidVersion: 10,
        executablePath: "/Applications/Evil.app/Contents/MacOS/Evil",
        signingID: AgentPeerVerifier.cliWrapperSigningID,
        teamID: "EVIL999999",
        cdHashHex: Self.sampleCDHash,
        requirementHashHex: Self.sampleRequirementHash,
        isSigned: true,
        isSignatureValid: true,
        isDynamicValid: true,
        isAdHoc: false,
        hasHardenedRuntime: true,
        hasAppleGenericAnchor: true,
        bundlePackageType: "APPL"
      )
      let impostorPeer = AgentPeerVerifier.classify(
        foreignTeamCLI, expectedCLITeamID: "TEAM123456", channel: .stable)
      #expect(impostorPeer.trustTier == .adHocOrUnsigned)
      #expect(impostorPeer.displayName != "Shaar CLI")
      #expect(impostorPeer.peerKey != Self.stableCLIBucketKey)
      #expect(!impostorPeer.isSharedCLIBucket)
      #expect(!impostorPeer.isEligibleForPersistentTrust)
      #expect(!impostorPeer.isEligibleForAlwaysApproval)

      // When the host's own Team ID is nil (unsigned local dev build), signed CLI binaries cannot
      // enter the shared bucket, while only the exact sibling `<ownBundle>/Contents/MacOS/shaar`
      // ad-hoc binary is labeled "Shaar CLI" (with an ephemeral, non-shared key).
      let unsignedHostPeer = AgentPeerVerifier.classify(firstRun, expectedCLITeamID: nil)
      #expect(unsignedHostPeer.trustTier == .adHocOrUnsigned)
      #expect(unsignedHostPeer.peerKey != Self.stableCLIBucketKey)
      #expect(unsignedHostPeer.peerKey != Self.previewCLIBucketKey)
      #expect(!unsignedHostPeer.isSharedCLIBucket)
      #expect(!unsignedHostPeer.isEligibleForAlwaysApproval)

      let localDevSibling = AgentPeerCodeSignatureSnapshot(
        pid: 4246,
        pidVersion: 11,
        executablePath: "/opt/local/build/Shaar.app/Contents/MacOS/shaar",
        signingID: nil,
        teamID: nil,
        isSigned: false,
        isSignatureValid: false,
        isDynamicValid: false,
        isAdHoc: true,
        hasHardenedRuntime: false
      )
      let siblingPeer = AgentPeerVerifier.classify(
        localDevSibling,
        expectedCLITeamID: nil,
        channel: .stable,
        ownBundlePath: "/opt/local/build/Shaar.app"
      )
      #expect(siblingPeer.trustTier == .cliWrapper)
      #expect(siblingPeer.displayName == "Shaar CLI")
      #expect(!siblingPeer.isSharedCLIBucket)
      #expect(!siblingPeer.isEligibleForAlwaysApproval)

      let nonSiblingDev = AgentPeerVerifier.classify(
        byPathOnly,
        expectedCLITeamID: nil,
        channel: .stable,
        ownBundlePath: "/opt/local/build/Shaar.app"
      )
      #expect(nonSiblingDev.trustTier == .adHocOrUnsigned)
      #expect(nonSiblingDev.displayName != "Shaar CLI")
    }

    @Test func unverifiedTiersHaveIsolatedPeerKeysWhileSharingCooldownBucket() {
      let profileID = UUID()
      let cli = AgentPeerVerifier.classify(
        AgentPeerCodeSignatureSnapshot(
          pid: 1001,
          pidVersion: 1,
          executablePath: "/Applications/Shaar.app/Contents/MacOS/shaar",
          signingID: AgentPeerVerifier.cliWrapperSigningID,
          teamID: "TEAM123456",
          isSigned: true,
          isSignatureValid: true,
          isDynamicValid: true,
          hasHardenedRuntime: true,
          hasAppleGenericAnchor: true
        ),
        expectedCLITeamID: "TEAM123456"
      )
      let shell = AgentPeerVerifier.classify(
        AgentPeerCodeSignatureSnapshot(
          pid: 1002,
          pidVersion: 1,
          executablePath: "/bin/zsh",
          signingID: "com.apple.zsh",
          isSigned: true,
          isSignatureValid: true,
          isDynamicValid: true,
          isApplePlatformBinary: true,
          hasHardenedRuntime: true,
          hasAppleGenericAnchor: true
        )
      )
      let terminal = AgentPeerVerifier.classify(
        AgentPeerCodeSignatureSnapshot(
          pid: 1003,
          pidVersion: 1,
          executablePath: "/Applications/Ghostty.app/Contents/MacOS/ghostty",
          signingID: "com.mitchellh.ghostty",
          teamID: "TERM123456",
          isSigned: true,
          isSignatureValid: true,
          isDynamicValid: true,
          hasHardenedRuntime: true,
          hasAppleGenericAnchor: true,
          bundlePackageType: "APPL"
        )
      )
      let platform = AgentPeerVerifier.classify(
        AgentPeerCodeSignatureSnapshot(
          pid: 1004,
          pidVersion: 1,
          executablePath: "/usr/libexec/some-apple-helper",
          signingID: "com.apple.helper",
          isSigned: true,
          isSignatureValid: true,
          isDynamicValid: true,
          isApplePlatformBinary: true,
          hasHardenedRuntime: true,
          hasAppleGenericAnchor: true
        )
      )
      let unsignedA = AgentPeerVerifier.classify(
        AgentPeerCodeSignatureSnapshot(
          pid: 1005,
          pidVersion: 1,
          executablePath: "/tmp/tool-a",
          isSigned: false,
          isSignatureValid: false,
          isDynamicValid: false,
          isAdHoc: true
        )
      )
      let unsignedB = AgentPeerVerifier.classify(
        AgentPeerCodeSignatureSnapshot(
          pid: 1006,
          pidVersion: 1,
          executablePath: "/tmp/tool-b",
          isSigned: false,
          isSignatureValid: false,
          isDynamicValid: false,
          isAdHoc: true
        )
      )

      let peers = [cli, shell, terminal, platform, unsignedA, unsignedB]
      let uniqueKeys = Set(peers.map(\.peerKey))
      #expect(uniqueKeys.count == peers.count)

      let expectedScope = cli.cooldownScopeKey(for: profileID)
      for peer in peers {
        #expect(peer.rateLimitBucket == .localUnverifiedBucket)
        #expect(peer.cooldownScopeKey(for: profileID) == expectedScope)
        #expect(peer.defaultApprovalLifetime == .untilQuit)
      }
      #expect(platform.trustTier == .applePlatformBinary)
      #expect(!platform.isEligibleForPersistentTrust)
      #expect(!platform.isEligibleForAlwaysApproval)
    }

    @Test func shellsAndVersionedInterpretersAreIsolatedEvenWhenSigned() {
      let profileID = UUID()
      let executables = [
        "/bin/sh",
        "/bin/bash",
        "/bin/zsh",
        "/bin/dash",
        "/bin/csh",
        "/bin/tcsh",
        "/bin/ksh",
        "/opt/homebrew/bin/ksh93",
        "/opt/homebrew/bin/fish",
        "/opt/homebrew/bin/pwsh",
        "/opt/homebrew/bin/pwsh7",
        "/usr/bin/env",
        "/usr/bin/python3",
        "/opt/homebrew/bin/python3.12",
        "/opt/homebrew/bin/node",
        "/opt/homebrew/bin/node20",
        "/opt/homebrew/bin/bun",
        "/opt/homebrew/bin/deno",
        "/usr/bin/ruby",
        "/opt/homebrew/bin/ruby3.3",
        "/usr/bin/perl",
        "/usr/bin/perl5.34",
        "/usr/bin/java",
        "/usr/bin/jshell",
        "/usr/bin/tclsh",
        "/usr/bin/tclsh8.6",
        "/usr/bin/expect",
        "/usr/bin/awk",
        "/opt/homebrew/bin/gawk",
        "/opt/homebrew/bin/lua",
        "/opt/homebrew/bin/lua5.4",
        "/opt/homebrew/bin/php",
        "/opt/homebrew/bin/php8.3",
        "/usr/bin/osascript",
        "/usr/bin/swift",
        "/usr/bin/curl",
        "/usr/bin/nc",
        "/opt/homebrew/bin/socat",
      ]

      var seenKeys = Set<AgentPeerKey>()
      var expectedScope: String?
      for (index, path) in executables.enumerated() {
        let snapshot = AgentPeerCodeSignatureSnapshot(
          pid: 5000 + pid_t(index),
          pidVersion: Int32(index + 1),
          executablePath: path,
          signingID: "com.example.runtime",
          teamID: "TEAM123456",
          cdHashHex: Self.sampleCDHash,
          requirementHashHex: Self.sampleRequirementHash,
          isSigned: true,
          isSignatureValid: true,
          isDynamicValid: true,
          isAdHoc: false,
          hasHardenedRuntime: true,
          hasAppleGenericAnchor: true,
          bundlePackageType: "APPL"
        )
        let peer = AgentPeerVerifier.classify(snapshot)
        #expect(peer.trustTier == .interpreterOrShell, "Expected interpreterOrShell for \(path)")
        #expect(peer.peerKey != Self.stableCLIBucketKey)
        #expect(peer.peerKey != Self.previewCLIBucketKey)
        #expect(seenKeys.insert(peer.peerKey).inserted)
        #expect(peer.rateLimitBucket == .localUnverifiedBucket)
        #expect(peer.isUnverifiedLocalCLI)
        #expect(!peer.isEligibleForPersistentTrust)
        #expect(!peer.isEligibleForAlwaysApproval)

        let scope = peer.cooldownScopeKey(for: profileID)
        if let expectedScope {
          #expect(scope == expectedScope)
        } else {
          expectedScope = scope
        }
      }
    }

    @Test func terminalAppsReceiveIsolatedKeysEvenWithHardenedTeamSignature() {
      let terminals = [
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
      ]

      var seenKeys = Set<AgentPeerKey>()
      for signingID in terminals {
        let snapshot = AgentPeerCodeSignatureSnapshot(
          pid: 6000,
          pidVersion: 3,
          executablePath: "/Applications/Terminal.app/Contents/MacOS/Terminal",
          signingID: signingID,
          teamID: "TEAM123456",
          cdHashHex: Self.sampleCDHash,
          requirementHashHex: Self.sampleRequirementHash,
          isSigned: true,
          isSignatureValid: true,
          isDynamicValid: true,
          isAdHoc: false,
          hasHardenedRuntime: true,
          hasAppleGenericAnchor: true,
          bundleDisplayName: "Terminal",
          bundlePackageType: "APPL"
        )
        let peer = AgentPeerVerifier.classify(snapshot)
        #expect(peer.trustTier == .terminalApp, "Expected terminalApp for \(signingID)")
        #expect(peer.peerKey != Self.stableCLIBucketKey)
        #expect(seenKeys.insert(peer.peerKey).inserted)
        #expect(peer.rateLimitBucket == .localUnverifiedBucket)
        #expect(!peer.isEligibleForPersistentTrust)
        #expect(!peer.isEligibleForAlwaysApproval)
      }
    }

    @Test func hardenedAppleAnchoredTeamAppBundleEarnsVerifiedCodeIdentity() {
      let profileID = UUID()
      let snapshot = AgentPeerCodeSignatureSnapshot(
        pid: 7000,
        pidVersion: 11,
        executablePath: "/Applications/ExampleClient.app/Contents/MacOS/ExampleClient",
        signingID: "com.example.desktop-client",
        teamID: "ABCD123456",
        cdHashHex: Self.sampleCDHash,
        requirementHashHex: Self.sampleRequirementHash,
        isSigned: true,
        isSignatureValid: true,
        isDynamicValid: true,
        isDebugged: false,
        isAdHoc: false,
        isLinkerSigned: false,
        isApplePlatformBinary: false,
        hasHardenedRuntime: true,
        hasAppleGenericAnchor: true,
        dangerousEntitlements: [],
        bundleDisplayName: "Example Client",
        bundlePackageType: "APPL"
      )

      let peer = AgentPeerVerifier.classify(snapshot)
      #expect(peer.trustTier == .verifiedTeamApp)
      #expect(
        peer.peerKey
          == .verifiedCode(
            teamID: "ABCD123456",
            signingID: "com.example.desktop-client",
            requirementHashHex: Self.sampleRequirementHash
          )
      )
      #expect(
        peer.rateLimitBucket
          == .verifiedCode(
            teamID: "ABCD123456",
            signingID: "com.example.desktop-client",
            requirementHashHex: Self.sampleRequirementHash
          )
      )
      #expect(peer.isEligibleForPersistentTrust)
      #expect(peer.isEligibleForAlwaysApproval)
      #expect(peer.defaultApprovalLifetime == .always)
      #expect(!peer.isUnverifiedLocalCLI)
      #expect(peer.displayName == "Example Client")
      #expect(peer.cooldownScopeKey(for: profileID).hasPrefix("verified:"))
    }

    @Test func nonBundleLinkerSignedNonHardenedSelfSignedAndDangerouslyEntitledPeersCannotPersist()
    {
      let nonBundleBinary = AgentPeerCodeSignatureSnapshot(
        pid: 8000,
        pidVersion: 1,
        executablePath: "/usr/local/bin/signed-cli",
        signingID: "com.example.signed-cli",
        teamID: "ABCD123456",
        requirementHashHex: Self.sampleRequirementHash,
        isSigned: true,
        isSignatureValid: true,
        isDynamicValid: true,
        isAdHoc: false,
        hasHardenedRuntime: true,
        hasAppleGenericAnchor: true,
        bundlePackageType: "APPL"
      )
      #expect(AgentPeerVerifier.classify(nonBundleBinary).trustTier == .adHocOrUnsigned)

      let missingPackageType = AgentPeerCodeSignatureSnapshot(
        pid: 8010,
        pidVersion: 1,
        executablePath: "/Applications/FakeBundle.app/Contents/MacOS/FakeBundle",
        signingID: "com.example.fakebundle",
        teamID: "ABCD123456",
        requirementHashHex: Self.sampleRequirementHash,
        isSigned: true,
        isSignatureValid: true,
        isDynamicValid: true,
        isAdHoc: false,
        hasHardenedRuntime: true,
        hasAppleGenericAnchor: true,
        bundlePackageType: "BNDL"
      )
      #expect(AgentPeerVerifier.classify(missingPackageType).trustTier == .adHocOrUnsigned)

      let linkerSigned = AgentPeerCodeSignatureSnapshot(
        pid: 8011,
        pidVersion: 1,
        executablePath: "/Applications/LinkerApp.app/Contents/MacOS/LinkerApp",
        signingID: "com.example.linkerapp",
        teamID: "ABCD123456",
        requirementHashHex: Self.sampleRequirementHash,
        isSigned: true,
        isSignatureValid: true,
        isDynamicValid: true,
        isAdHoc: false,
        isLinkerSigned: true,
        hasHardenedRuntime: true,
        hasAppleGenericAnchor: true,
        bundlePackageType: "APPL"
      )
      #expect(AgentPeerVerifier.classify(linkerSigned).trustTier == .adHocOrUnsigned)

      let adHoc = AgentPeerCodeSignatureSnapshot(
        pid: 8001,
        pidVersion: 1,
        executablePath: "/opt/local/bin/custom-tool",
        signingID: "custom-tool",
        teamID: nil,
        requirementHashHex: Self.sampleRequirementHash,
        isSigned: true,
        isSignatureValid: true,
        isDynamicValid: true,
        isAdHoc: true,
        hasHardenedRuntime: true
      )
      let adHocPeer = AgentPeerVerifier.classify(adHoc)
      #expect(adHocPeer.trustTier == .adHocOrUnsigned)
      #expect(adHocPeer.peerKey != Self.stableCLIBucketKey)
      #expect(!adHocPeer.isEligibleForPersistentTrust)
      #expect(adHocPeer.displayName == "custom-tool")

      let unsignedNoPath = AgentPeerCodeSignatureSnapshot(
        pid: 8002,
        pidVersion: 2,
        executablePath: nil,
        isSigned: false,
        isSignatureValid: false,
        isDynamicValid: false,
        isAdHoc: true,
        hasHardenedRuntime: false
      )
      let unsignedPeer = AgentPeerVerifier.classify(unsignedNoPath)
      #expect(unsignedPeer.trustTier == .adHocOrUnsigned)
      #expect(!unsignedPeer.isEligibleForPersistentTrust)
      #expect(unsignedPeer.displayName == AgentPeerVerifier.fallbackDisplayName)

      let noHardenedRuntime = AgentPeerCodeSignatureSnapshot(
        pid: 8003,
        pidVersion: 3,
        executablePath: "/Applications/Legacy.app/Contents/MacOS/Legacy",
        signingID: "com.example.legacy",
        teamID: "ABCD123456",
        requirementHashHex: Self.sampleRequirementHash,
        isSigned: true,
        isSignatureValid: true,
        isDynamicValid: true,
        isAdHoc: false,
        hasHardenedRuntime: false,
        hasAppleGenericAnchor: true,
        bundlePackageType: "APPL"
      )
      #expect(AgentPeerVerifier.classify(noHardenedRuntime).trustTier == .adHocOrUnsigned)

      let selfSignedLocalCert = AgentPeerCodeSignatureSnapshot(
        pid: 8005,
        pidVersion: 5,
        executablePath: "/Applications/SelfSigned.app/Contents/MacOS/SelfSigned",
        signingID: "com.example.selfsigned",
        teamID: "FAKE123456",
        requirementHashHex: Self.sampleRequirementHash,
        isSigned: true,
        isSignatureValid: true,
        isDynamicValid: true,
        isAdHoc: false,
        hasHardenedRuntime: true,
        hasAppleGenericAnchor: false,
        bundlePackageType: "APPL"
      )
      let selfSignedPeer = AgentPeerVerifier.classify(selfSignedLocalCert)
      #expect(selfSignedPeer.trustTier == .adHocOrUnsigned)
      #expect(!selfSignedPeer.isEligibleForPersistentTrust)

      #expect(AgentPeerVerifier.dangerousEntitlementKeys.contains("com.apple.security.cs.debugger"))
      #expect(
        AgentPeerVerifier.dangerousEntitlementKeys.contains(
          "com.apple.security.cs.disable-executable-page-protection"))
      #expect(
        AgentPeerVerifier.dangerousEntitlementKeys.contains(
          "com.apple.security.cs.allow-unsigned-executable-memory"))

      for entitlement in AgentPeerVerifier.dangerousEntitlementKeys {
        let dangerous = AgentPeerCodeSignatureSnapshot(
          pid: 8004,
          pidVersion: 4,
          executablePath: "/Applications/Debuggable.app/Contents/MacOS/Debuggable",
          signingID: "com.example.debuggable",
          teamID: "ABCD123456",
          requirementHashHex: Self.sampleRequirementHash,
          isSigned: true,
          isSignatureValid: true,
          isDynamicValid: true,
          isAdHoc: false,
          hasHardenedRuntime: true,
          hasAppleGenericAnchor: true,
          dangerousEntitlements: [entitlement],
          bundlePackageType: "APPL"
        )
        let peer = AgentPeerVerifier.classify(dangerous)
        #expect(
          peer.trustTier == .adHocOrUnsigned,
          "Dangerous entitlement \(entitlement) must disqualify verifiedTeamApp")
        #expect(!peer.isEligibleForPersistentTrust)
      }
    }

    @Test func reportedHintIsSanitizedAndNeverChangesIdentity() {
      let snapshot = AgentPeerCodeSignatureSnapshot(
        pid: 9001,
        pidVersion: 2,
        executablePath: "/bin/zsh",
        isSigned: true,
        isSignatureValid: true,
        isDynamicValid: true,
        isAdHoc: false,
        hasHardenedRuntime: true
      )
      let base = AgentPeerVerifier.classify(snapshot)
      let withHint = base.withReportedHint("  hello\u{202E}\u{0007}\nworld  ")

      #expect(withHint.peerKey == base.peerKey)
      #expect(withHint.trustTier == base.trustTier)
      #expect(withHint.rateLimitBucket == base.rateLimitBucket)
      #expect(withHint.displayName == base.displayName)
      #expect(withHint.reportedHint != nil)
      #expect(withHint.reportedHint?.contains("\u{202E}") == false)
      #expect(withHint.reportedHint?.contains("\u{0007}") == false)
    }

    @Test func adHocDevSiblingUsesStablePerLaunchEphemeralKeyAndNeverEntersSharedBucket() {
      let localDevSiblingA = AgentPeerCodeSignatureSnapshot(
        pid: 4301,
        pidVersion: 1,
        executablePath: "/opt/local/build/Shaar.app/Contents/MacOS/shaar",
        signingID: nil,
        teamID: nil,
        isSigned: false,
        isSignatureValid: false,
        isDynamicValid: false,
        isAdHoc: true,
        hasHardenedRuntime: false
      )
      let localDevSiblingB = AgentPeerCodeSignatureSnapshot(
        pid: 4302,
        pidVersion: 2,
        executablePath: "/opt/local/build/Shaar.app/Contents/MacOS/shaar",
        signingID: nil,
        teamID: nil,
        isSigned: false,
        isSignatureValid: false,
        isDynamicValid: false,
        isAdHoc: true,
        hasHardenedRuntime: false
      )

      let launchOneVerifier = AgentPeerVerifier(
        expectedCLITeamID: nil,
        channel: .stable,
        ownBundlePath: "/opt/local/build/Shaar.app"
      )
      let peer1 = launchOneVerifier.classify(localDevSiblingA)
      let peer2 = launchOneVerifier.classify(localDevSiblingB)

      // Within one host launch, sibling CLI invocations share one ephemeral `.pairedGrant` key
      // so `.untilQuit` approvals persist across commands, while `.always` remains forbidden.
      #expect(peer1.trustTier == .cliWrapper)
      #expect(peer1.displayName == "Shaar CLI")
      #expect(peer1.peerKey == peer2.peerKey)
      #expect(peer1.peerKey != Self.stableCLIBucketKey)
      #expect(peer1.peerKey != Self.previewCLIBucketKey)
      #expect(!peer1.isSharedCLIBucket)
      #expect(!peer1.isEligibleForAlwaysApproval)
      #expect(!peer1.isEligibleForPersistentTrust)

      // Across launches (new verifier instance), the ephemeral key rotates.
      let launchTwoVerifier = AgentPeerVerifier(
        expectedCLITeamID: nil,
        channel: .stable,
        ownBundlePath: "/opt/local/build/Shaar.app"
      )
      let peerNextLaunch = launchTwoVerifier.classify(localDevSiblingA)
      #expect(peerNextLaunch.trustTier == .cliWrapper)
      #expect(peerNextLaunch.peerKey != peer1.peerKey)
      #expect(!peerNextLaunch.isSharedCLIBucket)
      #expect(!peerNextLaunch.isEligibleForAlwaysApproval)

      // Defensive invariant: even if a caller passes a shared bucket UUID, ad-hoc dev siblings
      // can NEVER receive `sharedCLIBucketID` or `previewCLIBucketID`.
      for bucketID in AgentPeerVerifier.sharedCLIBucketIDs {
        let guarded = AgentPeerVerifier.classify(
          localDevSiblingA,
          expectedCLITeamID: nil,
          channel: .stable,
          ownBundlePath: "/opt/local/build/Shaar.app",
          adHocDevSiblingKey: bucketID
        )
        #expect(guarded.trustTier == .cliWrapper)
        #expect(!guarded.isSharedCLIBucket)
        #expect(!guarded.isEligibleForAlwaysApproval)
        #expect(guarded.peerKey != Self.stableCLIBucketKey)
        #expect(guarded.peerKey != Self.previewCLIBucketKey)
      }

      // Developer ID host (`expectedCLITeamID != nil`) never grants dev-sibling status.
      let developerIDVerifier = AgentPeerVerifier(
        expectedCLITeamID: "TEAM123456",
        channel: .stable,
        ownBundlePath: "/opt/local/build/Shaar.app"
      )
      let devIDResult = developerIDVerifier.classify(localDevSiblingA)
      #expect(devIDResult.trustTier == .adHocOrUnsigned)
      #expect(devIDResult.displayName != "Shaar CLI")
    }

    @Test func localPeerTokenVerificationFailsClosedOnBadFileDescriptors() throws {
      let verifier = AgentPeerVerifier()

      #expect(throws: AgentPeerVerificationError.invalidFileDescriptor) {
        _ = try verifier.verify(fileDescriptor: -1)
      }

      var pipeFDs: [Int32] = [-1, -1]
      #expect(Darwin.pipe(&pipeFDs) == 0)
      defer {
        if pipeFDs[0] >= 0 { Darwin.close(pipeFDs[0]) }
        if pipeFDs[1] >= 0 { Darwin.close(pipeFDs[1]) }
      }

      do {
        _ = try verifier.verify(fileDescriptor: pipeFDs[0])
        Issue.record("Expected LOCAL_PEERTOKEN verification to fail closed on a pipe FD")
      } catch let error as AgentPeerVerificationError {
        if case .peerTokenUnavailable = error {
          // Expected fail-closed behavior with no fallback to LOCAL_PEERPID/LOCAL_PEERCRED.
        } else {
          Issue.record("Unexpected AgentPeerVerificationError: \(error)")
        }
      }
    }
  }
#endif
