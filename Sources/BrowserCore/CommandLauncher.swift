// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A host menu command the launcher offers as an Action.
public struct LauncherCommand: Equatable, Sendable {
  public let id: String
  public let title: String
  public let detail: String
  public let symbol: String

  public init(id: String, title: String, detail: String, symbol: String) {
    self.id = id
    self.title = title
    self.detail = detail
    self.symbol = symbol
  }

  /// The same command under the title its menu item shows right now.
  public func retitled(_ title: String) -> LauncherCommand {
    LauncherCommand(id: id, title: title, detail: detail, symbol: symbol)
  }

  /// Actions match on word prefixes so short queries do not list every command.
  public func matches(_ query: String) -> Bool {
    guard !query.isEmpty else { return true }
    let title = title.lowercased()
    let query = query.lowercased()
    return title.hasPrefix(query)
      || title.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        .contains { $0.hasPrefix(query) }
  }
}

/// Spotlight-style chips that narrow the launcher to one kind of result.
public enum CommandFilter: String, CaseIterable, Identifiable, Sendable {
  case tabs, history, bookmarks, actions

  public var id: String { rawValue }
  public var title: String { BrowserLocalization.string(rawValue.capitalized) }

  public var symbol: String {
    switch self {
    case .tabs: "rectangle.on.rectangle"
    case .history: "clock"
    case .bookmarks: "star"
    case .actions: "command"
    }
  }

  /// Cycles through no filter and every chip, in chip order.
  public static func cycled(from current: CommandFilter?, by offset: Int) -> CommandFilter? {
    let order: [CommandFilter?] = [nil] + allCases
    let index = order.firstIndex(of: current) ?? 0
    let next = (index + offset % order.count + order.count) % order.count
    return order[next]
  }
}

public struct CommandSection: Identifiable, Equatable, Sendable {
  public let id: String
  /// Empty titles render without a header.
  public let title: String
  public let results: [CommandResult]

  public init(id: String, title: String, results: [CommandResult]) {
    self.id = id
    self.title = title
    self.results = results
  }
}

/// The selected launcher row, kept by identity so results that change underneath it cannot move
/// Enter onto a different row. `index` is where the row was last seen, used to clamp when the
/// row disappears.
public struct CommandSelection: Equatable, Sendable {
  public var id: CommandAction?
  public var index: Int

  public init(id: CommandAction? = nil, index: Int = 0) {
    self.id = id
    self.index = index
  }

  /// Selects the row at `index`, clamped to the results.
  public init(index: Int, in results: [CommandResult]) {
    let clamped = Self.clamp(index, count: results.count)
    self.init(id: results.indices.contains(clamped) ? results[clamped].id : nil, index: clamped)
  }

  /// Where the selected row is now, or the nearest row when it is gone.
  public func index(in results: [CommandResult]) -> Int {
    if let id, let found = results.firstIndex(where: { $0.id == id }) { return found }
    return Self.clamp(index, count: results.count)
  }

  /// The clamped position is useful for the next arrow key, but a replacement row
  /// must not inherit Return from a row the user explicitly selected.
  public func selectedIndex(in results: [CommandResult]) -> Int? {
    if let id { return results.firstIndex { $0.id == id } }
    return results.isEmpty ? nil : Self.clamp(index, count: results.count)
  }

  private static func clamp(_ index: Int, count: Int) -> Int {
    min(max(index, 0), max(count - 1, 0))
  }
}

extension Array where Element == CommandSection {
  public var results: [CommandResult] { flatMap(\.results) }
  public var headerCount: Int { count(where: { !$0.title.isEmpty }) }
}

public struct CommandSources: Equatable, Sendable {
  public var bookmarks: [BrowserBookmark]
  public var history: [BrowserHistoryEntry]
  public var commands: [LauncherCommand]
  public var searchEngine: BrowserSearchEngine
  public var providerSearch: CommandSearchProvider?
  public var localServers: [LocalhostServer]

  public init(
    bookmarks: [BrowserBookmark] = [], history: [BrowserHistoryEntry] = [],
    commands: [LauncherCommand] = [], searchEngine: BrowserSearchEngine = .google,
    providerSearch: CommandSearchProvider? = nil, localServers: [LocalhostServer] = []
  ) {
    self.bookmarks = bookmarks
    self.history = history
    self.commands = commands
    self.searchEngine = searchEngine
    self.providerSearch = providerSearch
    self.localServers = localServers
  }
}

