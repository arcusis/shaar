// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// Keeps long answers, so that an agent can read them part by part.
  @MainActor
  final class AgentLongTexts {
    /// The first part, with an id for the others. Short texts come back as they are.
    func shorten(_ text: String) -> JSONValue { .string(text) }

    /// Answers the command `more`.
    func answer(_ request: AgentRequest) throws -> JSONValue {
      throw AgentError(.unsupported, "This is not built yet.")
    }
  }
#endif
