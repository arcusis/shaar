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

    /// Deadline for first input, a partial line or a stalled write.
    static let socketTimeoutSeconds = 60

    private let callers: any DispatchSourceRead
    private let calls: AgentCalls
    private let path: String

    /// `nil` if another copy of Shaar listens there or the place cannot be made.
    init?(path: String, maxConnections: Int = AgentServer.maxConnections, answer: @escaping Answer)
    {
      guard let listener = AgentSocket.listen(at: path) else { return nil }
      guard AgentSocket.makeNonblocking(listener) else {
        close(listener)
        return nil
      }
      self.path = path
      let calls = AgentCalls(maxConnections: maxConnections)
      self.calls = calls
      callers = DispatchSource.makeReadSource(
        fileDescriptor: listener, queue: DispatchQueue(label: "com.arcusis.browser.agents"))
      callers.setEventHandler { [calls] in
        while true {
          let caller = accept(listener, nil, nil)
          if caller < 0, errno == EINTR { continue }
          guard caller >= 0 else { return }
          guard let connection = AgentSocket(connected: caller),
            let stream = calls.add(connection)
          else {
            close(caller)
            continue
          }
          let channel = AgentChannel(stream, in: calls, answer: answer)
          Task { await channel.run() }
        }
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
  }

  /// The connections that are open.
  private final class AgentCalls: Sendable {
    private struct State {
      var isOver = false
      var reason: AgentError?
      var last = 0
      var connections: [Int: AgentStream] = [:]
    }

    private let maxConnections: Int
    private let state = Mutex(State())

    init(maxConnections: Int) { self.maxConnections = maxConnections }

    var isOver: Bool { state.withLock(\.isOver) }
    var reason: AgentError? { state.withLock(\.reason) }

    /// `nil` if AI control has just been switched off or the concurrent connection cap is reached.
    func add(_ connection: AgentSocket) -> AgentStream? {
      state.withLock { state in
        guard !state.isOver, state.connections.count < maxConnections else { return nil }
        state.last += 1
        let number = state.last
        let stream = AgentStream(connection, timeout: .seconds(AgentServer.socketTimeoutSeconds)) {
          [self] in
          self.state.withLock { $0.connections[number] = nil }
        }
        state.connections[number] = stream
        return stream
      }
    }

    func endAll(because reason: AgentError?) {
      let connections = state.withLock { state in
        state.isOver = true
        state.reason = reason
        return state.connections.values
      }
      for connection in connections {
        if reason == nil { connection.close() } else { connection.stopReading() }
      }
    }
  }

  /// All admission, cancellation and reply decisions for a peer are serialized here. Neither
  /// decoding another line nor cancelling a command waits for a writer or for an answer.
  private actor AgentChannel {
    private enum Mode { case initial, legacy, multiplexed }
    private struct Header: Decodable { let id: UInt64 }

    private let stream: AgentStream
    private let calls: AgentCalls
    private let answer: AgentServer.Answer
    private var tasks: [UInt64?: Task<Void, Never>] = [:]
    private var mode = Mode.initial
    private var drain = false

    init(_ stream: AgentStream, in calls: AgentCalls, answer: @escaping AgentServer.Answer) {
      self.stream = stream
      self.calls = calls
      self.answer = answer
    }

    func run() async {
      let decoder = JSONDecoder()
      while !calls.isOver, let line = await stream.readLine(initial: mode == .initial) {
        guard !calls.isOver, mode != .legacy else { break }
        if let request = try? decoder.decode(AgentRequest.self, from: line) {
          let id = request.id
          guard tasks[id] == nil, id != nil || mode == .initial else { break }
          guard tasks.count < AgentServer.maxRequestsPerConnection else {
            enqueue(AgentError(.internalError, "Too many requests at once."), id: id)
            continue
          }
          mode = id == nil ? .legacy : .multiplexed
          tasks[id] = Task.detached { [answer, weak self] in
            guard !Task.isCancelled else { return }
            var response = await answer(request)
            guard !Task.isCancelled else { return }
            response.id = id
            let frame = AgentSocket.encode(response)
            guard !Task.isCancelled else { return }
            await self?.reply(frame, to: id)
          }
        } else if let frame = try? decoder.decode(AgentCancellation.self, from: line) {
          tasks.removeValue(forKey: frame.cancel)?.cancel()
        } else {
          let error = AgentError(
            .invalidRequest, "This version of Shaar does not know this request.")
          enqueue(error, id: (try? decoder.decode(Header.self, from: line))?.id)
          drain = true
          break
        }
      }
      for task in tasks.values { task.cancel() }
      if let reason = calls.reason {
        for id in tasks.keys { enqueue(reason, id: id) }
        drain = true
      }
      tasks.removeAll()
      stream.close(afterWriting: drain)
    }

    private func reply(_ frame: Data?, to id: UInt64?) {
      // This runs in the answering task. Recheck inside the actor before touching a reused id.
      guard !Task.isCancelled, !calls.isOver, tasks.removeValue(forKey: id) != nil else { return }
      if let frame {
        stream.enqueue(frame)
      } else {
        enqueue(AgentError(.internalError, "Shaar could not encode the answer."), id: id)
      }
      if id == nil {
        drain = true
        stream.stopReading()
      }
    }

    private func enqueue(_ error: AgentError, id: UInt64?) {
      var response = AgentResponse(error)
      response.id = id
      if let data = AgentSocket.encode(response) { stream.enqueue(data) }
    }
  }
#endif