/// Groups launcher results into sections: suggestions when empty, ranked hits when typing,
/// and one kind of result when a chip is selected.
public enum CommandLauncher {
  static let suggestedTabLimit = 6
  static let suggestedFavoriteLimit = 6
  static let suggestedPinnedLimit = 6
  static let suggestedClosedLimit = 3
  static let mostVisitedLimit = 4
  static let searchActionLimit = 3
  static let filteredLimit = 20

  public static func sections(
    for query: String, filter: CommandFilter?, in session: BrowserSession,
    sources: CommandSources = CommandSources()
  ) -> [CommandSection] {
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let sections: [CommandSection]
    switch filter {
    case nil where query.isEmpty: sections = suggestions(in: session, sources: sources)
    case nil: sections = searchSections(for: query, in: session, sources: sources)
    case .tabs: sections = tabSections(for: query, in: session)
    case .history: sections = [historySection(for: query, in: session, sources: sources)]
    case .bookmarks: sections = [bookmarkSection(for: query, in: session, sources: sources)]
    case .actions: sections = [actionSection(for: query, sources: sources, limit: nil)]
    }
    return sections.filter { !$0.results.isEmpty }
  }

  // MARK: Empty query

  static func suggestions(in session: BrowserSession, sources: CommandSources)
    -> [CommandSection]
  {
    let space = session.selectedSpace
    let tabs = space.orderedTabs
    let local = localSection(for: "", in: session, sources: sources, limit: suggestedTabLimit)
    let shown = Set(local.results.map(\.action))
    let openTabs = tabs.filter { !$0.isPinned }.prefix(suggestedTabLimit).map {
      CommandResult.tab($0, space: space.id, subtitle: CommandText.domain(of: $0.url))
    }
    let favorites = favoriteResults(matching: "", in: session).prefix(suggestedFavoriteLimit)
    let pinned = tabs.filter(\.isPinned).prefix(suggestedPinnedLimit).map {
      CommandResult.tab($0, space: space.id, subtitle: CommandText.domain(of: $0.url))
    }
    let closed = session.recentlyClosedTabs(in: space.id).prefix(suggestedClosedLimit).map {
      CommandResult.reopen($0, subtitle: CommandText.domain(of: $0.tab.url))
    }
    return [
      CommandSection(
        id: "open-tabs", title: BrowserLocalization.string("Open Tabs"),
        results: openTabs.filter { !shown.contains($0.action) }),
      local,
      CommandSection(
        id: "favorites", title: BrowserLocalization.string("Favorites & Pinned"),
        results: (Array(favorites) + pinned).filter { !shown.contains($0.action) }),
      CommandSection(
        id: "recently-closed", title: BrowserLocalization.string("Recently Closed"),
        results: Array(closed)),
      CommandSection(
        id: "most-visited", title: BrowserLocalization.string("Most Visited"),
        results: mostVisited(in: session, history: sources.history).filter { !local.includes($0) }),
    ]
  }

  /// Frequently visited pages that are not already open in this Space. One pass keeps the top
  /// few, and only entries that would make the cut have their address parsed.
  static func mostVisited(in session: BrowserSession, history: [BrowserHistoryEntry])
    -> [CommandResult]
  {
    let profileID = session.selectedSpace.profileID
    let favoriteIDs = Set(session.favorites(for: profileID).map(\.id))
    let open = openPageKeys(in: session, favoriteIDs: favoriteIDs)
    var top = TopRanked<BrowserHistoryEntry>(limit: mostVisitedLimit) {
      ($0.visitCount, $0.lastVisit) > ($1.visitCount, $1.lastVisit)
    }
    for entry in history
    where entry.profileID == profileID {
      guard top.admits(entry), !open.contains(CommandText.pageKey(entry.address)),
        entry.destination != nil
      else { continue }
      top.insert(entry)
    }
    return top.items.map {
      CommandResult.history($0, subtitle: CommandText.domain(of: $0.destination))
    }
  }

  /// Builds the set without allocating intermediate URL and key arrays.
  static func openPageKeys(in session: BrowserSession) -> Set<String> {
    let profileID = session.selectedSpace.profileID
    let favoriteIDs = Set(session.favorites.lazy.filter { $0.profileID == profileID }.map(\.id))
    return openPageKeys(in: session, favoriteIDs: favoriteIDs)
  }

  static func openPageKeys(in session: BrowserSession, favoriteIDs: Set<UUID>) -> Set<String> {
    var keys: Set<String> = []
    keys.reserveCapacity(session.selectedSpace.tabs.count + session.favoritePages.count)
    for tab in session.selectedSpace.tabs {
      keys.insert(CommandText.pageKey(tab.url.absoluteString))
    }
    for page in session.favoritePages where favoriteIDs.contains(page.favoriteID) {
      keys.insert(CommandText.pageKey(page.tab.url.absoluteString))
    }
    return keys
  }

