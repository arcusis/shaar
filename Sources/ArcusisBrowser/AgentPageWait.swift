// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// What an agent waits for on a page.
  struct AgentPageWait {
    static let pause = Duration.milliseconds(200)

    let isThere: String
    let patience: Duration

    init(_ request: AgentRequest) {
      patience = .milliseconds(min(max(request.number("timeout") ?? 30_000, 0), 600_000))
      isThere =
        if let text = request.text("text") {
          "\(AgentPageScript.text).includes(\(AgentPageScript.quoted(text)))"
        } else if let url = request.text("url") {
          "location.href.includes(\(AgentPageScript.quoted(url)))"
        } else if let selector = request.text("selector") {
          AgentPageScript.isVisible(selector)
        } else {
          "document.readyState === 'complete'"
        }
    }
  }

  extension AgentPageInput {
    func wait(for wait: AgentPageWait) async throws {
      let end = ContinuousClock.now + wait.patience
      while !(try await isThere(wait)) {
        guard .now < end else {
          throw AgentError(.timeout, "The page did not get there in time.")
        }
        try await Task.sleep(for: AgentPageWait.pause)
      }
    }

    /// While a page loads there may be nothing to ask.
    private func isThere(_ wait: AgentPageWait) async throws -> Bool {
      do {
        return try await run(wait.isThere).boolValue ?? false
      } catch let error as AgentError where error.code == .invalidArgument {
        throw error
      } catch  where AgentError(error).code == .pageError {
        return false
      }
    }
  }
#endif
