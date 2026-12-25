// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import Foundation
  import ShaarAgentProtocol

  // Favorites and Spaces. Nobody is shown what an agent changes here.
  extension AgentTabs {
    func addFavorite(_ request: AgentRequest) throws -> JSONValue {
      let place = try freePlaces(request)[0]
      guard let space = place.space else {
        throw AgentError(.invalidArgument, "This tab is a favorite already.")
      }
      let most = BrowserSession.maximumFavoritesPerProfile
      guard place.context.store.session.favorites(for: place.profileID).count < most else {
        throw AgentError(
          .unsupported, "This profile has \(most) favorites, and more do not fit. Remove one first."
        )
      }
      guard NavigationInput.isWebURL(place.tab.url) else {
        throw AgentError(.unsupported, "Only a page of the web can be a favorite.")
      }
      try organize(in: place.context) { session in
        session.changeBehind { $0.promoteTabToFavorite(place.tab.id, in: space.id) } != nil
      }
      return try describe(self.place(of: place.tab.id))
    }

    /// An open page of it stays as a usual tab. If there is none, the answer still has the address.
    func removeFavorite(_ request: AgentRequest) throws -> JSONValue {
      let favorite = try favorite(of: request)
      try organize { session in
        session.changeBehind { $0.removeFavorite(favorite.id, disposition: .preserveAsTab) }
      }
      return ["removed": describe(favorite)]
    }

    func moveFavorite(_ request: AgentRequest) throws -> JSONValue {
      let favorite = try favorite(of: request)
      try organize { session in
        let others = session.favorites(for: favorite.profileID).map(\.id)
          .filter { $0 != favorite.id }
        session.moveFavorite(
          favorite.id, in: favorite.profileID, before: Self.item(at: request, in: others))
        return true
      }
      let favorites = try openBrowser().workspace.workspace.catalog.favorites
      return .array(favorites.filter { $0.profileID == favorite.profileID }.map(describe))
    }

    /// The one that comes after the new place. None at the end.
    private static func item(at request: AgentRequest, in others: [UUID]) -> UUID? {
      guard let index = request.number("index"), others.indices.contains(index) else { return nil }
      return others[index]
    }

    private func favorite(of request: AgentRequest) throws -> BrowserFavorite {
      try only(
        openBrowser().workspace.workspace.catalog.favorites,
        named: request.text("favorite") ?? "", id: \.id, name: \.title, orElse: .invalidArgument,
        "a favorite. See shaar profiles")
    }

    // MARK: - Spaces

    func createSpace(_ request: AgentRequest) throws -> JSONValue {
      let look = try SpaceLook(request)
      let front = try frontWindow()?.store.session.selectedSpace.profileID
      guard let profile = try request.text("profile").map({ try self.profile($0).id }) ?? front
      else { throw AgentError(.invalidArgument, "Name the profile. See shaar profiles.") }
      return try describe(addSpace(named: request.text("name") ?? "", to: profile, look))
    }

    /// A new profile has no Space yet. Its first one gets the name of the profile.
    func firstSpace(of profile: BrowserProfile?) throws -> BrowserSpace {
      guard let profile else {
        throw AgentError(.invalidArgument, "Name the profile. See shaar profiles.")
      }
      return try addSpace(named: profile.name, to: profile.id, SpaceLook())
    }

    private func addSpace(
      named name: String, to profile: UUID, _ look: SpaceLook
    ) throws -> BrowserSpace {
      var id: UUID?
      try organize { session in
        id = session.changeBehind {
          $0.addSpace(name: name, sharingProfile: profile, tint: look.tint, customRGB: look.color)
        }
        guard let id else { return false }
        return look.symbol.map { session.updateSpaceSymbol(id, symbol: $0) } ?? true
      }
      return try space(id?.uuidString ?? "")
    }

    func changeSpace(_ request: AgentRequest) async throws -> JSONValue {
      let (space, look) = (try space(request.text("space") ?? ""), try SpaceLook(request))
      let profile = try request.text("profile").map(self.profile)
      // First, because a page can stop it, and then nothing else has changed.
      if let profile, profile.id != space.profileID {
        try await assign(space, to: profile, for: request)
      }
      try organize { session in
        guard
          session.updateSpace(
            space.id, name: request.text("name") ?? space.name, tint: look.tint ?? space.tint,
            customRGB: look.isColored ? look.color : space.customRGB)
        else { return false }
        if let symbol = look.symbol { session.updateSpaceSymbol(space.id, symbol: symbol) }
        guard request.number("index") != nil else { return true }
        let others = session.spaces.map(\.id).filter { $0 != space.id }
        session.moveSpace(space.id, before: Self.item(at: request, in: others))
        return true
      }
      return try describe(self.space(space.id.uuidString))
    }

    /// Every open page of the Space loads again in the other profile, so each may ask first.
    private func assign(
      _ space: BrowserSpace, to profile: BrowserProfile, for request: AgentRequest
    ) async throws {
      let workspace = try openBrowser().workspace
      let tabs = try pagesThatGo(with: space)
      try take(tabs, for: request)
      try await close(
        tabs, by: { _ = try? workspace.setSpaceProfile(space.id, to: profile.id) },
        until: {
          workspace.workspace.catalog.spaces.first { $0.id == space.id }?.profileID == profile.id
        })
    }

    /// The tabs go with it, and the answer lists them.
    func deleteSpace(_ request: AgentRequest) async throws -> JSONValue {
      let space = try space(request.text("space") ?? "")
      let workspace = try openBrowser().workspace
      guard workspace.workspace.catalog.spaces.count > 1 else {
        throw AgentError(.unsupported, "The last space cannot be deleted.")
      }
      let (pages, lost) = (try pagesThatGo(with: space), try addresses(in: space))
      try take(pages, for: request)
      try await close(
        pages, by: { workspace.removeSpace(space.id) },
        until: { !workspace.workspace.catalog.spaces.contains { $0.id == space.id } })
      return ["deleted": .string(space.id.uuidString), "tabs": .array(lost)]
    }

    private func pagesThatGo(with space: BrowserSpace) throws -> [UUID] {
      try openWindows().flatMap { $0.store.session.pagesThatGo(withSpace: space.id) }
    }

    /// In all windows. A pinned tab is in each of them and is named once.
    private func addresses(in space: BrowserSpace) throws -> [JSONValue] {
      let spaces = try openWindows().flatMap(\.store.session.spaces).filter { $0.id == space.id }
      return spaces.enumerated().flatMap { window, space in
        space.tabs.filter { window == 0 || !$0.isPinned }
          .map { ["title": .string($0.title), "url": .string($0.url.absoluteString)] }
      }
    }

    private func space(_ name: String) throws -> BrowserSpace {
      try space(name, in: openBrowser().workspace.workspace.catalog.spaces)
    }
  }

  /// What an agent says about the look of a Space.
  private struct SpaceLook {
    var tint: SpaceTint?
    var color: SpaceRGBColor?
    var symbol: String?
    var isColored: Bool { tint != nil || color != nil }

    init() {}

    @MainActor
    init(_ request: AgentRequest) throws {
      if let name = request.text("color") {
        tint = SpaceTint(rawValue: name.lowercased())
        color = tint == nil ? SpaceRGBColor(hex: name) : nil
        guard isColored else {
          let tints = SpaceTint.allCases.map(\.rawValue).joined(separator: ", ")
          throw AgentError(.invalidArgument, "A color is one of \(tints), or such as #4A90D9.")
        }
      }
      symbol = request.text("symbol")
      if let symbol, !SymbolCatalog.isAvailable(symbol), symbol.count != 1 {
        throw AgentError(
          .invalidArgument, "'\(symbol)' is neither an SF Symbol, such as briefcase, nor an emoji.")
      }
    }
  }
#endif
