// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// The tabs and windows of Shaar, as agents use them.
  @MainActor
  protocol AgentTabAccess: AnyObject {
    /// Does everything that is about tabs, windows and profiles, and not about a page.
    func answer(_ request: AgentRequest) async throws -> JSONValue

    /// The one door to a page. Finds the tab, wakes it without showing it, marks it as in use and
    /// then does the work. One tab does one thing after the other. Different tabs do not wait for
    /// each other.
    func use(
      _ tab: String, by agent: String?,
      _ work: @escaping @MainActor (AgentEngineTarget) async throws -> JSONValue
    ) async throws -> JSONValue

    /// Does the work as ``use(_:by:_:)`` does, but does not wait for its turn. Only for what does
    /// nothing on the page.
    func watch(
      _ tab: String, by agent: String?,
      _ work: @escaping @MainActor (AgentEngineTarget) async throws -> JSONValue
    ) async throws -> JSONValue
  }

  /// Something that works on a page. The tab is ready when it is asked.
  @MainActor
  protocol AgentPagePart: AnyObject {
    func answer(_ request: AgentRequest, in target: AgentEngineTarget) async throws -> JSONValue

    /// Ends what goes on without a command.
    func stop()
  }

  extension AgentPagePart {
    func stop() {}
  }

  /// Checks what an agent asks for and gives it to the part that does it.
  @MainActor
  final class AgentService {
    private let tabs: any AgentTabAccess
    private let page: any AgentPagePart
    private let tools: any AgentPagePart
    private let texts: AgentLongTexts

    init(
      tabs: any AgentTabAccess, page: any AgentPagePart, tools: any AgentPagePart,
      texts: AgentLongTexts
    ) {
      self.tabs = tabs
      self.page = page
      self.tools = tools
      self.texts = texts
    }

    /// Called when AI control goes off or Shaar quits.
    func stop() {
      page.stop()
      tools.stop()
      texts.forgetAll()
    }

    func answer(_ request: AgentRequest) async -> AgentResponse {
      if let problem = AgentCommand.of(request.method).problem(in: request.params) {
        return AgentResponse(AgentError(.invalidArgument, problem))
      }
      do {
        return AgentResponse(try await result(of: request))
      } catch {
        return AgentResponse(AgentError(error))
      }
    }

    private func result(of request: AgentRequest) async throws -> JSONValue {
      switch request.method {
      case .status: Self.status
      case .profiles, .windowList, .windowOpen, .windowFocus, .windowClose, .tabList, .tabOpen,
        .tabSelect, .tabMove, .tabClose, .folderCreate, .folderRename, .folderDelete, .favoriteAdd,
        .favoriteRemove, .favoriteMove, .spaceCreate, .spaceChange, .spaceDelete, .goto, .back,
        .forward, .reload, .dialog, .downloads:
        try await tabs.answer(request)
      case .batch, .snapshot, .text, .screenshot, .click, .hover, .fill, .type, .press, .choose,
        .scroll, .drag, .upload:
        try await use(page, for: request)
      case .eval: try await use(tools, for: request)
      // Who only waits must not keep others from the tab.
      case .wait: try await watch(page, for: request)
      case .console, .network: try await watch(tools, for: request)
      case .more: try texts.answer(request)
      }
    }

    private func watch(
      _ part: any AgentPagePart, for request: AgentRequest
    ) async throws -> JSONValue {
      try await tabs.watch(request.text("tab") ?? "", by: request.agent) { target in
        try await part.answer(request, in: target)
      }
    }

    private func use(
      _ part: any AgentPagePart, for request: AgentRequest
    ) async throws -> JSONValue {
      try await tabs.use(request.text("tab") ?? "", by: request.agent) { target in
        try await part.answer(request, in: target)
      }
    }

    private static var status: JSONValue {
      let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
      return ["app": "Shaar", "version": .string(version as? String ?? ""), "isOn": true]
    }
  }
#endif
