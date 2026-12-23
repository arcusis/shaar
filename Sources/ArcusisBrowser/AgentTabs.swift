// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// Profiles, windows, tabs, dialogs and downloads for agents.
  @MainActor
  final class AgentTabs: AgentTabAccess {
    var willUse: (AgentEngineTarget) async -> Void = { _ in }
    private weak var browser: NativeBrowserHost?

    init(browser: NativeBrowserHost) { self.browser = browser }

    func answer(_ request: AgentRequest) async throws -> JSONValue {
      throw AgentError(.unsupported, "This is not built yet.")
    }

    func target(of tab: String, for agent: String?) async throws -> AgentEngineTarget {
      throw AgentError(.unsupported, "This is not built yet.")
    }

    func use(
      _ tab: String, by agent: String?,
      _ work: @MainActor (AgentEngineTarget) async throws -> JSONValue
    ) async throws -> JSONValue {
      throw AgentError(.unsupported, "This is not built yet.")
    }
  }
#endif
