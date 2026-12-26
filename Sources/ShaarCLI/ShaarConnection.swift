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
    let line = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        DispatchQueue(label: "com.arcusis.browser.tool").async {
          // The I/O queue owns close. Cancellation only wakes it, even if the reply just arrived.
          let line = socket.send(request) ? socket.readLine() : nil
          socket.close()
          continuation.resume(returning: line)
        }
      }
    } onCancel: {
      socket.hangUp()
    }
    guard let line, let response = try? JSONDecoder().decode(AgentResponse.self, from: line) else {
      throw AgentError(.notRunning, "Shaar closed the connection.")
    }
    return response
  }

  private func socket(for request: AgentRequest) async throws(AgentError) -> AgentSocket {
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
