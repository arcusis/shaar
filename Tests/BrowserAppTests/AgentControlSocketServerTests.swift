// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation
  import ShaarAgentProtocol
  import Synchronization
  import Testing

  @testable import ArcusisBrowser

  @Suite
  struct AgentControlSocketServerTests {
    private struct MockPeerVerifier: PeerVerifierProtocol {
      let peer: VerifiedAgentPeer
      func verify(fileDescriptor: Int32) throws -> VerifiedAgentPeer { peer }
    }

    private static let testPeer = VerifiedAgentPeer(
      peerKey: .pairedGrant(grantID: AgentPeerVerifier.sharedCLIBucketID),
      trustTier: .cliWrapper,
      displayName: "Shaar CLI",
      signingID: AgentPeerVerifier.cliWrapperSigningID,
      executablePath: "/Applications/Shaar.app/Contents/MacOS/shaar",
      pid: getpid(),
      pidVersion: 1
    )

    @Test func outboundQueueCapDefaultsToSixteenMiBForLargeScreenshots() {
      #expect(AgentControlSocketConfiguration.defaultMaxOutboundQueueBytes == 16 * 1024 * 1024)
    }

    @Test func validRoundTripPublishesHardenedSocketAndEndpointCreatesParentsAndCleansUpOnStop()
      async throws
    {
      let baseDir = try makeShortTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      // Include a non-existent intermediate parent directory to verify automatic parent creation.
      let socketURL = baseDir.appendingPathComponent("a/sock/ctl.sock")
      let endpointURL = baseDir.appendingPathComponent("b/ai/endpoint.json")

      let config = AgentControlSocketConfiguration(
        socketURL: socketURL,
        endpointFileURL: endpointURL
      )
      let server = AgentControlSocketServer(
        configuration: config,
        peerVerifier: MockPeerVerifier(peer: Self.testPeer)
      ) { _, request in
        AgentControlPrivacyResponses.statusResponse(id: request.id, channel: .stable)
      }

      try server.start()
      defer { server.stop() }

      let dirPerms = try posixPermissions(of: socketURL.deletingLastPathComponent().path)
      let sockPerms = try posixPermissions(of: socketURL.path)
      let endpointPerms = try posixPermissions(of: endpointURL.path)
      #expect(dirPerms == 0o700)
      #expect(sockPerms == 0o600)
      #expect(endpointPerms == 0o600)

      let descriptor = try AgentEndpointDiscovery.readDescriptor(at: endpointURL)
      #expect(descriptor.pid == getpid())
      #expect(descriptor.socketPath == server.publishedSocketPath)
      #expect(descriptor.channel == AgentReleaseChannel.stable.rawValue)

      // A second server in the same directory must fail with lockFileBusy without touching
      // the live endpoint descriptor.
      let contender = AgentControlSocketServer(
        configuration: config,
        peerVerifier: MockPeerVerifier(peer: Self.testPeer)
      ) { _, request in
        AgentRPCResponse.success(id: request.id)
      }
      #expect(throws: AgentControlSocketServerError.lockFileBusy) {
        try contender.start()
      }
      #expect(try AgentEndpointDiscovery.readDescriptor(at: endpointURL) == descriptor)

      let clientFD = try connectUnixSocket(path: socketURL.path)
      defer { Darwin.close(clientFD) }

      let request = AgentRPCRequest(id: .string("req-1"), method: .status)
      let requestBytes = try JSONEncoder().encode(request)
      let framedRequest = try AgentIPCFrame.encode(
        requestBytes,
        maxBytes: AgentProtocolConstants.maxFrameBytes,
        maxNestingDepth: AgentProtocolConstants.maxNestingDepth
      )
      try writeAll(framedRequest, to: clientFD)

      let responseBytes = try readFramedMessage(from: clientFD, timeoutMilliseconds: 2_000)
      let response = try JSONDecoder().decode(AgentRPCResponse.self, from: responseBytes)
      #expect(response.id == .string("req-1"))
      #expect(response.ok)
      #expect(response.error == nil)

      server.stop()
      #expect(!FileManager.default.fileExists(atPath: socketURL.path))
      #expect(!FileManager.default.fileExists(atPath: endpointURL.path))
    }

    @Test func verifiedConnectionAcceptsLargeFirstFrameAboveSixteenKiB() async throws {
      let baseDir = try makeShortTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let socketURL = baseDir.appendingPathComponent("s/ctl.sock")
      let server = AgentControlSocketServer(
        configuration: AgentControlSocketConfiguration(socketURL: socketURL),
        peerVerifier: MockPeerVerifier(peer: Self.testPeer)
      ) { _, request in
        let length = request.params["value"]?.stringValue?.utf8.count ?? 0
        return AgentRPCResponse.success(
          id: request.id,
          data: .object(["receivedBytes": .int(Int64(length))])
        )
      }

      try server.start()
      defer { server.stop() }

      let clientFD = try connectUnixSocket(path: socketURL.path)
      defer { Darwin.close(clientFD) }

      // Single-shot `shaar fill --value-stdin` can send > 16 KiB on the very first frame.
      let largeValue = String(repeating: "x", count: 64 * 1024)
      let request = AgentRPCRequest(
        id: .string("large-first"),
        method: .fill,
        profileSelector: "Work",
        params: ["value": .string(largeValue)]
      )
      let framed = try AgentIPCFrame.encode(try JSONEncoder().encode(request))
      try writeAll(framed, to: clientFD)

      let responseBytes = try readFramedMessage(from: clientFD, timeoutMilliseconds: 2_000)
      let response = try JSONDecoder().decode(AgentRPCResponse.self, from: responseBytes)
      #expect(response.ok)
      let receivedBytes = try #require(response.data?.objectValue?["receivedBytes"]?.intValue)
      #expect(receivedBytes == Int64(64 * 1024))
    }

    @Test func schemaVersionMismatchReturnsStructuredProtocolMismatchResponse() async throws {
      let baseDir = try makeShortTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let socketURL = baseDir.appendingPathComponent("s/ctl.sock")
      let handlerCalled = Mutex(false)
      let server = AgentControlSocketServer(
        configuration: AgentControlSocketConfiguration(socketURL: socketURL),
        peerVerifier: MockPeerVerifier(peer: Self.testPeer)
      ) { _, request in
        handlerCalled.withLock { $0 = true }
        return AgentRPCResponse.success(id: request.id)
      }

      try server.start()
      defer { server.stop() }

      let clientFD = try connectUnixSocket(path: socketURL.path)
      defer { Darwin.close(clientFD) }

      let badRequest = AgentRPCRequest(
        schemaVersion: AgentProtocolConstants.schemaVersion + 99,
        id: .string("bad-ver"),
        method: .status
      )
      let framed = try AgentIPCFrame.encode(try JSONEncoder().encode(badRequest))
      try writeAll(framed, to: clientFD)

      let responseBytes = try readFramedMessage(from: clientFD, timeoutMilliseconds: 2_000)
      let response = try JSONDecoder().decode(AgentRPCResponse.self, from: responseBytes)
      #expect(!response.ok)
      #expect(response.id == .string("bad-ver"))
      #expect(response.error?.code == .protocolMismatch)
      #expect(!handlerCalled.withLock { $0 })

      // Future v2 frame with an unknown method and unknown top-level key must STILL return
      // `.protocolMismatch` via pre-decode `schemaVersion` + `id` peeking.
      let v2Payload = Data(
        "{\"schemaVersion\":2,\"id\":\"v2-req\",\"method\":\"futureMethod\",\"extraField\":true}"
          .utf8)
      try writeAll(try AgentIPCFrame.encode(v2Payload), to: clientFD)
      let v2Bytes = try readFramedMessage(from: clientFD, timeoutMilliseconds: 2_000)
      let v2Response = try JSONDecoder().decode(AgentRPCResponse.self, from: v2Bytes)
      #expect(!v2Response.ok)
      #expect(v2Response.id == .string("v2-req"))
      #expect(v2Response.error?.code == .protocolMismatch)
      #expect(!handlerCalled.withLock { $0 })
    }

    @Test func wireSanitizerStripsProfileCountsFromStatusAndCollapsesProfileDisabled() async throws
    {
      let baseDir = try makeShortTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let socketURL = baseDir.appendingPathComponent("s/ctl.sock")
      let server = AgentControlSocketServer(
        configuration: AgentControlSocketConfiguration(socketURL: socketURL),
        peerVerifier: MockPeerVerifier(peer: Self.testPeer)
      ) { _, request in
        switch request.method {
        case .status:
          return AgentRPCResponse.success(
            id: request.id,
            data: .object([
              "status": .string("ok"),
              "profileCount": .int(5),
              "totalProfiles": .int(5),
              "disabledProfileCount": .int(4),
              "agentEnabledProfileCount": .int(1),
              "activeAgentSessions": .int(2),
              "privateWindowCount": .int(1),
              "windowCount": .int(3),
              "unexpectedInternalField": .string("secret"),
            ])
          )
        case .windowsList:
          return AgentRPCResponse.failure(
            id: request.id,
            code: .profileNotFound,
            message: "Custom missing message that should be normalized",
            details: ["selector": .string("Hidden")]
          )
        default:
          return AgentRPCResponse.failure(
            id: request.id,
            code: .profileDisabled,
            message: "Leaked disabled profile detail",
            details: ["profileID": .string("secret-uuid")]
          )
        }
      }

      try server.start()
      defer { server.stop() }

      let clientFD = try connectUnixSocket(path: socketURL.path)
      defer { Darwin.close(clientFD) }

      let statusReq = AgentRPCRequest(id: .string("st-1"), method: .status)
      try writeAll(try AgentIPCFrame.encode(try JSONEncoder().encode(statusReq)), to: clientFD)
      let statusResp = try JSONDecoder().decode(
        AgentRPCResponse.self,
        from: try readFramedMessage(from: clientFD, timeoutMilliseconds: 2_000)
      )
      #expect(statusResp.ok)
      let statusData = try #require(statusResp.data?.objectValue)
      #expect(statusData["status"] == .string("ok"))
      #expect(statusData["profileCount"] == nil)
      #expect(statusData["totalProfiles"] == nil)
      #expect(statusData["disabledProfileCount"] == nil)
      #expect(statusData["agentEnabledProfileCount"] == nil)
      #expect(statusData["activeAgentSessions"] == nil)
      #expect(statusData["privateWindowCount"] == nil)
      #expect(statusData["windowCount"] == nil)
      #expect(statusData["unexpectedInternalField"] == nil)

      let tabsReq = AgentRPCRequest(id: .string("tb-1"), method: .tabs, profileSelector: "Hidden")
      try writeAll(try AgentIPCFrame.encode(try JSONEncoder().encode(tabsReq)), to: clientFD)
      let tabsResp = try JSONDecoder().decode(
        AgentRPCResponse.self,
        from: try readFramedMessage(from: clientFD, timeoutMilliseconds: 2_000)
      )
      let winReq = AgentRPCRequest(
        id: .string("tb-1"), method: .windowsList, profileSelector: "Missing")
      try writeAll(try AgentIPCFrame.encode(try JSONEncoder().encode(winReq)), to: clientFD)
      let winResp = try JSONDecoder().decode(
        AgentRPCResponse.self,
        from: try readFramedMessage(from: clientFD, timeoutMilliseconds: 2_000)
      )
      #expect(!tabsResp.ok)
      #expect(tabsResp == winResp)
      #expect(tabsResp.error == AgentProfileSelectionError.profileUnavailableWireError)
      #expect(tabsResp.error?.details == nil)
      #expect(tabsResp.error?.code == .profileNotFound)
      #expect(tabsResp.error?.message == AgentControlPrivacyResponses.profileUnavailableMessage)
      #expect(tabsResp.error?.hint == AgentControlPrivacyResponses.profileUnavailableHint)
      #expect(tabsResp.error?.code.exitCode == .notFound)
    }

    @Test func profilePrivacyBuilderRedactsUnapprovedAccountsOmitsDisabledAndMatchesNotFound() {
      let enabledApproved = AgentProfileCandidate(
        id: UUID(),
        name: "Work",
        accounts: [
          AgentConnectedAccountCandidate(
            provider: "google", email: "worker@example.com", displayName: "Work Account")
        ],
        isPrivate: false,
        agentEnabled: true
      )
      let enabledUnapproved = AgentProfileCandidate(
        id: UUID(),
        name: "Personal",
        accounts: [
          AgentConnectedAccountCandidate(provider: "google", email: "private@example.com")
        ],
        isPrivate: false,
        agentEnabled: true
      )
      let disabledProfile = AgentProfileCandidate(
        id: UUID(),
        name: "Banking",
        accounts: [
          AgentConnectedAccountCandidate(provider: "google", email: "bank@example.com")
        ],
        isPrivate: false,
        agentEnabled: false
      )
      let privateProfile = AgentProfileCandidate(
        id: UUID(),
        name: "Private",
        isPrivate: true,
        agentEnabled: true
      )
      let allProfiles = [enabledApproved, enabledUnapproved, disabledProfile, privateProfile]

      let listResp = AgentControlPrivacyResponses.profilesListResponse(
        id: .string("p-1"),
        profiles: allProfiles,
        approvedProfileIDs: [enabledApproved.id]
      )
      #expect(listResp.ok)
      let listed = listResp.data?.objectValue?["profiles"]?.arrayValue ?? []
      #expect(listed.count == 2)

      let workEntry = listed.first {
        $0.objectValue?["id"] == .string(enabledApproved.id.uuidString)
      }
      let personalEntry = listed.first {
        $0.objectValue?["id"] == .string(enabledUnapproved.id.uuidString)
      }
      #expect(workEntry?.objectValue?["name"] == .string("Work"))
      #expect(workEntry?.objectValue?["accounts"]?.arrayValue?.count == 1)
      #expect(personalEntry?.objectValue?["name"] == .string("Personal"))
      #expect(personalEntry?.objectValue?["accounts"] == nil)

      // Optional `profileSelector` on `profiles.list` filters cleanly without `invalidRequest`
      // and emits `"scopedToSelector": true`.
      #expect(listResp.data?.objectValue?["scopedToSelector"] == nil)
      let filteredResp = AgentControlPrivacyResponses.profilesListResponse(
        id: .string("p-2"),
        profiles: allProfiles,
        approvedProfileIDs: [enabledApproved.id],
        profileSelector: "Work"
      )
      #expect(filteredResp.ok)
      #expect(filteredResp.data?.objectValue?["profiles"]?.arrayValue?.count == 1)
      #expect(filteredResp.data?.objectValue?["scopedToSelector"] == .bool(true))

      // Approved profile can be matched by email, whereas unapproved profile's accounts are
      // stripped before `AgentProfileSelector.resolve` so email cannot act as an oracle.
      let approvedEmailResp = AgentControlPrivacyResponses.profilesListResponse(
        id: .string("p-2b"),
        profiles: allProfiles,
        approvedProfileIDs: [enabledApproved.id],
        profileSelector: "worker@example.com"
      )
      #expect(approvedEmailResp.ok)
      #expect(approvedEmailResp.data?.objectValue?["profiles"]?.arrayValue?.count == 1)

      let unapprovedEmailProbe = AgentControlPrivacyResponses.profilesListResponse(
        id: .string("p-3"),
        profiles: allProfiles,
        approvedProfileIDs: [enabledApproved.id],
        profileSelector: "private@example.com"
      )
      let completelyUnapprovedEmailProbe = AgentControlPrivacyResponses.profilesListResponse(
        id: .string("p-3"),
        profiles: allProfiles,
        approvedProfileIDs: [],
        profileSelector: "worker@example.com"
      )

      // Disabled, private, unapproved-email, and unknown profiles return the EXACT same wire
      // error code, message, hint, and exit code.
      let disabledResp = AgentControlPrivacyResponses.profilesListResponse(
        id: .string("p-3"),
        profiles: allProfiles,
        approvedProfileIDs: [],
        profileSelector: "Banking"
      )
      let privateResp = AgentControlPrivacyResponses.profilesListResponse(
        id: .string("p-3"),
        profiles: allProfiles,
        approvedProfileIDs: [],
        profileSelector: "Private"
      )
      let unknownResp = AgentControlPrivacyResponses.profilesListResponse(
        id: .string("p-3"),
        profiles: allProfiles,
        approvedProfileIDs: [],
        profileSelector: "NonExistent"
      )
      #expect(disabledResp == unknownResp)
      #expect(privateResp == unknownResp)
      #expect(unapprovedEmailProbe == unknownResp)
      #expect(completelyUnapprovedEmailProbe == unknownResp)
      #expect(
        AgentControlPrivacyResponses.profileResolutionFailureResponse(
          id: .string("p-3"), resolution: .privateRefused(selector: "Private")) == unknownResp)
      #expect(disabledResp.error?.code == .profileNotFound)
      #expect(disabledResp.error?.code.exitCode == .notFound)
      #expect(disabledResp.error?.message == AgentControlPrivacyResponses.profileUnavailableMessage)
    }

    @Test func halfClosedClientStillReceivesInFlightResponseBeforeDisconnect() async throws {
      let baseDir = try makeShortTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let socketURL = baseDir.appendingPathComponent("s/ctl.sock")
      let server = AgentControlSocketServer(
        configuration: AgentControlSocketConfiguration(socketURL: socketURL),
        peerVerifier: MockPeerVerifier(peer: Self.testPeer)
      ) { _, request in
        try? await Task.sleep(for: .milliseconds(80))
        return AgentRPCResponse.success(
          id: request.id,
          data: .object(["halfClose": .bool(true)])
        )
      }

      try server.start()
      defer { server.stop() }

      let clientFD = try connectUnixSocket(path: socketURL.path)
      defer { Darwin.close(clientFD) }

      let request = AgentRPCRequest(id: .string("hc-1"), method: .tabs, profileSelector: "Work")
      let framed = try AgentIPCFrame.encode(try JSONEncoder().encode(request))
      try writeAll(framed, to: clientFD)
      #expect(Darwin.shutdown(clientFD, SHUT_WR) == 0)

      let responseBytes = try readFramedMessage(from: clientFD, timeoutMilliseconds: 2_000)
      let response = try JSONDecoder().decode(AgentRPCResponse.self, from: responseBytes)
      #expect(response.ok)
      #expect(response.data?.objectValue?["halfClose"] == .bool(true))
      #expect(waitForPeerClose(fd: clientFD, timeoutMilliseconds: 1_500))
    }

    @Test func perConnectionInFlightRequestCapReturnsBusyWhenExceeded() async throws {
      let baseDir = try makeShortTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let socketURL = baseDir.appendingPathComponent("s/ctl.sock")
      let releaseGate = DispatchSemaphore(value: 0)
      let config = AgentControlSocketConfiguration(
        socketURL: socketURL,
        maxInFlightRequestsPerConnection: 1
      )
      let server = AgentControlSocketServer(
        configuration: config,
        peerVerifier: MockPeerVerifier(peer: Self.testPeer)
      ) { _, request in
        await withCheckedContinuation { continuation in
          DispatchQueue.global().async {
            _ = releaseGate.wait(timeout: .now() + .seconds(2))
            continuation.resume()
          }
        }
        return AgentRPCResponse.success(id: request.id)
      }

      try server.start()
      defer {
        releaseGate.signal()
        server.stop()
      }

      let clientFD = try connectUnixSocket(path: socketURL.path)
      defer { Darwin.close(clientFD) }

      let req1 = try AgentIPCFrame.encode(
        try JSONEncoder().encode(AgentRPCRequest(id: .string("r1"), method: .status)))
      let req2 = try AgentIPCFrame.encode(
        try JSONEncoder().encode(AgentRPCRequest(id: .string("r2"), method: .status)))
      try writeAll(req1 + req2, to: clientFD)

      // The second pipelined request exceeds maxInFlightRequestsPerConnection == 1 and gets `.busy`.
      let firstResp = try JSONDecoder().decode(
        AgentRPCResponse.self,
        from: try readFramedMessage(from: clientFD, timeoutMilliseconds: 2_000)
      )
      #expect(!firstResp.ok)
      #expect(firstResp.id == .string("r2"))
      #expect(firstResp.error?.code == .busy)

      releaseGate.signal()
      let secondResp = try JSONDecoder().decode(
        AgentRPCResponse.self,
        from: try readFramedMessage(from: clientFD, timeoutMilliseconds: 2_000)
      )
      #expect(secondResp.ok)
      #expect(secondResp.id == .string("r1"))
    }

    @Test func fifoReplacedEndpointDoesNotDeadlockStopAndPreservesForeignFile() throws {
      let baseDir = try makeShortTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let socketURL = baseDir.appendingPathComponent("s/ctl.sock")
      let endpointURL = baseDir.appendingPathComponent("ep/endpoint.json")
      let server = AgentControlSocketServer(
        configuration: AgentControlSocketConfiguration(
          socketURL: socketURL,
          endpointFileURL: endpointURL
        ),
        peerVerifier: MockPeerVerifier(peer: Self.testPeer)
      ) { _, request in
        AgentRPCResponse.success(id: request.id)
      }

      try server.start()
      // Replace endpoint.json with a FIFO (different inode, non-regular file).
      #expect(Darwin.unlink(endpointURL.path) == 0)
      #expect(Darwin.mkfifo(endpointURL.path, 0o600) == 0)

      // stop() must not deadlock on the FIFO and must NOT unlink the attacker-planted FIFO.
      server.stop()
      var st = stat()
      #expect(Darwin.lstat(endpointURL.path, &st) == 0)
      #expect((st.st_mode & S_IFMT) == S_IFIFO)
    }

    @Test func hugeFrameLengthHeaderIsRejectedImmediately() async throws {
      let baseDir = try makeShortTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let socketURL = baseDir.appendingPathComponent("s").appendingPathComponent("ctl.sock")
      let handlerCalled = Mutex(false)
      let server = AgentControlSocketServer(
        configuration: AgentControlSocketConfiguration(socketURL: socketURL),
        peerVerifier: MockPeerVerifier(peer: Self.testPeer)
      ) { _, request in
        handlerCalled.withLock { $0 = true }
        return AgentRPCResponse.success(id: request.id)
      }

      try server.start()
      defer { server.stop() }

      let clientFD = try connectUnixSocket(path: socketURL.path)
      defer { Darwin.close(clientFD) }

      let hugeHeader = Data([0xFF, 0xFF, 0xFF, 0xFF])
      try writeAll(hugeHeader, to: clientFD)

      #expect(waitForPeerClose(fd: clientFD, timeoutMilliseconds: 1_500))
      #expect(!handlerCalled.withLock { $0 })
    }

    @Test func zeroLengthFrameHeaderIsRejectedImmediately() async throws {
      let baseDir = try makeShortTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let socketURL = baseDir.appendingPathComponent("s").appendingPathComponent("ctl.sock")
      let server = AgentControlSocketServer(
        configuration: AgentControlSocketConfiguration(socketURL: socketURL),
        peerVerifier: MockPeerVerifier(peer: Self.testPeer)
      ) { _, request in
        AgentRPCResponse.success(id: request.id)
      }

      try server.start()
      defer { server.stop() }

      let clientFD = try connectUnixSocket(path: socketURL.path)
      defer { Darwin.close(clientFD) }

      try writeAll(Data([0x00, 0x00, 0x00, 0x00]), to: clientFD)
      #expect(waitForPeerClose(fd: clientFD, timeoutMilliseconds: 1_500))
    }

    @Test func jsonDepthBombIsRejectedBeforeDecoding() async throws {
      let baseDir = try makeShortTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let socketURL = baseDir.appendingPathComponent("s").appendingPathComponent("ctl.sock")
      let handlerCalled = Mutex(false)
      let server = AgentControlSocketServer(
        configuration: AgentControlSocketConfiguration(socketURL: socketURL),
        peerVerifier: MockPeerVerifier(peer: Self.testPeer)
      ) { _, request in
        handlerCalled.withLock { $0 = true }
        return AgentRPCResponse.success(id: request.id)
      }

      try server.start()
      defer { server.stop() }

      let clientFD = try connectUnixSocket(path: socketURL.path)
      defer { Darwin.close(clientFD) }

      // Manually prefix the 500-level JSON bomb because AgentIPCFrame.encode rejects deep JSON.
      let bombPayload = Data(
        (String(repeating: "[", count: 500) + String(repeating: "]", count: 500)).utf8)
      var length = UInt32(bombPayload.count).bigEndian
      var framedBomb = Data()
      withUnsafeBytes(of: &length) { framedBomb.append(contentsOf: $0) }
      framedBomb.append(bombPayload)
      try writeAll(framedBomb, to: clientFD)

      #expect(waitForPeerClose(fd: clientFD, timeoutMilliseconds: 1_500))
      #expect(!handlerCalled.withLock { $0 })
    }

    @Test func scmRightsFileDescriptorPassingDropsConnectionImmediately() async throws {
      let baseDir = try makeShortTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let socketURL = baseDir.appendingPathComponent("s").appendingPathComponent("ctl.sock")
      let handlerCalled = Mutex(false)
      let server = AgentControlSocketServer(
        configuration: AgentControlSocketConfiguration(socketURL: socketURL),
        peerVerifier: MockPeerVerifier(peer: Self.testPeer)
      ) { _, request in
        handlerCalled.withLock { $0 = true }
        return AgentRPCResponse.success(id: request.id)
      }

      try server.start()
      defer { server.stop() }

      let clientFD = try connectUnixSocket(path: socketURL.path)
      defer { Darwin.close(clientFD) }

      var pipeFDs: [Int32] = [-1, -1]
      #expect(Darwin.pipe(&pipeFDs) == 0)
      defer {
        if pipeFDs[0] >= 0 { Darwin.close(pipeFDs[0]) }
        if pipeFDs[1] >= 0 { Darwin.close(pipeFDs[1]) }
      }

      let request = AgentRPCRequest(id: .string("scm-1"), method: .status)
      let requestBytes = try JSONEncoder().encode(request)
      let framedRequest = try AgentIPCFrame.encode(
        requestBytes,
        maxBytes: AgentProtocolConstants.maxFrameBytes,
        maxNestingDepth: AgentProtocolConstants.maxNestingDepth
      )
      try sendWithSCMRights(payload: framedRequest, fdToPass: pipeFDs[0], over: clientFD)

      #expect(waitForPeerClose(fd: clientFD, timeoutMilliseconds: 1_500))
      #expect(!handlerCalled.withLock { $0 })
    }

    @Test func slowlorisPartialFrameIsClosedAtShortDeadline() async throws {
      let baseDir = try makeShortTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let socketURL = baseDir.appendingPathComponent("s").appendingPathComponent("ctl.sock")
      let config = AgentControlSocketConfiguration(
        socketURL: socketURL,
        handshakeDeadline: 0.25,
        frameReadDeadline: 0.25
      )
      let server = AgentControlSocketServer(
        configuration: config,
        peerVerifier: MockPeerVerifier(peer: Self.testPeer)
      ) { _, request in
        AgentRPCResponse.success(id: request.id)
      }

      try server.start()
      defer { server.stop() }

      let clientFD = try connectUnixSocket(path: socketURL.path)
      defer { Darwin.close(clientFD) }

      // Send a length header claiming 100 bytes and only 2 payload bytes, then stall.
      var partial = Data([0x00, 0x00, 0x00, 100])
      partial.append(contentsOf: [0x7B, 0x22])
      try writeAll(partial, to: clientFD)

      #expect(waitForPeerClose(fd: clientFD, timeoutMilliseconds: 1_500))
    }

    @Test func symlinkSocketDirectoryIsRefused() throws {
      let baseDir = try makeShortTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let realDir = baseDir.appendingPathComponent("real")
      let symlinkDir = baseDir.appendingPathComponent("link")
      try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
      try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: realDir)

      let server = AgentControlSocketServer(
        configuration: AgentControlSocketConfiguration(
          socketURL: symlinkDir.appendingPathComponent("ctl.sock")),
        peerVerifier: MockPeerVerifier(peer: Self.testPeer)
      ) { _, request in
        AgentRPCResponse.success(id: request.id)
      }

      do {
        try server.start()
        server.stop()
        Issue.record("Expected server startup to refuse a symlinked socket directory")
      } catch let error as AgentControlSocketServerError {
        if case .directorySymlinkOrNotDirectory(let code) = error {
          #expect(code == ENOTDIR || code == ELOOP)
        } else {
          Issue.record("Unexpected error when refusing symlink directory: \(error)")
        }
      }
    }

    @Test func atomicRenamePreservesSymlinkTargetContents() throws {
      let baseDir = try makeShortTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let sockDir = baseDir.appendingPathComponent("s")
      try FileManager.default.createDirectory(
        at: sockDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

      let victimURL = baseDir.appendingPathComponent("victim.txt")
      let victimContent = Data("precious-user-data".utf8)
      try victimContent.write(to: victimURL)

      let socketURL = sockDir.appendingPathComponent("ctl.sock")
      try FileManager.default.createSymbolicLink(at: socketURL, withDestinationURL: victimURL)

      let server = AgentControlSocketServer(
        configuration: AgentControlSocketConfiguration(socketURL: socketURL),
        peerVerifier: MockPeerVerifier(peer: Self.testPeer)
      ) { _, request in
        AgentRPCResponse.success(id: request.id)
      }

      try server.start()
      defer { server.stop() }

      var st = stat()
      #expect(Darwin.lstat(socketURL.path, &st) == 0)
      #expect((st.st_mode & S_IFMT) == S_IFSOCK)
      #expect(try Data(contentsOf: victimURL) == victimContent)
    }

    @Test func sunPathOf104BytesIsRejected() throws {
      let prefix = "/tmp/"
      let paddingLength = 104 - prefix.utf8.count
      let path104 = prefix + String(repeating: "a", count: paddingLength)
      #expect(path104.utf8.count == 104)

      let server = AgentControlSocketServer(
        configuration: AgentControlSocketConfiguration(socketURL: URL(fileURLWithPath: path104)),
        peerVerifier: MockPeerVerifier(peer: Self.testPeer)
      ) { _, request in
        AgentRPCResponse.success(id: request.id)
      }

      #expect(
        throws: AgentControlSocketServerError.socketPathTooLong(byteCount: 104, maxBytes: 103)
      ) {
        try server.start()
      }
    }

    @Test func concurrentConnectionCapRejectsExcessClients() throws {
      let baseDir = try makeShortTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let socketURL = baseDir.appendingPathComponent("s").appendingPathComponent("ctl.sock")
      let config = AgentControlSocketConfiguration(
        socketURL: socketURL,
        maxConcurrentConnections: 2,
        maxPreFirstRequestConnections: 2
      )
      let server = AgentControlSocketServer(
        configuration: config,
        peerVerifier: MockPeerVerifier(peer: Self.testPeer)
      ) { _, request in
        AgentRPCResponse.success(id: request.id)
      }

      try server.start()
      defer { server.stop() }

      let firstFD = try connectUnixSocket(path: socketURL.path)
      let secondFD = try connectUnixSocket(path: socketURL.path)
      defer {
        Darwin.close(firstFD)
        Darwin.close(secondFD)
      }

      let deadline = Date().addingTimeInterval(1.5)
      while server.activeConnectionCount < 2 && Date() < deadline {
        usleep(10_000)
      }
      #expect(server.activeConnectionCount == 2)

      let thirdFD = try connectUnixSocket(path: socketURL.path)
      defer { Darwin.close(thirdFD) }

      #expect(waitForPeerClose(fd: thirdFD, timeoutMilliseconds: 1_500))
      #expect(server.activeConnectionCount <= 2)
    }

    @Test func disconnectCallbackFiresWhenPeerClosesConnection() throws {
      let baseDir = try makeShortTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let socketURL = baseDir.appendingPathComponent("s").appendingPathComponent("ctl.sock")
      let disconnectedPeers = Mutex<[VerifiedAgentPeer]>([])
      let semaphore = DispatchSemaphore(value: 0)

      let server = AgentControlSocketServer(
        configuration: AgentControlSocketConfiguration(socketURL: socketURL),
        peerVerifier: MockPeerVerifier(peer: Self.testPeer),
        onPeerDisconnected: { peer in
          disconnectedPeers.withLock { $0.append(peer) }
          semaphore.signal()
        },
        handler: { _, request in
          AgentRPCResponse.success(id: request.id)
        }
      )

      try server.start()
      defer { server.stop() }

      let clientFD = try connectUnixSocket(path: socketURL.path)
      let deadline = Date().addingTimeInterval(1.5)
      while server.activeConnectionCount < 1 && Date() < deadline {
        usleep(10_000)
      }
      #expect(server.activeConnectionCount == 1)

      Darwin.close(clientFD)
      #expect(semaphore.wait(timeout: .now() + .seconds(2)) == .success)

      let recorded = disconnectedPeers.withLock { $0 }
      #expect(recorded == [Self.testPeer])
    }

    @Test func peerKillWhileRequestInFlightCancelsTaskAndFiresDisconnectCallback() async throws {
      let baseDir = try makeShortTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let socketURL = baseDir.appendingPathComponent("s/ctl.sock")
      let taskStarted = DispatchSemaphore(value: 0)
      let taskCancelled = DispatchSemaphore(value: 0)
      let disconnectFired = DispatchSemaphore(value: 0)

      let server = AgentControlSocketServer(
        configuration: AgentControlSocketConfiguration(socketURL: socketURL),
        peerVerifier: MockPeerVerifier(peer: Self.testPeer),
        onPeerDisconnected: { _ in
          disconnectFired.signal()
        },
        handler: { _, request in
          taskStarted.signal()
          do {
            try await Task.sleep(for: .seconds(10))
          } catch is CancellationError {
            taskCancelled.signal()
          } catch {}
          return AgentRPCResponse.success(id: request.id)
        }
      )

      try server.start()
      defer { server.stop() }

      // 1. Direct close() while request is in flight cancels task and fires disconnect immediately.
      let clientFD = try connectUnixSocket(path: socketURL.path)
      let req = try AgentIPCFrame.encode(
        try JSONEncoder().encode(AgentRPCRequest(id: .string("cancel-1"), method: .status)))
      try writeAll(req, to: clientFD)
      #expect(waitForSemaphore(taskStarted, seconds: 2))

      Darwin.close(clientFD)
      #expect(waitForSemaphore(taskCancelled, seconds: 2))
      #expect(waitForSemaphore(disconnectFired, seconds: 2))

      // 2. Graceful SHUT_WR followed later by close() also cancels in-flight task via monitor.
      let halfCloseFD = try connectUnixSocket(path: socketURL.path)
      let req2 = try AgentIPCFrame.encode(
        try JSONEncoder().encode(AgentRPCRequest(id: .string("cancel-2"), method: .status)))
      try writeAll(req2, to: halfCloseFD)
      #expect(waitForSemaphore(taskStarted, seconds: 2))
      #expect(Darwin.shutdown(halfCloseFD, SHUT_WR) == 0)
      try await Task.sleep(for: .milliseconds(30))

      Darwin.close(halfCloseFD)
      #expect(waitForSemaphore(taskCancelled, seconds: 2))
      #expect(waitForSemaphore(disconnectFired, seconds: 2))
    }

    private func waitForSemaphore(_ semaphore: DispatchSemaphore, seconds: Double) -> Bool {
      semaphore.wait(timeout: .now() + seconds) == .success
    }

    @Test func unverifiedBucketCapAndIdleTimeoutEnforcedWithoutBlockingVerifiedApps() async throws {
      let baseDir = try makeShortTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let verifiedPeer = VerifiedAgentPeer(
        peerKey: .verifiedCode(
          teamID: "TEAM123456",
          signingID: "com.example.verified",
          requirementHashHex: String(repeating: "a", count: 64)
        ),
        trustTier: .verifiedTeamApp,
        displayName: "Verified App",
        signingID: "com.example.verified",
        teamID: "TEAM123456",
        pid: getpid(),
        pidVersion: 2
      )

      final class SwitchingVerifier: PeerVerifierProtocol, Sendable {
        let currentPeer: Mutex<VerifiedAgentPeer>
        init(initial: VerifiedAgentPeer) { self.currentPeer = Mutex(initial) }
        func set(_ peer: VerifiedAgentPeer) { currentPeer.withLock { $0 = peer } }
        func verify(fileDescriptor: Int32) throws -> VerifiedAgentPeer {
          currentPeer.withLock { $0 }
        }
      }

      let verifier = SwitchingVerifier(initial: Self.testPeer)
      let socketURL = baseDir.appendingPathComponent("s/ctl.sock")
      let config = AgentControlSocketConfiguration(
        socketURL: socketURL,
        maxConcurrentConnections: 10,
        maxPreFirstRequestConnections: 10,
        maxUnverifiedBucketConnections: 2,
        unverifiedIdleDeadline: 0.25
      )
      let server = AgentControlSocketServer(
        configuration: config,
        peerVerifier: verifier
      ) { _, request in
        AgentRPCResponse.success(id: request.id)
      }

      try server.start()
      defer { server.stop() }

      let u1 = try connectUnixSocket(path: socketURL.path)
      let u2 = try connectUnixSocket(path: socketURL.path)
      defer {
        Darwin.close(u1)
        Darwin.close(u2)
      }

      // Complete first request on both unverified connections so they leave handshake phase.
      let req = try AgentIPCFrame.encode(
        try JSONEncoder().encode(AgentRPCRequest(id: .string("ok"), method: .status)))
      try writeAll(req, to: u1)
      _ = try readFramedMessage(from: u1, timeoutMilliseconds: 2_000)
      try writeAll(req, to: u2)
      _ = try readFramedMessage(from: u2, timeoutMilliseconds: 2_000)
      #expect(server.activeConnectionCount == 2)

      // A 3rd unverified connection exceeds maxUnverifiedBucketConnections == 2 and is dropped.
      let u3 = try connectUnixSocket(path: socketURL.path)
      defer { Darwin.close(u3) }
      #expect(waitForPeerClose(fd: u3, timeoutMilliseconds: 1_500))

      // A verified app is NOT blocked by the unverified bucket cap.
      verifier.set(verifiedPeer)
      let v1 = try connectUnixSocket(path: socketURL.path)
      defer { Darwin.close(v1) }
      try writeAll(req, to: v1)
      _ = try readFramedMessage(from: v1, timeoutMilliseconds: 2_000)

      // Idle unverified connections are closed automatically after unverifiedIdleDeadline.
      #expect(waitForPeerClose(fd: u1, timeoutMilliseconds: 1_500))
      #expect(waitForPeerClose(fd: u2, timeoutMilliseconds: 1_500))
    }

    @Test func symlinkAncestorOfSocketDirectoryIsRefused() throws {
      let baseDir = try makeShortTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let realParent = baseDir.appendingPathComponent("real-p")
      let linkParent = baseDir.appendingPathComponent("link-p")
      try FileManager.default.createDirectory(at: realParent, withIntermediateDirectories: true)
      try FileManager.default.createSymbolicLink(at: linkParent, withDestinationURL: realParent)

      let server = AgentControlSocketServer(
        configuration: AgentControlSocketConfiguration(
          socketURL: linkParent.appendingPathComponent("s/ctl.sock")),
        peerVerifier: MockPeerVerifier(peer: Self.testPeer)
      ) { _, request in
        AgentRPCResponse.success(id: request.id)
      }

      do {
        try server.start()
        server.stop()
        Issue.record("Expected server startup to refuse symlinked ancestor directory")
      } catch let error as AgentControlSocketServerError {
        if case .directorySymlinkOrNotDirectory = error {
          // Expected.
        } else {
          Issue.record("Unexpected error: \(error)")
        }
      }
    }

    @Test func dotDotTraversalThroughSymlinkAncestorRefusesBeforeCreateDirectory() throws {
      let baseDir = try makeShortTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let victimRoot = baseDir.appendingPathComponent("v")
      let victimSub = victimRoot.appendingPathComponent("sub")
      try FileManager.default.createDirectory(
        at: victimSub, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let evilSymlink = baseDir.appendingPathComponent("lnk")
      try FileManager.default.createSymbolicLink(at: evilSymlink, withDestinationURL: victimSub)

      let traversedSocketURL = URL(fileURLWithPath: "\(evilSymlink.path)/../esc/ctl.sock")
      let server = AgentControlSocketServer(
        configuration: AgentControlSocketConfiguration(socketURL: traversedSocketURL),
        peerVerifier: MockPeerVerifier(peer: Self.testPeer)
      ) { _, request in
        AgentRPCResponse.success(id: request.id)
      }

      do {
        try server.start()
        server.stop()
        Issue.record("Expected server startup to refuse '..' traversal through symlink ancestor")
      } catch let error as AgentControlSocketServerError {
        if case .directorySymlinkOrNotDirectory = error {
          // Expected.
        } else {
          Issue.record("Unexpected error: \(error)")
        }
      }
      #expect(
        !FileManager.default.fileExists(atPath: victimRoot.appendingPathComponent("esc").path))
    }

    @Test func fifoAtLockFileFailsImmediatelyWithoutBlocking() throws {
      let baseDir = try makeShortTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let lockPath = baseDir.appendingPathComponent("ipc.lock").path
      #expect(Darwin.mkfifo(lockPath, 0o600) == 0)

      let server = AgentControlSocketServer(
        configuration: AgentControlSocketConfiguration(
          socketURL: baseDir.appendingPathComponent("ctl.sock")),
        peerVerifier: MockPeerVerifier(peer: Self.testPeer)
      ) { _, request in
        AgentRPCResponse.success(id: request.id)
      }

      do {
        try server.start()
        server.stop()
        Issue.record("Expected server startup to refuse FIFO at ipc.lock without blocking")
      } catch let error as AgentControlSocketServerError {
        switch error {
        case .lockFileInvalidMetadata, .lockFileOpenFailed:
          break
        default:
          Issue.record("Unexpected error for FIFO ipc.lock: \(error)")
        }
      }
    }

    // MARK: - POSIX Test Helpers

    private func makeShortTempDirectory() throws -> URL {
      let token = String(UUID().uuidString.prefix(8)).lowercased()
      let rawURL = URL(fileURLWithPath: "/tmp/sh-\(token)", isDirectory: true)
      try FileManager.default.createDirectory(
        at: rawURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      guard let resolved = Darwin.realpath(rawURL.path, nil) else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
      defer { free(resolved) }
      return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    }

    private func posixPermissions(of path: String) throws -> mode_t {
      var st = stat()
      guard Darwin.lstat(path, &st) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
      return st.st_mode & 0o777
    }

    private func connectUnixSocket(path: String) throws -> Int32 {
      let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
      guard fd >= 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
      var one: Int32 = 1
      _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

      var addr = sockaddr_un()
      addr.sun_family = sa_family_t(AF_UNIX)
      let pathBytes = Array(path.utf8)
      withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        raw.initializeMemory(as: UInt8.self, repeating: 0)
        for (index, byte) in pathBytes.enumerated() {
          raw[index] = byte
        }
      }
      let offset = MemoryLayout<sockaddr_un>.offset(of: \.sun_path) ?? 2
      let sockLen = socklen_t(offset + pathBytes.count + 1)
      addr.sun_len = UInt8(min(Int(sockLen), Int(UInt8.max)))

      let rc = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
          Darwin.connect(fd, sockPtr, sockLen)
        }
      }
      guard rc == 0 else {
        let code = errno
        Darwin.close(fd)
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .ECONNREFUSED)
      }
      return fd
    }

    private func sendWithSCMRights(payload: Data, fdToPass: Int32, over socketFD: Int32) throws {
      let headerSize = (MemoryLayout<cmsghdr>.size + 3) & ~3
      let payloadSize = MemoryLayout<Int32>.size
      let controlSpace = (headerSize + payloadSize + 3) & ~3

      let controlBuffer = UnsafeMutableRawBufferPointer.allocate(
        byteCount: controlSpace, alignment: MemoryLayout<cmsghdr>.alignment)
      defer { controlBuffer.deallocate() }
      controlBuffer.initializeMemory(as: UInt8.self, repeating: 0)

      let header = cmsghdr(
        cmsg_len: socklen_t(headerSize + payloadSize),
        cmsg_level: SOL_SOCKET,
        cmsg_type: SCM_RIGHTS
      )
      controlBuffer.storeBytes(of: header, as: cmsghdr.self)
      controlBuffer.storeBytes(of: fdToPass, toByteOffset: headerSize, as: Int32.self)

      var mutablePayload = Array(payload)
      let sent: Int = mutablePayload.withUnsafeMutableBytes { dataRaw in
        var iov = iovec(iov_base: dataRaw.baseAddress, iov_len: dataRaw.count)
        return withUnsafeMutablePointer(to: &iov) { iovPtr in
          var msg = msghdr()
          msg.msg_iov = iovPtr
          msg.msg_iovlen = 1
          msg.msg_control = controlBuffer.baseAddress
          msg.msg_controllen = socklen_t(controlSpace)
          return Darwin.sendmsg(socketFD, &msg, 0)
        }
      }
      guard sent > 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EPIPE)
      }
    }

    private func writeAll(_ data: Data, to fd: Int32) throws {
      try data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var offset = 0
        while offset < raw.count {
          let n = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
          if n < 0 {
            let code = errno
            if code == EINTR { continue }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EPIPE)
          }
          guard n > 0 else {
            throw POSIXError(.EPIPE)
          }
          offset += n
        }
      }
    }

    private func readExact(_ count: Int, from fd: Int32, timeoutMilliseconds: Int32) throws -> Data
    {
      var result = Data()
      var buffer = [UInt8](repeating: 0, count: max(1, count))
      let deadline = Date().addingTimeInterval(Double(timeoutMilliseconds) / 1000.0)

      while result.count < count {
        let remainingMs = Int32(max(1, deadline.timeIntervalSinceNow * 1000.0))
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let ready = Darwin.poll(&pfd, 1, remainingMs)
        guard ready > 0 else {
          throw POSIXError(.ETIMEDOUT)
        }
        let needed = count - result.count
        let n = Darwin.read(fd, &buffer, needed)
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else {
          throw POSIXError(.ECONNRESET)
        }
        result.append(buffer, count: n)
      }
      return result
    }

    private func readFramedMessage(from fd: Int32, timeoutMilliseconds: Int32) throws -> Data {
      let header = try readExact(4, from: fd, timeoutMilliseconds: timeoutMilliseconds)
      let length =
        (Int(header[0]) << 24)
        | (Int(header[1]) << 16)
        | (Int(header[2]) << 8)
        | Int(header[3])
      return try readExact(length, from: fd, timeoutMilliseconds: timeoutMilliseconds)
    }

    private func waitForPeerClose(fd: Int32, timeoutMilliseconds: Int32) -> Bool {
      let deadline = Date().addingTimeInterval(Double(timeoutMilliseconds) / 1000.0)
      var byte: UInt8 = 0
      while Date() < deadline {
        let remainingMs = Int32(max(1, deadline.timeIntervalSinceNow * 1000.0))
        var pfd = pollfd(fd: fd, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0)
        let ready = Darwin.poll(&pfd, 1, remainingMs)
        if ready <= 0 { return false }
        let n = Darwin.read(fd, &byte, 1)
        if n == 0 { return true }
        if n < 0 && errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK {
          return true
        }
      }
      return false
    }
  }
#endif
