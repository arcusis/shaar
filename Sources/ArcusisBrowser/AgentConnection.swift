// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation
  import ShaarAgentProtocol
  import Synchronization

  /// One caller and its requests, one after the other.
  ///
  /// Several programs can hold the other end of a connection, and the system only names the one that
  /// used it last. Therefore:
  ///
  /// - Shaar begins with a random number, and every request has to bring it back.
  /// - Before a request is carried out and before it is answered, the name is read again and has to
  ///   be the one that was checked. If not, the connection is closed without an answer.
  /// - Nothing may arrive while a request is carried out. It would come from somebody else.
  final class AgentConnection: Sendable {
    struct Limits: Sendable {
      var firstRequest = Duration.seconds(AgentProtocolConstants.handshakeTimeoutSeconds)
      var nextRequest = Duration.seconds(30)
      var frame = Duration.seconds(AgentProtocolConstants.frameTimeoutSeconds)
      var write = Duration.seconds(AgentProtocolConstants.writeTimeoutSeconds)
      var frameBytes = AgentProtocolConstants.maxFrameBytes
    }

    /// The last value says whether it is still the same caller. Whoever carries out a request asks
    /// it again after every wait, right before it acts.
    typealias Handler =
      @Sendable (VerifiedAgentPeer, AgentRPCRequest, @escaping @Sendable () -> Bool) async ->
      AgentRPCResponse

    private enum State { case open, hungUp, closed }

    private let socket: AgentSocket
    private let limits: Limits
    private let readCaller: @Sendable (Int32) throws -> AgentCallerToken
    private let number = UUID().uuidString
    private let state = Mutex(State.open)

    init(
      descriptor: Int32, limits: Limits,
      readCaller: @escaping @Sendable (Int32) throws -> AgentCallerToken
    ) {
      socket = AgentSocket(descriptor: descriptor)
      self.limits = limits
      self.readCaller = readCaller
    }

    /// Checks the caller and answers it until one of the two hangs up. Blocks its thread.
    func run(
      verifier: any PeerVerifierProtocol, admit: (VerifiedAgentPeer) -> Bool,
      onRequest: () -> Void, handler: @escaping Handler
    ) -> VerifiedAgentPeer? {
      defer { close() }
      guard let caller = try? readCaller(socket.descriptor),
        let peer = try? verifier.verify(caller), admit(peer)
      else { return nil }

      let greeting = AgentGreeting(connectionNumber: number)
      guard send(greeting, to: caller) else { return peer }
      var patience = limits.firstRequest
      while let frame = readFrame(within: patience) {
        guard isStill(caller), socket.isQuiet else { return peer }
        switch read(frame) {
        case .unreadable: return peer
        case .refused(let answer):
          _ = send(answer, to: caller)
          return peer
        case .request(let request):
          onRequest()
          patience = limits.nextRequest
          guard let answer = carryOut(request, for: peer, caller: caller, handler: handler),
            send(answer, to: caller)
          else { return peer }
        }
      }
      return peer
    }

    /// Ends the conversation from another thread. The thread of the conversation closes it.
    func hangUp() {
      state.withLock { state in
        guard state == .open else { return }
        state = .hungUp
        shutdown(socket.descriptor, SHUT_RDWR)
      }
    }

    private func close() {
      state.withLock { state in
        state = .closed
        Darwin.close(socket.descriptor)
      }
    }

    private func isStill(_ caller: AgentCallerToken) -> Bool {
      state.withLock { $0 == .open && (try? readCaller(socket.descriptor)) == caller }
    }

    // MARK: - Requests

    private enum Reading {
      case request(AgentRPCRequest)
      case refused(AgentRPCResponse)
      case unreadable
    }

    /// Read before everything else, so that a tool of another version is told what is wrong.
    private struct Envelope: Decodable {
      let schemaVersion: Int?
      let id: JSONRPCID?
      let connectionNumber: String?
    }

    private func read(_ frame: Data) -> Reading {
      guard let envelope = try? JSONDecoder().decode(Envelope.self, from: frame) else {
        return .unreadable
      }
      let id = envelope.id ?? .string("unknown")
      guard envelope.connectionNumber == number else {
        return .refused(
          .failure(
            id: id, code: .peerVerificationFailed,
            message: "The number of this connection is missing or wrong.",
            hint: "Use the tool that belongs to the running Shaar."))
      }
      guard envelope.schemaVersion == AgentProtocolConstants.schemaVersion else {
        return .refused(
          .failure(
            id: id, code: .protocolMismatch,
            message: "Shaar and the tool do not speak the same version.",
            hint: "Use the tool that belongs to the running Shaar."))
      }
      guard let request = try? JSONDecoder().decode(AgentRPCRequest.self, from: frame) else {
        return .unreadable
      }
      return .request(request)
    }

    /// `nil` if the caller hung up or sent something else in the meantime. The work is stopped then.
    private func carryOut(
      _ request: AgentRPCRequest, for peer: VerifiedAgentPeer, caller: AgentCallerToken,
      handler: @escaping Handler
    ) -> AgentRPCResponse? {
      let outcome = Outcome()
      let known = peer.withReportedHint(request.clientHint)
      let task = Task { [self] in
        outcome.finish(await handler(known, request) { self.isStill(caller) })
      }
      while true {
        if let answer = outcome.wait(.milliseconds(100)) { return answer }
        guard socket.isQuiet else {
          task.cancel()
          return nil
        }
      }
    }

    private final class Outcome: Sendable {
      private let done = DispatchSemaphore(value: 0)
      private let answer = Mutex<AgentRPCResponse?>(nil)

      func finish(_ response: AgentRPCResponse) {
        answer.withLock { $0 = response }
        done.signal()
      }

      func wait(_ time: DispatchTimeInterval) -> AgentRPCResponse? {
        _ = done.wait(timeout: .now() + time)
        return answer.withLock { $0 }
      }
    }

    // MARK: - Messages

    /// Reads one message and not a byte more.
    private func readFrame(within patience: Duration) -> Data? {
      var reader = AgentFrameReader(maxFrameBytes: limits.frameBytes)
      var deadline = ContinuousClock.now + patience
      while true {
        let isNew = reader.bufferedByteCount == 0
        guard let bytes = socket.receive(upTo: reader.missingByteCount, until: deadline),
          let frames = try? reader.append(bytes)
        else { return nil }
        if let frame = frames.first { return frame }
        if isNew { deadline = ContinuousClock.now + limits.frame }
      }
    }

    private func send(_ message: some Encodable, to caller: AgentCallerToken) -> Bool {
      guard let frame = try? AgentIPCFrame.encodeJSON(message, maxBytes: limits.frameBytes) else {
        return false
      }
      return isStill(caller) && socket.send(frame, patience: limits.write)
    }
  }
#endif
