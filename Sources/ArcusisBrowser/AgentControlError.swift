// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// Why something an agent asked for was not done. The agent gets the message, so it never
  /// contains text of a page or an identifier of another profile.
  struct AgentControlError: Error, Equatable {
    let code: AgentErrorCode
    let message: String

    init(_ code: AgentErrorCode, _ message: String) {
      self.code = code
      self.message = message
    }
  }

  /// Why the window of an agent was closed for it.
  enum AgentStopReason: Equatable, Sendable {
    case userStopped, userTookOver, windowClosed, closedByAgent, profileDeleted, profileDisabled
    case approvalRevoked, hostDetached, engineQuitting

    /// The user ended the access of the agent. It stays out until the user lets it back in.
    var isUserStop: Bool { self == .userStopped || self == .userTookOver }
  }
#endif
