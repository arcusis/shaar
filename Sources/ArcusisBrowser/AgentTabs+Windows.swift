// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import Foundation
  import ShaarAgentProtocol

  // Opens, shows, moves and closes tabs and windows.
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

    private func placeForNewTab(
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
      let place = try freePlace(request)
      let store = place.context.store
      try checkShowsNoQuestion(place.context)
      let space = place.space ?? store.session.selectedSpace
      store.perform(.tab(space: space.id, tab: place.tab.id))
      if request.isSet("focus") { try openBrowser().bringForward(place.context) }
      return try describe(self.place(of: place.tab.id))
    }

    /// Another tab in front would take the question away, and its page would get a no.
    private func checkShowsNoQuestion(_ window: NativeBrowserContext) throws {
      guard window.store.sheet == nil else {
        throw AgentError(.unsupported, "This window shows a question. The user has to answer it.")
      }
    }

    func moveTab(_ request: AgentRequest) async throws -> JSONValue {
      let place = try freePlace(request)
      guard let source = place.space else {
        throw AgentError(.unsupported, "A favorite stays in its profile and cannot be moved.")
      }
      let window = try request.text("window").map(self.window) ?? place.context
      let session = window.store.session
      let spaces = session.spaces.filter { $0.profileID == place.profileID }
      let space =
        try request.text("space").map { try self.space($0, in: spaces) }
        ?? spaces.first { $0.id == source.id } ?? spaces.first
      guard let space else {
        throw AgentError(.invalidArgument, "This window has no space of the tab's profile.")
      }
      let next = nextTab(after: request.number("index"), for: place.tab, in: space)
      let isMoved =
        if window.id == place.context.id {
          window.store.moveTab(place.tab.id, from: source.id, to: space.id, before: next)
        } else {
          try await move(place, from: source, to: space, of: window, before: next)
        }
      guard isMoved else {
        throw AgentError(.unsupported, "The tab is there already, or this window shows a question.")
      }
      return try describe(self.place(of: place.tab.id))
    }

    private func move(
      _ place: AgentTabPlace, from source: BrowserSpace, to space: BrowserSpace,
      of window: NativeBrowserContext, before next: UUID?
    ) async throws -> Bool {
      guard !place.tab.isPinned else {
        throw AgentError(
          .unsupported, "A pinned tab stays in its window. It can only change space.")
      }
      var isMoved = false
      try await close(
        [place.tab.id],
        by: {
          isMoved =
            window.store.onTransferTabFromAnotherWindow?(
              place.context.store.dragSessionID, place.tab.id, source.id, space.id, next, nil, nil)
            ?? false
        }, until: { !isMoved || window.store.session.page(forTabID: place.tab.id) != nil })
      return isMoved
    }

    /// Pinned tabs and the others are two lists, and a tab stays in its own.
    private func nextTab(after index: Int?, for tab: BrowserTab, in space: BrowserSpace) -> UUID? {
      guard let index, index >= 0 else { return nil }
      let others = space.tabs.filter {
        $0.id != tab.id && $0.isPinned == tab.isPinned && $0.folderID == nil
      }
      return others.indices.contains(index) ? others[index].id : nil
    }

    func closeTab(_ request: AgentRequest) async throws -> JSONValue {
      let place = try freePlace(request)
      let (tab, window) = (place.tab.id, place.context)
      // A pinned tab stays in the list and only loses its page.
      try await close(
        [tab], by: { window.store.closeTab(tab) },
        until: {
          window.store.session.page(forTabID: tab) == nil || !window.engine.liveTabs.contains(tab)
        })
      return ["closed": .string(tab.uuidString)]
    }

    func closeWindow(_ request: AgentRequest) async throws -> JSONValue {
      let browser = try openBrowser()
      let window = try self.window(request.text("window") ?? "")
      let tabs = allTabs(of: window)
      try tabs.forEach(inUse.check)
      try await close(
        tabs, by: { browser.requestCloseWindow(window) },
        until: { browser.contexts[window.id] == nil })
      return ["closed": .string(window.id.uuidString)]
    }

    /// A page may ask whether to leave it.
    private func close(
      _ tabs: [UUID], by closing: () -> Void, until isDone: @MainActor () -> Bool
    ) async throws {
      try await inUse.whileClosing(tabs) {
        closing()
        let isClosed = try await AgentPatience.wait(.seconds(10)) {
          if isDone() { return true }
          for tab in tabs { try inUse.check(tab) }
          return false
        }
        guard isClosed else {
          throw AgentError(
            .timeout, "This is still open. A page waits for the user, or the user kept it.")
        }
      }
    }

    func focusWindow(_ request: AgentRequest) throws -> JSONValue {
      let window = try self.window(request.text("window") ?? "")
      try openBrowser().bringForward(window)
      return describe(window)
    }

    /// The tab of a request that changes the tab and not its page. It does not wait for a turn.
    private func freePlace(_ request: AgentRequest) throws -> AgentTabPlace {
      let place = try place(of: request.text("tab"))
      try inUse.check(place.tab.id)
      inUse.mark(place.tab.id, by: request.agent)
      return place
    }
  }
#endif
