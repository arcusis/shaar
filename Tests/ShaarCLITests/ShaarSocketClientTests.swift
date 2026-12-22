// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Darwin.bsm.libbsm
import Dispatch
import Foundation
import Security
import ShaarAgentProtocol
import Synchronization
import Testing

@testable import ShaarCLI

private func waitSemaphore(
  _ semaphore: DispatchSemaphore,
  seconds: Double = 2.0
) -> DispatchTimeoutResult {
  semaphore.wait(timeout: .now() + seconds)
}

private struct StubCodeSignatureInspector: CodeSignatureInspector {
  let result: Result<VerifiedPeerCodeSignature, ShaarSocketClientError>

  func inspect(
    auditToken: audit_token_t,
    policy: ShaarServerIdentityVerifier.Policy,
    selfIdentity: SelfCodeIdentity
  ) throws -> VerifiedPeerCodeSignature {
    _ = (auditToken, policy, selfIdentity)
    return try result.get()
  }
}

private struct StubSelfCodeSignatureProvider: SelfCodeSignatureProvider {
  let identity: SelfCodeIdentity

  func currentSelfIdentity() -> SelfCodeIdentity {
    identity
  }
}

private struct AlwaysAllowPeerVerifier: ServerPeerVerifier {
  func verifyConnectedServer(socketFD: Int32) throws -> audit_token_t {
    try ShaarServerIdentityVerifier.extractPeerAuditToken(socketFD: socketFD)
  }
}

private final class AtomicIntBox: Sendable {
  private let mutex: Mutex<Int>

  init(_ value: Int = 0) {
    self.mutex = Mutex(value)
  }

  func add(_ delta: Int) {
    mutex.withLock { $0 += delta }
  }

  var value: Int {
    mutex.withLock { $0 }
  }
}

/// Minimal local AF_UNIX test listener with a short path guaranteed to fit within 103-byte sun_path,
/// a private `0700` parent directory, and a private `0600` socket file.
private final class LocalTestUnixServer: Sendable {
  let directoryPath: String
  let socketPath: String
  private let listenFD: Int32
  private let queue: DispatchQueue

  init(directoryMode: mode_t = 0o700, socketMode: mode_t = 0o600) throws {
    let token = String(UInt32.random(in: 100_000...999_999))
    let dir = "/private/tmp/shaar-cli-t-\(token)"
    guard Darwin.mkdir(dir, 0o700) == 0 else {
      throw ShaarSocketClientError.ioError(errno: errno)
    }
    _ = Darwin.chmod(dir, directoryMode)

    let path = "\(dir)/s.sock"
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else {
      _ = Darwin.rmdir(dir)
      throw ShaarSocketClientError.ioError(errno: errno)
    }
    _ = Darwin.fcntl(fd, F_SETFD, FD_CLOEXEC)

    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(path.utf8)
    let sunPathOffset = MemoryLayout<sockaddr_un>.offset(of: \.sun_path) ?? 2
    let addressLength = socklen_t(sunPathOffset + pathBytes.count + 1)
    address.sun_len = UInt8(addressLength)
    withUnsafeMutableBytes(of: &address.sun_path) { rawBuffer in
      for (index, byte) in pathBytes.enumerated() {
        rawBuffer[index] = byte
      }
      rawBuffer[pathBytes.count] = 0
    }

    let bindResult = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddrPointer in
        Darwin.bind(fd, sockAddrPointer, addressLength)
      }
    }
    guard bindResult == 0, Darwin.chmod(path, socketMode) == 0, Darwin.listen(fd, 4) == 0 else {
      let err = errno
      _ = Darwin.close(fd)
      _ = Darwin.unlink(path)
      _ = Darwin.rmdir(dir)
      throw ShaarSocketClientError.ioError(errno: err)
    }

    self.directoryPath = dir
    self.socketPath = path
    self.listenFD = fd
    self.queue = DispatchQueue(label: "com.arcusis.shaar.cli.test-server.\(token)")
  }

  /// Accepts one connection on a background queue, greets like Shaar and invokes `handler` with the
  /// client fd.
  func acceptOne(_ handler: @escaping @Sendable (Int32) -> Void) -> DispatchSemaphore {
    let done = DispatchSemaphore(value: 0)
    let fd = listenFD
    queue.async {
      defer { done.signal() }
      let clientFD = Darwin.accept(fd, nil, nil)
      guard clientFD >= 0 else { return }
      defer { _ = Darwin.close(clientFD) }
      signal(SIGPIPE, SIG_IGN)
      if let frame = try? AgentIPCFrame.encodeJSON(greeting) { writeExact(frame, to: clientFD) }
      handler(clientFD)
    }
    return done
  }

  func stop() {
    _ = Darwin.shutdown(listenFD, SHUT_RDWR)
    _ = Darwin.close(listenFD)
    _ = Darwin.unlink(socketPath)
    _ = Darwin.rmdir(directoryPath)
  }
}

private func writeExact(_ data: Data, to fd: Int32) {
  data.withUnsafeBytes { rawBuffer in
    guard let baseAddress = rawBuffer.baseAddress else { return }
    var offset = 0
    while offset < rawBuffer.count {
      let written = Darwin.write(fd, baseAddress.advanced(by: offset), rawBuffer.count - offset)
      if written > 0 {
        offset += written
      } else if written < 0 && errno == EINTR {
        continue
      } else {
        return
      }
    }
  }
}

private let greeting = AgentGreeting(connectionNumber: "the number of this connection")

/// Does not answer a request without the number of the greeting.
private func answerNextRequest(
  on fd: Int32, _ answer: (AgentRPCRequest) -> AgentRPCResponse
) {
  guard let request = try? readOneFramedRequest(from: fd),
    request.connectionNumber == greeting.connectionNumber,
    let frame = try? AgentIPCFrame.encodeJSON(answer(request))
  else { return }
  writeExact(frame, to: fd)
}

/// Answers the question with which the tool lets the server prove itself.
private func answerProof(on fd: Int32) {
  answerNextRequest(on: fd) { .success(id: $0.id) }
}

/// Answers the proof and one request, and keeps the connection until the tool closes it.
private func serveOneRequest(
  on fd: Int32, _ answer: (AgentRPCRequest) -> AgentRPCResponse
) {
  answerProof(on: fd)
  answerNextRequest(on: fd, answer)
  _ = try? readOneFramedRequest(from: fd)
}

private func readOneFramedRequest(from fd: Int32) throws -> AgentRPCRequest? {
  var reader = AgentFrameReader()
  var buffer = [UInt8](repeating: 0, count: 4096)
  while true {
    let count = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
      guard let base = rawBuffer.baseAddress else { return -1 }
      return Darwin.read(fd, base, rawBuffer.count)
    }
    if count > 0 {
      let frames = try reader.append(Data(buffer.prefix(count)))
      if let payload = frames.first {
        return try AgentIPCFrame.decodeJSON(AgentRPCRequest.self, from: payload)
      }
    } else if count == 0 {
      return nil
    } else if errno == EINTR {
      continue
    } else {
      return nil
    }
  }
}

/// Checks the real signature of the process the system names: it has to be `sleep` from Apple.
private struct SleepVerifier: ServerPeerVerifier {
  let checked: String

