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
    /// Renew halfway through Chromium’s 30-second automation idle limit.
    private static let lifetime = Duration.seconds(15)
    var now: () -> ContinuousClock.Instant = { .now }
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
        let session = try await loadedPage(id)
        try await actAsInFront(session)
        return try await AgentPageSession.$current.withValue(session) {
          try await addNews(of: id, to: work(session.target))
        }
      }
    }

    /// The answer to a step also says what only Shaar knows: the tabs that the page opened, and
    /// whether it loads now.
    private func addNews(of tab: UUID, to answer: JSONValue) -> JSONValue {
      guard case .object(var facts) = answer, facts["done"] != nil else { return answer }
      let opened = inUse.takeOpened(by: tab)
      if !opened.isEmpty { facts["openedTabs"] = .array(opened.map { .string($0.uuidString) }) }
      let notes = inUse.takeNotes(in: tab)
      if !notes.isEmpty { facts["note"] = .string(notes.joined(separator: " ")) }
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
        let session = try await loadedPage(id)
        // Who only waits or reads notes can do so on any page.
        try? await actAsInFront(session)
        try Task.checkCancellation()
        let reminders = Task { try await keepActingAsInFront(session) }
        defer { reminders.cancel() }
        return try await AgentPageSession.$current.withValue(session) {
          try await work(session.target)
        }
      }
    }

    /// Waits until everybody who came earlier is done in this tab.
    func turn(
      in tab: UUID, by agent: String?,
      _ work: @escaping @MainActor (UUID) async throws -> JSONValue
    ) async throws -> JSONValue {
      try await inUse.run(in: tab, by: agent) { try await work(tab) }
    }

    private func keepActingAsInFront(_ session: AgentPageSession) async throws {
      // A watch can begin near the end of a cached hold. Count from the last successful call.
      var delay = reminder - (now() - (session.lastFocus ?? now()))
      while true {
        try await Task.sleep(for: max(.zero, delay))
        try? await actAsInFront(session, renew: true)
        delay = reminder
      }
    }

    private func recently(_ instant: ContinuousClock.Instant?) -> Bool {
      guard let instant else { return false }
      return now() - instant < Self.lifetime
    }

    private func actAsInFront(_ session: AgentPageSession, renew: Bool = false) async throws {
      if !renew && recently(session.lastFocus) { return }
      _ = try await engine.call(.actAsInFront, ["enabled": true], in: session.target)
      session.lastFocus = now()
    }
  }

  // From a tab to its page.
  extension AgentTabs {
    /// The page of a tab once there is something to work with.
    private func loadedPage(_ id: UUID) async throws -> AgentPageSession {
      let place = try await wake(id)
      try await waitForPage(of: id, in: place)
      try checkIsInChromium(place)
      guard place.context.engine.holds(id) else { return try await loadedPage(id) }
      guard !place.hasCrashed else {
        throw AgentError(.pageError, "This page has crashed. Reload it with shaar reload.")
      }
      return inUse.session(for: place)
    }

    private func checkIsInChromium(_ place: AgentTabPlace) throws {
      if place.usesWebKit {
        throw AgentError(
          .unsupported,
          "This page runs in the macOS web engine, where AI control cannot read or use it. "
            + "The user can choose Chromium for this site in Shaar.")
      }
      if place.usesNativeFileViewer {
        throw AgentError(
          .unsupported,
          "This tab shows a local file in the native viewer, where AI control cannot read or use it."
        )
      }
    }

    /// A page that loads for long can be worked with, as far as it is there.
    private func waitForPage(of id: UUID, in place: AgentTabPlace) async throws {
      let engine = place.context.engine
      if let known = neverLoaded[id], let page = engine.pages[id],
        page.loading, page.documentID == known
      {
        return
      }
      let isLoaded = try await AgentPatience.wait(loadPatience, on: engine) {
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
    func wake(_ id: UUID, forGoto: Bool = false) async throws -> AgentTabPlace {
      let place = try place(of: id)
      let engine = place.context.engine
      // A goto replaces the page. It needs no access to the non-Chromium document.
      if forGoto && (place.usesWebKit || place.usesNativeFileViewer) { return place }
      try checkIsInChromium(place)
      if !engine.hasPage(id) {
        let wasIsolated = engine.tabEngines[id]?.refusesLocalNetwork == true
        if !wasIsolated && !forGoto { engine.rememberLocalPage(id, url: place.tab.url) }
        engine.tabEngines[id, default: .init()].refusesLocalNetwork = true
        defer {
          // A failed, cancelled, or non-Chromium first wake must not leave local-network
          // isolation set on a tab that never opened in Chromium.
          if !wasIsolated, !engine.liveTabs.contains(id) {
            engine.tabEngines[id]?.refusesLocalNetwork = false
            engine.tabEngines[id]?.localPage = nil
          }
        }
        engine.openBehind(id)
        let isOver = try await AgentPatience.wait(.seconds(15), on: engine) {
          engine.hasPage(id) || engine.failedTabs.contains(id) || !engine.holds(id)
        }
        guard engine.holds(id) else { return try await wake(id, forGoto: forGoto) }
        guard isOver, engine.hasPage(id) else {
          throw AgentError(.pageError, "The page of this tab could not be opened.")
        }
        let wokenPlace = try self.place(of: id)
        if forGoto && (wokenPlace.usesWebKit || wokenPlace.usesNativeFileViewer) {
          return wokenPlace
        }
        try checkIsInChromium(wokenPlace)
      } else if !engine.refuseLocalNetwork(id) {
        throw AgentError(.pageError, "The tab could not be isolated from the local network.")
      }
      let session = inUse.session(for: place)
      if try await engine.wakeBehind(id, recentlyWoken: recently(session.lastWake)) {
        session.lastWake = now()
      }
      return place
    }
  }
#endif
