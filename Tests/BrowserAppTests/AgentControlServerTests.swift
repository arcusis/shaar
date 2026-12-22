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
  @testable import ShaarCLI

  /// Callers connect inside this process. The test says who they are.
  @Suite struct AgentControlServerTests {
    typealias OtherEnd = AgentConnectionTests.OtherEnd

    private static let proven = AgentConnectionTests.peer(proven: true)
    private static let ourTool = VerifiedAgentPeer(
      peerKey: .pairedGrant(grantID: AgentPeerVerifier.sharedCLIBucketID), trustTier: .cliWrapper,
      displayName: "Shaar", pid: 1, pidVersion: 1)

    /// Says who the next callers are.
    private final class Verifier: PeerVerifierProtocol {
      private let next = Mutex(AgentConnectionTests.peer())

      func nextCallers(are peer: VerifiedAgentPeer) { next.withLock { $0 = peer } }

      func verify(_ caller: AgentCallerToken) throws -> VerifiedAgentPeer { next.withLock { $0 } }
    }

    private final class Count: Sendable {
      private let number = Mutex(0)
      var value: Int { number.withLock { $0 } }
      func add() { number.withLock { $0 += 1 } }
    }

    private final class Place {
      let folder: URL
      let verifier = Verifier()
      let hungUp = Count()
      private(set) var server: AgentControlServer!

      init(
        change: (inout AgentControlServer.Configuration) -> Void = { _ in },
        handler: @escaping AgentConnection.Handler = { _, request, _ in .success(id: request.id) }
      ) throws {
        folder = URL(
          fileURLWithPath: "/private/tmp/sh-\(UUID().uuidString.prefix(8).lowercased())")
        var configuration = AgentControlServer.Configuration(
          socketURL: folder.appendingPathComponent("s/ctl.sock"))
        configuration.limits = AgentConnectionTests.endlessLimits
        change(&configuration)
        server = AgentControlServer(
          configuration: configuration, verifier: verifier,
          onHangUp: { [hungUp] _ in hungUp.add() }, handler: handler)
        try server.start()
      }

      deinit {
        server.stop()
        try? FileManager.default.removeItem(at: folder)
      }

      func connect() throws -> OtherEnd {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(descriptor >= 0)
        let other = OtherEnd(descriptor)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = try #require(server.socketPath)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let connected = withUnsafePointer(to: &address) {
          $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
          }
        }
        try #require(connected == 0)
        return other
      }

      /// `nil` if Shaar hung up without a greeting.
      func enter() async throws -> OtherEnd? {
        let other = try connect()
        guard let greeting = try await other.read(AgentGreeting.self) else { return nil }
        other.accept(greeting)
        return other
      }

      func ask(_ other: OtherEnd) async throws -> Bool {
        try await other.send(AgentRPCRequest(id: .int(1), method: .tabs))
        return try await other.read(AgentRPCResponse.self)?.ok == true
      }

      /// The limit only keeps a broken test from waiting forever.
      func eventually(_ holds: () -> Bool) async throws -> Bool {
        let limit = ContinuousClock.now + .seconds(60)
        while !holds() {
          guard ContinuousClock.now < limit else { return false }
          try await Task.sleep(for: .milliseconds(5))
        }
        return true
      }
    }

    @Test func aCallerIsAnsweredAndItsEndIsNoted() async throws {
      let place = try Place()
      var other = try await place.enter()
      #expect(try await place.ask(#require(other)))
      #expect(place.server.connectionCount == 1)
      #expect(place.hungUp.value == 0)
      other = nil
      #expect(try await place.eventually { place.server.connectionCount == 0 })
      #expect(try await place.eventually { place.hungUp.value == 1 })
    }

    @Test func whoSaysNothingUsesOnlyAFewPlaces() async throws {
      let place = try Place { $0.silentConnections = 2 }
      place.verifier.nextCallers(are: Self.proven)
      let silent = [try await place.enter(), try await place.enter()]
      #expect(try await place.enter() == nil)
      #expect(try await place.ask(#require(silent[0])))
      let next = try #require(try await place.enter())
      #expect(try await place.ask(next))
    }

    @Test func callersWithoutAProvenNameDoNotShutOutOthers() async throws {
      let place = try Place { $0.unprovenConnections = 1 }
      let first = try #require(try await place.enter())
      #expect(try await place.ask(first))
      #expect(try await place.enter() == nil)
      place.verifier.nextCallers(are: Self.proven)
      let proven = try #require(try await place.enter())
      #expect(try await place.ask(proven))
    }

    @Test func thereIsAMostForEverybody() async throws {
      let place = try Place { $0.connections = 2 }
      place.verifier.nextCallers(are: Self.proven)
      let guests = [try await place.enter(), try await place.enter()].compactMap { $0 }
      #expect(guests.count == 2)
      for guest in guests { #expect(try await place.ask(guest)) }
      #expect(try await place.enter() == nil)
    }

    /// An MCP server opens a connection for each of the eight calls it makes at once.
    @Test func eightCallsOfOurToolAtOnceAreCarriedOutTogether() async throws {
      let running = Count()
      let place = try Place(handler: { _, request, _ in
        running.add()
        while running.value < 8, !Task.isCancelled {
          try? await Task.sleep(for: .milliseconds(5))
        }
        return .success(id: request.id)
      })
      place.verifier.nextCallers(are: Self.ourTool)
      let calls = try (1...8).map { _ in try place.connect() }
      for (id, call) in calls.enumerated() {
        let greeting = try await call.read(AgentGreeting.self)
        call.accept(try #require(greeting, "Call \(id + 1) was turned away"))
      }
      for call in calls { try await call.send(AgentRPCRequest(id: .int(1), method: .tabs)) }
      for call in calls { #expect(try await call.read(AgentRPCResponse.self)?.ok == true) }
      #expect(running.value == 8)
    }

    private struct AnyShaar: ServerPeerVerifier {
      func verifyConnectedServer(socketFD: Int32) throws -> audit_token_t {
        try AgentCallerToken(ofConnection: socketFD).auditToken
      }
    }

    /// The code of our tool on one side, that of Shaar on the other, eight calls at once.
    @Test func ourToolAndShaarUnderstandEachOther() async throws {
      let running = Count()
      let place = try Place(handler: { _, request, _ in
        guard request.method == .fill else { return .success(id: request.id) }
        running.add()
        while running.value < 8, !Task.isCancelled {
          try? await Task.sleep(for: .milliseconds(5))
        }
        return .success(id: request.id, data: request.params["value"])
      })
      place.verifier.nextCallers(are: Self.ourTool)
      let tool = ShaarSocketClient(
        endpoint: SocketEndpointConfiguration(explicitSocketPath: place.server.socketPath),
        peerVerifier: AnyShaar())
      let answers = try await withThrowingTaskGroup(of: AgentRPCResponse.self) { group in
        for number in 1...8 {
          group.addTask {
            try await tool.send(
              AgentRPCRequest(
                id: .int(Int64(number)), method: .fill, params: ["value": .int(Int64(number))]),
              timeout: .seconds(60))
          }
        }
        return try await group.reduce(into: []) { $0.append($1) }
      }
      #expect(answers.count == 8)
      for answer in answers {
        guard case .int(let number) = answer.id else { continue }
        #expect(answer.data == .int(number))
      }
    }

    @Test func stoppingCutsEverybodyOffAtOnce() async throws {
      let started = DispatchSemaphore(value: 0)
      let stopped = DispatchSemaphore(value: 0)
      let place = try Place(handler: { _, request, isStillTheSame in
        started.signal()
        try? await Task.sleep(for: .seconds(60))
        if Task.isCancelled, !isStillTheSame() { stopped.signal() }
        return .success(id: request.id)
      })
      let working = try #require(try await place.enter())
      try await working.send(AgentRPCRequest(id: .int(1), method: .tabs))
      #expect(try await started.arrives())
      let path = try #require(place.server.socketPath)
      place.server.stop()
      #expect(try await stopped.arrives())
      #expect(try await working.isClosed())
      #expect(place.server.socketPath == nil)
      #expect(!FileManager.default.fileExists(atPath: path))
      #expect(try await place.eventually { place.server.connectionCount == 0 })
      try place.server.start()
      #expect(try await place.enter() != nil)
    }
  }
#endif
