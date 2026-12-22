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
  struct AgentPeerVerifierLiveTests {
    private enum HelperError: Error {
      case acceptTimedOut
    }

    @Test func verifyRejectsInvalidPipeClosedAndUnconnectedSocketDescriptors() throws {
      let verifier = AgentPeerVerifier(channel: .stable)

      #expect(throws: AgentPeerVerificationError.invalidFileDescriptor) {
        _ = try verifier.verify(AgentCallerToken(ofConnection: -1))
      }
      #expect(throws: AgentPeerVerificationError.invalidFileDescriptor) {
        _ = try verifier.verify(AgentCallerToken(ofConnection: Int32.min))
      }

      var pipeFDs: [Int32] = [-1, -1]
      #expect(Darwin.pipe(&pipeFDs) == 0)
      defer {
        if pipeFDs[0] >= 0 { Darwin.close(pipeFDs[0]) }
        if pipeFDs[1] >= 0 { Darwin.close(pipeFDs[1]) }
      }
      #expect(throws: AgentPeerVerificationError.peerTokenUnavailable(errno: ENOTSOCK)) {
        _ = try verifier.verify(AgentCallerToken(ofConnection: pipeFDs[0]))
      }

      let closedFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
      #expect(closedFD >= 0)
      Darwin.close(closedFD)
      #expect(throws: AgentPeerVerificationError.peerTokenUnavailable(errno: EBADF)) {
        _ = try verifier.verify(AgentCallerToken(ofConnection: closedFD))
      }

      let baseDir = try makeShortTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }
      let socketPath = baseDir.appendingPathComponent("listen.sock").path
      let listenFD = try bindAndListenUnixSocket(path: socketPath)
      defer { Darwin.close(listenFD) }

      do {
        _ = try verifier.verify(AgentCallerToken(ofConnection: listenFD))
        Issue.record("Expected unconnected listening socket FD to fail LOCAL_PEERTOKEN lookup")
      } catch let error as AgentPeerVerificationError {
        if case .peerTokenUnavailable(let code) = error {
          #expect(code == ENOTCONN || code == EINVAL)
        } else {
          Issue.record("Unexpected AgentPeerVerificationError: \(error)")
        }
      }
    }

    /// The last number changes when a process becomes another program or its number is used again.
    @Test func theNameOfACallerIsComparedAsAWhole() {
      var token = audit_token_t()
      token.val.5 = 42
      token.val.7 = 1
      let first = AgentCallerToken(token)
      #expect(first == AgentCallerToken(token))
      token.val.7 = 2
      #expect(first != AgentCallerToken(token))
    }

    /// The name of this process with one number changed.
    @Test func anotherUserAndANameThatIsNoLongerTrueAreRefused() throws {
      var pair: [Int32] = [-1, -1]
      try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
      defer { for descriptor in pair { Darwin.close(descriptor) } }
      let own = try AgentCallerToken(ofConnection: pair[0]).auditToken
      let verifier = AgentPeerVerifier(channel: .stable)

      for user in [\audit_token_t.val.1, \audit_token_t.val.3] {
        var token = own
        token[keyPath: user] += 1
        let error = #expect(throws: AgentPeerVerificationError.self) {
          try verifier.verify(AgentCallerToken(token))
        }
        guard case .uidMismatch = error else {
          Issue.record("Refused for another reason: \(String(describing: error))")
          continue
        }
      }
      var old = own
      old.val.7 += 1
      #expect(throws: AgentPeerVerificationError.self) {
        try verifier.verify(AgentCallerToken(old))
      }
    }

    /// The file may have been exchanged between the check of the process and the reading.
    @Test func whatWasReadHasToBelongToTheRunningProgram() throws {
      var pair: [Int32] = [-1, -1]
      try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
      defer { for descriptor in pair { Darwin.close(descriptor) } }
      let own = try AgentCallerToken(ofConnection: pair[0])
      let hash = try #require(
        try AgentPeerVerifier.inspectCodeSignature(of: own, ownBundlePath: nil).cdHashHex)
      let other = (hash.first == "0" ? "1" : "0") + hash.dropFirst()

      try AgentPeerVerifier.confirm(own, runs: hash, fromApple: false)
      for wrong in [other, "", nil] {
        #expect(throws: AgentPeerVerificationError.self) {
          try AgentPeerVerifier.confirm(own, runs: wrong, fromApple: false)
        }
      }
    }

    @Test func verifyAuthenticatesLiveInProcessUnixSocketPeerAndEnforcesAdHocNonPersistence() throws
    {
      let baseDir = try makeShortTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }
      let socketPath = baseDir.appendingPathComponent("live.sock").path

      let listenFD = try bindAndListenUnixSocket(path: socketPath)
      defer { Darwin.close(listenFD) }

      let clientFD = try connectUnixSocket(path: socketPath)
      defer { Darwin.close(clientFD) }

      let acceptedFD = try acceptUnixSocket(listenFD: listenFD)
      defer { Darwin.close(acceptedFD) }

      let stableVerifier = AgentPeerVerifier(channel: .stable)
      let peer: VerifiedAgentPeer
      do {
        peer = try stableVerifier.verify(AgentCallerToken(ofConnection: acceptedFD))
      } catch AgentPeerVerificationError.peerDebugged {
        // Under a debugger (such as lldb), the kernel marks this process P_TRACED and the
        // verifier intentionally fails closed with `.peerDebugged`.
        return
      }

      let caller = try AgentCallerToken(ofConnection: acceptedFD)
      #expect(try AgentCallerToken(ofConnection: acceptedFD) == caller)
      let expectedTeamID = AgentPeerVerifier.currentProcessTeamID()
      #expect(peer.pid == Darwin.getpid())
      #expect(peer.pidVersion != 0)
      let executablePath = try #require(peer.executablePath)
      #expect(!executablePath.isEmpty)
      #expect(!peer.displayName.isEmpty)
      #expect(peer.launcherDisplayName == nil)
      #expect(peer.teamID == expectedTeamID)

      let signingID = try #require(peer.signingID)
      #expect(!signingID.isEmpty)
      let cdHashHex = try #require(peer.cdHashHex)
      #expect(cdHashHex.count >= 40)
      #expect(cdHashHex.allSatisfy { $0.isHexDigit && !$0.isUppercase })

      if expectedTeamID == nil {
        #expect(peer.trustTier == .adHocOrUnsigned)
        #expect(peer.teamID == nil)
        #expect(peer.rateLimitBucket == .localUnverifiedBucket)
        #expect(!peer.isEligibleForAlwaysApproval)
        #expect(!peer.isSharedCLIBucket)
        if case .pairedGrant(let grantID) = peer.peerKey {
          #expect(!AgentPeerVerifier.sharedCLIBucketIDs.contains(grantID))
        } else {
          Issue.record("Expected ephemeral pairedGrant peerKey for ad-hoc test runner")
        }

        // Re-verifying with a second verifier must mint a distinct ephemeral grant and never
        // grant persistent or shared-bucket approval.
        let previewVerifier = AgentPeerVerifier(channel: .preview)
        let secondPeer = try previewVerifier.verify(AgentCallerToken(ofConnection: acceptedFD))
        #expect(secondPeer.trustTier == .adHocOrUnsigned)
        #expect(secondPeer.peerKey != peer.peerKey)
        #expect(!secondPeer.isEligibleForAlwaysApproval)
      }

      // Pointing `ownBundlePath` at the test binary's parent directory (non-`.app`) or an
      // unrelated `.app` bundle must not misclassify the test runner as a CLI wrapper.
      let parentDir = URL(fileURLWithPath: executablePath).deletingLastPathComponent().path
      let parentVerifier = AgentPeerVerifier(
        expectedCLITeamID: nil, channel: .stable, ownBundlePath: parentDir)
      let parentPeer = try parentVerifier.verify(AgentCallerToken(ofConnection: acceptedFD))
      #expect(parentPeer.pid == Darwin.getpid())
      #expect(parentPeer.launcherDisplayName == nil)
      #expect(parentPeer.displayName != "Shaar CLI")
      if expectedTeamID == nil {
        #expect(parentPeer.trustTier == .adHocOrUnsigned)
        #expect(!parentPeer.isEligibleForAlwaysApproval)
      }

      let fakeAppBundlePath = baseDir.appendingPathComponent("OtherHost.app").path
      let unrelatedAppVerifier = AgentPeerVerifier(
        expectedCLITeamID: nil, channel: .stable, ownBundlePath: fakeAppBundlePath)
      let unrelatedAppPeer = try unrelatedAppVerifier.verify(
        AgentCallerToken(ofConnection: acceptedFD))
      #expect(unrelatedAppPeer.launcherDisplayName == nil)
      #expect(unrelatedAppPeer.displayName != "Shaar CLI")
      if expectedTeamID == nil {
        #expect(unrelatedAppPeer.trustTier == .adHocOrUnsigned)
        #expect(!unrelatedAppPeer.isEligibleForAlwaysApproval)
      }
    }

    private func makeShortTempDirectory() throws -> URL {
      let token = String(UUID().uuidString.prefix(8)).lowercased()
      let rawURL = URL(fileURLWithPath: "/tmp/sh-pv-\(token)", isDirectory: true)
      try FileManager.default.createDirectory(
        at: rawURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      guard let resolved = Darwin.realpath(rawURL.path, nil) else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
      defer { Darwin.free(resolved) }
      return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    }

    private func makeUnixAddress(path: String) throws -> (sockaddr_un, socklen_t) {
      var addr = sockaddr_un()
      addr.sun_family = sa_family_t(AF_UNIX)
      let pathBytes = Array(path.utf8)
      let maxSunPathBytes = MemoryLayout.size(ofValue: addr.sun_path) - 1
      guard pathBytes.count <= maxSunPathBytes else {
        throw POSIXError(.ENAMETOOLONG)
      }
      withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        raw.initializeMemory(as: UInt8.self, repeating: 0)
        for (index, byte) in pathBytes.enumerated() {
          raw[index] = byte
        }
      }
      let offset = MemoryLayout<sockaddr_un>.offset(of: \.sun_path) ?? 2
      let sockLen = socklen_t(offset + pathBytes.count + 1)
      addr.sun_len = UInt8(min(Int(sockLen), Int(UInt8.max)))
      return (addr, sockLen)
    }

    private func bindAndListenUnixSocket(path: String) throws -> Int32 {
      let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
      guard fd >= 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
      var one: Int32 = 1
      _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

      let (initialAddr, sockLen) = try makeUnixAddress(path: path)
      var addr = initialAddr
      let bindRC = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
          Darwin.bind(fd, sockPtr, sockLen)
        }
      }
      guard bindRC == 0 else {
        let code = errno
        Darwin.close(fd)
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
      }
      guard Darwin.listen(fd, 4) == 0 else {
        let code = errno
        Darwin.close(fd)
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
      }
      return fd
    }

    private func connectUnixSocket(path: String) throws -> Int32 {
      let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
      guard fd >= 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
      var one: Int32 = 1
      _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

      let (initialAddr, sockLen) = try makeUnixAddress(path: path)
      var addr = initialAddr
      let connectRC = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
          Darwin.connect(fd, sockPtr, sockLen)
        }
      }
      guard connectRC == 0 else {
        let code = errno
        Darwin.close(fd)
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .ECONNREFUSED)
      }
      return fd
    }

    private func acceptUnixSocket(listenFD: Int32, timeoutMilliseconds: Int32 = 5_000) throws
      -> Int32
    {
      let deadline = Date().addingTimeInterval(Double(timeoutMilliseconds) / 1000.0)
      while Date() < deadline {
        let remainingMs = Int32(max(1, deadline.timeIntervalSinceNow * 1000.0))
        var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
        let ready = Darwin.poll(&pfd, 1, remainingMs)
        if ready < 0 {
          if errno == EINTR { continue }
          throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        if ready == 0 {
          throw HelperError.acceptTimedOut
        }
        let accepted = Darwin.accept(listenFD, nil, nil)
        if accepted < 0 {
          if errno == EINTR { continue }
          throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return accepted
      }
      throw HelperError.acceptTimedOut
    }
  }
#endif
