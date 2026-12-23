// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol

/// Gives one request to Shaar and waits for the answer.
struct ShaarConnection: Sendable {
  let path: String?

  func answer(_ request: AgentRequest) async -> AgentResponse {
    guard let path, let socket = AgentSocket.connect(to: path) else {
      return AgentResponse(
        AgentError(
          .notRunning,
          "Shaar does not run, or AI control is off. The user can turn it on in Settings > AI Agents."
        ))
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
}