  // MARK: Typed query

  /// Plain text defaults to web search. Typed addresses default to opening the address.
  static func searchSections(
    for query: String, in session: BrowserSession, sources: CommandSources
  ) -> [CommandSection] {
    let actions = actionSection(for: query, sources: sources, limit: searchActionLimit)
    let budget = CommandSearch.resultLimit - actions.results.count
    let local = localSection(for: query, in: session, sources: sources, limit: budget - 1)
    let results = CommandSearch.results(
      for: query, in: session, bookmarks: sources.bookmarks, history: sources.history,
      searchEngine: sources.searchEngine,
      limit: budget - local.results.count
    ).filter { !local.includes($0) }
    let hits = CommandSection(id: "top-hits", title: "", results: results.filter { !$0.isOpen })
    let open = CommandSection(id: "open", title: "", results: results.filter(\.isOpen))
    if let port = Int(query), local.results.first?.localServer?.port == port {
      return [local, open, hits, actions]
    }
    if case .tab(_, let id) = results.first?.action, let tab = session.page(forTabID: id)?.tab {
      if query.hasPrefix(":"), let address = NavigationInput.address(for: query),
        CommandText.sameAddress(tab.url, address)
      {
        return [hits, local, actions]
      }
      if let port = Int(query), CommandText.developmentPort(of: tab.url) == port {
        return [hits, open, local, actions]
      }
    }
    return [open, local, hits, actions]
  }

  private static func localSection(
    for query: String, in session: BrowserSession, sources: CommandSources, limit: Int
  ) -> CommandSection {
    guard !sources.localServers.isEmpty else {
      return CommandSection(id: "local-servers", title: "", results: [])
    }
    let exact = Int(query)
    // A framework such as Next.js is also a plausible domain. Keep the navigation
    // row first for those queries while still matching the framework by name.
    let address =
      query.hasPrefix(":") || query.contains("://")
      ? NavigationInput.address(for: query) : nil
    var seen: Set<Int> = []
    let servers = sources.localServers.filter { server in
      guard seen.insert(server.port).inserted else { return false }
      if let address { return CommandText.sameAddress(server.url, address) }
      if server.port == exact { return true }
      return CommandText.matches(
        query,
        (
          "\(server.host):\(server.port)", server.framework ?? "", server.title ?? "",
          server.projectName ?? ""
        ))
    }.sorted { $0.port == exact && $1.port != exact }
    let profile = session.selectedSpace.profileID
    var targets: [Int: CommandAction] = [:]
    if !servers.isEmpty {
      let spaces = session.spaces.filter { $0.profileID == profile }.sorted {
        $0.id == session.selectedSpaceID && $1.id != session.selectedSpaceID
      }
      for space in spaces {
        for tab in space.orderedTabs {
          guard let port = LocalhostServer.port(of: tab.url), targets[port] == nil,
            address.map({ CommandText.sameAddress(tab.url, $0) }) ?? true
          else { continue }
          targets[port] = .tab(space: space.id, tab: tab.id)
        }
      }
      for favorite in session.favorites where favorite.profileID == profile {
        guard let page = session.favoritePage(for: favorite.id),
          let port = LocalhostServer.port(of: page.tab.url), targets[port] == nil,
          address.map({ CommandText.sameAddress(page.tab.url, $0) }) ?? true
        else { continue }
        targets[port] = .favorite(profile: profile, id: favorite.id)
      }
    }
    let rows = servers.prefix(limit).map { server in
      let endpoint = "\(server.host):\(server.port)"
      let subtitle = [endpoint, server.framework ?? server.runtime].compactMap { $0 }
        .joined(separator: " · ")
      let title = [
        server.title ?? server.projectName ?? BrowserLocalization.string("Local Server"),
        server.gitBranch,
      ].compactMap { $0 }.joined(separator: " · ")
      return CommandResult(
        title: title, subtitle: subtitle, symbol: "server.rack",
        action: targets[server.port] ?? .open(server.url), localServer: server)
    }
    return CommandSection(
      id: "local-servers", title: BrowserLocalization.string("Local Servers"), results: rows)
  }

  // MARK: Chips

