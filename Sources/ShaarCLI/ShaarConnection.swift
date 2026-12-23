// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol

/// Gives one request to Shaar and waits for the answer.
struct ShaarConnection: Sendable {
  let path: String?

  func answer(_ request: AgentRequest) async -> AgentResponse {
    let socket: AgentSocket
    do {
      socket = try AgentSocket.open(path ?? "")
    } catch {
      return AgentResponse(Self.explain(error))
    }
    let line = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        DispatchQueue(label: "com.arcusis.browser.tool").async {
          continuation.resume(returning: socket.send(request) ? socket.readLine() : nil)
        }
      }
    } onCancel: {
      socket.hangUp()
    }
    socket.close()
    guard let line, let response = try? JSONDecoder().decode(AgentResponse.self, from: line) else {
      return AgentResponse(AgentError(.notRunning, "Shaar closed the connection."))
    }
    return response
  }

  private static func explain(_ problem: POSIXError) -> AgentError {
    guard [.EPERM, .EACCES].contains(problem.code) else {
      return AgentError(
        .notRunning,
        "Shaar does not run, or AI control is off. The user can turn it on in Settings > AI Agents."
      )
    }
    return AgentError(
      .notAllowed,
      "This command may not connect to Shaar. The sandbox of your AI program is in the way, not "
        + "Shaar. Use the tools of Shaar over MCP instead. If they are missing, ask the user to "
        + "connect the program in Shaar, in Settings > AI Agents.")
  }
}
