// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

public enum WorkspaceError: Error, LocalizedError {
  case unsupportedVersion, invalidState, unknownWindow

  public var errorDescription: String? {
    switch self {
    case .unsupportedVersion:
      BrowserLocalization.string("The saved workspace version is unsupported.")
    case .invalidState:
      BrowserLocalization.string(
        "The workspace has conflicting window, Space, profile, or tab ownership.")
    case .unknownWindow:
      BrowserLocalization.string("The window no longer belongs to this workspace.")
    }
  }
}

/// Pin IDs identify shared definitions. They are not reusable native tab IDs.
public struct WorkspacePinReference: Codable, Equatable, Sendable {
  public let tabID: UUID
  public let pinID: UUID
}

public struct WorkspaceWindow: Codable, Identifiable, Equatable, Sendable {
  public let id: UUID
  public internal(set) var session: BrowserSession
  public internal(set) var pins: [WorkspacePinReference]
  public internal(set) var geometry: WorkspaceWindowGeometry? = nil

  /// The window to keep for reopening. A temporary page cannot be opened again.
  public func withoutTemporaryTabs() -> WorkspaceWindow {
    var saved = self
    saved.session = session.withoutTemporaryTabs()
    return saved
  }

  /// The tabs that go away with this window. Pinned tabs belong to every window and stay.
  public var tabsOfItsOwn: [ClosedBrowserTab] {
    session.spaces.flatMap { space in
      space.tabs.enumerated().filter { !$0.element.isPinned }.map { index, tab in
        ClosedBrowserTab(tab: tab, spaceID: space.id, profileID: space.profileID, index: index)
      }
    }
  }

  /// The window to keep after a profile is deleted: without its Spaces, Favorites, tabs and name.
  /// Nil if no tab of its own is left.
  public func withoutProfile(_ profileID: UUID) -> WorkspaceWindow? {
    let spaces = session.spaces.filter { $0.profileID != profileID }
    let favorites = session.favorites.filter { $0.profileID != profileID }
    let favoriteIDs = Set(favorites.map(\.id))
    let selected = spaces.first { $0.id == session.selectedSpaceID } ?? spaces.first
    guard let selected,
      var kept = try? BrowserSession(
        profiles: session.profiles.filter { $0.id != profileID }, spaces: spaces,
        selectedSpaceID: selected.id, favorites: favorites,
        favoritePages: session.favoritePages.filter { favoriteIDs.contains($0.favoriteID) })
    else { return nil }
    kept.closedTabs = session.closedTabs.filter { $0.profileID != profileID }
    var saved = self
    saved.session = kept
    let tabIDs = Set(spaces.flatMap(\.tabs).map(\.id))
    saved.pins = pins.filter { tabIDs.contains($0.tabID) }
    return saved.tabsOfItsOwn.isEmpty ? nil : saved
  }
}

public struct WorkspaceWindowGeometry: Codable, Equatable, Sendable {
  public let x: Double
  public let y: Double
  public let width: Double
  public let height: Double

  public init(x: Double, y: Double, width: Double, height: Double) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }

  public var isValid: Bool {
    [x, y, width, height].allSatisfy(\.isFinite) && width >= 760 && height >= 520
  }
}

/// Contains shared metadata and original pin addresses, never window navigation or recovery state.
public struct WorkspaceCatalog: Codable, Equatable, Sendable {
  public internal(set) var profiles: [BrowserProfile]
  public internal(set) var spaces: [BrowserSpace]
  public internal(set) var favorites: [BrowserFavorite]
}

private struct LegacyWorkspaceCatalog: Decodable {
  let profiles: [BrowserProfile]
  let spaces: [BrowserSpace]

  private enum CodingKeys: String, CodingKey { case profiles, spaces, favorites }

  init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    guard !values.contains(.favorites) else { throw WorkspaceError.invalidState }
    profiles = try values.decode([BrowserProfile].self, forKey: .profiles)
    spaces = try values.decode([BrowserSpace].self, forKey: .spaces)
  }
}

private struct LegacyWorkspaceWindow: Decodable {
  let id: UUID
  let session: BrowserSession
  let pins: [WorkspacePinReference]
  let geometry: WorkspaceWindowGeometry?
}

public struct BrowserWorkspace: Codable, Equatable, Sendable {
  public static let currentVersion = 2
  public let version: Int
  public internal(set) var catalog: WorkspaceCatalog
  public internal(set) var windows: [WorkspaceWindow]
  public private(set) var focusedWindowID: UUID?

  public init(session: BrowserSession) throws {
    guard !session.isPrivateWindow else { throw WorkspaceError.invalidState }
    try session.validate()
    version = Self.currentVersion
    catalog = WorkspaceCatalog(
      profiles: session.profiles,
      spaces: session.spaces.map { source in
        var space = source
        space.tabs = source.tabs.filter(\.isPinned)
        let pins = Set(space.tabs.map(\.id))
        space.splits = source.splits.filter { Set($0.tabIDs).isSubset(of: pins) }
        space.selectedTabID = nil
        space.selectedFavoriteID = nil
        space.folders = source.folders.map(Self.sharedFolder)
        return space
      }, favorites: session.favorites)
    let window = WorkspaceWindow(
      id: UUID(), session: session,
      pins: session.spaces.flatMap { $0.tabs.filter(\.isPinned) }.map {
        WorkspacePinReference(tabID: $0.id, pinID: $0.id)
      })
    windows = [window]
    focusedWindowID = window.id
    try validate()
  }