  static func tabSections(for query: String, in session: BrowserSession) -> [CommandSection] {
    let orderedSpaces = session.spaces.sorted {
      $0.id == session.selectedSpaceID && $1.id != session.selectedSpaceID
    }
    var tabs: [CommandResult] = []
    for space in orderedSpaces where tabs.count < filteredLimit {
      let folders = Set(
        space.folders.filter { folderMatches($0, query: query, in: space) }.map(\.id))
      tabs += space.orderedTabs.firstMatches(filteredLimit - tabs.count) { tab in
        CommandText.matches(query, CommandFields.tab(tab))
          || tab.folderID.map(folders.contains) == true
      }.map { tab in
        CommandResult.tab(
          tab, space: space.id, subtitle: tabSubtitle(tab, in: space, session: session))
      }
    }
    let closed = session.recentlyClosedTabs(in: session.selectedSpaceID)
      .filter { CommandText.matches(query, CommandFields.closedTab($0)) }
      .prefix(filteredLimit)
      .map { CommandResult.reopen($0, subtitle: CommandText.domain(of: $0.tab.url)) }
    return [
      CommandSection(
        id: "tabs", title: BrowserLocalization.string("Open Tabs"),
        results: tabs),
      CommandSection(
        id: "favorites", title: BrowserLocalization.string("Favorites"),
        results: Array(favoriteResults(matching: query, in: session).prefix(filteredLimit))),
      CommandSection(
        id: "recently-closed", title: BrowserLocalization.string("Recently Closed"),
        results: Array(closed)),
    ]
  }

  static func historySection(
    for query: String, in session: BrowserSession, sources: CommandSources
  ) -> CommandSection {
    let profileID = session.selectedSpace.profileID
    let results = sources.history
      .firstMatches(filteredLimit) {
        $0.profileID == profileID && CommandText.matches(query, CommandFields.history($0))
          && $0.destination != nil
      }
      .map { CommandResult.history($0, subtitle: CommandText.domain(of: $0.destination)) }
    return CommandSection(
      id: "history", title: BrowserLocalization.string("History"), results: results)
  }

  static func bookmarkSection(
    for query: String, in session: BrowserSession, sources: CommandSources
  ) -> CommandSection {
    let profileID = session.selectedSpace.profileID
    let results = sources.bookmarks
      .firstMatches(filteredLimit) {
        $0.profileID == profileID && CommandText.matches(query, CommandFields.bookmark($0))
          && $0.destination != nil
      }
      .map { CommandResult.bookmark($0, subtitle: CommandText.domain(of: $0.destination)) }
    return CommandSection(
      id: "bookmarks", title: BrowserLocalization.string("Bookmarks"), results: results)
  }

  static func actionSection(for query: String, sources: CommandSources, limit: Int?)
    -> CommandSection
  {
    let providerSearches = CommandProviderSearch.results(
      for: query, provider: sources.providerSearch)
    let matching =
      providerSearches
      + sources.commands.filter { $0.matches(query) }
      .map(CommandResult.command)
    let limited = limit.map { Array(matching.prefix($0)) } ?? matching
    return CommandSection(
      id: "actions", title: BrowserLocalization.string("Actions"),
      results: limited)
  }

  // MARK: Shared helpers

  static func favoriteResults(matching query: String, in session: BrowserSession)
    -> [CommandResult]
  {
    let profileID = session.selectedSpace.profileID
    return session.favorites.compactMap { favorite in
      guard favorite.profileID == profileID else { return nil }
      let page = session.favoritePage(for: favorite.id)
      guard CommandText.matches(query, CommandFields.favorite(favorite, page: page)) else {
        return nil
      }
      let url = page?.tab.url ?? favorite.originalURL
      return CommandResult.favorite(favorite, subtitle: CommandText.domain(of: url))
    }
  }

  static func tabSubtitle(_ tab: BrowserTab, in space: BrowserSpace, session: BrowserSession)
    -> String
  {
    let domain = CommandText.domain(of: tab.url)
    return space.id == session.selectedSpaceID ? domain : "\(space.name) · \(domain)"
  }

  private static func folderMatches(
    _ folder: BrowserFolder, query: String, in space: BrowserSpace
  ) -> Bool {
    let path = space.folderPath(to: folder.id).reversed().map(\.name).joined(separator: " / ")
    return CommandText.matches(query, path)
  }
}

extension CommandSection {
  fileprivate func includes(_ result: CommandResult) -> Bool {
    results.contains { row in
      if row.action == result.action { return true }
      guard let server = row.localServer else { return false }
      switch result.action {
      case .open(let url): return CommandText.sameAddress(url, server.url)
      case .history(_, let address):
        return CommandText.sameAddress(URL(string: address), server.url)
      default: return false
      }
    }
  }
}
