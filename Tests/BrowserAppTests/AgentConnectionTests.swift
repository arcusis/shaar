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

  /// Both ends of the connection are in this process. The name of the caller comes from the test.
  @Suite struct AgentConnectionTests {
    static func peer(proven: Bool = false) -> VerifiedAgentPeer {
      VerifiedAgentPeer(
        peerKey: .pairedGrant(grantID: UUID()),
        trustTier: proven ? .verifiedTeamApp : .adHocOrUnsigned,
        rateLimitBucket: proven
          ? .provenApp(teamID: "TEAM000001", signingID: "test.app") : .localUnverifiedBucket,
        displayName: "example", pid: 1, pidVersion: 1)
    }

    struct Verifier: PeerVerifierProtocol {
      var peer: VerifiedAgentPeer? = AgentConnectionTests.peer()

      func verify(_ caller: AgentCallerToken) throws -> VerifiedAgentPeer {
        guard let peer else { throw AgentPeerVerificationError.peerDebugged }
        return peer
      }
    }

    /// The name the system gives the other end. A test can change it at any time.
    final class Caller: Sendable {
      private let process = Mutex<UInt32>(1)

      func change() { process.withLock { $0 += 1 } }

      func token() -> AgentCallerToken {
        var token = audit_token_t()
        token.val.5 = process.withLock { $0 }
        return AgentCallerToken(token)
      }
    }

    /// The other end of a connection.
    final class OtherEnd: Sendable {
      let descriptor: Int32
      private let connectionNumber = Mutex("")

      var number: String { connectionNumber.withLock { $0 } }

      init(_ descriptor: Int32) {
        self.descriptor = descriptor
        var one: Int32 = 1
        setsockopt(
          descriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
      }

      deinit { Darwin.close(descriptor) }

      func readGreeting() async throws {
        let greeting = try await read(AgentGreeting.self)
        accept(try #require(greeting))
      }

      func accept(_ greeting: AgentGreeting) {
        connectionNumber.withLock { $0 = greeting.connectionNumber }
      }

      /// `nil` once Shaar has closed the connection.
      func read<Message: Decodable & Sendable>(_: Message.Type) async throws -> Message? {
        try await onOwnThread { try self.readNow() }
      }

      private struct Silence: Error, CustomStringConvertible {
        let description = "Shaar neither answered nor hung up"
      }

      private func readNow<Message: Decodable>() throws -> Message? {
        var reader = AgentFrameReader()
        while true {
          var item = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
          guard poll(&item, 1, 60_000) > 0 else { throw Silence() }
          var buffer = [UInt8](repeating: 0, count: 64 * 1024)
          let count = Darwin.read(descriptor, &buffer, buffer.count)
          guard count > 0 else { return nil }
          if let frame = try reader.append(Data(buffer[..<count])).first {
            return try JSONDecoder().decode(Message.self, from: frame)
          }
        }
      }

      func send(_ request: AgentRPCRequest) async throws {
        try await write(
          AgentIPCFrame.encodeJSON(request.answering(AgentGreeting(connectionNumber: number))))
      }

      func write(_ data: Data) async throws {
        try await onOwnThread { [descriptor] in
          var rest = data[...]
          while !rest.isEmpty {
            let count = rest.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
            guard count > 0 else { return }
            rest = rest.dropFirst(count)
          }
        }
      }

      func isClosed() async throws -> Bool { try await read(AgentRPCResponse.self) == nil }
    }

    /// Nobody waits that long in a test. So a conversation ends only because of the limit that a
    /// test sets itself, and a busy computer ends none.
    static let endlessLimits = AgentConnection.Limits(
      firstRequest: .seconds(600), nextRequest: .seconds(600), frame: .seconds(600),
      write: .seconds(600))

    /// A running conversation. `requests` are those that were carried out.
    final class Conversation: Sendable {
      let caller = Caller()
      let connection: AgentConnection
      private let carriedOut = Mutex<[AgentMethod]>([])
      private let ended = DispatchSemaphore(value: 0)
      let other: OtherEnd

      var requests: [AgentMethod] { carriedOut.withLock { $0 } }

      init(
        limits: AgentConnection.Limits = AgentConnectionTests.endlessLimits,
        peer: VerifiedAgentPeer? = AgentConnectionTests.peer(),
        handler: @escaping AgentConnection.Handler = { _, request, _ in .success(id: request.id) }
      ) throws {
        var pair: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        try #require(AgentSocket.prepare(pair[0]))
        other = OtherEnd(pair[1])
        connection = AgentConnection(descriptor: pair[0], limits: limits) { [caller] _ in
          caller.token()
        }
        Thread { [self] in
          _ = connection.run(
            verifier: Verifier(peer: peer), admit: { _ in true }, onRequest: {},
            handler: { [self] peer, request, isStillTheSame in
              carriedOut.withLock { $0.append(request.method) }
              return await handler(peer, request, isStillTheSame)
            })
          ended.signal()
        }.start()
      }

      func hasEnded() async throws -> Bool { try await ended.arrives() }
    }

    private static let tabs = AgentRPCRequest(id: .int(1), method: .tabs)

    // MARK: - The number

    @Test func aRequestWithTheNumberIsAnswered() async throws {
      let talk = try Conversation()
      try await talk.other.readGreeting()
      for id in 1...3 {
        try await talk.other.send(AgentRPCRequest(id: .int(Int64(id)), method: .tabs))
        let answer = try #require(try await talk.other.read(AgentRPCResponse.self))
        #expect(answer.id == .int(Int64(id)))
        #expect(answer.ok)
      }
      #expect(talk.requests == [.tabs, .tabs, .tabs])
    }

    @Test(arguments: [nil, "", "another number"])
    func withoutTheNumberOnlyThatIsSaid(number: String?) async throws {
      let talk = try Conversation()
      try await talk.other.readGreeting()
      let request = number.map { Self.tabs.answering(AgentGreeting(connectionNumber: $0)) }
      try await talk.other.write(try AgentIPCFrame.encodeJSON(request ?? Self.tabs))
      let answer = try #require(try await talk.other.read(AgentRPCResponse.self))
      #expect(answer.error?.code == .peerVerificationFailed)
      #expect(try await talk.other.isClosed())
      #expect(talk.requests.isEmpty)
    }

    @Test func everyConnectionHasAnotherNumber() async throws {
      var numbers: Set<String> = []
      for _ in 1...5 {
        let talk = try Conversation()
        try await talk.other.readGreeting()
        numbers.insert(talk.other.number)
      }
      #expect(numbers.count == 5)
      #expect(numbers.allSatisfy { $0.count >= 32 })
    }

    @Test func anotherVersionIsTold() async throws {
      let talk = try Conversation()
      try await talk.other.readGreeting()
      try await talk.other.send(AgentRPCRequest(schemaVersion: 99, id: .int(7), method: .tabs))
      let answer = try #require(try await talk.other.read(AgentRPCResponse.self))
      #expect(answer.id == .int(7))
      #expect(answer.error?.code == .protocolMismatch)
      #expect(try await talk.other.isClosed())
      #expect(talk.requests.isEmpty)
    }

    // MARK: - The same caller

    @Test func aRefusedCallerHearsNothing() async throws {
      let talk = try Conversation(peer: nil)
      #expect(try await talk.other.read(AgentGreeting.self) == nil)
      #expect(try await talk.hasEnded())
    }

    @Test func aRequestOfAnotherCallerIsNotCarriedOut() async throws {
      let talk = try Conversation()
      try await talk.other.readGreeting()
      talk.caller.change()
      try await talk.other.send(Self.tabs)
      #expect(try await talk.other.isClosed())
      #expect(talk.requests.isEmpty)
    }

    @Test func anotherCallerGetsNoAnswer() async throws {
      let isStill = Mutex<[Bool]>([])
      let changed = Mutex<Caller?>(nil)
      let talk = try Conversation { _, request, isStillTheSame in
        isStill.withLock { $0.append(isStillTheSame()) }
        changed.withLock { $0 }?.change()
        isStill.withLock { $0.append(isStillTheSame()) }
        return .success(id: request.id)
      }
      changed.withLock { $0 = talk.caller }
      try await talk.other.readGreeting()
      try await talk.other.send(Self.tabs)
      #expect(try await talk.other.isClosed())
      #expect(isStill.withLock { $0 } == [true, false])
    }

    @Test func nobodyIsTheSameCallerAfterTheEnd() async throws {
      let question = Mutex<(@Sendable () -> Bool)?>(nil)
      let talk = try Conversation { _, request, isStillTheSame in
        question.withLock { $0 = isStillTheSame }
        return .success(id: request.id)
      }
      try await talk.other.readGreeting()
      try await talk.other.send(Self.tabs)
      _ = try await talk.other.read(AgentRPCResponse.self)
      let isStillTheSame = try #require(question.withLock { $0 })
      #expect(isStillTheSame())
      talk.connection.hangUp()
      #expect(!isStillTheSame())
      #expect(try await talk.hasEnded())
      #expect(!isStillTheSame())
    }

    // MARK: - Hanging up and talking in between

    /// `true`: the other end sends another request while the first one is carried out.
    @Test(arguments: [true, false])
    func theWorkStopsWhenSomethingArrivesOrTheCallerIsGone(sends: Bool) async throws {
      let started = DispatchSemaphore(value: 0)
      let stopped = DispatchSemaphore(value: 0)
      let talk = try Conversation { _, request, _ in
        started.signal()
        try? await Task.sleep(for: .seconds(60))
        if Task.isCancelled { stopped.signal() }
        return .success(id: request.id)
      }
      try await talk.other.readGreeting()
      try await talk.other.send(Self.tabs)
      #expect(try await started.arrives())
      if sends {
        try await talk.other.send(Self.tabs)
      } else {
        shutdown(talk.other.descriptor, SHUT_RDWR)
      }
      #expect(try await stopped.arrives())
      #expect(try await talk.hasEnded())
      #expect(try await talk.other.isClosed())
      #expect(talk.requests == [.tabs])
    }

    // MARK: - Limits

    @Test(arguments: [
      Data([0, 0, 0, 0]), Data([0xFF, 0xFF, 0xFF, 0xFF]), Data([0, 0, 0, 2]) + Data("[]".utf8),
      Data([0, 0, 0, 80]) + Data(repeating: UInt8(ascii: "["), count: 80),
    ])
    func whatIsNoRequestEndsTheConversation(bytes: Data) async throws {
      let talk = try Conversation()
      try await talk.other.readGreeting()
      try await talk.other.write(bytes)
      #expect(try await talk.other.isClosed())
      #expect(talk.requests.isEmpty)
    }

    @Test func silenceEndsTheConversation() async throws {
      var limits = Self.endlessLimits
      limits.firstRequest = .milliseconds(100)
      let silent = try Conversation(limits: limits)
      try await silent.other.readGreeting()
      #expect(try await silent.other.isClosed())

      limits = Self.endlessLimits
      limits.frame = .milliseconds(100)
      let slow = try Conversation(limits: limits)
      try await slow.other.readGreeting()
      try await slow.other.write(Data([0, 0, 0, 50, 1]))
      #expect(try await slow.other.isClosed())

      limits = Self.endlessLimits
      limits.nextRequest = .milliseconds(100)
      let idle = try Conversation(limits: limits)
      try await idle.other.readGreeting()
      try await idle.other.send(Self.tabs)
      #expect(try await idle.other.read(AgentRPCResponse.self) != nil)
      #expect(try await idle.other.isClosed())
    }

    @Test func whoDoesNotReadTheAnswerIsCutOff() async throws {
      var limits = Self.endlessLimits
      limits.write = .milliseconds(100)
      let talk = try Conversation(limits: limits) { _, request, _ in
        .success(id: request.id, data: .string(String(repeating: "x", count: 4_000_000)))
      }
      try await talk.other.readGreeting()
      try await talk.other.send(Self.tabs)
      #expect(try await talk.hasEnded())
    }

    @Test func whoReadsTheAnswerSlowlyIsCutOff() async throws {
      var limits = Self.endlessLimits
      limits.write = .milliseconds(200)
      let talk = try Conversation(limits: limits) { _, request, _ in
        .success(id: request.id, data: .string(String(repeating: "x", count: 4_000_000)))
      }
      try await talk.other.readGreeting()
      try await talk.other.send(Self.tabs)
      let read = try await onOwnThread { [other = talk.other] in
        var (read, buffer) = (0, [UInt8](repeating: 0, count: 8 * 1024))
        while true {
          let count = Darwin.read(other.descriptor, &buffer, buffer.count)
          guard count > 0 else { return read }
          read += count
          usleep(10_000)
        }
      }
      #expect(read < 4_000_000)
      #expect(try await talk.hasEnded())
    }

    @Test func largeMessagesArriveWhole() async throws {
      let text = String(repeating: "x", count: 4_000_000)
      let talk = try Conversation { _, request, _ in
        .success(id: request.id, data: request.params["value"])
      }
      try await talk.other.readGreeting()
      try await talk.other.send(
        AgentRPCRequest(id: .int(1), method: .fill, params: ["value": .string(text)]))
      #expect(try await talk.other.read(AgentRPCResponse.self)?.data == .string(text))
    }

    @Test func aFileSentAlongIsClosedAndEndsTheConversation() async throws {
      let talk = try Conversation()
      try await talk.other.readGreeting()
      var pipe: [Int32] = [-1, -1]
      try #require(Darwin.pipe(&pipe) == 0)
      defer { Darwin.close(pipe[0]) }
      try sendFile(pipe[1], over: talk.other.descriptor)
      Darwin.close(pipe[1])
      #expect(try await talk.hasEnded())
      #expect(talk.requests.isEmpty)
      // Nobody holds the other end of the pipe any more.
      let events = try await onOwnThread { [readEnd = pipe[0]] in
        var item = pollfd(fd: readEnd, events: Int16(POLLIN), revents: 0)
        return poll(&item, 1, 60_000) == 1 ? item.revents : 0
      }
      #expect(events & Int16(POLLHUP) != 0)
    }

    private func sendFile(_ file: Int32, over descriptor: Int32) throws {
      var control = [Int32](repeating: 0, count: 4)
      control[0] = 16
      control[1] = SOL_SOCKET
      control[2] = SCM_RIGHTS
      control[3] = file
      var byte: UInt8 = 0
      let sent = withUnsafeMutablePointer(to: &byte) { byte in
        control.withUnsafeMutableBytes { control in
          var part = iovec(iov_base: byte, iov_len: 1)
          return withUnsafeMutablePointer(to: &part) { part in
            var message = msghdr()
            message.msg_iov = part
            message.msg_iovlen = 1
            message.msg_control = control.baseAddress
            message.msg_controllen = 16
            return sendmsg(descriptor, &message, 0)
          }
        }
      }
      try #require(sent == 1)
    }
  }
#endif
