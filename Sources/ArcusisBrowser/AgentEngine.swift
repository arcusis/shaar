// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import ChromiumBridge
  import Foundation

  /// Everything AI control asks the engine to do. There is no command to run a script and none for
  /// private windows, and the engine refuses all others as well.
  enum AgentEngineCommand: String, CaseIterable, Sendable {
    case enablePageTree = "DOM.enable"
    case pageTree = "DOM.getDocument"
    case boxOfElement = "DOM.getBoxModel"
    case describeElement = "DOM.describeNode"
    case focusElement = "DOM.focus"
    case scrollToElement = "DOM.scrollIntoViewIfNeeded"
    case chooseFiles = "DOM.setFileInputFiles"
    case enableAccessibilityTree = "Accessibility.enable"
    case accessibilityTree = "Accessibility.getFullAXTree"
    case picture = "Page.captureScreenshot"
    case viewOfPage = "Page.getLayoutMetrics"
    case mouse = "Input.dispatchMouseEvent"
    case key = "Input.dispatchKeyEvent"
    case insertText = "Input.insertText"
  }

  /// The tab a command is for. The engine refuses it if the tab is not in this window and profile.
  struct AgentEngineTarget: Equatable, Sendable {
    let tabID: String
    let profileID: String
    let windowID: String
  }

  @MainActor
  protocol AgentEngine: AnyObject {
    /// Older engines cannot do it.
    var supportsAgents: Bool { get }

    /// Errors of the engine arrive as they are; ``AgentEngineFailure`` says what to tell the agent.
    func call(
      _ command: AgentEngineCommand, _ params: [String: Any], in target: AgentEngineTarget
    ) async throws -> [String: Any]
  }

  extension AgentEngine {
    func call(
      _ command: AgentEngineCommand, in target: AgentEngineTarget
    ) async throws -> [String: Any] {
      try await call(command, [:], in: target)
    }
  }

  @MainActor
  final class ChromiumAgentEngine: AgentEngine {
    /// The dictionary is made for one answer and handed over once.
    private struct Reply: @unchecked Sendable { let values: [String: Any] }

    private weak var runtime: ARCChromiumRuntime?

    init(runtime: ARCChromiumRuntime) { self.runtime = runtime }

    var supportsAgents: Bool { runtime?.automationSupported == true }

    /// Ends at once if the task is cancelled, also if the engine has not answered yet. So a stop
    /// by the user does not wait for a page.
    func call(
      _ command: AgentEngineCommand, _ params: [String: Any], in target: AgentEngineTarget
    ) async throws -> [String: Any] {
      guard let runtime, runtime.automationSupported else {
        throw AgentControlError(
          .unsupportedEngineCapability, "This version of Shaar cannot do this yet.")
      }
      let answer = CancellableContinuation<Reply, any Error>()
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          answer.install(continuation)
          guard !Task.isCancelled else { return }
          runtime.automationCall(
            command.rawValue, params: params, tabID: target.tabID, profileID: target.profileID,
            windowID: target.windowID
          ) { values, error in
            if let values, error == nil {
              answer.resume(returning: Reply(values: values))
            } else {
              answer.resume(
                throwing: error ?? AgentControlError(.engineError, "The page gave no answer."))
            }
          }
        }
      } onCancel: {
        answer.resume(throwing: CancellationError())
      }.values
    }
  }
#endif
