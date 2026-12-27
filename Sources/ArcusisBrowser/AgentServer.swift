// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation
  import ShaarAgentProtocol
  import Synchronization

  /// Legacy callers send a single request. Tagged requests can share one connection.
  final class AgentServer: Sendable {
    typealias Answer = @Sendable (AgentRequest) async -> AgentResponse

    /// Maximum number of concurrent client connections accepted before overflow connections are
    /// closed immediately.
    static let maxConnections = 64

    /// Multiplexing must not let one peer start unbounded work.
    static let maxRequestsPerConnection = 64

    /// Socket read/write timeout in seconds for accepted client descriptors.
    static let socketTimeoutSeconds = 60

    private let callers: any DispatchSourceRead
    private let calls: AgentCalls
    private let path: String

    /// `nil` if another copy of Shaar listens there or the place cannot be made.
    init?(path: String, maxConnections: Int = AgentServer.maxConnections, answer: @escaping Answer)
    {
      guard let listener = AgentSocket.listen(at: path) else { return nil }
      self.path = path
      let calls = AgentCalls(maxConnections: maxConnections)
      self.calls = calls
      callers = DispatchSource.makeReadSource(
        fileDescriptor: listener, queue: DispatchQueue(label: "com.arcusis.browser.agents"))
      callers.setEventHandler { [calls] in
        let caller = accept(listener, nil, nil)
        guard caller >= 0 else { return }
        guard let connection = AgentSocket(connected: caller),
          Self.configureTimeouts(on: connection.descriptor),
          let number = calls.add(connection)
        else {
          close(caller)
          return
        }
        AgentChannel(connection, number: number, in: calls).start(answer)
      }
      callers.setCancelHandler { close(listener) }
      callers.activate()
    }

    deinit { stop() }

    /// Ends all work at once, also what waits for its turn. Who still waits for an answer is only
    /// told the reason.
    func stop(because reason: AgentError? = nil) {
      // Only once: after that the place may belong to the next one.
      guard !callers.isCancelled else { return }
      callers.cancel()
      calls.endAll(because: reason)
      // The system may close it later. The next one would take it for another copy of Shaar.
      unlink(path)
    }

    /// Sets receive and send timeouts on an accepted client descriptor so idle or stalled clients
    /// cannot pin worker threads indefinitely.
    private static func configureTimeouts(on descriptor: Int32) -> Bool {
      var timeout = timeval(tv_sec: time_t(socketTimeoutSeconds), tv_usec: 0)
      let size = socklen_t(MemoryLayout<timeval>.size)
      return setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, size) == 0
        && setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, size) == 0
    }
  }

  /// The connections that are open.
  private final class AgentCalls: Sendable {
    private struct State {
      var isOver = false
      var reason: AgentError?
      var last = 0
      var connections: [Int: AgentSocket] = [:]
    }

    private let maxConnections: Int
    private let state = Mutex(State())

    init(maxConnections: Int) { self.maxConnections = maxConnections }

    var isOver: Bool { state.withLock(\.isOver) }
    var reason: AgentError? { state.withLock(\.reason) }

    /// `nil` if AI control has just been switched off or the concurrent connection cap is reached.
    func add(_ connection: AgentSocket) -> Int? {
      state.withLock { state in
        guard !state.isOver, state.connections.count < maxConnections else {
          return nil
        }
        state.last += 1
        state.connections[state.last] = connection
        return state.last
      }
    }

    /// Closes under the lock. The system may give the number of a closed connection to another one,
    /// and that must not be hung up.
    func close(_ number: Int) {
      state.withLock { $0.connections.removeValue(forKey: number)?.close() }
    }

    func endAll(because reason: AgentError?) {
      state.withLock { state in
        state.isOver = true
        state.reason = reason
        for connection in state.connections.values {
          if reason == nil { connection.hangUp() } else { connection.stopReading() }
        }
      }
    }
  }

  /// A single read source watches one peer for both more frames and EOF. The first read and
  /// partial frames have the socket timeout. Between frames even a ten-minute wait uses no thread.
  private final class AgentChannel: Sendable {
    private struct State {
      var tasks: [UInt64?: Task<Void, Never>] = [:]
      var ended = false
      enum Mode { case initial, legacy, multiplexed }
      var mode = Mode.initial
    }

    private let connection: AgentSocket
    private let calls: AgentCalls
    private let input: any DispatchSourceRead
    private let state = Mutex(State())
    private let output = Mutex(())

    init(_ connection: AgentSocket, number: Int, in calls: AgentCalls) {
      self.connection = connection
      self.calls = calls
      input = DispatchSource.makeReadSource(
        fileDescriptor: connection.descriptor, queue: .global())
      input.setCancelHandler { calls.close(number) }
    }

    func start(_ answer: @escaping AgentServer.Answer) {
      input.setEventHandler { [self] in read(answer) }
      DispatchQueue.global().async { [self] in
        read(answer)
        input.activate()
      }
    }

    private func read(_ answer: @escaping AgentServer.Answer) {
      repeat {
        // A legacy caller sends nothing after the first line. Readability means it has gone.
        guard state.withLock({ $0.mode != .legacy }), let line = connection.readLine(),
          !calls.isOver
        else { return end() }
        let decoder = JSONDecoder()
        if let request = try? decoder.decode(AgentRequest.self, from: line) {
          switch start(request, answer) {
          case .started: break
          case .rejected: return end()
          case .busy:
            var response = AgentResponse(AgentError(.internalError, "Too many requests at once."))
            response.id = request.id
            guard output.withLock({ _ in connection.send(response) }) else { return end() }
          }
        } else if let frame = try? decoder.decode(AgentCancellation.self, from: line) {
          let task = state.withLock { $0.tasks[frame.cancel] }
          task?.cancel()
        } else {
          let error = AgentError(
            .invalidRequest, "This version of Shaar does not know this request.")
          var response = AgentResponse(error)
          response.id = (try? decoder.decode(Header.self, from: line))?.id
          output.withLock { _ in _ = connection.send(response) }
          return end()
        }
      } while connection.hasBufferedInput
    }

    private struct Header: Decodable { let id: UInt64 }

    private enum Admission { case started, rejected, busy }

    private func start(_ request: AgentRequest, _ answer: @escaping AgentServer.Answer) -> Admission
    {
      let id = request.id
      return state.withLock { state in
        guard !state.ended, !calls.isOver, state.tasks[id] == nil,
          id != nil || state.mode == .initial
        else { return .rejected }
        guard state.tasks.count < AgentServer.maxRequestsPerConnection else { return .busy }
        state.mode = id == nil ? .legacy : .multiplexed
        state.tasks[id] = Task { [self] in
          let response = Task.isCancelled ? AgentResponse(.null) : await answer(request)
          DispatchQueue.global().async { [self] in reply(response, to: id) }
        }
        return .started
      }
    }

    /// Never hold the task registry lock across a blocking write. Slow receivers must not prevent
    /// cancellation, and large responses may each take several writes to complete.
    private func reply(_ response: AgentResponse, to id: UInt64?) {
      let finished = output.withLock { _ in
        guard !calls.isOver, let task = state.withLock({ $0.tasks.removeValue(forKey: id) }),
          !task.isCancelled
        else { return false }
        var reply = response
        reply.id = id
        switch connection.sendFrame(reply) {
        case .sent: return id == nil
        case .invalid:
          var failure = AgentResponse(
            AgentError(.internalError, "Shaar could not encode the answer."))
          failure.id = id
          if connection.send(failure) { return id == nil }
        case .disconnected: break
        }
        connection.hangUp()
        return true
      }
      if finished { end() }
    }

    private func end() {
      let tasks = state.withLock { state -> [UInt64?: Task<Void, Never>]? in
        guard !state.ended else { return nil }
        state.ended = true
        defer { state.tasks.removeAll() }
        return state.tasks
      }
      guard let tasks else { return }
      for task in tasks.values { task.cancel() }
      if let reason = calls.reason {
        output.withLock { _ in
          for id in tasks.keys {
            var response = AgentResponse(reason)
            response.id = id
            if !connection.send(response) { break }
          }
        }
      }
      connection.stopReading()
      input.cancel()
    }
  }
#endif
