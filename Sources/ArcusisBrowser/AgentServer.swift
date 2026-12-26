// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation
  import ShaarAgentProtocol
  import Synchronization

  /// Takes the callers at the socket. Each connection is for one request and its answer, and each
  /// has its own queue, so many can wait at the same time.
  final class AgentServer: Sendable {
    typealias Answer = @Sendable (AgentRequest) async -> AgentResponse

    /// Maximum number of concurrent client connections accepted before overflow connections are
    /// closed immediately.
    static let maxConnections = 64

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
        AgentCall(connection, number: number, in: calls).start(answer)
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
        for connection in state.connections.values { connection.stopReading() }
      }
    }
  }

  /// One request and its answer.
  private struct AgentCall {
    private let connection: AgentSocket
    private let number: Int
    private let calls: AgentCalls
    private let queue = DispatchQueue(label: "com.arcusis.browser.agent")

    init(_ connection: AgentSocket, number: Int, in calls: AgentCalls) {
      self.connection = connection
      self.number = number
      self.calls = calls
    }

    func start(_ answer: @escaping AgentServer.Answer) {
      queue.async {
        // A line can still be there after the end.
        guard let line = connection.readLine(), !calls.isOver else {
          sayWhyItIsOver()
          return calls.close(number)
        }
        work(on: line, answer)
      }
    }

    private func work(on line: Data, _ answer: @escaping AgentServer.Answer) {
      let work = Task { await Self.reply(to: line, answer) }
      // Nothing more is said until the answer, so this only fires when somebody hangs up: the caller,
      // or Shaar at the end. Then nobody wants the answer any more.
      let hangUp = DispatchSource.makeReadSource(
        fileDescriptor: connection.descriptor, queue: queue)
      hangUp.setEventHandler {
        work.cancel()
        sayWhyItIsOver()
        hangUp.cancel()
      }
      hangUp.setCancelHandler { calls.close(number) }
      hangUp.activate()
      Task {
        let response = await work.value
        queue.async {
          guard !hangUp.isCancelled else { return }
          _ = connection.send(response)
          hangUp.cancel()
        }
      }
    }

    /// Only on the queue of this call, so that it never gets into an answer.
    private func sayWhyItIsOver() {
      if let reason = calls.reason { _ = connection.send(AgentResponse(reason)) }
    }

    private static func reply(
      to line: Data, _ answer: AgentServer.Answer
    ) async -> AgentResponse {
      guard let request = try? JSONDecoder().decode(AgentRequest.self, from: line) else {
        return AgentResponse(
          AgentError(.invalidRequest, "This version of Shaar does not know this request."))
      }
      return await answer(request)
    }
  }
#endif