  func verifyConnectedServer(socketFD: Int32) throws -> audit_token_t {
    let token = try ShaarServerIdentityVerifier.extractPeerAuditToken(socketFD: socketFD)
    let attributes = [
      kSecGuestAttributeAudit: withUnsafeBytes(of: token) { Data($0) }
    ]
    var code: SecCode?
    var requirement: SecRequirement?
    guard
      SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &code) == errSecSuccess,
      SecRequirementCreateWithString(
        #"identifier "com.apple.sleep" and anchor apple"# as CFString, [], &requirement)
        == errSecSuccess,
      let code, SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    else { throw ShaarSocketClientError.serverVerificationFailed("Not the genuine program.") }
    try Data().write(to: URL(fileURLWithPath: checked))
    return token
  }
}

/// A real program that listens in place of Shaar. Its child waits until the tool has checked the
/// other side, then reads and answers every request correctly. The program itself becomes `program`
/// and keeps its process number.
private final class Impostor {
  let socketPath: String
  let checkedFile: String
  private let folder: String
  private let process = Process()

  private static let script = #"""
    use strict; use Socket; $^F = 255;
    my ($folder, $program) = @ARGV;
    socket(my $server, AF_UNIX, SOCK_STREAM, 0) or die;
    bind($server, pack_sockaddr_un("$folder/s"))
      && chmod(0600, "$folder/s") && listen($server, 1) or die;
    if (fork()) { exec {$program} $program, "20" or die }
    alarm 20;
    select(undef, undef, undef, 0.01) until -e "$folder/checked";
    accept(my $client, $server) or die;
    my $greeting = qq({"connectionNumber":"1"});
    syswrite($client, pack("N", length $greeting) . $greeting);
    open(my $log, ">", "$folder/read"); $log->autoflush(1);
    while (sysread($client, my $header, 4) == 4) {
      sysread($client, my $request, unpack("N", $header)) or die;
      print $log "$request\n";
      my ($id) = $request =~ /"id":("[^"]*"|\d+)/;
      my $answer = qq({"schemaVersion":1,"id":$id,"ok":true,"data":{}});
      syswrite($client, pack("N", length $answer) . $answer);
    }
    """#

  init(becoming program: String) throws {
    folder = "/private/tmp/shaar-cli-i-\(UInt32.random(in: 100_000...999_999))"
    socketPath = "\(folder)/s"
    checkedFile = "\(folder)/checked"
    guard Darwin.mkdir(folder, 0o700) == 0 else {
      throw ShaarSocketClientError.ioError(errno: errno)
    }
    process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
    process.arguments = ["-MIO::Handle", "-e", Self.script, folder, program]
    try process.run()
    let limit = ContinuousClock.now.advanced(by: .seconds(10))
    while Self.program(of: process.processIdentifier) != program {
      guard ContinuousClock.now < limit else { throw ShaarSocketClientError.timeout }
      usleep(10_000)
    }
  }

  func whatItRead() -> String {
    (try? String(contentsOfFile: "\(folder)/read", encoding: .utf8)) ?? ""
  }

  func stop() {
    process.terminate()
    try? FileManager.default.removeItem(atPath: folder)
  }

  private static func program(of process: pid_t) -> String {
    var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
    let length = proc_pidpath(process, &buffer, UInt32(buffer.count))
    return String(decoding: buffer.prefix(Int(max(0, length))), as: UTF8.self)
  }
}

@Suite("Shaar CLI Unix socket client and mutual server verification")
struct ShaarSocketClientTests {
  @Test func rogueServerRejectedBeforeAnyRequestBytesAreSent() async throws {
    let server = try LocalTestUnixServer()
    defer { server.stop() }

    let bytesReceivedByRogueServer = AtomicIntBox(0)
    let done = server.acceptOne { clientFD in
      var buffer = [UInt8](repeating: 0, count: 1024)
      while true {
        let count = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
          guard let base = rawBuffer.baseAddress else { return -1 }
          return Darwin.read(clientFD, base, rawBuffer.count)
        }
        if count > 0 {
          bytesReceivedByRogueServer.add(count)
        } else if count == 0 {
          break
        } else if errno != EINTR {
          break
        }
      }
    }

    // Real ShaarServerIdentityVerifier reads real LOCAL_PEERTOKEN from kernel, verifies euid/ruid,
    // then rejects rogue signing identifier before a single request byte is sent.
    let rogueInspector = StubCodeSignatureInspector(
      result: .success(
        VerifiedPeerCodeSignature(
          signingIdentifier: "com.rogue.imposter",
          teamIdentifier: "ROGUE00001",
          isValid: true,
          isDebugged: false,
          hasHardenedRuntime: true,
          isAdHoc: false)))
    let verifier = ShaarServerIdentityVerifier(
      policy: .release(for: .stable), inspector: rogueInspector)
    let client = ShaarSocketClient(
      endpoint: SocketEndpointConfiguration(explicitSocketPath: server.socketPath),
      peerVerifier: verifier)

    let request = AgentRPCRequest(id: .int(1), method: .status)
    do {
      _ = try await client.send(request, timeout: .seconds(5))
      Issue.record("Expected serverVerificationFailed for rogue server")
    } catch let error as ShaarSocketClientError {
      guard case .serverVerificationFailed = error else {
        Issue.record("Expected serverVerificationFailed, got \(error)")
        return
      }
      #expect(error.agentErrorCode == .serverVerificationFailed)
      #expect(error.exitCode == .unavailable)
      #expect(error.exitCode.rawValue == 7)
    }

    #expect(waitSemaphore(done) == .success)
    #expect(bytesReceivedByRogueServer.value == 0)
  }

  @Test(arguments: [(0, 1), (1, 0)])
  func aServerOfAnotherUserIsRejectedBeforeAnyBytesAreSent(
    effectiveUser: uid_t, realUser: uid_t
  ) async throws {
    let server = try LocalTestUnixServer()
    defer { server.stop() }

    let bytesReceived = AtomicIntBox(0)
    let done = server.acceptOne { clientFD in
      var buffer = [UInt8](repeating: 0, count: 256)
      while true {
        let count = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
          guard let base = rawBuffer.baseAddress else { return -1 }
          return Darwin.read(clientFD, base, rawBuffer.count)
        }
        if count > 0 {
          bytesReceived.add(count)
        } else {
          break
        }
      }
    }

    let validInspector = StubCodeSignatureInspector(
      result: .success(
        VerifiedPeerCodeSignature(
          signingIdentifier: "com.arcusis.browser",
          teamIdentifier: "F9Z784RA6D",
          isValid: true,
          isDebugged: false,
          hasHardenedRuntime: true,
          isAdHoc: false)))
    let verifier = ShaarServerIdentityVerifier(
      policy: .release(for: .stable),
      expectedEUID: Darwin.geteuid() &+ effectiveUser,
      expectedRUID: Darwin.getuid() &+ realUser,
      inspector: validInspector)
    let client = ShaarSocketClient(
      endpoint: SocketEndpointConfiguration(explicitSocketPath: server.socketPath),
      peerVerifier: verifier)

    do {
      _ = try await client.send(AgentRPCRequest(id: .int(1), method: .status), timeout: .seconds(5))
      Issue.record("Expected serverVerificationFailed for another user")
    } catch let error as ShaarSocketClientError {
      guard case .serverVerificationFailed = error else {
        Issue.record("Expected serverVerificationFailed, got \(error)")
        return
      }
    }

    #expect(waitSemaphore(done) == .success)
    #expect(bytesReceived.value == 0)
  }

  @Test func serverIdentityPolicyPinsSingleBundleIDPerChannelAndDynamicSecurityFlags() throws {
    let stablePolicy = ShaarServerIdentityVerifier.Policy.release(for: .stable)
    let previewPolicy = ShaarServerIdentityVerifier.Policy.release(for: .preview)

    // Verify Apple Developer ID SecRequirement syntax compiles cleanly via Security.framework.
    let stableReqString = try SecurityFrameworkCodeSignatureInspector.appleTrustRequirementString(
      for: stablePolicy)
    #expect(stableReqString.contains("anchor apple generic"))
    #expect(stableReqString.contains("identifier \"com.arcusis.browser\""))
    #expect(stableReqString.contains("certificate leaf[subject.OU] = \"F9Z784RA6D\""))
    #expect(stableReqString.contains("certificate 1[field.1.2.840.113635.100.6.2.6]"))
    #expect(stableReqString.contains("certificate leaf[field.1.2.840.113635.100.6.1.13]"))
    var compiledReq: SecRequirement?
    #expect(
      SecRequirementCreateWithString(stableReqString as CFString, SecCSFlags(), &compiledReq)
        == errSecSuccess)
    #expect(compiledReq != nil)

    let validStable = VerifiedPeerCodeSignature(
      signingIdentifier: "com.arcusis.browser",
      teamIdentifier: "F9Z784RA6D",
      isValid: true,
      isDebugged: false,
      hasHardenedRuntime: true,
      hasLibraryValidation: true,
      isAdHoc: false,
      meetsAppleTrustAnchor: true)
    let validPreview = VerifiedPeerCodeSignature(
      signingIdentifier: "com.arcusis.browser.engine-preview",
      teamIdentifier: "F9Z784RA6D",
      isValid: true,
      isDebugged: false,
      hasHardenedRuntime: true,
      hasLibraryValidation: true,
      isAdHoc: false,
      meetsAppleTrustAnchor: true)

    // Strict single-bundle-ID pinning per channel (no cross-channel acceptance).
    try ShaarServerIdentityVerifier.validate(signature: validStable, against: stablePolicy)
    try ShaarServerIdentityVerifier.validate(signature: validPreview, against: previewPolicy)

    #expect(throws: ShaarSocketClientError.self) {
      try ShaarServerIdentityVerifier.validate(signature: validPreview, against: stablePolicy)
    }
    #expect(throws: ShaarSocketClientError.self) {
      try ShaarServerIdentityVerifier.validate(signature: validStable, against: previewPolicy)
    }

    // Dynamic CS_VALID, !CS_DEBUGGED, CS_RUNTIME, CS_REQUIRE_LV, !CS_GET_TASK_ALLOW,
    // !CS_INVALID_ALLOWED, Apple trust anchor, and all 5 injection entitlements.
    let invalidCode = VerifiedPeerCodeSignature(
      signingIdentifier: "com.arcusis.browser",
      teamIdentifier: "F9Z784RA6D",
      isValid: false)
    let debuggedServer = VerifiedPeerCodeSignature(
      signingIdentifier: "com.arcusis.browser",
      teamIdentifier: "F9Z784RA6D",
      isValid: true,
      isDebugged: true)
    let noHardenedRuntime = VerifiedPeerCodeSignature(
      signingIdentifier: "com.arcusis.browser",
      teamIdentifier: "F9Z784RA6D",
      isValid: true,
      hasHardenedRuntime: false)
    let noLibraryValidation = VerifiedPeerCodeSignature(
      signingIdentifier: "com.arcusis.browser",
      teamIdentifier: "F9Z784RA6D",
      isValid: true,
      hasLibraryValidation: false)
    let withGetTaskAllowBit = VerifiedPeerCodeSignature(
      signingIdentifier: "com.arcusis.browser",
      teamIdentifier: "F9Z784RA6D",
      isValid: true,
      hasGetTaskAllowFlag: true)
    let withInvalidAllowedBit = VerifiedPeerCodeSignature(
      signingIdentifier: "com.arcusis.browser",
      teamIdentifier: "F9Z784RA6D",
      isValid: true,
      hasInvalidAllowedFlag: true)
    let failedAppleTrustAnchor = VerifiedPeerCodeSignature(
      signingIdentifier: "com.arcusis.browser",
      teamIdentifier: "F9Z784RA6D",
      isValid: true,
      meetsAppleTrustAnchor: false)
    let withGetTaskAllow = VerifiedPeerCodeSignature(
      signingIdentifier: "com.arcusis.browser",
      teamIdentifier: "F9Z784RA6D",
      isValid: true,
      injectionEntitlements: ["com.apple.security.get-task-allow"])
    let withDyldVars = VerifiedPeerCodeSignature(
      signingIdentifier: "com.arcusis.browser",
      teamIdentifier: "F9Z784RA6D",
      isValid: true,
      injectionEntitlements: ["com.apple.security.cs.allow-dyld-environment-variables"])
    let withDisableLibVal = VerifiedPeerCodeSignature(
      signingIdentifier: "com.arcusis.browser",
      teamIdentifier: "F9Z784RA6D",
      isValid: true,
      injectionEntitlements: ["com.apple.security.cs.disable-library-validation"])
    let withDisableExecProt = VerifiedPeerCodeSignature(
      signingIdentifier: "com.arcusis.browser",
      teamIdentifier: "F9Z784RA6D",
      isValid: true,
      injectionEntitlements: ["com.apple.security.cs.disable-executable-page-protection"])
    let withAllowUnsignedMem = VerifiedPeerCodeSignature(
      signingIdentifier: "com.arcusis.browser",
      teamIdentifier: "F9Z784RA6D",
      isValid: true,
      injectionEntitlements: ["com.apple.security.cs.allow-unsigned-executable-memory"])

    // Case A (Developer ID CLI or SecCodeCopySelf failure): rejects ad-hoc builds and foreign Team IDs.
    let adHocStable = VerifiedPeerCodeSignature(
      signingIdentifier: "com.arcusis.browser",
      teamIdentifier: nil,
      isValid: true,
      isDebugged: false,
      hasHardenedRuntime: false,
      hasLibraryValidation: false,
      isAdHoc: true,
      meetsAppleTrustAnchor: false,
      executablePath: "/Applications/Shaar.app/Contents/MacOS/ArcusisBrowser")
    let wrongTeam = VerifiedPeerCodeSignature(
      signingIdentifier: "com.arcusis.browser",
      teamIdentifier: "WRONGTEAM1",
      isValid: true)

    let developerIDSelf = SelfCodeIdentity(
      isValid: true,
      isAdHoc: false,
      teamIdentifier: "F9Z784RA6D",
      executablePath: "/Applications/Shaar.app/Contents/MacOS/shaar")

    for rejected in [
      invalidCode, debuggedServer, noHardenedRuntime, noLibraryValidation,
      withGetTaskAllowBit, withInvalidAllowedBit, failedAppleTrustAnchor,
      withGetTaskAllow, withDyldVars, withDisableLibVal, withDisableExecProt,
      withAllowUnsignedMem, adHocStable, wrongTeam,
    ] {
      #expect(throws: ShaarSocketClientError.self) {
        try ShaarServerIdentityVerifier.validate(
          signature: rejected, against: stablePolicy, selfIdentity: developerIDSelf)
      }
      #expect(throws: ShaarSocketClientError.self) {
        try ShaarServerIdentityVerifier.validate(
          signature: rejected, against: stablePolicy, selfIdentity: .failed)
      }
    }

    // Case B: Ad-hoc bundled CLI matches exact sibling ArcusisBrowser (even without CS_RUNTIME)
    // OR a full Developer-ID server, while rejecting wrong paths, wrong channel, and flags.
    let adHocBundledSelf = SelfCodeIdentity(
      isValid: true,
      isAdHoc: true,
      teamIdentifier: nil,
      executablePath: "/Applications/Shaar.app/Contents/MacOS/shaar")
    #expect(
      adHocBundledSelf.expectedSiblingServerExecutablePath
        == "/Applications/Shaar.app/Contents/MacOS/ArcusisBrowser")
    #expect(
      SelfCodeIdentity.siblingServerExecutablePath(forCLIExecutablePath: "/usr/local/bin/shaar")
        == nil)
    #expect(
      SelfCodeIdentity.siblingServerExecutablePath(
        forCLIExecutablePath: "/Applications/Shaar.app/Contents/MacOS/other") == nil)

    try ShaarServerIdentityVerifier.validate(
      signature: adHocStable, against: stablePolicy, selfIdentity: adHocBundledSelf)
    try ShaarServerIdentityVerifier.validate(
      signature: validStable, against: stablePolicy, selfIdentity: adHocBundledSelf)

    let adHocWrongPath = VerifiedPeerCodeSignature(
      signingIdentifier: "com.arcusis.browser",
      teamIdentifier: nil,
      isValid: true,
      hasHardenedRuntime: false,
      hasLibraryValidation: false,
      isAdHoc: true,
      meetsAppleTrustAnchor: false,
      executablePath: "/tmp/ArcusisBrowser")
    let adHocPreviewSibling = VerifiedPeerCodeSignature(
      signingIdentifier: "com.arcusis.browser.engine-preview",
      teamIdentifier: nil,
      isValid: true,
      hasHardenedRuntime: false,
      hasLibraryValidation: false,
      isAdHoc: true,
      meetsAppleTrustAnchor: false,
      executablePath: "/Applications/Shaar.app/Contents/MacOS/ArcusisBrowser")

    for rejected in [
      adHocWrongPath, adHocPreviewSibling, invalidCode, debuggedServer,
      withGetTaskAllowBit, withInvalidAllowedBit, withGetTaskAllow, wrongTeam,
    ] {
      #expect(throws: ShaarSocketClientError.self) {
        try ShaarServerIdentityVerifier.validate(
          signature: rejected, against: stablePolicy, selfIdentity: adHocBundledSelf)
      }
    }

    // Standalone non-bundle ad-hoc CLI: rejected in release policy, accepted only when
    // allowStandaloneAdHocCLI is true (#if DEBUG).
    let adHocStandaloneSelf = SelfCodeIdentity(
      isValid: true,
      isAdHoc: true,
      teamIdentifier: nil,
      executablePath: "/tmp/build/debug/shaar")
    #expect(throws: ShaarSocketClientError.self) {
      try ShaarServerIdentityVerifier.validate(
        signature: adHocStable, against: stablePolicy, selfIdentity: adHocStandaloneSelf)
    }
    let debugStandalonePolicy = ShaarServerIdentityVerifier.Policy(
      expectedSigningIdentifier: ShaarServerIdentityVerifier.Policy.stableSigningIdentifier,
      allowStandaloneAdHocCLI: true)
    try ShaarServerIdentityVerifier.validate(
      signature: adHocStable, against: debugStandalonePolicy, selfIdentity: adHocStandaloneSelf)

    // Verify entitlement extractor handles all 5 injection entitlements and fails closed on
    // raw kSecCodeInfoEntitlements without a parseable kSecCodeInfoEntitlementsDict.
    let extracted = SecurityFrameworkCodeSignatureInspector.extractInjectionEntitlements(from: [
      "com.apple.security.get-task-allow": true,
      "com.apple.security.cs.allow-dyld-environment-variables": false,
      "com.apple.security.cs.disable-library-validation": NSNumber(value: 1),
      "com.apple.security.cs.disable-executable-page-protection": true,
      "com.apple.security.cs.allow-unsigned-executable-memory": NSNumber(value: 1),
      "com.apple.security.network.client": true,
    ])
    #expect(
      extracted
        == Set([
          "com.apple.security.get-task-allow",
          "com.apple.security.cs.disable-library-validation",
          "com.apple.security.cs.disable-executable-page-protection",
          "com.apple.security.cs.allow-unsigned-executable-memory",
        ]))

    #expect(throws: ShaarSocketClientError.self) {
      _ = try SecurityFrameworkCodeSignatureInspector.extractEntitlementsDictionary(from: [
        kSecCodeInfoEntitlements as String: Data("<plist/>".utf8)
      ])
    }

    // Dynamic library validation accepts CS_FORCED_LV (set by codesign --options runtime)
    // as well as CS_REQUIRE_LV, and rejects when neither bit is present.
    #expect(
      SecurityFrameworkCodeSignatureInspector.hasDynamicLibraryValidation(
        dynamicStatus: SecurityFrameworkCodeSignatureInspector.csForcedLVBit))
    #expect(
      SecurityFrameworkCodeSignatureInspector.hasDynamicLibraryValidation(
        dynamicStatus: SecCodeSignatureFlags.libraryValidation.rawValue))
    #expect(
      SecurityFrameworkCodeSignatureInspector.hasDynamicLibraryValidation(
        dynamicStatus: SecCodeStatus.valid.rawValue
          | SecCodeSignatureFlags.runtime.rawValue
          | SecurityFrameworkCodeSignatureInspector.csForcedLVBit))
    #expect(
      !SecurityFrameworkCodeSignatureInspector.hasDynamicLibraryValidation(
        dynamicStatus: SecCodeStatus.valid.rawValue | SecCodeSignatureFlags.runtime.rawValue))
    #expect(!SecurityFrameworkCodeSignatureInspector.hasDynamicLibraryValidation(dynamicStatus: 0))
  }

  @Test func adHocVerificationSiblingAcceptedOnlyForAdHocVerificationBundle() throws {
    let stablePolicy = ShaarServerIdentityVerifier.Policy.release(for: .stable)
    let bundlePath = "/tmp/Shaar Verification.app"
    let cliPath = "\(bundlePath)/Contents/MacOS/shaar"
    let serverPath = "\(bundlePath)/Contents/MacOS/ShaarVerification"

    let verificationSelf = SelfCodeIdentity(
      isValid: true,
      isAdHoc: true,
      teamIdentifier: nil,
      executablePath: cliPath,
      signingIdentifier: "com.arcusis.browser.verification.cli",
      bundleExecutableName: "ShaarVerification")
    #expect(verificationSelf.expectedSiblingBundleExecutablePath == serverPath)
    #expect(
      SelfCodeIdentity.siblingBundleExecutablePath(
        forCLIExecutablePath: cliPath, executableName: "shaar") == nil)
    #expect(
      SelfCodeIdentity.siblingBundleExecutablePath(
        forCLIExecutablePath: cliPath, executableName: "../ShaarVerification") == nil)

    let verificationServer = VerifiedPeerCodeSignature(
      signingIdentifier: "com.arcusis.browser.verification",
      teamIdentifier: nil,
      isValid: true,
      isDebugged: false,
      hasHardenedRuntime: false,
      hasLibraryValidation: false,
      isAdHoc: true,
      meetsAppleTrustAnchor: false,
      executablePath: serverPath)

    // Ad-hoc verification CLI accepts its exact sibling executable.
    try ShaarServerIdentityVerifier.validate(
      signature: verificationServer, against: stablePolicy, selfIdentity: verificationSelf)

    // Developer ID CLI, failed self-identity, and normal ad-hoc CLI all reject it.
    let developerIDSelf = SelfCodeIdentity(
      isValid: true,
      isAdHoc: false,
      teamIdentifier: "F9Z784RA6D",
      executablePath: cliPath,
      signingIdentifier: "com.arcusis.browser.verification.cli",
      bundleExecutableName: "ShaarVerification")
    let normalAdHocSelf = SelfCodeIdentity(
      isValid: true,
      isAdHoc: true,
      teamIdentifier: nil,
      executablePath: cliPath,
      signingIdentifier: "com.arcusis.browser.cli",
      bundleExecutableName: nil)
    for selfID in [developerIDSelf, SelfCodeIdentity.failed, normalAdHocSelf] {
      #expect(throws: ShaarSocketClientError.self) {
        try ShaarServerIdentityVerifier.validate(
          signature: verificationServer, against: stablePolicy, selfIdentity: selfID)
      }
    }

    // Wrong path, debugged, or wrong signing identifier are rejected even for verification CLI.
    let wrongPathServer = VerifiedPeerCodeSignature(
      signingIdentifier: "com.arcusis.browser.verification",
      teamIdentifier: nil,
      isValid: true,
      hasHardenedRuntime: false,
      hasLibraryValidation: false,
      isAdHoc: true,
      meetsAppleTrustAnchor: false,
      executablePath: "/tmp/Other.app/Contents/MacOS/ShaarVerification")
    let debuggedServer = VerifiedPeerCodeSignature(
      signingIdentifier: "com.arcusis.browser.verification",
      teamIdentifier: nil,
      isValid: true,
      isDebugged: true,
      hasHardenedRuntime: false,
      hasLibraryValidation: false,
      isAdHoc: true,
      meetsAppleTrustAnchor: false,
      executablePath: serverPath)
    let rogueIDServer = VerifiedPeerCodeSignature(
      signingIdentifier: "com.rogue.imposter",
      teamIdentifier: nil,
      isValid: true,
      hasHardenedRuntime: false,
      hasLibraryValidation: false,
      isAdHoc: true,
      meetsAppleTrustAnchor: false,
      executablePath: serverPath)

    for rejected in [wrongPathServer, debuggedServer, rogueIDServer] {
      #expect(throws: ShaarSocketClientError.self) {
        try ShaarServerIdentityVerifier.validate(
          signature: rejected, against: stablePolicy, selfIdentity: verificationSelf)
      }
    }
  }

  @Test func verifiedServerRoundTripsFramedRequestAndResponse() async throws {
    let server = try LocalTestUnixServer()
    defer { server.stop() }

    let done = server.acceptOne { clientFD in
      serveOneRequest(on: clientFD) { incoming in
        .success(
          id: incoming.id,
          data: .object([
            "echoMethod": .string(incoming.method.rawValue),
            "echoProfile": .string(incoming.profileSelector ?? ""),
          ]))
      }
    }

    let validInspector = StubCodeSignatureInspector(
      result: .success(
        VerifiedPeerCodeSignature(
          signingIdentifier: "com.arcusis.browser",
          teamIdentifier: "F9Z784RA6D",
          isValid: true,
          isDebugged: false,
          hasHardenedRuntime: true,
          isAdHoc: false)))
    let verifier = ShaarServerIdentityVerifier(
      policy: .release(for: .stable), inspector: validInspector)
    let client = ShaarSocketClient(
      endpoint: SocketEndpointConfiguration(explicitSocketPath: server.socketPath),
      peerVerifier: verifier)

    let request = AgentRPCRequest(
      id: .string("req-42"),
      method: .tabs,
      profileSelector: "work",
      params: ["agentOwnedOnly": .bool(true)])
    let response = try await client.send(request, timeout: .seconds(5))
    #expect(waitSemaphore(done) == .success)

    #expect(response.ok)
    #expect(response.id == .string("req-42"))
    #expect(response.data?["echoMethod"] == .string("tabs"))
    #expect(response.data?["echoProfile"] == .string("work"))
  }

  @Test func serverClosingMidRequestMapsToAppNotRunningExit7() async throws {
    let server = try LocalTestUnixServer()
    defer { server.stop() }

    let done = server.acceptOne { clientFD in
      answerProof(on: clientFD)
      _ = try? readOneFramedRequest(from: clientFD)
      // Close immediately without replying (simulates Shaar restart/quit mid-request).
    }

    let client = ShaarSocketClient(
      endpoint: SocketEndpointConfiguration(explicitSocketPath: server.socketPath),
      peerVerifier: AlwaysAllowPeerVerifier())

    do {
      _ = try await client.send(AgentRPCRequest(id: .int(1), method: .status), timeout: .seconds(5))
      Issue.record("Expected serverClosedConnection")
    } catch let error as ShaarSocketClientError {
      #expect(error == .serverClosedConnection)
      #expect(error.agentErrorCode == .appNotRunning)
      #expect(error.exitCode == .unavailable)
      #expect(error.exitCode.rawValue == 7)
    }

    #expect(waitSemaphore(done) == .success)
  }

  @Test func unresponsiveServerHonorsTimeoutWithExit5() async throws {
    let server = try LocalTestUnixServer()
    defer { server.stop() }

    let releaseServer = DispatchSemaphore(value: 0)
    let done = server.acceptOne { clientFD in
      answerProof(on: clientFD)
      _ = try? readOneFramedRequest(from: clientFD)
      _ = releaseServer.wait(timeout: .now() + 5.0)
    }
    defer {
      releaseServer.signal()
      _ = waitSemaphore(done)
    }

    let client = ShaarSocketClient(
      endpoint: SocketEndpointConfiguration(explicitSocketPath: server.socketPath),
      peerVerifier: AlwaysAllowPeerVerifier())

    do {
      _ = try await client.send(
        AgentRPCRequest(id: .int(1), method: .status),
        timeout: .milliseconds(150))
      Issue.record("Expected timeout error")
    } catch let error as ShaarSocketClientError {
      #expect(error == .timeout)
      #expect(error.agentErrorCode == .timeout)
      #expect(error.exitCode == .timeout)
      #expect(error.exitCode.rawValue == 5)
    }
  }

  @Test func mismatchedResponseIDProducesProtocolMismatch() async throws {
    let server = try LocalTestUnixServer()
    defer { server.stop() }

    let done = server.acceptOne { clientFD in
      serveOneRequest(on: clientFD) { _ in .success(id: .int(999), data: .object([:])) }
    }

    let client = ShaarSocketClient(
      endpoint: SocketEndpointConfiguration(explicitSocketPath: server.socketPath),
      peerVerifier: AlwaysAllowPeerVerifier())

    do {
      _ = try await client.send(AgentRPCRequest(id: .int(1), method: .status), timeout: .seconds(5))
      Issue.record("Expected protocolMismatch error")
    } catch let error as ShaarSocketClientError {
      guard case .protocolMismatch = error else {
        Issue.record("Expected protocolMismatch, got \(error)")
        return
      }
      #expect(error.agentErrorCode == .protocolMismatch)
      #expect(error.exitCode == .unavailable)
    }

    #expect(waitSemaphore(done) == .success)
  }

  @Test func socketPathPermissionsOwnershipAndSymlinkParentChecksRejectUnsafeTargets() async throws
  {
    // 1. Path > 103 UTF-8 bytes
    let longPath = "/" + String(repeating: "a", count: 104)
    let longClient = ShaarSocketClient(
      endpoint: SocketEndpointConfiguration(explicitSocketPath: longPath),
      peerVerifier: AlwaysAllowPeerVerifier())
    do {
      _ = try await longClient.send(
        AgentRPCRequest(id: .int(1), method: .status), timeout: .seconds(1))
      Issue.record("Expected socketPathTooLong")
    } catch let error as ShaarSocketClientError {
      guard case .socketPathTooLong = error else {
        Issue.record("Expected socketPathTooLong, got \(error)")
        return
      }
    }

    // 2. Non-existent socket inside a private 0700 dir -> exit 7 appNotRunning
    let realServer = try LocalTestUnixServer()
    defer { realServer.stop() }
    let missingPath = "\(realServer.directoryPath)/missing.sock"
    let missingClient = ShaarSocketClient(
      endpoint: SocketEndpointConfiguration(explicitSocketPath: missingPath),
      peerVerifier: AlwaysAllowPeerVerifier())
    do {
      _ = try await missingClient.send(
        AgentRPCRequest(id: .int(1), method: .status), timeout: .seconds(1))
      Issue.record("Expected socketNotFound")
    } catch let error as ShaarSocketClientError {
      guard case .socketNotFound = error else {
        Issue.record("Expected socketNotFound, got \(error)")
        return
      }
      #expect(error.agentErrorCode == .appNotRunning)
      #expect(error.exitCode == .unavailable)
    }

    // 3. Regular file at socket path -> socketNotUnixSocket
    let regularFile = "\(realServer.directoryPath)/reg.sock"
    try Data("not a socket".utf8).write(to: URL(fileURLWithPath: regularFile))
    defer { _ = Darwin.unlink(regularFile) }

    let regularClient = ShaarSocketClient(
      endpoint: SocketEndpointConfiguration(explicitSocketPath: regularFile),
      peerVerifier: AlwaysAllowPeerVerifier())
    do {
      _ = try await regularClient.send(
        AgentRPCRequest(id: .int(1), method: .status), timeout: .seconds(1))
      Issue.record("Expected socketNotUnixSocket")
    } catch let error as ShaarSocketClientError {
      #expect(error == .socketNotUnixSocket(regularFile))
    }

    // 4. Symlink to a real socket -> rejected by AT_SYMLINK_NOFOLLOW S_IFSOCK check
    let symlinkPath = "\(realServer.directoryPath)/link.sock"
    try FileManager.default.createSymbolicLink(
      atPath: symlinkPath, withDestinationPath: realServer.socketPath)
    defer { _ = Darwin.unlink(symlinkPath) }

    let symlinkClient = ShaarSocketClient(
      endpoint: SocketEndpointConfiguration(explicitSocketPath: symlinkPath),
      peerVerifier: AlwaysAllowPeerVerifier())
    do {
      _ = try await symlinkClient.send(
        AgentRPCRequest(id: .int(1), method: .status), timeout: .seconds(1))
      Issue.record("Expected socketNotUnixSocket for symlink")
    } catch let error as ShaarSocketClientError {
      #expect(error == .socketNotUnixSocket(symlinkPath))
    }

    // 5. Symlinked parent directory -> rejected by O_NOFOLLOW parent dir check
    let symlinkParentDir = "/private/tmp/shaar-plink-\(UInt32.random(in: 100_000...999_999))"
    try FileManager.default.createSymbolicLink(
      atPath: symlinkParentDir, withDestinationPath: realServer.directoryPath)
    defer { _ = Darwin.unlink(symlinkParentDir) }

    let symlinkParentClient = ShaarSocketClient(
      endpoint: SocketEndpointConfiguration(explicitSocketPath: "\(symlinkParentDir)/s.sock"),
      peerVerifier: AlwaysAllowPeerVerifier())
    do {
      _ = try await symlinkParentClient.send(
        AgentRPCRequest(id: .int(1), method: .status), timeout: .seconds(1))
      Issue.record("Expected socketParentDirectoryUnsafe for symlink parent dir")
    } catch let error as ShaarSocketClientError {
      guard case .socketParentDirectoryUnsafe = error else {
        Issue.record("Expected socketParentDirectoryUnsafe, got \(error)")
        return
      }
    }

    // 6. Socket permissions != 0600 -> socketInsecurePermissions
    let looseSocketServer = try LocalTestUnixServer(directoryMode: 0o700, socketMode: 0o660)
    defer { looseSocketServer.stop() }
    let looseSocketClient = ShaarSocketClient(
      endpoint: SocketEndpointConfiguration(explicitSocketPath: looseSocketServer.socketPath),
      peerVerifier: AlwaysAllowPeerVerifier())
    do {
      _ = try await looseSocketClient.send(
        AgentRPCRequest(id: .int(1), method: .status), timeout: .seconds(1))
      Issue.record("Expected socketInsecurePermissions for 0660 socket")
    } catch let error as ShaarSocketClientError {
      #expect(
        error
          == .socketInsecurePermissions(
            path: looseSocketServer.socketPath, actualMode: 0o660, expectedMode: 0o600))
    }

    // 7. Parent directory permissions != 0700 -> socketInsecurePermissions
    let looseDirServer = try LocalTestUnixServer(directoryMode: 0o755, socketMode: 0o600)
    defer { looseDirServer.stop() }
    let looseDirClient = ShaarSocketClient(
      endpoint: SocketEndpointConfiguration(explicitSocketPath: looseDirServer.socketPath),
      peerVerifier: AlwaysAllowPeerVerifier())
    do {
      _ = try await looseDirClient.send(
        AgentRPCRequest(id: .int(1), method: .status), timeout: .seconds(1))
      Issue.record("Expected socketInsecurePermissions for 0755 parent dir")
    } catch let error as ShaarSocketClientError {
      #expect(
        error
          == .socketInsecurePermissions(
            path: looseDirServer.directoryPath, actualMode: 0o755, expectedMode: 0o700))
    }

    // 8. Wrong owner UID check
    let wrongOwnerClient = ShaarSocketClient(
      endpoint: SocketEndpointConfiguration(explicitSocketPath: realServer.socketPath),
      peerVerifier: AlwaysAllowPeerVerifier(),
      expectedSocketUID: Darwin.geteuid() &+ 1)
    do {
      _ = try await wrongOwnerClient.send(
        AgentRPCRequest(id: .int(1), method: .status), timeout: .seconds(1))
      Issue.record("Expected socketWrongOwner")
    } catch let error as ShaarSocketClientError {
      guard case .socketWrongOwner = error else {
        Issue.record("Expected socketWrongOwner, got \(error)")
        return
      }
    }
  }

  @Test func endpointDiscoveryValidatesChannelAndFallsBackOnCorruptMismatchedOrSymlinkFile() throws
  {
    let appSupportBase = FileManager.default.temporaryDirectory
      .appendingPathComponent("shaar-ep-\(UUID().uuidString)", isDirectory: true)
    let appDir = appSupportBase.appendingPathComponent("Arcusis Browser", isDirectory: true)
    let discoveryURL = AgentEndpointDiscovery.discoveryFileURL(appSupportDirectory: appDir)
    let discoveryDir = discoveryURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(
      at: discoveryDir, withIntermediateDirectories: true)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o700], ofItemAtPath: discoveryDir.path)
    defer { try? FileManager.default.removeItem(at: appSupportBase) }

    let fallbackCacheBase = "/private/tmp/shaar-cache"
    let expectedFallbackSocket = "\(fallbackCacheBase)/shaar/ctl.sock"

    let config = SocketEndpointConfiguration(
      explicitSocketPath: nil,
      channel: .stable,
      applicationSupportBaseURL: appSupportBase,
      cacheDirectoryOverride: fallbackCacheBase)

    // 1. Missing endpoint.json -> falls back cleanly to deterministic cache socket path
    #expect(try config.resolveSocketPath() == expectedFallbackSocket)

    // 2. Valid matching-channel endpoint.json confined under cache dir -> uses descriptor socketPath
    let confinedSocketPath = "\(fallbackCacheBase)/shaar/ctl-2.sock"
    let stableDescriptor = AgentEndpointDescriptor(
      socketPath: confinedSocketPath,
      pid: 4242,
      startedAt: "2026-12-19T22:00:00Z",
      channel: "stable")
    try JSONEncoder().encode(stableDescriptor).write(to: discoveryURL)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600], ofItemAtPath: discoveryURL.path)
    #expect(try config.resolveSocketPath() == confinedSocketPath)

    // 2b. Unconfined socketPath outside expected channel cache dir -> ignores & falls back
    for outsidePath in [
      "/private/tmp/shaar-outside.sock",
      "\(fallbackCacheBase)/shaar-evil/ctl.sock",
      "\(fallbackCacheBase)/shaar-preview/ctl.sock",
    ] {
      let outsideDescriptor = AgentEndpointDescriptor(
        socketPath: outsidePath,
        pid: 4242,
        startedAt: "2026-12-19T22:00:00Z",
        channel: "stable")
      try JSONEncoder().encode(outsideDescriptor).write(to: discoveryURL)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o600], ofItemAtPath: discoveryURL.path)
      #expect(try config.resolveSocketPath() == expectedFallbackSocket)
    }

    // 3. Mismatched channel in endpoint.json ("preview" vs .stable) -> ignores & falls back
    let wrongChannelDescriptor = AgentEndpointDescriptor(
      socketPath: "\(fallbackCacheBase)/shaar/ctl-preview.sock",
      pid: 4242,
      startedAt: "2026-12-19T22:00:00Z",
      channel: "preview")
    try JSONEncoder().encode(wrongChannelDescriptor).write(to: discoveryURL)
    #expect(try config.resolveSocketPath() == expectedFallbackSocket)

    // 4. Corrupt endpoint.json -> ignores & falls back
    try Data("{corrupt json".utf8).write(to: discoveryURL)
    #expect(try config.resolveSocketPath() == expectedFallbackSocket)

    // 5. Symlink endpoint.json -> never trusted, falls back to deterministic cache socket path
    let decoyFile = appSupportBase.appendingPathComponent("decoy.json")
    try JSONEncoder().encode(stableDescriptor).write(to: decoyFile)
    try FileManager.default.removeItem(at: discoveryURL)
    try FileManager.default.createSymbolicLink(at: discoveryURL, withDestinationURL: decoyFile)
    #expect(try config.resolveSocketPath() == expectedFallbackSocket)
  }

  @Test func taskCancellationAbortsPendingSendPromptly() async throws {
    let server = try LocalTestUnixServer()
    defer { server.stop() }

    let releaseServer = DispatchSemaphore(value: 0)
    let done = server.acceptOne { clientFD in
      answerProof(on: clientFD)
      _ = try? readOneFramedRequest(from: clientFD)
      _ = releaseServer.wait(timeout: .now() + 60)
    }
    defer {
      releaseServer.signal()
      _ = waitSemaphore(done)
    }

    let client = ShaarSocketClient(
      endpoint: SocketEndpointConfiguration(explicitSocketPath: server.socketPath),
      peerVerifier: AlwaysAllowPeerVerifier())

    let start = ContinuousClock.now
    let task = Task {
      try await client.send(
        AgentRPCRequest(id: .int(1), method: .status),
        timeout: .seconds(30))
    }

    try await Task.sleep(for: .milliseconds(60))
    task.cancel()

    do {
      _ = try await task.value
      Issue.record("Expected CancellationError when Task is cancelled")
    } catch is CancellationError {
      let elapsed = start.duration(to: ContinuousClock.now)
      // Without the cancellation, the request would wait for its own limit of 30 seconds.
      #expect(elapsed < .seconds(20))
    }
  }

  @Test func defaultVerifierForwardsExpectedUIDAndUsesGenericHint() {
    let customUID: uid_t = Darwin.geteuid() &+ 42
    let client = ShaarSocketClient(
      endpoint: SocketEndpointConfiguration(channel: .preview),
      expectedSocketUID: customUID)
    let verifier = client.peerVerifier as? ShaarServerIdentityVerifier
    #expect(verifier?.expectedEUID == customUID)
    #expect(verifier?.expectedRUID == customUID)
    #expect(
      verifier?.policy.expectedSigningIdentifier
        == ShaarServerIdentityVerifier.Policy.previewSigningIdentifier)

    #expect(
      ShaarSocketClientError.socketNotFound("/tmp/missing.sock").hint
        == "Launch Shaar and verify the local agent control socket is available.")

    #expect(ShaarSocketClient.defaultConnectTimeout == .seconds(5))
    #expect(ShaarSocketClient.defaultInteractiveApprovalTimeout == .seconds(125))
    #expect(client.connectTimeout == ShaarSocketClient.defaultConnectTimeout)
  }

  // MARK: - The process that was checked has to answer

  /// A program takes the place of Shaar, starts a child that keeps the connection and then becomes
  /// the genuine program. The check sees the genuine program; the child reads and answers.
  @Test func aProgramThatBorrowsAGenuineIdentityIsFoundOut() async throws {
    let impostor = try Impostor(becoming: "/bin/sleep")
    defer { impostor.stop() }
    let verifier = SleepVerifier(checked: impostor.checkedFile)
    let client = ShaarSocketClient(
      endpoint: SocketEndpointConfiguration(explicitSocketPath: impostor.socketPath),
      peerVerifier: verifier)
    let request = AgentRPCRequest(
      id: .int(1), method: .fill, profileSelector: "Sample",
      params: ["value": .string("invented secret text")])

    let error = await #expect(throws: ShaarSocketClientError.self) {
      try await client.send(request, timeout: .seconds(10))
    }

    #expect(FileManager.default.fileExists(atPath: impostor.checkedFile))
    #expect(
      error == .serverVerificationFailed("Another process answered in place of Shaar."))
    let read = impostor.whatItRead()
    #expect(read.contains(#""method":"status""#))
    #expect(!read.contains("invented"))
    #expect(!read.contains("Sample"))
  }

  @Test func theQuestionCannotBeAnsweredInAdvance() async throws {
    let questions = Mutex<[JSONRPCID]>([])
    for _ in 0..<2 {
      let server = try LocalTestUnixServer()
      defer { server.stop() }
      let done = server.acceptOne { clientFD in
        answerNextRequest(on: clientFD) { question in
          questions.withLock { $0.append(question.id) }
          return .success(id: question.id)
        }
      }
      let client = ShaarSocketClient(
        endpoint: SocketEndpointConfiguration(explicitSocketPath: server.socketPath),
        peerVerifier: AlwaysAllowPeerVerifier())
      _ = try? await client.send(AgentRPCRequest(id: .int(1), method: .tabs), timeout: .seconds(5))
      #expect(waitSemaphore(done) == .success)
    }
    let seen = questions.withLock { $0 }
    #expect(seen.count == 2 && seen[0] != seen[1] && !seen.contains(.int(1)))
  }

  @Test func bytesAfterTheAnswerAreRefused() async throws {
    let server = try LocalTestUnixServer()
    defer { server.stop() }
    let requests = AtomicIntBox()
    let done = server.acceptOne { clientFD in
      guard let question = try? readOneFramedRequest(from: clientFD),
        let answer = try? AgentIPCFrame.encodeJSON(AgentRPCResponse.success(id: question.id))
      else { return }
      writeExact(answer + Data([0]), to: clientFD)
      if (try? readOneFramedRequest(from: clientFD)) != nil { requests.add(1) }
    }
    let client = ShaarSocketClient(
      endpoint: SocketEndpointConfiguration(explicitSocketPath: server.socketPath),
      peerVerifier: AlwaysAllowPeerVerifier())

    await #expect(throws: ShaarSocketClientError.self) {
      try await client.send(AgentRPCRequest(id: .int(1), method: .tabs), timeout: .seconds(5))
    }
    #expect(waitSemaphore(done) == .success)
    #expect(requests.value == 0)
  }

  @Test func anErrorOfShaarIsPassedOnWithoutSendingTheRequest() async throws {
    let server = try LocalTestUnixServer()
    defer { server.stop() }
    let requests = AtomicIntBox()
    let done = server.acceptOne { clientFD in
      answerNextRequest(on: clientFD) {
        .failure(id: $0.id, code: .busy, message: "Too many requests.")
      }
      if (try? readOneFramedRequest(from: clientFD)) != nil { requests.add(1) }
    }
    let client = ShaarSocketClient(
      endpoint: SocketEndpointConfiguration(explicitSocketPath: server.socketPath),
      peerVerifier: AlwaysAllowPeerVerifier())

    let response = try await client.send(
      AgentRPCRequest(id: .int(7), method: .tabs), timeout: .seconds(5))

    #expect(waitSemaphore(done) == .success)
    #expect(response.id == .int(7))
    #expect(response.error?.code == .busy)
    #expect(requests.value == 0)
  }

  @Test func selfAnchoredMutualAuthCaseAAndCaseBOverRealUnixSocket() async throws {
    let server = try LocalTestUnixServer()
    defer { server.stop() }

    let siblingServerSig = VerifiedPeerCodeSignature(
      signingIdentifier: "com.arcusis.browser",
      teamIdentifier: nil,
      isValid: true,
      isDebugged: false,
      hasHardenedRuntime: false,
      hasLibraryValidation: false,
      isAdHoc: true,
      meetsAppleTrustAnchor: false,
      executablePath: "/Applications/Shaar.app/Contents/MacOS/ArcusisBrowser")

    // Case A: Developer-ID-signed CLI refuses ad-hoc sibling server before sending any bytes.
    let caseABytes = AtomicIntBox(0)
    let doneA = server.acceptOne { clientFD in
      var buf = [UInt8](repeating: 0, count: 256)
      while true {
        let n = buf.withUnsafeMutableBytes { raw -> Int in
          guard let base = raw.baseAddress else { return -1 }
          return Darwin.read(clientFD, base, raw.count)
        }
        if n > 0 { caseABytes.add(n) } else { break }
      }
    }

    let verifierA = ShaarServerIdentityVerifier(
      policy: .release(for: .stable),
      inspector: StubCodeSignatureInspector(result: .success(siblingServerSig)),
      selfSignatureProvider: StubSelfCodeSignatureProvider(
        identity: SelfCodeIdentity(
          isValid: true,
          isAdHoc: false,
          teamIdentifier: "F9Z784RA6D",
          executablePath: "/Applications/Shaar.app/Contents/MacOS/shaar")))
    let clientA = ShaarSocketClient(
      endpoint: SocketEndpointConfiguration(explicitSocketPath: server.socketPath),
      peerVerifier: verifierA)
    do {
      _ = try await clientA.send(
        AgentRPCRequest(id: .int(1), method: .status), timeout: .seconds(5))
      Issue.record("Expected Case A Developer-ID CLI to reject ad-hoc server")
    } catch let error as ShaarSocketClientError {
      #expect(error.agentErrorCode == .serverVerificationFailed)
      #expect(error.exitCode == .unavailable)
    }
    #expect(waitSemaphore(doneA) == .success)
    #expect(caseABytes.value == 0)

    // Case B: Ad-hoc bundled CLI accepts exact sibling ArcusisBrowser and completes RPC.
    let doneB = server.acceptOne { clientFD in
      serveOneRequest(on: clientFD) {
        .success(id: $0.id, data: .object(["ok": .bool(true)]))
      }
    }

    let verifierB = ShaarServerIdentityVerifier(
      policy: .release(for: .stable),
      inspector: StubCodeSignatureInspector(result: .success(siblingServerSig)),
      selfSignatureProvider: StubSelfCodeSignatureProvider(
        identity: SelfCodeIdentity(
          isValid: true,
          isAdHoc: true,
          teamIdentifier: nil,
          executablePath: "/Applications/Shaar.app/Contents/MacOS/shaar")))
    let clientB = ShaarSocketClient(
      endpoint: SocketEndpointConfiguration(explicitSocketPath: server.socketPath),
      peerVerifier: verifierB)
    let response = try await clientB.send(
      AgentRPCRequest(id: .int(2), method: .status), timeout: .seconds(5))
    #expect(waitSemaphore(doneB) == .success)
    #expect(response.ok)
  }
}
