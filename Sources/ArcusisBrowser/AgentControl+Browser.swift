// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  extension AgentPageTools {
    /// Moving a tab closes its renderer before the destination takes ownership. Keep only the
    /// recording counters so the next console or network read can report that interruption.
    func observeTabClosures(in browser: NativeBrowserHost) {
      browser.events.router.onTabRetired = { [weak self, weak browser] id in
        guard let self else { return }
        if let tab = UUID(uuidString: id),
          browser?.contexts.values.contains(where: {
            $0.engine.isLeaving(tab) && $0.engine.pageLeaves.pending[tab]?.isWindowTransfer == true
          }) == true
        {
          stop(in: tab)
        } else {
          forget(id)
        }
      }
    }
  }

  extension AgentControl {
    /// Called when the first window is there.
    func start(in browser: NativeBrowserHost) {
      let runtime = browser.events.runtime
      guard runtime.automationSupported else { return }
      let engine = ChromiumAgentEngine(runtime: runtime)
      let tabs = AgentTabs(browser: browser, engine: engine)
      let texts = AgentLongTexts()
      let tools = AgentPageTools(
        engine: engine, runtime: runtime, panelLeases: browser.events.panelLeases, texts: texts)
      tools.observeTabClosures(in: browser)
      tabs.inUse.onTakenBack = { [weak tools] in tools?.stop(in: $0) }
      let page = AgentPages(engine: engine, texts: texts) { [weak tabs] in
        tabs?.pointer(for: $0, in: $1)
      }
      tabs.inUse.onForgotten = { [weak page] tab in
        AgentPointers.shared.forget(tab)
        page?.snapshots[tab.uuidString] = nil
      }
      start(
        AgentService(
          tabs: AgentWorkspace(tabs: tabs, defaults: defaults), page: page, tools: tools,
          texts: texts))
    }
  }

  /// Routes workspace actions on the profiles request. Page work stays on the same tab queue.
  @MainActor
  final class AgentWorkspace: AgentTabAccess {
    let tabs: AgentTabs
    let defaults: UserDefaults

    init(tabs: AgentTabs, defaults: UserDefaults) {
      self.tabs = tabs
      self.defaults = defaults
    }

    func answer(_ request: AgentRequest) async throws -> JSONValue {
      guard request.method == .profiles, let name = request.text("action") else {
        return try await tabs.answer(request)
      }
      guard let action = AgentCommand.Action(rawValue: name) else {
        throw AgentError(.invalidArgument, "Unknown workspace action.")
      }
      try tabs.forgetClosedTabs()
      switch action {
      case .folderMove: return try tabs.moveFolder(request)
      case .spaceRename: return try await tabs.changeSpace(request)
      case .spaceSwitch, .profileSwitch: return try tabs.switchSpace(request)
      case .profileOpen: return try await tabs.openWindow(request)
      case .profileCreate: return try tabs.createProfile(request)
      case .profileRename: return try tabs.renameProfile(request)
      case .profileDelete: return try await tabs.deleteProfile(request)
      case .settingsList, .settingsGet, .settingsSet:
        return try await settings(request)
      }
    }

    func use(
      _ tab: String, by agent: String?,
      _ work: @escaping @MainActor (AgentEngineTarget) async throws -> JSONValue
    ) async throws -> JSONValue {
      try await tabs.use(tab, by: agent, work)
    }

    func watch(
      _ tab: String, by agent: String?,
      _ work: @escaping @MainActor (AgentEngineTarget) async throws -> JSONValue
    ) async throws -> JSONValue {
      try await tabs.watch(tab, by: agent, work)
    }
  }
#endif
