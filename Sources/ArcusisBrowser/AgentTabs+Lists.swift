// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import Foundation
  import ShaarAgentProtocol

  // What there is.
  extension AgentTabs {
    func profiles() throws -> JSONValue {
      let catalog = try openBrowser().workspace.workspace.catalog
      return .array(
        catalog.profiles.map { profile in
          let spaces = catalog.spaces.filter { $0.profileID == profile.id }
          let favorites = catalog.favorites.filter { $0.profileID == profile.id }
          var facts: [String: JSONValue] = [
            "id": .string(profile.id.uuidString), "name": .string(profile.name),
            "spaces": .array(spaces.map(describe)),
          ]
          if !favorites.isEmpty { facts["favorites"] = .array(favorites.map(describe)) }
          return .object(facts)
        })
    }

    func describe(_ favorite: BrowserFavorite) -> JSONValue {
      [
        "id": .string(favorite.id.uuidString), "title": .string(favorite.title),
        "url": .string(favorite.originalURL.absoluteString),
      ]
    }

    func describe(_ space: BrowserSpace) -> JSONValue {
      var facts: [String: JSONValue] = [
        "id": .string(space.id.uuidString), "name": .string(space.name),
        "color": .string(space.customRGB?.hex ?? space.tint.rawValue),
        "symbol": .string(space.symbol),
      ]
      let spaces = (try? openBrowser())?.workspace.workspace.catalog.spaces
      facts["index"] = spaces?.firstIndex { $0.id == space.id }.map { .int(Int64($0)) }
      if !space.folders.isEmpty { facts["folders"] = .array(space.folders.map(describe)) }
      return .object(facts)
    }

    private func describe(_ folder: BrowserFolder) -> JSONValue {
      var facts: [String: JSONValue] = [
        "id": .string(folder.id.uuidString), "name": .string(folder.name),
      ]
      if folder.isPinned { facts["isPinned"] = true }
      facts["folder"] = folder.parentID.map { .string($0.uuidString) }
      facts["parentFolder"] = facts["folder"]
      return .object(facts)
    }

    func windows(_ request: AgentRequest) throws -> JSONValue {
      let profile = try request.text("profile").map(self.profile)
      return .array(
        try openWindows()
          .filter { profile == nil || $0.store.session.selectedSpace.profileID == profile?.id }
          .map(describe))
    }

    /// Every tab, also those that were not opened yet since Shaar started. A favorite counts once
    /// it is open.
    func tabs(_ request: AgentRequest) throws -> JSONValue {
      let profile = try request.text("profile").map(self.profile)
      let windows = try request.text("window").map { [try self.window($0)] } ?? openWindows()
      let places = windows.flatMap(places).filter { profile == nil || $0.profileID == profile?.id }
      return .array(places.map(describe))
    }

    private func places(in context: NativeBrowserContext) -> [AgentTabPlace] {
      let session = context.store.session
      let tabs = session.spaces.flatMap { space in
        space.orderedTabs.map {
          AgentTabPlace(context: context, tab: $0, profileID: space.profileID, space: space)
        }
      }
      let favorites = session.favoritePages.filter { context.engine.liveTabs.contains($0.tab.id) }
        .compactMap { page in
          session.profileID(forTabID: page.tab.id).map {
            AgentTabPlace(context: context, tab: page.tab, profileID: $0, space: nil)
          }
        }
      return favorites + tabs
    }

    func describe(_ context: NativeBrowserContext) -> JSONValue {
      let session = context.store.session
      return [
        "id": .string(context.id.uuidString),
        "title": .string(session.selectedPage?.tab.title ?? ""),
        "profile": .string(session.selectedSpace.profileID.uuidString),
        "space": .string(session.selectedSpaceID.uuidString),
        "tabs": .int(Int64(session.spaces.reduce(0) { $0 + $1.tabs.count })),
        "isFront": .bool((try? frontWindow())?.id == context.id),
      ]
    }

    func describe(_ place: AgentTabPlace) -> JSONValue {
      let id = place.tab.id
      var facts: [String: JSONValue] = [
        "id": .string(id.uuidString), "title": .string(place.tab.title),
        "url": .string(place.tab.url.absoluteString),
        "window": .string(place.context.id.uuidString),
        "profile": .string(place.profileID.uuidString),
        "isSelected": .bool(place.context.store.session.selectedPage?.tab.id == id),
        "isLoading": .bool(place.context.engine.pages[id]?.loading == true),
      ]
      facts["name"] = place.tab.givenName.map(JSONValue.string)
      facts["space"] = place.space.map { .string($0.id.uuidString) }
      if place.space == nil { facts["isFavorite"] = true }
      facts["folder"] = place.tab.folderID.map { .string($0.uuidString) }
      if place.tab.isPinned { facts["isPinned"] = true }
      if place.usesWebKit { facts["engine"] = "webkit" }
      if place.hasCrashed { facts["hasCrashed"] = true }
      if inUse.stopped.contains(id) { facts["isTakenBack"] = true }
      facts["agent"] = inUse.names[id].map(JSONValue.string)
      return .object(facts)
    }

    func downloads(_ request: AgentRequest) throws -> JSONValue {
      let browser = try openBrowser()
      let profiles =
        try request.text("profile").map { [try self.profile($0)] }
        ?? browser.workspace.workspace.catalog.profiles
      let known = try profiles.flatMap { profile in
        // Every window hears of the downloads of every profile it uses.
        try openWindows().map { $0.engine.downloads.items(in: profile.id) }
          .max { $0.count < $1.count } ?? []
      }
      let last = known.sorted { $0.startTime > $1.startTime }
        .prefix(max(request.number("limit") ?? 20, 0))
      return .array(last.map(Self.describe))
    }

    private static func describe(_ download: BrowserDownload) -> JSONValue {
      var facts: [String: JSONValue] = [
        "id": .string(download.id), "name": .string(download.filename),
        "from": .string(download.source), "profile": .string(download.profileID.uuidString),
        "state": .string(download.paused ? "paused" : download.state.rawValue),
        "received": .int(download.receivedBytes),
      ]
      facts["path"] = download.fileURL.map { .string($0.path(percentEncoded: false)) }
      facts["size"] = download.totalBytes.map(JSONValue.int)
      return .object(facts)
    }
  }
#endif
