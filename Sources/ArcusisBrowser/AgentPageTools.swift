// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import ChromiumBridge
  import Foundation
  import ShaarAgentProtocol

  /// Runs scripts in a page and gives its console and its requests.
  @MainActor
  final class AgentPageTools: AgentPagePart {
    private let engine: any AgentEngine
    private let runtime: ARCChromiumRuntime

    init(engine: any AgentEngine, runtime: ARCChromiumRuntime, texts: AgentLongTexts) {
      self.engine = engine
      self.runtime = runtime
    }

    /// Starts to note the console and the requests of a tab, if it does not yet.
    func watch(_ target: AgentEngineTarget) async {}

    func answer(_ request: AgentRequest, in target: AgentEngineTarget) async throws -> JSONValue {
      throw AgentError(.unsupported, "This is not built yet.")
    }
  }
#endif
