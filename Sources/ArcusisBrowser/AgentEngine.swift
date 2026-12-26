// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import ChromiumBridge
  import Foundation
  import ShaarAgentProtocol

  /// Everything AI control asks the engine to do in a tab.
  enum AgentEngineCommand: String, CaseIterable, Sendable {
    case boxOfElement = "DOM.getBoxModel"
    case describeElement = "DOM.describeNode"
    case elementAtPoint = "DOM.getNodeForLocation"
    case focusElement = "DOM.focus"
    case scrollToElement = "DOM.scrollIntoViewIfNeeded"
    case chooseFiles = "DOM.setFileInputFiles"
    case enablePageTree = "DOM.enable"
    case pageTree = "DOM.getDocument"
    case enableAccessibilityTree = "Accessibility.enable"
    case accessibilityNode = "Accessibility.getPartialAXTree"
    case accessibilityTree = "Accessibility.getFullAXTree"
    case picture = "Page.captureScreenshot"
    case mouse = "Input.dispatchMouseEvent"
    case key = "Input.dispatchKeyEvent"
    case insertText = "Input.insertText"
    /// Lets a page behind another one draw and answer as if it were in front. Ends by itself half a
    /// minute after the last command.
    case actAsInFront = "Emulation.setFocusEmulationEnabled"
    case script = "Runtime.evaluate"
  }

  /// The tab a command is for. The engine refuses it if the tab is not in this window and profile.
  struct AgentEngineTarget: Equatable, Sendable {
    let tabID: String
    let profileID: String
    let windowID: String
  }

  @MainActor
  protocol AgentEngine: AnyObject {
    func call(
      _ command: AgentEngineCommand, _ params: [String: Any], in target: AgentEngineTarget
    ) async throws -> [String: Any]
  }

  @MainActor
  final class ChromiumAgentEngine: AgentEngine {
    /// The dictionary is made for one answer and handed over once.
    private struct Reply: @unchecked Sendable { let values: [String: Any] }

    private let runtime: ARCChromiumRuntime

    init(runtime: ARCChromiumRuntime) { self.runtime = runtime }

    /// Ends at once if the task is cancelled, also if the engine has not answered yet.
    func call(
      _ command: AgentEngineCommand, _ params: [String: Any], in target: AgentEngineTarget
    ) async throws -> [String: Any] {
      let answer = CancellableContinuation<Reply, any Error>()
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          answer.install(continuation)
          guard !Task.isCancelled else { return }
          // The engine exposes single-node reads only to the inspector.
          let send =
            switch command {
            case .script: runtime.developerCall
            case .accessibilityNode: runtime.inspectorCall
            default: runtime.automationCall
            }
          send(command.rawValue, params, target.tabID, target.profileID, target.windowID) {
            values, error in
            if let values, error == nil {
              answer.resume(returning: Reply(values: values))
            } else {
              answer.resume(throwing: self.reason(error, in: target))
            }
          }
        }
      } onCancel: {
        answer.resume(throwing: CancellationError())
      }.values
    }

    /// Shaar itself refuses a call for a tab that is gone, and that error does not say why.
    private func reason(_ error: (any Error)?, in target: AgentEngineTarget) -> any Error {
      let error = error ?? AgentError(.pageError, "The page did not answer.")
      let isVague = [.internalError, .pageError].contains(AgentError(error).code)
      let isThere = runtime.windowID(forTabID: target.tabID) == target.windowID
      return isVague && !isThere ? AgentError.tabIsGone : error
    }
  }

  extension AgentError {
    static let isSwitchedOff = AgentError(.switchedOff, "The user switched AI control off.")
    static let isClosing = AgentError(.notRunning, "Shaar is closing.")
    static let tabIsGone = AgentError(
      .tabNotFound, "This tab has moved or closed. List the tabs again.")

    private static let engine = "org.arcusis.shaar.engine.devtools"

    /// Whether the engine does not allow this. The numbers are those of `shaar_error_code`.
    static func isRefusal(_ error: NSError) -> Bool {
      error.domain == engine && error.code == 8
    }

    /// What an agent is told about any error, also one of the engine.
    init(_ error: any Error) {
      switch error {
      case let error as AgentError: self = error
      case is CancellationError: self.init(.timeout, "This was stopped before it was done.")
      case let error as NSError where error.domain == Self.engine:
        self = Self.ofEngine(error)
      default: self.init(.internalError, error.localizedDescription)
      }
    }

    /// The numbers are those of `shaar_error_code`.
    private static func ofEngine(_ error: NSError) -> AgentError {
      switch error.code {
      case 3:
        AgentError(
          .timeout,
          "The page did not answer in time. It may have happened all the same, so look "
            + "before you repeat it.")
      case 4, 5, 6: .tabIsGone
      case 7, 8, 9: AgentError(.unsupported, "Shaar cannot work on this kind of page.")
      case 11: AgentError(CancellationError())
      case 14: .isClosing
      case 15: AgentError(.unsupported, "This version of Shaar cannot do this.")
      default: AgentError(.pageError, "The page did not accept this. \(error.localizedDescription)")
      }
    }
  }
#endif
