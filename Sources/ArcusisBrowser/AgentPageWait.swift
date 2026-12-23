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
      patience = .milliseconds(min(max(request.number("timeout") ?? 30_000, 200), 600_000))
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
    /// Keeps to its time also if the page does not answer at all.
    func wait(for wait: AgentPageWait) async throws {
      let work = Task {
        while !(try await isThere(wait)) { try await Task.sleep(for: AgentPageWait.pause) }
      }
      let end = Task {
        try await Task.sleep(for: wait.patience)
        work.cancel()
      }
      defer { end.cancel() }
      do {
        try await withTaskCancellationHandler {
          try await work.value
        } onCancel: {
          work.cancel()
        }
      } catch is CancellationError where !Task.isCancelled {
        throw AgentError(.timeout, "The page did not get there in time.")
      }
    }

    /// While a page loads there may be nothing to ask.
    private func isThere(_ wait: AgentPageWait) async throws -> Bool {
      do {
        return try await run(wait.isThere).boolValue ?? false
      } catch let error as AgentError where error.code == .invalidArgument {
        throw error
      } catch  where [.pageError, .timeout].contains(AgentError(error).code) {
        return false
      }
    }
  }
#endif
