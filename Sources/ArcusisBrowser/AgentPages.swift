// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// Reads pages and acts on them.
  @MainActor
  final class AgentPages: AgentPagePart {
    init(engine: any AgentEngine, texts: AgentLongTexts) {}

    func answer(_ request: AgentRequest, in target: AgentEngineTarget) async throws -> JSONValue {
      throw AgentError(.unsupported, "This is not built yet.")
    }
  }
#endif
