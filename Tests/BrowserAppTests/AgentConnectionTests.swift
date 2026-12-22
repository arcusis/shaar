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
    final class OtherEnd {
      let descriptor: Int32
      private(set) var number = ""

      init(_ descriptor: Int32) {
        self.descriptor = descriptor
        var one: Int32 = 1
        setsockopt(
          descriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
      }

      deinit { Darwin.close(descriptor) }

      func readGreeting() throws {
        let greeting = try read(AgentGreeting.self)
        accept(try #require(greeting))
      }

      func accept(_ greeting: AgentGreeting) { number = greeting.connectionNumber }

      /// `nil` once Shaar has closed the connection.
      func read<Message: Decodable>(_: Message.Type) throws -> Message? {
        var reader = AgentFrameReader()
        while true {
          var item = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
          try #require(poll(&item, 1, 10_000) > 0, "Shaar neither answered nor hung up")
          var buffer = [UInt8](repeating: 0, count: 64 * 1024)
          let count = Darwin.read(descriptor, &buffer, buffer.count)
          guard count > 0 else { return nil }
          if let frame = try reader.append(Data(buffer[..<count])).first {
            return try JSONDecoder().decode(Message.self, from: frame)
          }
        }
      }

      func send(_ request: AgentRPCRequest) throws {
        try write(
          AgentIPCFrame.encodeJSON(request.answering(AgentGreeting(connectionNumber: number))))
      }

      func write(_ data: Data) {
        var rest = data[...]
        while !rest.isEmpty {
          let count = rest.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
          guard count > 0 else { return }
          rest = rest.dropFirst(count)
        }
      }

      func isClosed() throws -> Bool { try read(AgentRPCResponse.self) == nil }
    }

    /// A running conversation. `requests` are those that were carried out.
    final class Conversation: Sendable {
      let caller = Caller()
      let connection: AgentConnection
      private let carriedOut = Mutex<[AgentMethod]>([])
      private let ended = DispatchSemaphore(value: 0)
      nonisolated(unsafe) let other: OtherEnd

      var requests: [AgentMethod] { carriedOut.withLock { $0 } }

      init(
        limits: AgentConnection.Limits = AgentConnection.Limits(),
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

      func hasEnded() -> Bool { ended.wait(timeout: .now() + 10) == .success }
    }

    private static let tabs = AgentRPCRequest(id: .int(1), method: .tabs)

    // MARK: - The number

    @Test func aRequestWithTheNumberIsAnswered() throws {
      let talk = try Conversation()
      try talk.other.readGreeting()
      for id in 1...3 {
        try talk.other.send(AgentRPCRequest(id: .int(Int64(id)), method: .tabs))
        let answer = try #require(try talk.other.read(AgentRPCResponse.self))
        #expect(answer.id == .int(Int64(id)))
        #expect(answer.ok)
      }
      #expect(talk.requests == [.tabs, .tabs, .tabs])
    }

    @Test(arguments: [nil, "", "another number"])
    func withoutTheNumberOnlyThatIsSaid(number: String?) throws {
      let talk = try Conversation()
      try talk.other.readGreeting()
      let request = number.map { Self.tabs.answering(AgentGreeting(connectionNumber: $0)) }
      talk.other.write(try AgentIPCFrame.encodeJSON(request ?? Self.tabs))
      let answer = try #require(try talk.other.read(AgentRPCResponse.self))
      #expect(answer.error?.code == .peerVerificationFailed)
      #expect(try talk.other.isClosed())
      #expect(talk.requests.isEmpty)
    }

    @Test func everyConnectionHasAnotherNumber() throws {
      let numbers = try (1...5).map { _ in
        let talk = try Conversation()
        try talk.other.readGreeting()
        return talk.other.number
      }
      #expect(Set(numbers).count == 5)
      #expect(numbers.allSatisfy { $0.count >= 32 })
    }

    @Test func anotherVersionIsTold() throws {
      let talk = try Conversation()
      try talk.other.readGreeting()
      try talk.other.send(AgentRPCRequest(schemaVersion: 99, id: .int(7), method: .tabs))
      let answer = try #require(try talk.other.read(AgentRPCResponse.self))
      #expect(answer.id == .int(7))
      #expect(answer.error?.code == .protocolMismatch)
      #expect(try talk.other.isClosed())
      #expect(talk.requests.isEmpty)
    }

    // MARK: - The same caller

    @Test func aRefusedCallerHearsNothing() throws {
      let talk = try Conversation(peer: nil)
      #expect(try talk.other.read(AgentGreeting.self) == nil)
      #expect(talk.hasEnded())
    }

    @Test func aRequestOfAnotherCallerIsNotCarriedOut() throws {
      let talk = try Conversation()
      try talk.other.readGreeting()
      talk.caller.change()
      try talk.other.send(Self.tabs)
      #expect(try talk.other.isClosed())
      #expect(talk.requests.isEmpty)
    }

    @Test func anotherCallerGetsNoAnswer() throws {
      let isStill = Mutex<[Bool]>([])
      let changed = Mutex<Caller?>(nil)
      let talk = try Conversation { _, request, isStillTheSame in
        isStill.withLock { $0.append(isStillTheSame()) }
        changed.withLock { $0 }?.change()
        isStill.withLock { $0.append(isStillTheSame()) }
        return .success(id: request.id)
      }
      changed.withLock { $0 = talk.caller }
      try talk.other.readGreeting()
      try talk.other.send(Self.tabs)
      #expect(try talk.other.isClosed())
      #expect(isStill.withLock { $0 } == [true, false])
    }

    @Test func nobodyIsTheSameCallerAfterTheEnd() async throws {
      let question = Mutex<(@Sendable () -> Bool)?>(nil)
      let talk = try Conversation { _, request, isStillTheSame in
        question.withLock { $0 = isStillTheSame }
        return .success(id: request.id)
      }
      try talk.other.readGreeting()
      try talk.other.send(Self.tabs)
      _ = try talk.other.read(AgentRPCResponse.self)
      let isStillTheSame = try #require(question.withLock { $0 })
      #expect(isStillTheSame())
      talk.connection.hangUp()
      #expect(!isStillTheSame())
      #expect(talk.hasEnded())
      #expect(!isStillTheSame())
    }

    // MARK: - Hanging up and talking in between

    /// `true`: the other end sends another request while the first one is carried out.
    @Test(arguments: [true, false])
    func theWorkStopsWhenSomethingArrivesOrTheCallerIsGone(sends: Bool) throws {
      let started = DispatchSemaphore(value: 0)
      let stopped = DispatchSemaphore(value: 0)
      let talk = try Conversation { _, request, _ in
        started.signal()
        try? await Task.sleep(for: .seconds(60))
        if Task.isCancelled { stopped.signal() }
        return .success(id: request.id)
      }
      try talk.other.readGreeting()
      try talk.other.send(Self.tabs)
      #expect(started.wait(timeout: .now() + 10) == .success)
      if sends {
        try talk.other.send(Self.tabs)
      } else {
        shutdown(talk.other.descriptor, SHUT_RDWR)
      }
      #expect(stopped.wait(timeout: .now() + 10) == .success)
      #expect(talk.hasEnded())
      #expect(try talk.other.isClosed())
      #expect(talk.requests == [.tabs])
    }

    // MARK: - Limits

    @Test(arguments: [
      Data([0, 0, 0, 0]), Data([0xFF, 0xFF, 0xFF, 0xFF]), Data([0, 0, 0, 2]) + Data("[]".utf8),
      Data([0, 0, 0, 80]) + Data(repeating: UInt8(ascii: "["), count: 80),
    ])
    func whatIsNoRequestEndsTheConversation(bytes: Data) throws {
      let talk = try Conversation()
      try talk.other.readGreeting()
      talk.other.write(bytes)
      #expect(try talk.other.isClosed())
      #expect(talk.requests.isEmpty)
    }

    @Test func silenceEndsTheConversation() throws {
      var limits = AgentConnection.Limits()
      limits.firstRequest = .milliseconds(100)
      let silent = try Conversation(limits: limits)
      try silent.other.readGreeting()
      #expect(try silent.other.isClosed())

      limits = AgentConnection.Limits()
      limits.frame = .milliseconds(100)
      let slow = try Conversation(limits: limits)
      try slow.other.readGreeting()
      slow.other.write(Data([0, 0, 0, 50, 1]))
      #expect(try slow.other.isClosed())

      limits = AgentConnection.Limits()
      limits.nextRequest = .milliseconds(100)
      let idle = try Conversation(limits: limits)
      try idle.other.readGreeting()
      try idle.other.send(Self.tabs)
      #expect(try idle.other.read(AgentRPCResponse.self) != nil)
      #expect(try idle.other.isClosed())
    }

    @Test func whoDoesNotReadTheAnswerIsCutOff() throws {
      var limits = AgentConnection.Limits()
      limits.write = .milliseconds(100)
      let talk = try Conversation(limits: limits) { _, request, _ in
        .success(id: request.id, data: .string(String(repeating: "x", count: 4_000_000)))
      }
      try talk.other.readGreeting()
      try talk.other.send(Self.tabs)
      #expect(talk.hasEnded())
    }

    @Test func whoReadsTheAnswerSlowlyIsCutOff() throws {
      var limits = AgentConnection.Limits()
      limits.write = .milliseconds(200)
      let talk = try Conversation(limits: limits) { _, request, _ in
        .success(id: request.id, data: .string(String(repeating: "x", count: 4_000_000)))
      }
      try talk.other.readGreeting()
      try talk.other.send(Self.tabs)
      var read = 0
      var buffer = [UInt8](repeating: 0, count: 8 * 1024)
      while true {
        let count = Darwin.read(talk.other.descriptor, &buffer, buffer.count)
        guard count > 0 else { break }
        read += count
        usleep(10_000)
      }
      #expect(read < 4_000_000)
      #expect(talk.hasEnded())
    }

    @Test func largeMessagesArriveWhole() throws {
      let text = String(repeating: "x", count: 4_000_000)
      let talk = try Conversation { _, request, _ in
        .success(id: request.id, data: request.params["value"])
      }
      try talk.other.readGreeting()
      try talk.other.send(
        AgentRPCRequest(id: .int(1), method: .fill, params: ["value": .string(text)]))
      #expect(try talk.other.read(AgentRPCResponse.self)?.data == .string(text))
    }

    @Test func aFileSentAlongIsClosedAndEndsTheConversation() throws {
      let talk = try Conversation()
      try talk.other.readGreeting()
      var pipe: [Int32] = [-1, -1]
      try #require(Darwin.pipe(&pipe) == 0)
      defer { Darwin.close(pipe[0]) }
      try sendFile(pipe[1], over: talk.other.descriptor)
      Darwin.close(pipe[1])
      #expect(talk.hasEnded())
      #expect(talk.requests.isEmpty)
      // Nobody holds the other end of the pipe any more.
      var item = pollfd(fd: pipe[0], events: Int16(POLLIN), revents: 0)
      #expect(poll(&item, 1, 5_000) == 1)
      #expect(item.revents & Int16(POLLHUP) != 0)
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