  private enum CodingKeys: String, CodingKey { case version, catalog, windows, focusedWindowID }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let sourceVersion = try values.decode(Int.self, forKey: .version)
    guard [1, Self.currentVersion].contains(sourceVersion) else {
      throw WorkspaceError.unsupportedVersion
    }
    version = Self.currentVersion
    if sourceVersion == 1 {
      let legacyCatalog = try values.decode(LegacyWorkspaceCatalog.self, forKey: .catalog)
      catalog = WorkspaceCatalog(
        profiles: legacyCatalog.profiles, spaces: legacyCatalog.spaces, favorites: [])
      windows = try values.decode([LegacyWorkspaceWindow].self, forKey: .windows).map {
        WorkspaceWindow(id: $0.id, session: $0.session, pins: $0.pins, geometry: $0.geometry)
      }
      focusedWindowID = try values.decodeIfPresent(UUID.self, forKey: .focusedWindowID)
    } else {
      catalog = try values.decode(WorkspaceCatalog.self, forKey: .catalog)
      windows = try values.decode([WorkspaceWindow].self, forKey: .windows)
      focusedWindowID = try values.decodeIfPresent(UUID.self, forKey: .focusedWindowID)
    }
    try validate()
  }

  public func window(_ id: UUID) -> WorkspaceWindow? { windows.first { $0.id == id } }

  public func favorites(for profileID: UUID) -> [BrowserFavorite] {
    catalog.favorites.filter { $0.profileID == profileID }
  }

  @discardableResult
  public mutating func addFavorite(
    windowID: UUID, profileID: UUID, originalURL: URL, title: String? = nil, id: UUID = UUID()
  ) throws -> UUID? {
    guard var session = window(windowID)?.session else { throw WorkspaceError.unknownWindow }
    guard
      let favoriteID = session.addFavorite(
        profileID: profileID, originalURL: originalURL, title: title, id: id)
    else { return nil }
    try updateWindow(windowID, session: session)
    return favoriteID
  }

  @discardableResult
  public mutating func moveFavorite(
    windowID: UUID, favoriteID: UUID, in profileID: UUID, before targetID: UUID? = nil
  ) throws -> Bool {
    guard var session = window(windowID)?.session else { throw WorkspaceError.unknownWindow }
    guard session.moveFavorite(favoriteID, in: profileID, before: targetID) else { return false }
    try updateWindow(windowID, session: session)
    return true
  }

  @discardableResult
  public mutating func openFavorite(windowID: UUID, favoriteID: UUID) throws -> UUID? {
    guard var session = window(windowID)?.session else { throw WorkspaceError.unknownWindow }
    guard let tabID = session.openFavorite(favoriteID) else { return nil }
    try updateWindow(windowID, session: session)
    return tabID
  }

  @discardableResult
  public mutating func selectFavorite(
    windowID: UUID, favoriteID: UUID, in spaceID: UUID
  ) throws -> Bool {
    guard var session = window(windowID)?.session else { throw WorkspaceError.unknownWindow }
    guard session.selectFavorite(favoriteID, in: spaceID) else { return false }
    try updateWindow(windowID, session: session)
    return true
  }

  @discardableResult
  public mutating func updateFavoritePage(
    windowID: UUID, favoriteID: UUID, url: URL, title: String
  ) throws -> Bool {
    guard var session = window(windowID)?.session else { throw WorkspaceError.unknownWindow }
    guard session.updateFavoritePage(favoriteID, url: url, title: title) else { return false }
    try updateWindow(windowID, session: session)
    return true
  }

  @discardableResult
  public mutating func closeFavoritePage(windowID: UUID, favoriteID: UUID) throws -> Bool {
    guard var session = window(windowID)?.session else { throw WorkspaceError.unknownWindow }
    guard session.closeFavoritePage(favoriteID) else { return false }
    try updateWindow(windowID, session: session)
    return true
  }

  /// Disposition applies only in source window; peer pages survive as ordinary tabs.
  @discardableResult
  public mutating func removeFavorite(
    windowID: UUID, favoriteID: UUID, disposition: FavoritePageDisposition
  ) throws -> Bool {
    guard var session = window(windowID)?.session else { throw WorkspaceError.unknownWindow }
    guard session.removeFavorite(favoriteID, disposition: disposition) else { return false }
    try updateWindow(windowID, session: session)
    return true
  }

  @discardableResult
  public mutating func removeSpace(
    _ spaceID: UUID, windowID: UUID, favoriteDisposition: FavoritePageDisposition
  ) throws -> Bool {
    guard var session = window(windowID)?.session else { throw WorkspaceError.unknownWindow }
    guard session.removeSpace(spaceID, favoriteDisposition: favoriteDisposition) else {
      return false
    }
    try updateWindow(windowID, session: session)
    return true
  }

  /// Reassigns shared Space metadata and every window in one validated transaction.
  @discardableResult
  public mutating func setSpaceProfile(_ spaceID: UUID, to profileID: UUID) throws -> Bool {
    guard catalog.profiles.contains(where: { $0.id == profileID }),
      let index = catalog.spaces.firstIndex(where: { $0.id == spaceID })
    else { return false }
    guard catalog.spaces[index].profileID != profileID else { return true }
    var draft = self
    draft.catalog.spaces[index].profileID = profileID
    for windowIndex in draft.windows.indices {
      guard draft.windows[windowIndex].session.setSpaceProfile(spaceID, to: profileID) else {
        throw WorkspaceError.invalidState
      }
    }
    try draft.validate()
    self = draft
    return true
  }

  public func validate() throws {
    guard version == Self.currentVersion else { throw WorkspaceError.unsupportedVersion }
    guard let first = catalog.spaces.first else { throw WorkspaceError.invalidState }
    let catalogSession = try BrowserSession(
      profiles: catalog.profiles, spaces: catalog.spaces, selectedSpaceID: first.id,
      favorites: catalog.favorites)
    try catalogSession.validate()
    guard
      catalog.spaces.allSatisfy({
        $0.selectedTabID == nil && $0.tabs.allSatisfy(\.isPinned)
          && $0.folders.allSatisfy { !$0.isCollapsed }
      }), Set(windows.map(\.id)).count == windows.count,
      windows.isEmpty
        ? focusedWindowID == nil : windows.contains(where: { $0.id == focusedWindowID })
    else { throw WorkspaceError.invalidState }
    let definitions = Dictionary(
      uniqueKeysWithValues: catalog.spaces.flatMap { space in space.tabs.map { ($0.id, space) } })
    let pinIDsBySpace = Dictionary(
      uniqueKeysWithValues: catalog.spaces.map { space in (space.id, space.tabs.map(\.id)) })
    let definitionTabs = Dictionary(
      uniqueKeysWithValues: catalog.spaces.flatMap { space in space.tabs.map { ($0.id, $0) } })
    let favorites = Dictionary(uniqueKeysWithValues: catalog.favorites.map { ($0.id, $0) })
    let spaceProfileIDs = Set(catalog.spaces.map(\.profileID))
    var claimed: Set<UUID> = []
    for window in windows {
      guard window.geometry?.isValid != false else { throw WorkspaceError.invalidState }
      try window.session.validate()
      guard window.session.profiles == catalog.profiles,
        window.session.spaces.map(Self.spaceMetadata) == catalog.spaces.map(Self.spaceMetadata),
        window.session.favorites == catalog.favorites,
        window.pins.count == definitions.count,
        Set(window.pins.map(\.tabID)).count == window.pins.count,
        Set(window.pins.map(\.pinID)) == Set(definitions.keys)
      else { throw WorkspaceError.invalidState }
      let bindings = Dictionary(uniqueKeysWithValues: window.pins.map { ($0.tabID, $0.pinID) })
      let localTabs = window.session.spaces.flatMap(\.tabs)
      guard Set(bindings.keys) == Set(localTabs.filter(\.isPinned).map(\.id)) else {
        throw WorkspaceError.invalidState
      }
      for id in localTabs.map(\.id) + window.session.closedTabs.map(\.id)
        + window.session.favoritePages.map(\.tab.id)
      {
        guard claimed.insert(id).inserted else { throw WorkspaceError.invalidState }
      }
      guard window.session.favoritePages.count <= catalog.favorites.count,
        window.session.favoritePages.allSatisfy({ page in
          guard let favorite = favorites[page.favoriteID] else { return false }
          return spaceProfileIDs.contains(favorite.profileID)
        })
      else { throw WorkspaceError.invalidState }
      for space in window.session.spaces {
        let pins = space.tabs.filter(\.isPinned)
        guard
          pins.compactMap({ bindings[$0.id] })
            == pinIDsBySpace[space.id],
          pins.allSatisfy({ tab in
            guard let pinID = bindings[tab.id], let owner = definitions[pinID],
              let definition = definitionTabs[pinID]
            else { return false }
            return owner.id == space.id && owner.profileID == space.profileID
              && definition.folderID == tab.folderID
          })
        else { throw WorkspaceError.invalidState }
      }
    }
  }

  /// New windows share definitions/accounts, not another window's live pages or recovery list.
  @discardableResult
  public mutating func addWindow(from sourceID: UUID? = nil) throws -> UUID {
    if let sourceID, window(sourceID) == nil { throw WorkspaceError.unknownWindow }
    var draft = self
    var allocated = allocatedIDs
    let source = sourceID.flatMap(window)
    let spaceProfileIDs = Set(catalog.spaces.map(\.profileID))
    var emptyFavoritePages: [BrowserFavoritePage] = []
    for favorite in catalog.favorites where spaceProfileIDs.contains(favorite.profileID) {
      emptyFavoritePages.append(
        BrowserFavoritePage(
          favoriteID: favorite.id,
          tab: BrowserTab(
            id: Self.allocate(&allocated), url: favorite.originalURL, title: favorite.title)))
    }
    let empty = try BrowserSession(
      profiles: catalog.profiles,
      spaces: catalog.spaces.map { definition in
        var space = definition
        space.tabs = []
        space.splits = []
        space.selectedTabID = nil
        space.selectedFavoriteID = nil
        return space
      }, selectedSpaceID: source?.session.selectedSpaceID ?? catalog.spaces[0].id,
      favorites: catalog.favorites, favoritePages: emptyFavoritePages)
    let id = Self.allocate(&allocated)
    let projected = try draft.project(
      WorkspaceWindow(id: id, session: empty, pins: []), allocated: &allocated)
    draft.windows.append(projected)
    draft.focusedWindowID = id
    try draft.validate()
    self = draft
    return id
  }

  /// The ordinary tabs of a saved window that no window in this workspace holds.
  public func unrestoredTabs(in window: WorkspaceWindow) -> [BrowserTab] {
    unrestoredTabs(in: window, excluding: claimedTabIDs)
  }

  /// Total ordinary tabs across `backup` that no window in this workspace holds.
  public func unrestoredTabCount(in backup: BrowserWorkspace) -> Int {
    let claimed = claimedTabIDs
    return backup.windows.reduce(0) { total, window in
      total + unrestoredTabs(in: window, excluding: claimed).count
    }
  }

  private func unrestoredTabs(in window: WorkspaceWindow, excluding claimed: Set<UUID>)
    -> [BrowserTab]
  {
    window.session.spaces.flatMap(\.tabs).filter { !$0.isPinned && !claimed.contains($0.id) }
  }

  /// Every tab ID a window holds: open tabs, recently closed tabs and Favorite pages.
  private var claimedTabIDs: Set<UUID> {
    var ids: Set<UUID> = []
    for window in windows {
      ids.formUnion(window.session.spaces.flatMap(\.tabs).map(\.id))
      ids.formUnion(window.session.closedTabs.map(\.id))
      ids.formUnion(window.session.favoritePages.map(\.tab.id))
    }
    return ids
  }

  /// Restores a closed window's local browsing state against the workspace's current shared data.
  @discardableResult
  public mutating func restoreWindow(
    _ closedWindow: WorkspaceWindow, from sourceID: UUID? = nil
  ) throws -> UUID {
    let open = claimedTabIDs
    var draft = self
    let id = try draft.addWindow(from: sourceID)
    guard let current = draft.window(id) else { throw WorkspaceError.invalidState }
    let saved = closedWindow.session
    var restored = current.session
    let currentPins = Dictionary(uniqueKeysWithValues: current.pins.map { ($0.pinID, $0.tabID) })
    let savedPins = Dictionary(uniqueKeysWithValues: closedWindow.pins.map { ($0.tabID, $0.pinID) })
    var tabIDs: [UUID: UUID] = [:]
    for (tabID, pinID) in savedPins {
      if let newID = currentPins[pinID] { tabIDs[tabID] = newID }
    }
    for space in saved.spaces {
      for tab in space.tabs where !tab.isPinned && !open.contains(tab.id) {
        tabIDs[tab.id] = tab.id
      }
    }
    let savedOwners = Dictionary(
      uniqueKeysWithValues: saved.favorites.map { ($0.id, $0.profileID) })
    let retainedFavorites = Set(
      restored.favorites.compactMap {
        savedOwners[$0.id] == $0.profileID ? $0.id : nil
      })
    let savedSpaces = Dictionary(uniqueKeysWithValues: saved.spaces.map { ($0.id, $0) })
    restored.spaces = restored.spaces.map { source in
      // A Space can be reassigned while its window is closed. Never reopen local pages
      // against the new profile's accounts.
      guard let previous = savedSpaces[source.id], previous.profileID == source.profileID else {
        return source
      }
      var space = source
      // Tabs still open elsewhere, as after restoring a backup of a session that survived in
      // part, stay where they are.
      let missing = previous.tabs.filter { !$0.isPinned && !open.contains($0.id) }
      space.tabs += Self.projectLocalTabs(missing, into: source)
      let tabIDsInSpace = Set(space.tabs.map(\.id))
      space.selectedTabID = previous.selectedTabID.flatMap { tabIDs[$0] }
        .flatMap { tabIDsInSpace.contains($0) ? $0 : nil }
      space.selectedFavoriteID = previous.selectedFavoriteID.flatMap { favoriteID in
        retainedFavorites.contains(favoriteID) ? favoriteID : nil
      }
      let collapsed = Dictionary(
        uniqueKeysWithValues: previous.folders.map { ($0.id, $0.isCollapsed) })
      space.folders = space.folders.map { folder in
        var restoredFolder = folder
        restoredFolder.isCollapsed = collapsed[folder.id] ?? folder.isCollapsed
        return restoredFolder
      }
      let mappedSplits = previous.splits.compactMap { split -> BrowserSplit? in
        guard let root = split.root.mappingPanes(tabIDs),
          Set(root.paneIDs).isSubset(of: tabIDsInSpace)
        else { return nil }
        return BrowserSplit(id: split.id, root: root)
      }
      space.splits += Self.projectLocalSplits(mappedSplits, onto: space.splits, tabs: space.tabs)
      space.reconcileSplits()
      return space
    }
    if restored.spaces.contains(where: { $0.id == saved.selectedSpaceID }) {
      restored.selectedSpaceID = saved.selectedSpaceID
    }
    restored.closedTabs = Self.projectClosedTabs(from: saved, into: restored.spaces)
      .filter { !open.contains($0.id) }
    let savedFavoritePages = Dictionary(
      uniqueKeysWithValues: saved.favoritePages.map { ($0.favoriteID, $0) })
    restored.favoritePages = restored.favoritePages.map { page in
      guard retainedFavorites.contains(page.favoriteID),
        let savedPage = savedFavoritePages[page.favoriteID], !open.contains(savedPage.tab.id)
      else { return page }
      return savedPage
    }
    try draft.updateWindow(id, session: restored)
    guard let restoredIndex = draft.windows.firstIndex(where: { $0.id == id }) else {
      throw WorkspaceError.invalidState
    }
    draft.windows[restoredIndex].geometry = closedWindow.geometry
    try draft.validate()
    self = draft
    return id
  }

  public mutating func focusWindow(_ id: UUID) throws {
    guard window(id) != nil else { throw WorkspaceError.unknownWindow }
    focusedWindowID = id
  }

  /// Adds an unused account profile without changing any live window session state. A caller
  /// may choose the identity up front so engine storage prepared before creation stays attached.
  @discardableResult
  public mutating func createProfile(
    name: String, tint: SpaceTint? = nil, customRGB: SpaceRGBColor? = nil, symbol: String? = nil,
    id: UUID = UUID()
  ) throws -> UUID {
    let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanSymbol = symbol?.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanName.isEmpty, cleanSymbol.map({ !$0.isEmpty }) ?? true,
      !catalog.profiles.contains(where: { $0.id == id })
    else {
      throw WorkspaceError.invalidState
    }
    var draft = self
    draft.catalog.profiles.append(
      BrowserProfile(
        id: id, name: cleanName, tint: tint, customRGB: customRGB, symbol: cleanSymbol))
    try draft.projectAllWindows()
    self = draft
    return id
  }

  /// Renames shared profile metadata while retaining its immutable identity.
  public mutating func renameProfile(_ id: UUID, name: String) throws {
    let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanName.isEmpty else { throw WorkspaceError.invalidState }
    try updateProfile(id) { $0.name = cleanName }
  }

  /// Sets or clears a profile's color; a custom color takes precedence over the preset tint.
  public mutating func setProfileColor(
    _ id: UUID, tint: SpaceTint?, customRGB: SpaceRGBColor?
  ) throws {
    try updateProfile(id) { profile in
      profile.tint = tint
      profile.customRGB = customRGB
    }
  }

  public mutating func setProfileSymbol(_ id: UUID, symbol: String) throws {
    let cleanSymbol = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanSymbol.isEmpty else { throw WorkspaceError.invalidState }
    try updateProfile(id) { $0.symbol = cleanSymbol }
  }

  private mutating func updateProfile(_ id: UUID, change: (inout BrowserProfile) -> Void) throws {
    guard let index = catalog.profiles.firstIndex(where: { $0.id == id }) else {
      throw WorkspaceError.invalidState
    }
    var draft = self
    change(&draft.catalog.profiles[index])
    guard draft.windows.allSatisfy({ $0.session.profiles.contains(where: { $0.id == id }) }) else {
      throw WorkspaceError.invalidState
    }
    try draft.projectAllWindows()
    self = draft
  }

  /// Forgets the closed tabs of a profile in every window.
  public mutating func clearClosedTabs(ofProfile profileID: UUID) {
    for index in windows.indices {
      windows[index].session.closedTabs.removeAll { $0.profileID == profileID }
    }
  }

  /// Forgets single closed tabs in every window.
  public mutating func forgetClosedTabs(_ ids: Set<UUID>) {
    for index in windows.indices {
      windows[index].session.closedTabs.removeAll { ids.contains($0.id) }
    }
  }

  mutating func projectAllWindows() throws {
    var allocated = allocatedIDs
    for index in windows.indices {
      windows[index] = try project(windows[index], allocated: &allocated)
    }
    try validate()
  }

  /// Sessions need one Space. Removing all others must not keep one of their pages alive merely
  /// to satisfy that invariant.
  mutating func keepOneSpace(in profile: BrowserProfile) {
    guard catalog.spaces.isEmpty else { return }
    var allocated = allocatedIDs
    catalog.spaces.append(
      BrowserSpace(
        id: Self.allocate(&allocated), profileID: profile.id, name: profile.name,
        symbol: "square.stack.3d.up", tint: profile.tint ?? .ocean, customRGB: profile.customRGB))
  }

  /// Deletes a profile atomically. A nil destination removes its Spaces and their pages.
  public mutating func deleteProfile(_ id: UUID, movingSpacesTo destinationID: UUID?) throws {
    guard catalog.profiles.count > 1, id != destinationID,
      catalog.profiles.contains(where: { $0.id == id }),
      destinationID == nil || catalog.profiles.contains(where: { $0.id == destinationID })
    else { throw WorkspaceError.invalidState }
    var draft = self
    if let destinationID {
      var movedSpaceIDs: Set<UUID> = []
      for spaceIndex in draft.catalog.spaces.indices
      where draft.catalog.spaces[spaceIndex].profileID == id {
        draft.catalog.spaces[spaceIndex].profileID = destinationID
        movedSpaceIDs.insert(draft.catalog.spaces[spaceIndex].id)
      }
      if !movedSpaceIDs.isEmpty {
        for windowIndex in draft.windows.indices {
          guard
            draft.windows[windowIndex].session.profiles.contains(where: { $0.id == destinationID })
          else { throw WorkspaceError.invalidState }
          var matchedSpaceIDs: Set<UUID> = []
          var reassignedSpaceIDs: Set<UUID> = []
          var reassignedProfiles: Set<UUID> = []
          for spaceIndex in draft.windows[windowIndex].session.spaces.indices {
            let spaceID = draft.windows[windowIndex].session.spaces[spaceIndex].id
            guard movedSpaceIDs.contains(spaceID) else { continue }
            matchedSpaceIDs.insert(spaceID)
            let oldProfile = draft.windows[windowIndex].session.spaces[spaceIndex].profileID
            if oldProfile != destinationID {
              draft.windows[windowIndex].session.spaces[spaceIndex].profileID = destinationID
              draft.windows[windowIndex].session.spaces[spaceIndex].selectedFavoriteID = nil
              reassignedSpaceIDs.insert(spaceID)
              reassignedProfiles.insert(oldProfile)
            }
          }
          guard matchedSpaceIDs == movedSpaceIDs else { throw WorkspaceError.invalidState }
          if !reassignedSpaceIDs.isEmpty {
            draft.windows[windowIndex].session.closedTabs.removeAll {
              reassignedSpaceIDs.contains($0.spaceID)
            }
            let remainingProfiles = Set(
              draft.windows[windowIndex].session.spaces.map(\.profileID))
            let emptiedProfiles = reassignedProfiles.subtracting(remainingProfiles)
            if !emptiedProfiles.isEmpty {
              let oldFavorites = Set(
                draft.windows[windowIndex].session.favorites
                  .filter { emptiedProfiles.contains($0.profileID) }
                  .map(\.id))
              draft.windows[windowIndex].session.favoritePages.removeAll {
                oldFavorites.contains($0.favoriteID)
              }
            }
          }
        }
      }
    } else {
      draft.catalog.spaces.removeAll { $0.profileID == id }
      if let remaining = draft.catalog.profiles.first(where: { $0.id != id }) {
        draft.keepOneSpace(in: remaining)
      }
    }
    draft.catalog.favorites.removeAll { $0.profileID == id }
    draft.catalog.profiles.removeAll { $0.id == id }
    try draft.projectAllWindows()
    self = draft
  }

  public mutating func setGeometry(_ geometry: WorkspaceWindowGeometry, for id: UUID) throws {
    guard geometry.isValid else { throw WorkspaceError.invalidState }
    guard let index = windows.firstIndex(where: { $0.id == id }) else {
      throw WorkspaceError.unknownWindow
    }
    windows[index].geometry = geometry
  }

  func withoutTemporaryTabs() -> BrowserWorkspace {
    var saved = self
    saved.windows = windows.map { $0.withoutTemporaryTabs() }
    return saved
  }

  /// Ordinary closure removes only that window. App quit should retain open-window records.
  public mutating func removeWindow(_ id: UUID) throws {
    guard window(id) != nil else { throw WorkspaceError.unknownWindow }
    windows.removeAll { $0.id == id }
    if focusedWindowID == id { focusedWindowID = windows.last?.id }
  }

  /// Page and selection changes stay inside their window, so they are checked on their own. Every
  /// other change is projected into the catalog and all windows, and the whole result is checked.
  @discardableResult
  public mutating func updateWindow(_ id: UUID, session: BrowserSession) throws -> WorkspaceChange {
    guard !session.isPrivateWindow else { throw WorkspaceError.invalidState }
    guard let index = windows.firstIndex(where: { $0.id == id }) else {
      throw WorkspaceError.unknownWindow
    }
    if session.changedPages(since: windows[index].session) != nil {
      windows[index].session = session
      return .pages
    }
    try session.validate()
    let previous = windows[index]
    let oldFavoriteOwners = Dictionary(
      uniqueKeysWithValues: catalog.favorites.map { ($0.id, $0.profileID) })
    for favorite in session.favorites {
      if let oldOwner = oldFavoriteOwners[favorite.id], oldOwner != favorite.profileID {
        throw WorkspaceError.invalidState
      }
    }
    let previousProfiles = Set(catalog.profiles.map(\.id))
    guard previousProfiles.isSubset(of: Set(session.profiles.map(\.id))) else {
      throw WorkspaceError.invalidState
    }
    let oldSpaces = Dictionary(uniqueKeysWithValues: catalog.spaces.map { ($0.id, $0) })
    let oldOwners = Self.tabProfiles(previous.session)
    let newOwners = Self.tabProfiles(session)
    // Explicit comparisons keep immutable account ownership separate from mutable metadata.
    for space in session.spaces {
      if let old = oldSpaces[space.id], old.profileID != space.profileID {
        throw WorkspaceError.invalidState
      }
    }
    for (tab, owner) in newOwners {
      if let old = oldOwners[tab], old != owner { throw WorkspaceError.invalidState }
    }
    let oldFolderOwners = Dictionary(
      uniqueKeysWithValues: catalog.spaces.flatMap { space in
        space.folders.map { ($0.id, space.profileID) }
      })
    for space in session.spaces {
      for folder in space.folders {
        if let old = oldFolderOwners[folder.id], old != space.profileID {
          throw WorkspaceError.invalidState
        }
      }
    }
    var draft = self
    var allocated = allocatedIDs.union(session.spaces.flatMap { $0.tabs.map(\.id) }).union(
      session.closedTabs.map(\.id)
    ).union(session.favoritePages.map(\.tab.id))
    let oldBindings = Dictionary(uniqueKeysWithValues: previous.pins.map { ($0.tabID, $0.pinID) })
    let oldDefinitions = Dictionary(
      uniqueKeysWithValues: catalog.spaces.flatMap(\.tabs).map { ($0.id, $0) })
    var references: [WorkspacePinReference] = []
    let spaces = session.spaces.map { source in
      var space = source
      var bindings: [UUID: UUID] = [:]
      space.selectedTabID = nil
      space.selectedFavoriteID = nil
      space.folders = source.folders.map(Self.sharedFolder)
      space.tabs = source.tabs.filter(\.isPinned).map { tab in
        let pinID = oldBindings[tab.id] ?? Self.allocate(&allocated)
        bindings[tab.id] = pinID
        references.append(WorkspacePinReference(tabID: tab.id, pinID: pinID))
        let definition = oldDefinitions[pinID]
        let url = definition?.url ?? tab.url
        // A pin can be showing a different file from the one it opens in a new window.
        let bookmark = tab.url == url ? tab.fileBookmark : nil
        return BrowserTab(
          id: pinID, url: url, title: definition?.title ?? tab.title,
          isPinned: true, folderID: tab.folderID, keepAlive: tab.keepAlive,
          fileBookmark: bookmark ?? definition?.fileBookmark,
          givenName: tab.givenName)
      }
      space.splits = source.splits.compactMap { split in
        split.root.mappingPanes(bindings).map { BrowserSplit(id: split.id, root: $0) }
      }
      return space
    }
    draft.catalog = WorkspaceCatalog(
      profiles: session.profiles, spaces: spaces, favorites: session.favorites)
    draft.windows[index] = WorkspaceWindow(
      id: id, session: session, pins: references, geometry: previous.geometry)
    if draft.catalog != catalog {
      for other in draft.windows.indices where other != index {
        draft.windows[other] = try draft.project(draft.windows[other], allocated: &allocated)
      }
    }
    try draft.validate()
    self = draft
    return .structure
  }

  private var allocatedIDs: Set<UUID> {
    var allocated = Set(windows.map(\.id))
    for space in catalog.spaces {
      allocated.formUnion(space.tabs.map(\.id))
    }
    for window in windows {
      for space in window.session.spaces {
        allocated.formUnion(space.tabs.map(\.id))
      }
      allocated.formUnion(window.session.closedTabs.map(\.id))
      allocated.formUnion(window.session.favoritePages.map(\.tab.id))
    }
    return allocated
  }

  private func project(_ old: WorkspaceWindow, allocated: inout Set<UUID>) throws -> WorkspaceWindow
  {
    let oldTabs = Dictionary(
      uniqueKeysWithValues: old.session.spaces.flatMap(\.tabs).map { ($0.id, $0) })
    let oldFavorites = Dictionary(uniqueKeysWithValues: old.session.favorites.map { ($0.id, $0) })
    let oldFavoritePages = Dictionary(
      uniqueKeysWithValues: old.session.favoritePages.map { ($0.favoriteID, $0) })
    let bindings = Dictionary(uniqueKeysWithValues: old.pins.map { ($0.pinID, $0.tabID) })
    let definitions = Set(catalog.spaces.flatMap { $0.tabs.map(\.id) })
    let retainedPins = Set(old.pins.filter { definitions.contains($0.pinID) }.map(\.tabID))
    let collapsed = Dictionary(
      uniqueKeysWithValues: old.session.spaces.flatMap(\.folders).map { ($0.id, $0.isCollapsed) })
    let oldSpacesByID = Dictionary(
      uniqueKeysWithValues: old.session.spaces.map { ($0.id, $0) })
    let catalogFavoritesByProfile = catalog.favorites.reduce(into: [UUID: Set<UUID>]()) {
      $0[$1.profileID, default: []].insert($1.id)
    }
    var references: [WorkspacePinReference] = []
    references.reserveCapacity(definitions.count)
    var pinBindings: [UUID: UUID] = [:]
    pinBindings.reserveCapacity(definitions.count)
    var spaces = catalog.spaces.map { definition in
      let prior = oldSpacesByID[definition.id]
      var space = definition
      space.selectedFavoriteID = prior?.selectedFavoriteID.flatMap { id in
        catalogFavoritesByProfile[definition.profileID]?.contains(id) == true ? id : nil
      }
      space.folders = definition.folders.map {
        var folder = $0
        folder.isCollapsed = collapsed[folder.id] ?? false
        return folder
      }
      space.tabs = definition.tabs.map { pin in
        var tab =
          bindings[pin.id].flatMap { oldTabs[$0] }
          ?? BrowserTab(
            id: Self.allocate(&allocated), url: pin.url, title: pin.title,
            keepAlive: pin.keepAlive, fileBookmark: pin.fileBookmark)
        tab.isPinned = true
        tab.folderID = pin.folderID
        tab.givenName = pin.givenName
        if let bookmark = pin.fileBookmark, tab.url == pin.url { tab.fileBookmark = bookmark }
        references.append(WorkspacePinReference(tabID: tab.id, pinID: pin.id))
        pinBindings[pin.id] = tab.id
        return tab
      }
      let localTabs = (prior?.tabs ?? []).filter { !retainedPins.contains($0.id) }
      space.tabs += Self.projectLocalTabs(localTabs, into: definition)
      let sharedSplits = definition.splits.compactMap { split in
        split.root.mappingPanes(pinBindings).map { BrowserSplit(id: split.id, root: $0) }
      }
      space.splits =
        sharedSplits
        + Self.projectLocalSplits(prior?.splits ?? [], onto: sharedSplits, tabs: space.tabs)
      space.reconcileSplits()
      space.selectedTabID = prior?.selectedTabID.flatMap { id in
        space.tabs.contains { $0.id == id } ? id : nil
      }
      return space
    }
    let newFavoriteIDs = Set(catalog.favorites.map(\.id))
    let removedFavoritePages = old.session.favoritePages.filter {
      !newFavoriteIDs.contains($0.favoriteID)
    }
    var favoritePages: [BrowserFavoritePage] = []
    var removedSelectedPage: (favoriteID: UUID, tab: BrowserTab, profileID: UUID)?
    if !removedFavoritePages.isEmpty {
      let oldSelectedSpace = oldSpacesByID[old.session.selectedSpaceID]
      var oldSpaceBySelectedFavoriteID: [UUID: BrowserSpace] = [:]
      var firstOldSpaceByProfileID: [UUID: BrowserSpace] = [:]
      for space in old.session.spaces {
        if let favoriteID = space.selectedFavoriteID,
          oldSpaceBySelectedFavoriteID[favoriteID] == nil
        {
          oldSpaceBySelectedFavoriteID[favoriteID] = space
        }
        if firstOldSpaceByProfileID[space.profileID] == nil {
          firstOldSpaceByProfileID[space.profileID] = space
        }
      }
      let spaceIndexByID = Dictionary(
        uniqueKeysWithValues: spaces.enumerated().map { ($1.id, $0) })
      var firstSpaceIndexByProfileID: [UUID: Int] = [:]
      for (index, space) in spaces.enumerated()
      where firstSpaceIndexByProfileID[space.profileID] == nil {
        firstSpaceIndexByProfileID[space.profileID] = index
      }
      for page in removedFavoritePages {
        guard let favorite = oldFavorites[page.favoriteID] else { continue }
        let selectedOldSpace =
          oldSelectedSpace?.profileID == favorite.profileID ? oldSelectedSpace : nil
        let spaceSelectingFavorite = oldSpaceBySelectedFavoriteID[page.favoriteID]
        guard
          let preferredSpace = selectedOldSpace ?? spaceSelectingFavorite
            ?? firstOldSpaceByProfileID[favorite.profileID],
          let destination =
            spaceIndexByID[preferredSpace.id].flatMap({
              spaces[$0].profileID == favorite.profileID ? $0 : nil
            }) ?? firstSpaceIndexByProfileID[favorite.profileID]
        else { continue }
        var tab = page.tab
        tab.isPinned = false
        tab.folderID = nil
        spaces[destination].tabs.append(tab)
        if spaceSelectingFavorite != nil {
          spaces[destination].selectedTabID = tab.id
          if oldSelectedSpace?.selectedFavoriteID == page.favoriteID {
            removedSelectedPage = (page.favoriteID, tab, favorite.profileID)
          }
        }
      }
    }
    let spaceProfileIDs = Set(spaces.map(\.profileID))
    for favorite in catalog.favorites where spaceProfileIDs.contains(favorite.profileID) {
      if let page = oldFavoritePages[favorite.id] {
        favoritePages.append(page)
      } else if oldFavorites[favorite.id] == nil {
        favoritePages.append(
          BrowserFavoritePage(
            favoriteID: favorite.id,
            tab: BrowserTab(
              id: Self.allocate(&allocated), url: favorite.originalURL, title: favorite.title)))
      }
    }
    var selectedSpace =
      spaces.contains { $0.id == old.session.selectedSpaceID }
      ? old.session.selectedSpaceID : spaces[0].id
    if old.session.selectedSpace.selectedFavoriteID == nil,
      let selected = old.session.selectedSpace.selectedTabID,
      let destination = spaces.firstIndex(where: { $0.tabs.contains { $0.id == selected } })
    {
      selectedSpace = spaces[destination].id
      spaces[destination].selectedTabID = selected
    }
    if let removedSelectedPage,
      let destination = spaces.firstIndex(where: {
        $0.profileID == removedSelectedPage.profileID
          && $0.tabs.contains(where: { $0.id == removedSelectedPage.tab.id })
      })
    {
      selectedSpace = spaces[destination].id
    }
    var session = try BrowserSession(
      profiles: catalog.profiles, spaces: spaces, selectedSpaceID: selectedSpace,
      favorites: catalog.favorites, favoritePages: favoritePages)
    session.closedTabs = Self.projectClosedTabs(from: old.session, into: spaces)
    return WorkspaceWindow(id: old.id, session: session, pins: references, geometry: old.geometry)
  }

  private static func projectLocalSplits(
    _ splits: [BrowserSplit], onto sharedSplits: [BrowserSplit], tabs: [BrowserTab]
  ) -> [BrowserSplit] {
    let sharedPanes = Set(sharedSplits.flatMap(\.tabIDs))
    let sharedSplitIDs = Set(sharedSplits.map(\.id))
    var usedSplitIDs = sharedSplitIDs.union(splits.map(\.id))
    let pinnedIDs = Set(tabs.filter(\.isPinned).map(\.id))
    return splits.compactMap { split -> BrowserSplit? in
      guard !Set(split.tabIDs).isSubset(of: pinnedIDs) else { return nil }
      var root: SplitNode? = split.root
      for id in sharedPanes { root = root?.removing(id) }
      guard let root, root.paneIDs.count >= 2 else { return nil }
      let id = sharedSplitIDs.contains(split.id) ? Self.allocate(&usedSplitIDs) : split.id
      return BrowserSplit(id: id, root: root)
    }
  }

  private static func projectLocalTabs(_ tabs: [BrowserTab], into space: BrowserSpace)
    -> [BrowserTab]
  {
    let todayFolderIDs = Set(space.folders.filter { !$0.isPinned }.map(\.id))
    return tabs.map {
      var tab = $0
      // Removing a shared pin keeps another window's existing live document as an ordinary tab.
      // Ordinary Today tabs keep their local folder when that folder still exists.
      if tab.isPinned || tab.folderID.map({ todayFolderIDs.contains($0) }) != true {
        tab.folderID = nil
      }
      tab.isPinned = false
      return tab
    }
  }

  private static func projectClosedTabs(from old: BrowserSession, into spaces: [BrowserSpace])
    -> [ClosedBrowserTab]
  {
    guard !old.closedTabs.isEmpty else { return [] }
    let projectedSpaces = Dictionary(
      uniqueKeysWithValues: spaces.map {
        ($0.id, (profileID: $0.profileID, folderIDs: Set($0.folders.map(\.id))))
      })
    var oldSpacesByID: [UUID: BrowserSpace]?
    return old.closedTabs.compactMap { entry in
      guard let projectedSpace = projectedSpaces[entry.spaceID],
        projectedSpace.profileID == entry.profileID
      else { return nil }
      guard let folderID = entry.tab.folderID,
        !projectedSpace.folderIDs.contains(folderID)
      else { return entry }
      if oldSpacesByID == nil {
        oldSpacesByID = Dictionary(uniqueKeysWithValues: old.spaces.map { ($0.id, $0) })
      }
      let priorSpace = oldSpacesByID?[entry.spaceID]
      let parent = priorSpace?.folderPath(to: folderID).first { candidate in
        projectedSpace.folderIDs.contains(candidate.id)
      }
      var tab = entry.tab
      tab.folderID = parent?.id
      tab.isPinned = parent?.isPinned ?? tab.isPinned
      return ClosedBrowserTab(
        tab: tab, spaceID: entry.spaceID, profileID: entry.profileID, index: entry.index)
    }
  }

  private static func allocate(_ used: inout Set<UUID>) -> UUID {
    while true {
      let id = UUID()
      if used.insert(id).inserted { return id }
    }
  }

  private static func sharedFolder(_ source: BrowserFolder) -> BrowserFolder {
    var folder = source
    folder.isCollapsed = false
    return folder
  }

  private static func spaceMetadata(_ source: BrowserSpace) -> BrowserSpace {
    var space = source
    space.tabs = []
    space.splits = []
    space.selectedTabID = nil
    space.selectedFavoriteID = nil
    space.folders = source.folders.map(sharedFolder)
    return space
  }

  private static func tabProfiles(_ session: BrowserSession) -> [UUID: UUID] {
    let favoriteProfiles = Dictionary(
      uniqueKeysWithValues: session.favorites.map { ($0.id, $0.profileID) })
    return Dictionary(
      uniqueKeysWithValues: session.spaces.flatMap { space in
        space.tabs.map { ($0.id, space.profileID) }
      }
        + session.closedTabs.map { ($0.id, $0.profileID) }
    )
    .merging(
      Dictionary(
        uniqueKeysWithValues: session.favoritePages.compactMap { page in
          favoriteProfiles[page.favoriteID].map { (page.tab.id, $0) }
        }), uniquingKeysWith: { first, _ in first })
  }
}
