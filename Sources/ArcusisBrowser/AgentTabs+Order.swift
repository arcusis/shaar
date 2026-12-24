// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import Foundation
  import ShaarAgentProtocol

  // Keeps tabs in order: moves one or many at once, and makes folders for them.
  extension AgentTabs {
    func moveTabs(_ request: AgentRequest) async throws -> JSONValue {
      let places = try freePlaces(request)
      let profile = places[0].profileID
      guard places.allSatisfy({ $0.space != nil }) else {
        throw AgentError(.unsupported, "A favorite stays in its profile and cannot be moved.")
      }
      guard places.allSatisfy({ $0.profileID == profile }) else {
        throw AgentError(
          .invalidArgument, "These tabs belong to several profiles. Move those of one at a time.")
      }
      let window = try request.text("window").map(self.window)
      let destination = try destination(
        of: request, for: profile, in: (window ?? places[0].context).store.session)
      if let window {
        let others = places.filter { $0.context !== window }
        guard !others.contains(where: \.tab.isPinned) else {
          throw AgentError(
            .unsupported, "A pinned tab stays in its window. It can only change space.")
        }
        for place in others { try await bring(place, to: window, space: destination.space) }
      }
      try move(places.map(\.tab.id), to: destination)
      guard places.count == 1 else { return ["moved": .int(Int64(places.count))] }
      return try describe(place(of: places[0].tab.id))
    }

    /// Each window has its own tabs, and one change for all that are in it.
    private func move(_ tabs: [UUID], to destination: TabDestination) throws {
      let places = try tabs.map(place)
      for window in try openWindows() {
        let group = places.filter { $0.context === window }.map(\.tab.id)
        if group.isEmpty { continue }
        try checkShowsNoQuestion(window)
        guard window.store.organize({ $0.moveTabs(group, to: destination) }) else {
          throw AgentError(.unsupported, "One of these tabs cannot go there.")
        }
      }
    }

    private func bring(
      _ place: AgentTabPlace, to window: NativeBrowserContext, space: UUID?
    ) async throws {
      guard let source = place.space else { return }
      let tab = place.tab.id
      var isMoved = false
      try await close(
        [tab],
        by: {
          isMoved =
            window.store.onTransferTabFromAnotherWindow?(
              place.context.store.dragSessionID, tab, source.id, space ?? source.id, nil, nil, nil)
            ?? false
        }, until: { !isMoved || window.store.session.page(forTabID: tab) != nil })
      guard isMoved else {
        throw AgentError(.unsupported, "Tab \(tab) cannot move to this window.")
      }
    }

    private func destination(
      of request: AgentRequest, for profile: UUID, in session: BrowserSession
    ) throws -> TabDestination {
      let spaces = session.spaces.filter { $0.profileID == profile }
      let space = try request.text("space").map { try self.space($0, in: spaces) }
      var destination = TabDestination(
        space: space?.id, isPinned: request.params["pinned"]?.boolValue,
        index: request.number("index"))
      guard let name = request.text("folder") else { return destination }
      if name.isEmpty {
        destination.folder = .outside
        return destination
      }
      let (folder, home) = try self.folder(name, in: space.map { [$0] } ?? spaces)
      guard destination.isPinned == nil || destination.isPinned == folder.isPinned else {
        let place = folder.isPinned ? "among" : "not among"
        throw AgentError(.invalidArgument, "This folder is \(place) the pinned tabs.")
      }
      (destination.space, destination.folder) = (home.id, .inside(folder.id))
      return destination
    }

    func closeTabs(_ request: AgentRequest) async throws -> JSONValue {
      let places = try freePlaces(request)
      let tabs = places.map(\.tab.id)
      try await close(
        tabs,
        by: {
          for window in Dictionary(grouping: places, by: \.context.id).values {
            window[0].context.store.closeTabs(window.map(\.tab))
          }
        }, until: { places.allSatisfy(isClosed) })
      return ["closed": tabs.count == 1 ? .string(tabs[0].uuidString) : .int(Int64(tabs.count))]
    }

    /// A pinned tab stays in the list and only loses its page.
    private func isClosed(_ place: AgentTabPlace) -> Bool {
      place.context.store.session.page(forTabID: place.tab.id) == nil
        || !place.context.engine.liveTabs.contains(place.tab.id)
    }

    // MARK: - Folders

    func createFolder(_ request: AgentRequest) throws -> JSONValue {
      let space = try placeForNewTab(request).1
      var id: UUID?
      try organize {
        id = $0.addFolder(
          name: request.text("name") ?? "", in: space.id,
          section: request.isSet("pinned") ? .pinned : .today)
        return id != nil
      }
      return ["id": .string(id?.uuidString ?? ""), "space": .string(space.id.uuidString)]
    }

    func renameFolder(_ request: AgentRequest) throws -> JSONValue {
      let (folder, space) = try anyFolder(request.text("folder") ?? "")
      let name = request.text("name") ?? ""
      try organize { $0.renameFolder(folder.id, in: space.id, name: name) }
      return ["id": .string(folder.id.uuidString), "name": .string(name)]
    }

    /// The tabs in it stay, and the answer names them.
    func deleteFolder(_ request: AgentRequest) throws -> JSONValue {
      let (folder, space) = try anyFolder(request.text("folder") ?? "")
      let tabs = try openWindows().flatMap { $0.store.session.spaces.flatMap(\.tabs) }
        .filter { $0.folderID == folder.id }
      try organize { $0.removeFolder(folder.id, in: space.id) }
      return [
        "deleted": .string(folder.id.uuidString),
        "tabs": .array(tabs.map { .string($0.id.uuidString) }),
      ]
    }

    private func anyFolder(_ name: String) throws -> (BrowserFolder, BrowserSpace) {
      try folder(name, in: openBrowser().workspace.workspace.catalog.spaces)
    }

    /// Spaces and folders are the same in every window, so any window without a question does.
    private func organize(_ change: (inout BrowserSession) -> Bool) throws {
      let windows = try [frontWindow()].compactMap(\.self) + openWindows()
      guard let window = windows.first(where: { $0.store.sheet == nil }) else {
        throw AgentError(
          .unsupported, "No window can be changed now. Each shows a question, or none is open.")
      }
      guard window.store.organize(change) else {
        throw AgentError(.invalidArgument, "This change is not possible. A name must not be empty.")
      }
    }
  }
#endif
