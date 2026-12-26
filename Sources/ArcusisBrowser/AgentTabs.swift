// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import Foundation
  import ShaarAgentProtocol

  /// Profiles, windows, tabs, dialogs and downloads for agents. Private windows are not here, and
  /// their tabs are as unknown as any wrong id.
  @MainActor
  final class AgentTabs: AgentTabAccess {
    weak var browser: NativeBrowserHost?
    let inUse: AgentTabUse
    /// How long to wait for a page that loads before the first command in it.
    var loadPatience = Duration.seconds(15)
    /// The page of each tab that was still loading after this time. It is not waited for again.
    private var neverLoaded: [UUID: UUID?] = [:]
    /// The engine lets a page go 30 seconds after the last command that it knows of, and it knows
    /// nothing of an agent that only waits.
    var reminder = Duration.seconds(20)
    private let engine: any AgentEngine

    init(browser: NativeBrowserHost, engine: any AgentEngine, inUse: AgentTabUse = .shared) {
      self.browser = browser
      self.engine = engine
      self.inUse = inUse
    }

    func answer(_ request: AgentRequest) async throws -> JSONValue {
      try forgetClosedTabs()
      return try await result(of: request)
    }

    private func result(of request: AgentRequest) async throws -> JSONValue {
      switch request.method {
      case .profiles: try profiles()
      case .windowList: try windows(request)
      case .windowOpen: try await openWindow(request)
      case .windowFocus: try focusWindow(request)
      case .windowClose: try await closeWindow(request)
      case .tabList: try tabs(request)
      case .tabOpen: try await openTab(request)
      case .tabSelect: try selectTab(request)
      case .tabMove: try await moveTabs(request)
      case .tabClose: try await closeTabs(request)
      case .folderCreate: try createFolder(request)
      case .folderRename: try renameFolder(request)
      case .folderDelete: try deleteFolder(request)
      case .favoriteAdd: try addFavorite(request)
      case .favoriteRemove: try removeFavorite(request)
      case .favoriteMove: try moveFavorite(request)
      case .spaceCreate: try createSpace(request)
      case .spaceChange: try await changeSpace(request)
      case .spaceDelete: try await deleteSpace(request)
      case .goto, .back, .forward, .reload: try await navigate(request)
      case .dialog: try answerDialog(request)
      case .downloads: try downloads(request)
      default: throw AgentError(.unsupported, "This is not about tabs.")
      }
    }

    func use(
      _ tab: String, by agent: String?,
      _ work: @escaping @MainActor (AgentEngineTarget) async throws -> JSONValue
    ) async throws -> JSONValue {
      try await turn(in: place(of: tab).tab.id, by: agent) { [self] id in
        let target = try await loadedPage(id)
        try await actAsInFront(target)
        return try await addNews(of: id, to: work(target))
      }
    }

    /// The answer to a step also says what only Shaar knows: the tabs that the page opened, and
    /// whether it loads now.
    private func addNews(of tab: UUID, to answer: JSONValue) -> JSONValue {
      guard case .object(var facts) = answer, facts["done"] != nil else { return answer }
      let opened = inUse.takeOpened(by: tab)
      if !opened.isEmpty { facts["openedTabs"] = .array(opened.map { .string($0.uuidString) }) }
      let page = (try? place(of: tab))?.context.engine.pages[tab]
      if page?.loading == true { facts["isLoading"] = true }
      return .object(facts)
    }

    func watch(
      _ tab: String, by agent: String?,
      _ work: @escaping @MainActor (AgentEngineTarget) async throws -> JSONValue
    ) async throws -> JSONValue {
      let id = try place(of: tab).tab.id
      return try await inUse.watch(in: id, by: agent) { [self] in
        let target = try await loadedPage(id)
        // Who only waits or reads notes can do so on any page.
        try? await actAsInFront(target)
        try Task.checkCancellation()
        let reminders = Task { try await keepActingAsInFront(target) }
        defer { reminders.cancel() }
        return try await work(target)
      }
    }

    /// Waits until everybody who came earlier is done in this tab.
    func turn(
      in tab: UUID, by agent: String?,
      _ work: @escaping @MainActor (UUID) async throws -> JSONValue
    ) async throws -> JSONValue {
      try await inUse.run(in: tab, by: agent) { try await work(tab) }
    }

    private func keepActingAsInFront(_ target: AgentEngineTarget) async throws {
      while true {
        try await Task.sleep(for: reminder)
        try? await actAsInFront(target)
      }
    }

    private func actAsInFront(_ target: AgentEngineTarget) async throws {
      _ = try await engine.call(.actAsInFront, ["enabled": true], in: target)
    }
  }

  // From a tab to its page.
  extension AgentTabs {
    /// The page of a tab once there is something to work with.
    private func loadedPage(_ id: UUID) async throws -> AgentEngineTarget {
      let place = try await wake(id)
      try await waitForPage(of: id, in: place)
      try checkIsInChromium(place)
      guard place.context.engine.holds(id) else { return try await loadedPage(id) }
      guard !place.hasCrashed else {
        throw AgentError(.pageError, "This page has crashed. Reload it with shaar reload.")
      }
      return place.target
    }

    private func checkIsInChromium(_ place: AgentTabPlace) throws {
      guard place.usesWebKit else { return }
      throw AgentError(
        .unsupported,
        "This page runs in the macOS web engine, where AI control cannot read or use it. "
          + "The user can choose Chromium for this site in Shaar.")
    }

    /// A page that loads for long can be worked with, as far as it is there.
    private func waitForPage(of id: UUID, in place: AgentTabPlace) async throws {
      let engine = place.context.engine
      if let known = neverLoaded[id], let page = engine.pages[id],
        page.loading, page.documentID == known
      {
        return
      }
      let isLoaded = try await AgentPatience.wait(loadPatience) {
        place.hasCrashed || !engine.holds(id) || engine.pages[id].map { !$0.loading } == true
      }
      if isLoaded {
        neverLoaded.removeValue(forKey: id)
      } else {
        neverLoaded.updateValue(engine.pages[id]?.documentID, forKey: id)
      }
    }

    /// Gives a tab its page without showing it: a tab that was never shown has none yet, and one
    /// that sleeps lost it.
    func wake(_ id: UUID) async throws -> AgentTabPlace {
      let place = try place(of: id)
      let engine = place.context.engine
      try checkIsInChromium(place)
      if !engine.hasPage(id) {
        let wasIsolated = engine.tabEngines[id]?.refusesLocalNetwork == true
        engine.tabEngines[id, default: .init()].refusesLocalNetwork = true
        defer {
          // A failed or cancelled first wake must not change how the user opens this tab later.
          if !wasIsolated, !engine.hasPage(id) {
            engine.tabEngines[id]?.refusesLocalNetwork = false
          }
        }
        engine.openBehind(id)
        let isOver = try await AgentPatience.wait(.seconds(15)) {
          engine.hasPage(id) || engine.failedTabs.contains(id) || !engine.holds(id)
        }
        guard engine.holds(id) else { return try await wake(id) }
        guard isOver, engine.hasPage(id) else {
          throw AgentError(.pageError, "The page of this tab could not be opened.")
        }
      } else if !engine.refuseLocalNetwork(id) {
        throw AgentError(.pageError, "The tab could not be isolated from the local network.")
      }
      try await engine.wakeBehind(id)
      return place
    }
  }
#endif
