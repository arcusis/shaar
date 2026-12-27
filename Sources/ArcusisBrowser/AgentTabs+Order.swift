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
      let tabs = places.map(\.tab.id)
      _ = try groups(of: tabs, goingTo: destination)
      do {
        if let window { try await bring(places, to: window, space: destination.space) }
        try move(tabs, to: destination)
      } catch {
        let arrived = places.filter {
          $0.context !== window && window?.store.session.page(forTabID: $0.tab.id) != nil
        }
        throw AgentError(error).naming(arrived.map(\.tab.id), "In that window now:")
      }
      guard places.count == 1 else { return ["moved": .int(Int64(places.count))] }
      return try describe(place(of: places[0].tab.id))
    }

    /// The tabs by window, because each has its own. Fails if one of them cannot go there. The
    /// Spaces and folders are the same in every window.
    private func groups(
      of tabs: [UUID], goingTo destination: TabDestination
    ) throws -> [(window: NativeBrowserContext, tabs: [UUID])] {
      let places = try tabs.map(place)
      let groups = try openWindows().map { window in
        (window: window, tabs: places.filter { $0.context === window }.map(\.tab.id))
      }.filter { !$0.tabs.isEmpty }
      for group in groups {
        try checkShowsNoQuestion(group.window)
        var draft = group.window.store.session
        guard draft.moveTabs(group.tabs, to: destination) else {
          throw AgentError(.unsupported, "One of these tabs cannot go there.")
        }
      }
      return groups
    }

    /// One change for each window, after a look at all of them.
    private func move(_ tabs: [UUID], to destination: TabDestination) throws {
      for group in try groups(of: tabs, goingTo: destination) {
        guard group.window.store.organize({ $0.moveTabs(group.tabs, to: destination) }) else {
          throw AgentError(.internalError, "Not every tab was moved. List the tabs again.")
        }
      }
    }

    /// One after the other, because the page of each tab has to end first and may ask.
    private func bring(
      _ places: [AgentTabPlace], to window: NativeBrowserContext, space: UUID?
    ) async throws {
      let guests = places.filter { $0.context !== window }
      guard !guests.contains(where: \.tab.isPinned) else {
        throw AgentError(
          .unsupported, "A pinned tab stays in its window. It can only change space.")
      }
      try checkShowsNoQuestion(window)
      for place in guests { try await bring(place, to: window, space: space) }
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
      do {
        try await close(
          tabs,
          by: {
            for window in Dictionary(grouping: places, by: \.context.id).values {
              window[0].context.store.closeTabs(window.map(\.tab))
            }
          }, until: { places.allSatisfy(isClosed) })
      } catch {
        throw AgentError(error).naming(
          places.filter { !isClosed($0) }.map(\.tab.id), "Still open:")
      }
      return ["closed": tabs.count == 1 ? .string(tabs[0].uuidString) : .int(Int64(tabs.count))]
    }

    /// A pinned tab stays in the list and only loses its page.
    private func isClosed(_ place: AgentTabPlace) -> Bool {
      place.context.store.session.page(forTabID: place.tab.id) == nil
        || !place.context.engine.liveTabs.contains(place.tab.id)
    }

    // MARK: - Folders

    func createFolder(_ request: AgentRequest) throws -> JSONValue {
      let (space, parent) = try folderDestination(request, from: nil)
      let pinned = parent?.isPinned ?? request.isSet("pinned")
      var id: UUID?
      try organize {
        id = $0.addFolder(
          name: request.text("name") ?? "", in: space.id,
          section: pinned ? .pinned : .today, parentID: parent?.id)
        return id != nil
      }
      return try folderResult(id, in: space.id)
    }

    private func folderDestination(_ request: AgentRequest, from source: BrowserSpace?) throws
      -> (BrowserSpace, BrowserFolder?)
    {
      let profile = try request.text("profile").map(self.profile)?.id ?? source?.profileID
      let spaces = try openBrowser().workspace.workspace.catalog.spaces.filter {
        profile == nil || $0.profileID == profile
      }
      let space = try request.text("space").map { try self.space($0, in: spaces) }
      guard let name = request.text("parentFolder"), !name.isEmpty else {
        return try (space ?? source ?? placeForNewTab(request).1, nil)
      }
      let (parent, home) = try folder(name, in: space.map { [$0] } ?? spaces)
      if let pinned = request.params["pinned"]?.boolValue, parent.isPinned != pinned {
        throw AgentError(.invalidArgument, "A folder must match its parent's pinned state.")
      }
      return (home, parent)
    }

    private func folderResult(_ id: UUID?, in space: UUID) throws -> JSONValue {
      guard let id,
        let home = try openBrowser().workspace.workspace.catalog.spaces.first(where: {
          $0.id == space
        }),
        let folder = home.folders.first(where: { $0.id == id })
      else { throw AgentError(.internalError, "The folder change could not be saved.") }
      var result: [String: JSONValue] = [
        "id": .string(id.uuidString), "space": .string(space.uuidString),
      ]
      result["parentFolder"] = folder.parentID.map { .string($0.uuidString) }
      if folder.isPinned { result["isPinned"] = true }
      return .object(result)
    }

    func moveFolder(_ request: AgentRequest) throws -> JSONValue {
      let (folder, source) = try anyFolder(request.text("folder") ?? "")
      let (home, parent) = try folderDestination(request, from: source)
      guard !home.folderPath(to: parent?.id).contains(where: { $0.id == folder.id }) else {
        throw AgentError(
          .invalidArgument, "A folder cannot contain itself or one of its ancestors.")
      }
      let pinned = parent?.isPinned ?? request.params["pinned"]?.boolValue ?? folder.isPinned
      if source.id == home.id, folder.parentID == parent?.id, pinned == folder.isPinned {
        return try folderResult(folder.id, in: home.id)
      }
      // Shared pins follow the catalog. Ordinary tabs belong to individual windows, so
      // remember their folders before broadcasting the new tree to the other windows.
      let children = Dictionary(grouping: source.folders, by: \.parentID)
      var tree = Set<UUID>()
      var remaining = [folder.id]
      while let next = remaining.popLast(), tree.insert(next).inserted {
        remaining.append(contentsOf: children[next, default: []].map(\.id))
      }
      var local: [(window: NativeBrowserContext, tabs: [BrowserTab])] = []
      func moveTree(_ session: inout BrowserSession) -> Bool {
        session.changeBehind {
          $0.moveFolder(
            folder.id, from: source.id, to: home.id, parentID: parent?.id, pinned: pinned)
        }
      }
      for window in try openWindows() {
        var draft = window.store.session
        let members =
          draft.spaces.first { $0.id == source.id }?.tabs.filter {
            $0.folderID.map(tree.contains) == true
          } ?? []
        guard !members.isEmpty else { continue }
        try checkShowsNoQuestion(window)
        for member in members { try inUse.check(member.id) }
        guard moveTree(&draft) else {
          throw AgentError(.unsupported, "A tab in this folder cannot move there.")
        }
        local.append((window, members))
      }
      try organize(in: local.first?.window, moveTree)
      if source.id != home.id || folder.isPinned != pinned {
        for (window, members) in local.dropFirst() where !folder.isPinned || !pinned {
          let grouped = Dictionary(grouping: members, by: \.folderID)
          try organize(in: window) { session in
            session.changeBehind { draft in
              grouped.allSatisfy { id, tabs in
                guard let id else { return false }
                return draft.moveTabs(
                  tabs.map(\.id), to: TabDestination(space: home.id, folder: .inside(id)))
              }
            }
          }
        }
      }
      return try folderResult(folder.id, in: home.id)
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
    func organize(
      in window: NativeBrowserContext? = nil, _ change: (inout BrowserSession) -> Bool
    ) throws {
      if let window { try checkShowsNoQuestion(window) }
      let windows = try [window, frontWindow()].compactMap(\.self) + openWindows()
      guard let window = windows.first(where: { $0.store.sheet == nil }) else {
        throw AgentError(
          .unsupported, "No window can be changed now. Each shows a question, or none is open.")
      }
      guard window.store.organize(change) else {
        throw AgentError(.invalidArgument, "This change is not possible. A name must not be empty.")
      }
    }
  }

  extension AgentError {
    /// For a change that stopped in the middle. An agent has to know how far it came.
    fileprivate func naming(_ tabs: [UUID], _ what: String) -> AgentError {
      if tabs.isEmpty { return self }
      let names = tabs.map(\.uuidString).joined(separator: ", ")
      return AgentError(code, "\(message) \(what) \(names).")
    }
  }
#endif
