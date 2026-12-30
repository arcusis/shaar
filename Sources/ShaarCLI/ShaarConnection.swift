// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol

/// Gives one request to Shaar and waits for the answer. Opens Shaar first if it does not run.
struct ShaarConnection: Sendable {
  let path: String?
  var app: ShaarApp?
  /// How long a start is waited for before Shaar is opened once more. One that is just quitting
  /// does not open again.
  var patience = Duration.seconds(15)
  private static let starts = 4

  func answer(_ request: AgentRequest) async -> AgentResponse {
    do {
      return try await send(request, over: socket(for: request))
    } catch {
      return AgentResponse(error)
    }
  }

  private func send(_ request: AgentRequest, over socket: AgentSocket) async throws(AgentError)
    -> AgentResponse
  {
    let stream = AgentStream(socket)
    defer { stream.close() }
    let line: Data? = await withTaskCancellationHandler {
      guard await stream.send(request) == .sent else { return nil }
      return await stream.readLine()
    } onCancel: {
      stream.close()
    }
    guard let line, let response = try? JSONDecoder().decode(AgentResponse.self, from: line) else {
      throw AgentError(.notRunning, "Shaar closed the connection.")
    }
    return response
  }

  fileprivate func socket(for request: AgentRequest) async throws(AgentError) -> AgentSocket {
    if let socket = try listeningSocket() { return socket }
    guard let app else { throw AgentError(.notRunning, "Shaar does not run.") }
    guard app.letsAgentsIn() else {
      throw AgentError(
        .switchedOff,
        "AI control is off. The user can turn it on in Shaar, in Settings > AI Agents.")
    }
    guard !app.isLeftClosed() else {
      throw AgentError(
        .notRunning, "The user has quit Shaar. Ask them to open it if you still need it.")
    }
    guard request.method != .status else {
      throw AgentError(.notRunning, "Shaar does not run. Any other command opens it.")
    }
    return try await open(app)
  }

  /// `nil` if nobody listens there.
  private func listeningSocket() throws(AgentError) -> AgentSocket? {
    do {
      return try AgentSocket.open(path ?? "")
    } catch {
      guard [.EPERM, .EACCES].contains(error.code) else { return nil }
      throw AgentError(
        .notAllowed,
        "This command may not connect to Shaar. The sandbox of your AI program is in the way, not "
          + "Shaar. Use the tools of Shaar over MCP instead. If they are missing, ask the user to "
          + "connect the program in Shaar, in Settings > AI Agents.")
    }
  }

  private func open(_ app: ShaarApp) async throws(AgentError) -> AgentSocket {
    for _ in 0..<Self.starts where !Task.isCancelled {
      guard app.comesBack() || app.open() else {
        throw AgentError(
          .notRunning, "Shaar does not run, and it could not be opened. Ask the user to open it.")
      }
      let end = ContinuousClock.now + patience
      while ContinuousClock.now < end, !Task.isCancelled {
        if let socket = try listeningSocket() { return socket }
        try? await Task.sleep(for: .milliseconds(100))
      }
    }
    throw AgentError(.notRunning, "Shaar was opened, but it does not answer yet. Try again.")
  }
}

