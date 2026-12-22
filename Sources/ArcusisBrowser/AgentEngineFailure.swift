// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// What an agent is told when the engine refuses or fails a command.
  /// The text is fixed here, because the engine's own message can contain page text.
  enum AgentEngineFailure: Int {
    case wrongProfile = 5
    case wrongSession, privateDisallowed, policyBlocked, permissionDenied, conflict, cancelled
    case ioError, chromiumError, shuttingDown, unsupportedCapability

    static let errorDomain = "org.arcusis.shaar.engine.devtools"

    /// Nil for an error that did not come from the engine. Lower numbers are general and say
    /// nothing an agent can use.
    init?(_ error: any Error) {
      let error = error as NSError
      guard error.domain == Self.errorDomain else { return nil }
      self.init(rawValue: error.code)
    }

    /// What to tell the agent about any error.
    static func controlError(for error: any Error) -> AgentControlError {
      error as? AgentControlError ?? AgentEngineFailure(error)?.controlError
        ?? AgentControlError(.engineError, "Agent action failed unexpectedly.")
    }

    var controlError: AgentControlError {
      switch self {
      case .wrongProfile:
        .init(.wrongProfile, "Target does not belong to the selected profile.")
      case .wrongSession:
        .init(.windowNotFound, "Target does not belong to this browsing session.")
      case .privateDisallowed:
        .init(.privateWindowRefused, "Private windows are never accessible to agents.")
      case .policyBlocked:
        .init(.restrictedURLRefused, "The engine does not allow agents on this page.")
      case .permissionDenied:
        .init(.permissionDenied, "The engine denied permission for this action.")
      case .conflict:
        .init(.busy, "Another operation is using this page. Try again shortly.")
      case .cancelled:
        .init(.timeout, "The engine cancelled this action before it finished.")
      case .ioError:
        .init(.engineError, "The engine could not read or write a file for this action.")
      case .chromiumError:
        .init(.engineError, "The page did not accept this command. Take a new snapshot.")
      case .shuttingDown:
        .init(.appNotRunning, "Shaar is closing.")
      case .unsupportedCapability:
        .init(.unsupportedEngineCapability, "This engine does not support this command.")
      }
    }
  }
#endif
