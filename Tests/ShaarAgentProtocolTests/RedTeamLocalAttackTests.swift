// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation
import ShaarAgentProtocol
import Testing

@Suite("RedTeam Local IPC & Protocol Attack Suite")
struct RedTeamLocalAttackTests {
  // MARK: - 1. AgentIPCFrame & AgentFrameReader Framing DoS

  @Test func frameReaderRejectsMaxUInt32ZeroAndOverLimitHeaders() throws {
    var maxReader = AgentFrameReader(maxFrameBytes: 1024, maxNestingDepth: 32)
    #expect(throws: AgentIPCFrameError.frameTooLarge(actual: Int(UInt32.max), max: 1024)) {
      _ = try maxReader.append(Data([0xFF, 0xFF, 0xFF, 0xFF]))
    }
    #expect(maxReader.bufferedByteCount == 0)

    var zeroReader = AgentFrameReader(maxFrameBytes: 1024, maxNestingDepth: 32)
    #expect(throws: AgentIPCFrameError.emptyPayload) {
      _ = try zeroReader.append(Data([0x00, 0x00, 0x00, 0x00]))
    }
    #expect(zeroReader.bufferedByteCount == 0)

    // Exact boundary: maxFrameBytes succeeds, maxFrameBytes + 1 fails immediately on header.
    let limit = 256
    let exactPayload = Data(("{" + String(repeating: " ", count: limit - 2) + "}").utf8)
    let encoded = try AgentIPCFrame.encode(exactPayload, maxBytes: limit, maxNestingDepth: 32)
    var okReader = AgentFrameReader(maxFrameBytes: limit, maxNestingDepth: 32)
    let frames = try okReader.append(encoded)
    #expect(frames == [exactPayload])
    #expect(okReader.bufferedByteCount == 0)

    var overReader = AgentFrameReader(maxFrameBytes: limit, maxNestingDepth: 32)
    var overHeader = UInt32(limit + 1).bigEndian
    let overHeaderBytes = withUnsafeBytes(of: &overHeader) { Data($0) }
    #expect(throws: AgentIPCFrameError.frameTooLarge(actual: limit + 1, max: limit)) {
      _ = try overReader.append(overHeaderBytes)
    }
    #expect(overReader.bufferedByteCount == 0)
  }

  @Test func frameReaderHandlesOneByteHeaderTrickleAndClearsStateAfterError() throws {
    let payload = Data(#"{"op":"ping"}"#.utf8)
    let wire = try AgentIPCFrame.encode(payload, maxBytes: 1024, maxNestingDepth: 32)
    var reader = AgentFrameReader(maxFrameBytes: 1024, maxNestingDepth: 32)

    var decoded: [Data] = []
    for byte in wire {
      decoded.append(contentsOf: try reader.append(Data([byte])))
    }
    #expect(decoded == [payload])
    #expect(reader.bufferedByteCount == 0)

    // Trickling an oversized 4-byte header rejects immediately on byte 4 without buffering payload.
    var badReader = AgentFrameReader(maxFrameBytes: 64, maxNestingDepth: 32)
    var bigLen = UInt32(65).bigEndian
    let bigHeader = withUnsafeBytes(of: &bigLen) { Data($0) }
    for index in 0..<3 {
      let result = try badReader.append(Data([bigHeader[index]]))
      #expect(result.isEmpty)
    }
    #expect(throws: AgentIPCFrameError.frameTooLarge(actual: 65, max: 64)) {
      _ = try badReader.append(Data([bigHeader[3]]))
    }
    #expect(badReader.bufferedByteCount == 0)
  }

  @Test func frameEncodeRejectsEmptyOversizedAndDeepPayloads() {
    #expect(throws: AgentIPCFrameError.emptyPayload) {
      _ = try AgentIPCFrame.encode(Data(), maxBytes: 1024, maxNestingDepth: 32)
    }
    #expect(throws: AgentIPCFrameError.frameTooLarge(actual: 17, max: 16)) {
      _ = try AgentIPCFrame.encode(
        Data(repeating: 0x20, count: 17), maxBytes: 16, maxNestingDepth: 32)
    }
    let bomb = Data((String(repeating: "[", count: 500) + String(repeating: "]", count: 500)).utf8)
    #expect(throws: AgentIPCFrameError.nestingTooDeep(maxDepth: 32)) {
      _ = try AgentIPCFrame.encode(bomb, maxBytes: 4096, maxNestingDepth: 32)
    }
  }

  // MARK: - 2. validateJSONNestingDepth Bombs & Scanner Bypasses

  @Test func jsonNestingValidatorBlocksBombsEscapesNegativeDepthNulAndUnclosedContainers() {
    let arrayBomb = Data(
      (String(repeating: "[", count: 500) + String(repeating: "]", count: 500)).utf8)
    #expect(!validateJSONNestingDepth(arrayBomb, maxDepth: 32))

    let objectBomb = Data(
      (String(repeating: "{\"a\":", count: 500) + "1" + String(repeating: "}", count: 500)).utf8)
    #expect(!validateJSONNestingDepth(objectBomb, maxDepth: 32))

    // Even backslash count before quote (`"\\"`) ends the string so following brackets count!
    let escapedQuoteBypass = Data(
      (#"{"a":"\\","b":"# + String(repeating: "[", count: 500) + String(repeating: "]", count: 500)
        + "}").utf8)
    #expect(!validateJSONNestingDepth(escapedQuoteBypass, maxDepth: 32))

    // Unbalanced closers must never underflow depth to allow deep openers afterward.
    let negativeDepthBypass = Data(
      (String(repeating: "]", count: 6) + String(repeating: "[", count: 40)
        + String(repeating: "]", count: 34)).utf8)
    #expect(!validateJSONNestingDepth(negativeDepthBypass, maxDepth: 32))

    // Raw NUL bytes must always fail.
    let rawNul = Data([0x7B, 0x22, 0x61, 0x22, 0x3A, 0x22, 0x00, 0x22, 0x7D])
    #expect(!validateJSONNestingDepth(rawNul, maxDepth: 32))

    // Unclosed containers and unterminated strings must fail.
    #expect(!validateJSONNestingDepth(Data(#"{"a":[1,2"#.utf8), maxDepth: 32))
    #expect(!validateJSONNestingDepth(Data(#"{"a":"unterminated"#.utf8), maxDepth: 32))

    // Brackets inside a properly quoted string must not false-positive.
    let harmless = Data((#"{"note":""# + String(repeating: "[", count: 500) + #""}"#).utf8)
    #expect(validateJSONNestingDepth(harmless, maxDepth: 32))
  }

  // MARK: - 3. AgentEndpointDiscovery (sun_path, Symlinks, FIFOs, Oversized)

  @Test func socketPathValidationEnforces103UTF8ByteLimitIncludingMultiByteUnicode() throws {
    let exact103 = "/" + String(repeating: "a", count: 102)
    #expect(exact103.utf8.count == 103)
    #expect(AgentEndpointDiscovery.isValidSocketPath(exact103))
    try AgentEndpointDiscovery.validateSocketPath(exact103)

    let exact104 = "/" + String(repeating: "a", count: 103)
    #expect(exact104.utf8.count == 104)
    #expect(!AgentEndpointDiscovery.isValidSocketPath(exact104))
    #expect(
      throws: AgentEndpointDiscoveryError.socketPathTooLong(byteCount: 104, maxByteCount: 103)
    ) {
      try AgentEndpointDiscovery.validateSocketPath(exact104)
    }

    // Multi-byte Unicode: character count < 103, UTF-8 byte count == 104 -> MUST fail.
    // Hebrew alef (U+05D0) is 2 UTF-8 bytes per scalar.
    let unicode104 = "/" + String(repeating: "\u{05D0}", count: 51) + "x"
    #expect(unicode104.count == 53)
    #expect(unicode104.utf8.count == 104)
    #expect(!AgentEndpointDiscovery.isValidSocketPath(unicode104))
    #expect(
      throws: AgentEndpointDiscoveryError.socketPathTooLong(byteCount: 104, maxByteCount: 103)
    ) {
      try AgentEndpointDiscovery.validateSocketPath(unicode104)
    }

    // Embedded NUL and relative paths must fail.
    #expect(!AgentEndpointDiscovery.isValidSocketPath("relative/ctl.sock"))
    #expect(!AgentEndpointDiscovery.isValidSocketPath("/tmp/bad\u{0000}ctl.sock"))
  }

  @Test func openDirectoryNoFollowRejectsSymlinkDirAndRegularFile() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("shaar-rt-dir-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    #expect(chmod(tempDir.path, 0o700) == 0)

    let realSubdir = tempDir.appendingPathComponent("real", isDirectory: true)
    try FileManager.default.createDirectory(at: realSubdir, withIntermediateDirectories: false)
    #expect(chmod(realSubdir.path, 0o700) == 0)

    let symlinkDir = tempDir.appendingPathComponent("link-dir", isDirectory: false)
    try FileManager.default.createSymbolicLink(
      atPath: symlinkDir.path, withDestinationPath: realSubdir.path)

    let regularFile = tempDir.appendingPathComponent("file.txt", isDirectory: false)
    try Data("hello".utf8).write(to: regularFile)

    // Real directory succeeds and returns a valid fd.
    let fd = try AgentEndpointDiscovery.openDirectoryNoFollow(at: realSubdir.path)
    #expect(fd >= 0)
    _ = Darwin.close(fd)

    let canonicalTempPath =
      Darwin.realpath(tempDir.path, nil).map { ptr -> String in
        defer { free(ptr) }
        return String(cString: ptr)
      } ?? tempDir.path
    let canonicalSymlinkDir = (canonicalTempPath as NSString).appendingPathComponent("link-dir")
    let canonicalRegularFile = (canonicalTempPath as NSString).appendingPathComponent("file.txt")
    // Symlink to directory must be rejected as discoveryFileSymlink (Darwin ENOTDIR/ELOOP).
    #expect(throws: AgentEndpointDiscoveryError.discoveryFileSymlink(canonicalSymlinkDir)) {
      let leaked = try AgentEndpointDiscovery.openDirectoryNoFollow(at: symlinkDir.path)
      _ = Darwin.close(leaked)
    }

    // Regular file must be rejected as discoveryFileNotRegular.
    #expect(throws: AgentEndpointDiscoveryError.discoveryFileNotRegular(canonicalRegularFile)) {
      let leaked = try AgentEndpointDiscovery.openDirectoryNoFollow(at: regularFile.path)
      _ = Darwin.close(leaked)
    }
  }

  @Test func readDescriptorRejectsSymlinkFIFOAndOversizedFiles() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("shaar-rt-desc-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    #expect(chmod(tempDir.path, 0o700) == 0)

    let validDescriptor = AgentEndpointDescriptor(
      schemaVersion: AgentProtocolConstants.schemaVersion,
      socketPath: "/tmp/shaar-test.sock",
      pid: getpid(),
      startedAt: "2026-01-01T00:00:00Z",
      channel: AgentReleaseChannel.stable.rawValue
    )
    let validFile = tempDir.appendingPathComponent("endpoint.json")
    try JSONEncoder().encode(validDescriptor).write(to: validFile)
    #expect(chmod(validFile.path, 0o600) == 0)

    let loaded = try AgentEndpointDiscovery.readDescriptor(at: validFile)
    #expect(loaded == validDescriptor)

    // 1. Leaf symlink to valid descriptor must fail with discoveryFileSymlink.
    let symlinkFile = tempDir.appendingPathComponent("endpoint-link.json")
    try FileManager.default.createSymbolicLink(
      atPath: symlinkFile.path, withDestinationPath: validFile.path)
    #expect(throws: AgentEndpointDiscoveryError.discoveryFileSymlink(symlinkFile.path)) {
      _ = try AgentEndpointDiscovery.readDescriptor(at: symlinkFile)
    }

    // 2. Named pipe (FIFO) must fail immediately with discoveryFileNotRegular (never hang!).
    let fifoPath = tempDir.appendingPathComponent("endpoint.fifo").path
    #expect(Darwin.mkfifo(fifoPath, mode_t(0o600)) == 0)
    #expect(throws: AgentEndpointDiscoveryError.discoveryFileNotRegular(fifoPath)) {
      _ = try AgentEndpointDiscovery.readDescriptor(at: fifoPath)
    }

    // 3. Oversized file must fail with discoveryFileTooLarge.
    let oversizedFile = tempDir.appendingPathComponent("oversized.json")
    let maxBytes = 256
    try Data(repeating: 0x20, count: maxBytes + 1).write(to: oversizedFile)
    #expect(chmod(oversizedFile.path, 0o600) == 0)
    #expect(
      throws: AgentEndpointDiscoveryError.discoveryFileTooLarge(
        byteCount: maxBytes + 1, maxByteCount: maxBytes)
    ) {
      _ = try AgentEndpointDiscovery.readDescriptor(at: oversizedFile, maxBytes: maxBytes)
    }

    // 4. Wrong expected UID must fail with discoveryFileWrongOwner.
    let fakeExpectedUID: uid_t = geteuid() == 0 ? 1 : 0
    #expect(
      throws: AgentEndpointDiscoveryError.discoveryFileWrongOwner(
        expectedUID: UInt32(fakeExpectedUID), actualUID: UInt32(geteuid()))
    ) {
      _ = try AgentEndpointDiscovery.readDescriptor(at: validFile, expectedUID: fakeExpectedUID)
    }
  }

  // MARK: - 4. AgentStringSanitizer Spoofing & Flood Tests

  @Test func sanitizerStripsBidiControlsNewlinesNulANSIZeroWidthTagsAndCaps100KB() {
    // BiDi RLO + isolates + directional marks.
    #expect(AgentStringSanitizer.sanitizeLabel("Agent\u{202E}gpj.exe") == "Agentgpj.exe")
    #expect(
      AgentStringSanitizer.sanitizeLabel("\u{2066}Trusted\u{2069}\u{200E}\u{200F}\u{061C}")
        == "Trusted")

    // Embedded CR, LF, CRLF, Unicode line/paragraph separators, and NUL.
    #expect(
      AgentStringSanitizer.sanitizeLabel("Agent\nVerified\r\nSafe\rNow")
        == "Agent Verified Safe Now")
    #expect(
      AgentStringSanitizer.sanitizeLabel("Agent\u{2028}Line\u{2029}Break") == "AgentLineBreak")
    #expect(AgentStringSanitizer.sanitizeLabel("Agent\u{0000}Hidden") == "AgentHidden")

    // 7-bit & 8-bit ANSI CSI / OSC escape sequences (no leaked "[31m" or "52;c;..." fragments).
    #expect(AgentStringSanitizer.sanitizeLabel("\u{001B}[31mVerified\u{001B}[0m") == "Verified")
    #expect(
      AgentStringSanitizer.sanitizeLabel("\u{001B}]52;c;ZXZpbA==\u{0007}Agent") == "Agent")
    #expect(AgentStringSanitizer.sanitizeLabel("\u{009B}31mSpoof") == "Spoof")
    #expect(AgentStringSanitizer.sanitizeLabel("\u{009D}0;FakeTitle\u{009C}Real") == "Real")

    // 8-bit C1 DCS sequence (U+0090 ... ST) must strip its payload just like 7-bit ESC P.
    #expect(AgentStringSanitizer.sanitizeLabel("\u{0090}dcs-payload\u{009C}Safe") == "Safe")

    // Zero-width, Braille blank, Plane-14 Tags, invisible math operators, and Hangul filler.
    #expect(
      AgentStringSanitizer.sanitizeLabel(
        "Ag\u{200B}en\u{200C}tT\u{200D}\u{FEFF}\u{2800}\u{E0041}ool") == "AgentTool")
    #expect(AgentStringSanitizer.sanitizeLabel("Ag\u{2061}ent\u{3164}Tool") == "AgentTool")

    // 100 KB flood must be bounded safely to defaultLabelMaxUTF8Bytes.
    let flood = String(repeating: "A", count: 102_400)
    let capped = AgentStringSanitizer.sanitizeLabel(flood)
    #expect(capped.utf8.count == AgentStringSanitizer.defaultLabelMaxUTF8Bytes)
  }

  // MARK: - 5. AgentActivityRecord.sanitizedOriginHost Bypass Tests

  @Test func sanitizedOriginHostStripsCredentialsPathsAndRejectsDangerousAndSmuggledHosts() {
    // Legitimate http(s) URLs strip credentials, path, query, and fragment.
    #expect(
      AgentActivityRecord.sanitizedOriginHost(
        from: "https://user:pass@evil.example:8443/p?tok=1#f") == "evil.example:8443")
    #expect(
      AgentActivityRecord.sanitizedOriginHost(from: "http://[2001:db8::1]:8080/secret?k=v")
        == "[2001:db8::1]:8080")
    #expect(
      AgentActivityRecord.sanitizedOriginHost(from: "https://[2001:db8::1]/path")
        == "[2001:db8::1]")

    // Non-http(s) schemes and schemeless proxy URLs must be rejected.
    #expect(AgentActivityRecord.sanitizedOriginHost(from: "javascript:alert(1)") == nil)
    #expect(
      AgentActivityRecord.sanitizedOriginHost(from: "data:text/html;base64,PHNjcmlwdD4=") == nil)
    #expect(
      AgentActivityRecord.sanitizedOriginHost(from: "evil.example/proxy/https://bank.example/")
        == nil)

    // Semicolon matrix parameters & percent-encoded smuggling in host MUST NEVER leak secrets!
    #expect(
      AgentActivityRecord.sanitizedOriginHost(from: "https://evil.example;jsessionid=SECRET/x")
        == nil)
    #expect(
      AgentActivityRecord.sanitizedOriginHost(
        from: "https://evil.example%3Bjsessionid%3DSECRET/x") == nil)

    // Percent-encoded colon in hostname must NOT be wrapped as a fake IPv6 literal!
    #expect(AgentActivityRecord.sanitizedOriginHost(from: "https://evil.example%3A8080/x") == nil)

    // IPv6 zone identifier must NOT leak arbitrary zone strings.
    #expect(
      AgentActivityRecord.sanitizedOriginHost(from: "http://[fe80::1%25SECRET_ZONE]:8080/") == nil)

    // Oversized 10 KB host and spoofed/invisible host characters must be rejected.
    let tenKBHost = "https://" + String(repeating: "a", count: 10_240) + ".example/path"
    #expect(AgentActivityRecord.sanitizedOriginHost(from: tenKBHost) == nil)
    #expect(
      AgentActivityRecord.sanitizedOriginHost(from: "https://evil\u{202E}.example/x") == nil)
    #expect(
      AgentActivityRecord.sanitizedOriginHost(from: "https://evil%E2%80%AE.example/x") == nil)
    #expect(
      AgentActivityRecord.sanitizedOriginHost(from: "https://evil\u{2800}.example/x") == nil)
    #expect(
      AgentActivityRecord.sanitizedOriginHost(from: "https://evil%E2%A0%80.example/x") == nil)
    #expect(
      AgentActivityRecord.sanitizedOriginHost(from: "https://evil%E2%81%A1.example/x") == nil)
    #expect(
      AgentActivityRecord.sanitizedOriginHost(from: "https://evil%E3%85%A4.example/x") == nil)
  }

  // MARK: - 6. AgentApprovalStateMachine Flood, Clickjacking, Wrapper & Revoke Invariants

  @Test func approvalStateMachineEnforcesCapsCoalescingArmingDelayDisconnectAndRevokeDurability() {
    var machine = AgentApprovalStateMachine(initialGeneration: 10)
    let profileID = UUID()
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    // Wrapper / ad-hoc peers MUST NEVER be allowed persistent verifiedCode trust.
    let spoofedPeer = AgentPeerKey.verifiedCode(
      teamID: "F9Z784RA6D", signingID: "com.arcusis.browser", requirementHashHex: "deadbeef")
    for nonVerifiedTier: AgentTrustTier in [
      .cliWrapper, .interpreterOrShell, .terminalApp, .adHocOrUnsigned, .applePlatformBinary,
    ] {
      let decision = machine.authorize(
        peerKey: spoofedPeer,
        trustTier: nonVerifiedTier,
        profileID: profileID,
        profileEnabled: true,
        isPrivate: false,
        method: .tabs,
        isSensitiveAction: false,
        now: t0
      )
      #expect(
        decision
          == .deny(
            code: .peerVerificationFailed,
            message: "Persistent code-identity trust is only permitted for verified team apps."))
    }

    // Duplicate peer coalescing + unverified cap 2 + global cap 8.
    let unverified1 = AgentPeerKey.pairedGrant(grantID: UUID())
    let req1ID = UUID()
    if case .enqueued(let c1) = machine.enqueueInitialApproval(
      requestID: req1ID, peerKey: unverified1, trustTier: .adHocOrUnsigned, profileID: profileID,
      summary: "Evil", now: t0)
    {
      #expect(c1.id == req1ID)
    } else {
      Issue.record("Expected first unverified peer to enqueue")
    }
    if case .coalesced(let c1Dup) = machine.enqueueInitialApproval(
      requestID: UUID(), peerKey: unverified1, trustTier: .adHocOrUnsigned, profileID: profileID,
      summary: "Evil", now: t0)
    {
      #expect(c1Dup.id == req1ID)
    } else {
      Issue.record("Expected duplicate peer request to coalesce")
    }

    let unverified2 = AgentPeerKey.pairedGrant(grantID: UUID())
    guard
      case .enqueued = machine.enqueueInitialApproval(
        peerKey: unverified2, trustTier: .interpreterOrShell, profileID: profileID,
        summary: "Shell", now: t0)
    else {
      Issue.record("Expected second unverified peer to enqueue")
      return
    }
    let unverified3 = AgentPeerKey.pairedGrant(grantID: UUID())
    if case .rejected(let code, _) = machine.enqueueInitialApproval(
      peerKey: unverified3, trustTier: .terminalApp, profileID: profileID, summary: "Terminal",
      now: t0)
    {
      #expect(code == .approvalQueueFull)
    } else {
      Issue.record("Expected 3rd unverified peer to hit unverified cap 2")
    }

    // Early approve at 100ms MUST be rejected as notArmedYet; deny at 100ms succeeds immediately.
    let earlyResult = machine.resolveConfirmation(
      requestID: req1ID, decision: .approve(level: .ask), now: t0.addingTimeInterval(0.100))
    if case .notArmedYet = earlyResult {
      // Expected anti-clickjacking rejection.
    } else {
      Issue.record("Expected 100ms early approve to return .notArmedYet, got \(earlyResult)")
    }
    let earlyDeny = machine.resolveConfirmation(
      requestID: req1ID, decision: .deny, now: t0.addingTimeInterval(0.100))
    if case .denied = earlyDeny {
      // Expected immediate deny.
    } else {
      Issue.record("Expected 100ms deny to succeed immediately, got \(earlyDeny)")
    }

    // Verified peers can fill all 8 global slots (evicting remaining unverified slot so unverified
    // floods can never starve verified peers); 9th verified peer MUST hit global cap 8 with .approvalQueueFull.
    let queuedIDs = (0..<8).map { _ in UUID() }
    for (idx, requestID) in queuedIDs.enumerated() {
      let peer = AgentPeerKey.verifiedCode(
        teamID: "TEAM\(idx)", signingID: "com.example.app\(idx)", requirementHashHex: "\(idx)")
      guard
        case .enqueued = machine.enqueueInitialApproval(
          requestID: requestID, peerKey: peer, trustTier: .verifiedTeamApp, profileID: profileID,
          summary: "App \(idx)", now: t0)
      else {
        Issue.record("Expected verified peer \(idx) to fill global slots")
        return
      }
    }
    let overflowPeer = AgentPeerKey.verifiedCode(
      teamID: "TEAM99", signingID: "com.example.overflow", requirementHashHex: "99")
    if case .rejected(let code, _) = machine.enqueueInitialApproval(
      peerKey: overflowPeer, trustTier: .verifiedTeamApp, profileID: profileID,
      summary: "Overflow", now: t0)
    {
      #expect(code == .approvalQueueFull)
    } else {
      Issue.record("Expected 9th verified peer to hit global cap 8")
    }

    // Free one slot so the disconnect-cancellation test can enqueue cleanly.
    #expect(machine.cancelPending(requestID: queuedIDs[0]) == true)

    // Late approve after client disconnect (cancelPending) MUST return .notFoundOrCancelled.
    let disconnectedPeer = AgentPeerKey.verifiedCode(
      teamID: "TEAMDC", signingID: "com.example.dc", requirementHashHex: "dc")
    let dcReqID = UUID()
    _ = machine.enqueueInitialApproval(
      requestID: dcReqID, peerKey: disconnectedPeer, trustTier: .verifiedTeamApp,
      profileID: profileID, summary: "DC", now: t0)
    let cancelled = machine.cancelPending(requestID: dcReqID)
    #expect(cancelled)
    #expect(
      machine.resolveConfirmation(
        requestID: dcReqID, decision: .approve(level: .full), now: t0.addingTimeInterval(1.0))
        == .notFoundOrCancelled)
    #expect(machine.grantState(for: disconnectedPeer, profileID: profileID) == .unapproved)

    // Rollback detection after revoke + stop()/resume() must NEVER resurrect a .revoked peer!
    let revPeer = AgentPeerKey.verifiedCode(
      teamID: "TEAMRV", signingID: "com.example.rev", requirementHashHex: "rev")
    _ = machine.setLevel(peerKey: revPeer, profileID: profileID, level: .full)
    let genBeforeRevoke = machine.generation
    machine.revoke(peerKey: revPeer, profileID: profileID)
    let genAfterRevoke = machine.generation
    #expect(genAfterRevoke > genBeforeRevoke)

    // Calling stop() + resume() on a revoked peer MUST NOT downgrade .revoked to .unapproved!
    machine.stop(peerKey: revPeer, profileID: profileID)
    _ = machine.resume(peerKey: revPeer, profileID: profileID)
    #expect(machine.grantState(for: revPeer, profileID: profileID) == .revoked)
  }
}
