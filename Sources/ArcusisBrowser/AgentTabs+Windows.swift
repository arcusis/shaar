// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import Foundation
  import ShaarAgentProtocol

  // Opens and shows tabs and windows, and closes them.
  extension AgentTabs {
    func openTab(_ request: AgentRequest) async throws -> JSONValue {
      let url = try address(request.text("url") ?? "")
      let (window, space) = try placeForNewTab(request)
      let isShown = request.isSet("focus")
      if isShown { try checkShowsNoQuestion(window) }
      let tab = try open(url, in: space, of: window, isSelected: isShown)
      if isShown { try openBrowser().bringForward(window) }
      return try await loadedTab(tab, for: request)
    }

    func openWindow(_ request: AgentRequest) async throws -> JSONValue {
      let url = try request.text("url").map(address)
      let window = try openBrowser().openWindowBehind(showing: spaceForNewWindow(request).id)
      guard let url else { return describe(window) }
      let tab = try open(url, in: window.store.session.selectedSpace, of: window, isSelected: true)
      _ = try await loadedTab(tab, for: request)
      return describe(window)
    }

    private func open(
      _ url: URL, in space: BrowserSpace, of window: NativeBrowserContext, isSelected: Bool
    ) throws -> UUID {
      guard let tab = window.store.openTab(url, in: space.id, isSelected: isSelected) else {
        throw AgentError(.internalError, "The tab could not be opened.")
      }
      window.engine.openBehind(tab)
      return tab
    }

    private func loadedTab(_ tab: UUID, for request: AgentRequest) async throws -> JSONValue {
      try await turn(in: tab, by: request.agent) { [self] tab in
        let place = try await wake(tab)
        try await AgentPageLoad(ofNew: tab, in: place.context.engine).wait(request.patience)
        return try describe(self.place(of: tab))
      }
    }

    func placeForNewTab(
      _ request: AgentRequest
    ) throws -> (NativeBrowserContext, BrowserSpace) {
      let profile = try request.text("profile").map(self.profile)
      let window = try request.text("window").map(self.window) ?? self.window(showing: profile)
      let selected = window.store.session.selectedSpace
      let spaces = window.store.session.spaces.filter {
        profile == nil || $0.profileID == profile?.id
      }
      if let name = request.text("space") { return (window, try self.space(name, in: spaces)) }
      guard let space = spaces.first(where: { $0.id == selected.id }) ?? spaces.first else {
        throw AgentError(.profileNotFound, "This profile has no space. Create one in Shaar.")
      }
      return (window, space)
    }

    private func window(showing profile: BrowserProfile?) throws -> NativeBrowserContext {
      guard let front = try frontWindow() else {
        throw AgentError(.windowNotFound, "No window is open. Open one with shaar window open.")
      }
      let windows = try [front] + openWindows()
      let showing = windows.first { $0.store.session.selectedSpace.profileID == profile?.id }
      return showing ?? front
    }

    private func spaceForNewWindow(_ request: AgentRequest) throws -> BrowserSpace {
      let front = try frontWindow()?.store.session.selectedSpace
      let spaces = try openBrowser().workspace.workspace.catalog.spaces
      let profile = try request.text("profile").map { try self.profile($0).id } ?? front?.profileID
      let matching = spaces.filter { profile == nil || $0.profileID == profile }
      guard let space = matching.first(where: { $0.id == front?.id }) ?? matching.first else {
        throw AgentError(.profileNotFound, "This profile has no space. Create one in Shaar.")
      }
      return space
    }

    func selectTab(_ request: AgentRequest) throws -> JSONValue {
      let place = try freePlaces(request)[0]
      let store = place.context.store
      try checkShowsNoQuestion(place.context)
      let space = place.space ?? store.session.selectedSpace
      store.perform(.tab(space: space.id, tab: place.tab.id))
      if request.isSet("focus") { try openBrowser().bringForward(place.context) }
      return try describe(self.place(of: place.tab.id))
    }

    /// Another tab in front would take the question away, and its page would get a no.
    func checkShowsNoQuestion(_ window: NativeBrowserContext) throws {
      guard window.store.sheet == nil else {
        throw AgentError(.unsupported, "This window shows a question. The user has to answer it.")
      }
    }

    func closeWindow(_ request: AgentRequest) async throws -> JSONValue {
      let browser = try openBrowser()
      let window = try self.window(request.text("window") ?? "")
      let tabs = allTabs(of: window)
      try checkFree(tabs)
      try await close(
        tabs, by: { browser.requestCloseWindow(window) },
        until: { browser.contexts[window.id] == nil })
      return ["closed": .string(window.id.uuidString)]
    }

    /// A page may ask whether to leave it.
    func close(
      _ tabs: [UUID], by closing: () -> Void, until isDone: @MainActor () -> Bool
    ) async throws {
      try await inUse.whileClosing(tabs) {
        closing()
        let isClosed = try await AgentPatience.wait(.seconds(10 + tabs.count / 10)) {
          if isDone() { return true }
          try checkFree(tabs)
          return false
        }
        guard isClosed else {
          throw AgentError(
            .timeout, "Not everything is closed. A page waits for the user, or the user kept it.")
        }
      }
    }

    func focusWindow(_ request: AgentRequest) throws -> JSONValue {
      let window = try self.window(request.text("window") ?? "")
      try openBrowser().bringForward(window)
      return describe(window)
    }

    /// The tabs of a request that changes the tabs and not their pages. It does not wait for a turn.
    /// Nothing is changed if one of them is missing or cannot be used.
    func freePlaces(_ request: AgentRequest) throws -> [AgentTabPlace] {
      let names = request.texts("tab")
      let places = try names.map { try place(of: $0) }
      let tabs = places.map(\.tab.id)
      guard !tabs.isEmpty, Set(tabs).count == tabs.count else {
        throw AgentError(.invalidArgument, "Name every tab once, and at least one.")
      }
      try checkFree(tabs)
      for tab in tabs { inUse.mark(tab, by: request.agent) }
      return places
    }

    private func checkFree(_ tabs: [UUID]) throws {
      for tab in tabs {
        do {
          try inUse.check(tab)
        } catch let error as AgentError where tabs.count > 1 {
          throw AgentError(error.code, "Tab \(tab): \(error.message)")
        }
      }
    }
  }
#endif