/// One session per MCP server. Only the writer opens sockets and writes frames. The reader runs
/// independently so a slow browser operation never holds up the next request or its cancellation.
actor ShaarSession {
  private struct Call {
    let continuation: CheckedContinuation<AgentResponse, Never>
    let timer: Task<Void, Never>
    enum Phase { case queued, writing, sent }
    var phase = Phase.queued
  }

  private enum Frame {
    case request(AgentRequest, UInt64)
    case cancel(AgentStream, UInt64)
  }

  private let connection: ShaarConnection
  private let timeout: Duration
  private var socket: AgentStream?
  private var nextID: UInt64 = 0
  private var calls: [UInt64: Call] = [:]
  private var outgoing: [Frame] = []
  private var cancellations: [Frame] = []
  private var writer: Task<Void, Never>?
  private static let closed = AgentResponse(AgentError(.notRunning, "Shaar closed the connection."))

  // Page waits may themselves last up to ten minutes.
  init(_ connection: ShaarConnection, timeout: Duration = .seconds(660)) {
    self.connection = connection
    self.timeout = timeout
  }

  deinit { socket?.close() }

  func answer(_ request: AgentRequest) async -> AgentResponse {
    nextID += 1
    let id = nextID
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        guard !Task.isCancelled else { return continuation.resume(returning: Self.closed) }
        let timer = Task {
          do { try await Task.sleep(for: timeout) } catch { return }
          cancel(id, because: AgentResponse(AgentError(.timeout, "Shaar did not answer in time.")))
        }
        calls[id] = Call(continuation: continuation, timer: timer)
        enqueue(.request(request, id))
      }
    } onCancel: {
      Task { await self.cancel(id, because: Self.closed) }
    }
  }

  func close() {
    writer?.cancel()
    writer = nil
    outgoing.removeAll()
    cancellations.removeAll()
    socket?.close()
    socket = nil
    for id in calls.keys { finish(id, with: Self.closed) }
  }

  private func finish(_ id: UInt64, with response: AgentResponse) {
    guard let call = calls.removeValue(forKey: id) else { return }
    call.timer.cancel()
    call.continuation.resume(returning: response)
  }

  private func cancel(_ id: UInt64, because response: AgentResponse) {
    if let call = calls[id], call.phase != .queued, let socket { enqueue(.cancel(socket, id)) }
    finish(id, with: response)
    if calls.isEmpty, socket == nil { writer?.cancel() }
  }

  private func enqueue(_ frame: Frame) {
    switch frame {
    case .cancel: cancellations.append(frame)
    case .request: outgoing.append(frame)
    }
    if writer == nil { writer = Task { await writeFrames() } }
  }

  private func writeFrames() async {
    // Never split a partly written line. At each boundary take cancellations first, in order.
    while !Task.isCancelled {
      guard !cancellations.isEmpty || !outgoing.isEmpty else { break }
      switch cancellations.isEmpty ? outgoing.removeFirst() : cancellations.removeFirst() {
      case .cancel(let peer, let id):
        if socket === peer, await peer.send(AgentCancellation(id)) != .sent {
          disconnect(peer)
        }
      case .request(var request, let id):
        request.id = id
        await send(request, id: id)
      }
    }
    writer = outgoing.isEmpty && cancellations.isEmpty ? nil : Task { await writeFrames() }
  }

  private func send(_ request: AgentRequest, id: UInt64) async {
    // Retry only an incomplete write. Once the newline was sent, even a lost reply may mean a
    // click or an upload succeeded. Replaying it on another connection would run it twice.
    for _ in 0..<2 {
      guard calls[id] != nil else { return }
      if socket == nil {
        do {
          let connected = try await connection.socket(for: request)
          guard !Task.isCancelled else { return connected.close() }
          let peer = AgentStream(connected)
          socket = peer
          readReplies(from: peer)
        } catch {
          return finish(id, with: AgentResponse(error))
        }
      }
      guard let peer = socket, calls[id] != nil else { return }
      calls[id]?.phase = .writing
      switch await peer.send(request) {
      case .invalid:
        return finish(
          id,
          with: AgentResponse(
            AgentError(.invalidRequest, "Cannot encode this request within the socket limit.")))
      case .disconnected:
        calls[id]?.phase = .queued
        disconnect(peer)
      case .sent:
        guard socket === peer else { return finish(id, with: Self.closed) }
        calls[id]?.phase = .sent
        return
      }
    }
    finish(id, with: Self.closed)
  }

  private func readReplies(from peer: AgentStream) {
    Task.detached { [weak self] in
      let decoder = JSONDecoder()
      while let line = await peer.readLine(),
        let response = try? decoder.decode(AgentResponse.self, from: line), let id = response.id
      {
        await self?.receive(response, id: id, from: peer)
      }
      await self?.disconnect(peer)
    }
  }

  private func receive(_ response: AgentResponse, id: UInt64, from peer: AgentStream) {
    guard socket === peer, calls[id]?.phase != .queued else { return }
    var reply = response
    reply.id = nil
    finish(id, with: reply)
  }

  private func disconnect(_ peer: AgentStream) {
    guard socket === peer else { return }
    peer.close()
    socket = nil
    for (id, call) in calls where call.phase == .sent { finish(id, with: Self.closed) }
  }
}
