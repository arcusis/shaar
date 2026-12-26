// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CryptoKit
import Foundation

/// What the person chose to take over from the sidebar of another browser, for one profile.
public struct SidebarImportPart: Equatable, Sendable {
  public enum Target: Hashable, Sendable {
    case existing(UUID)
    case new(name: String)

    fileprivate var existingProfileID: UUID? {
      if case .existing(let id) = self { id } else { nil }
    }
  }

  public var target: Target
  public var favorites: [BrowserTab]
  /// Everything in them comes along, also open tabs. See `ImportedSpace.keeping`.
  public var spaces: [ImportedSpace]

  public init(target: Target, favorites: [BrowserTab], spaces: [ImportedSpace]) {
    self.target = target
    self.favorites = favorites
    self.spaces = spaces
  }
}

/// What an import added, so that it can be undone as a whole.
public struct SidebarImportReceipt: Equatable, Sendable {
  /// The profiles that it made.
  public fileprivate(set) var profileIDs: [UUID] = []
  /// Where each part went, in the order of the parts, for data that is not in the workspace such as
  /// bookmarks. Nil for a part that brought nothing and would have needed a new profile.
  public fileprivate(set) var targetProfileIDs: [UUID?] = []
  /// As they arrived. A difference means that the person used them since.
  public fileprivate(set) var spaces: [BrowserSpace] = []
  public fileprivate(set) var favorites: [BrowserFavorite] = []
  /// Open tabs by Space. They belong to one window, like all tabs that are not pinned.
  public fileprivate(set) var openTabs: [UUID: [BrowserTab]] = [:]
  /// The Space that the window which asked showed before it went to the first new one.
  public fileprivate(set) var spaceBefore: UUID?
  /// Favorites that were there before with the same address.
  public fileprivate(set) var knownFavorites = 0
  /// Favorites that found no room and arrived as pinned tabs.
  public fileprivate(set) var favoritesAsTabs = 0

  public var isEmpty: Bool { spaces.isEmpty && favorites.isEmpty }
}

extension BrowserWorkspace {
  /// The Space that an earlier import made from the same Space of the other browser.
  public func earlierImport(of space: ImportedSpace) -> BrowserSpace? {
    let id = space.stableID
    return catalog.spaces.first { $0.id == id }
  }

  /// Adds everything in one step, in every window. What is there already does not change.
  ///
  /// `windowID` is the window that asked. It goes to the first new Space and gets the open tabs.
  /// Other windows keep what they show. Without a window, open tabs have no place to go.
  @discardableResult
  public mutating func importSidebar(
    _ parts: [SidebarImportPart], arrivingIn windowID: UUID? = nil
  ) throws -> SidebarImportReceipt {
    var draft = self
    var receipt = SidebarImportReceipt()
    for part in parts {
      guard !part.favorites.isEmpty || !part.spaces.isEmpty else {
        receipt.targetProfileIDs.append(part.target.existingProfileID)
        continue
      }
      let profileID = try draft.profile(for: part.target, receipt: &receipt)
      receipt.targetProfileIDs.append(profileID)
      let overflow = draft.addFavorites(part.favorites, to: profileID, receipt: &receipt)
      draft.addSpaces(part, overflow: overflow, to: profileID, receipt: &receipt)
    }
    guard !receipt.isEmpty else { return receipt }
    try draft.projectAllWindows()
    let folderIDs = Set(receipt.spaces.flatMap(\.folders).map(\.id))
    for index in draft.windows.indices {
      draft.windows[index].session.collapseFolders(folderIDs)
    }
    if let windowID {
      try draft.arrive(in: windowID, receipt: &receipt)
    } else {
      receipt.openTabs = [:]
    }
    try draft.validate()
    self = draft
    return receipt
  }

  /// Whether something from the import is not as it arrived: undoing it would lose that.
  public func hasChanges(since receipt: SidebarImportReceipt) -> Bool {
    let spaces = catalog.spaces.filter { space in receipt.spaces.contains { $0.id == space.id } }
    let favorites = catalog.favorites.filter { favorite in
      receipt.favorites.contains { $0.id == favorite.id }
    }
    guard spaces == receipt.spaces, favorites == receipt.favorites else { return true }
    let addresses = Dictionary(
      uniqueKeysWithValues: spaces.flatMap(\.tabs).map { ($0.id, $0.url) }
        + favorites.map { ($0.id, $0.originalURL) })
    let openAddresses = Dictionary(
      uniqueKeysWithValues: receipt.openTabs.values.joined().map { ($0.id, $0.url) })
    let spaceIDs = Set(spaces.map(\.id))
    return windows.contains { window in
      let pins = Dictionary(uniqueKeysWithValues: window.pins.map { ($0.tabID, $0.pinID) })
      let tabs = window.session.spaces.filter { spaceIDs.contains($0.id) }.flatMap(\.tabs)
      return tabs.contains { tab in
        (pins[tab.id].flatMap { addresses[$0] } ?? openAddresses[tab.id]) != tab.url
      }
        || window.session.favoritePages.contains { page in
          addresses[page.favoriteID].map { $0 != page.tab.url } ?? false
        }
    }
  }

  /// Takes the Spaces and Favorites of an import out again, with their pages. A profile that it
  /// made stays here, because its saved data leaves together with it: see `emptyProfiles(of:)`.
  public mutating func undoSidebarImport(_ receipt: SidebarImportReceipt) throws {
    let spaceIDs = Set(receipt.spaces.map(\.id))
    let favoriteIDs = Set(receipt.favorites.map(\.id))
    var draft = self
    draft.catalog.spaces.removeAll { spaceIDs.contains($0.id) }
    draft.catalog.favorites.removeAll { favoriteIDs.contains($0.id) }
    let profiles = draft.catalog.profiles
    if let profile = profiles.first(where: { !receipt.profileIDs.contains($0.id) })
      ?? profiles.first
    {
      draft.keepOneSpace(in: profile)
    }
    for index in draft.windows.indices {
      draft.windows[index].session.favoritePages.removeAll { favoriteIDs.contains($0.favoriteID) }
      if spaceIDs.contains(draft.windows[index].session.selectedSpaceID),
        let before = receipt.spaceBefore, draft.catalog.spaces.contains(where: { $0.id == before })
      {
        draft.windows[index].session.selectedSpaceID = before
      }
    }
    try draft.projectAllWindows()
    self = draft
  }

  /// Profiles that the import made and that hold nothing now.
  public func emptyProfiles(of receipt: SidebarImportReceipt) -> [UUID] {
    receipt.profileIDs.filter { id in
      catalog.profiles.contains { $0.id == id } && !catalog.spaces.contains { $0.profileID == id }
        && !catalog.favorites.contains { $0.profileID == id }
    }
  }

  private mutating func profile(
    for target: SidebarImportPart.Target, receipt: inout SidebarImportReceipt
  ) throws -> UUID {
    switch target {
    case .existing(let id):
      guard catalog.profiles.contains(where: { $0.id == id }) else {
        throw WorkspaceError.invalidState
      }
      return id
    case .new(let name):
      let id = try createProfile(name: name)
      receipt.profileIDs.append(id)
      return id
    }
  }

  /// Returns the Favorites for which the profile has no room.
  private mutating func addFavorites(
    _ favorites: [BrowserTab], to profileID: UUID, receipt: inout SidebarImportReceipt
  ) -> [BrowserTab] {
    let present = self.favorites(for: profileID)
    var known = Set(present.map(\.originalURL))
    var room = BrowserSession.maximumFavoritesPerProfile - present.count
    var overflow: [BrowserTab] = []
    for page in favorites {
      guard known.insert(page.url).inserted else {
        receipt.knownFavorites += 1
        continue
      }
      guard room > 0 else {
        overflow.append(page)
        continue
      }
      room -= 1
      let favorite = BrowserFavorite(
        profileID: profileID, originalURL: page.url, title: page.displayName)
      catalog.favorites.append(favorite)
      receipt.favorites.append(favorite)
    }
    receipt.favoritesAsTabs += overflow.count
    return overflow
  }

  /// Favorites show above the Spaces of their profile, so a profile without a Space gets one.
  private mutating func addSpaces(
    _ part: SidebarImportPart, overflow: [BrowserTab], to profileID: UUID,
    receipt: inout SidebarImportReceipt
  ) {
    let title = BrowserLocalization.string("Favorites")
    var added = part.spaces.map { source in
      let isKnown = catalog.spaces.contains { $0.id == source.stableID }
      let space = source.space(id: isKnown ? UUID() : source.stableID, profileID: profileID)
      if !source.openTabs.isEmpty {
        receipt.openTabs[space.id] = source.openTabs.map {
          BrowserTab(url: $0.url, title: $0.title, givenName: $0.givenName)
        }
      }
      return space
    }
    if added.isEmpty,
      !overflow.isEmpty || !catalog.spaces.contains(where: { $0.profileID == profileID })
    {
      added = [
        BrowserSpace(
          profileID: profileID, name: title, symbol: "star.fill", tint: ImportedSpace.defaultTint)
      ]
    }
    if !overflow.isEmpty {
      let folder = BrowserFolder(name: title)
      added[0].folders.append(folder)
      added[0].tabs += overflow.map {
        BrowserTab(
          url: $0.url, title: $0.title, isPinned: true, folderID: folder.id, givenName: $0.givenName
        )
      }
    }
    catalog.spaces += added
    receipt.spaces += added
  }

  /// No tab is selected in a new Space, so no page loads.
  private mutating func arrive(in windowID: UUID, receipt: inout SidebarImportReceipt) throws {
    guard let window = windows.firstIndex(where: { $0.id == windowID }) else {
      throw WorkspaceError.unknownWindow
    }
    for space in windows[window].session.spaces.indices {
      let id = windows[window].session.spaces[space].id
      windows[window].session.spaces[space].tabs += receipt.openTabs[id] ?? []
    }
    guard let first = receipt.spaces.first else { return }
    receipt.spaceBefore = windows[window].session.selectedSpaceID
    windows[window].session.selectedSpaceID = first.id
  }
}

extension BrowserSession {
  fileprivate mutating func collapseFolders(_ ids: Set<UUID>) {
    for space in spaces.indices {
      for folder in spaces[space].folders.indices
      where ids.contains(spaces[space].folders[folder].id) {
        spaces[space].folders[folder].isCollapsed = true
      }
    }
  }
}

extension ImportedSpace {
  /// The Space as it will look, to show before anything is added. Folders and tabs keep the
  /// identities they have here, so that the person can leave them out.
  public var preview: BrowserSpace {
    var space = look(id: stableID, profileID: stableID)
    space.folders = folders
    space.tabs = pinnedTabs
    return space
  }

  /// Without the folders and tabs that the person leaves out. A folder takes everything in it along.
  /// For malformed imports, keep the first folder with each ID and omit branches with cyclic ancestry.
  public func keeping(allBut leftOut: Set<UUID>, openTabs keepsOpenTabs: Bool) -> ImportedSpace {
    var seen: Set<UUID> = []
    let distinctFolders = folders.filter { seen.insert($0.id).inserted }
    let parents = Dictionary(uniqueKeysWithValues: distinctFolders.map { ($0.id, $0.parentID) })
    func isLeftOut(_ folder: UUID?) -> Bool {
      var place = folder
      var visited: Set<UUID> = []
      while let id = place {
        if leftOut.contains(id) || !visited.insert(id).inserted { return true }
        place = parents[id] ?? nil
      }
      return false
    }
    return ImportedSpace(
      source: source, id: id, name: name, symbol: symbol, color: color,
      folders: distinctFolders.filter { !isLeftOut($0.id) },
      pinnedTabs: pinnedTabs.filter { !leftOut.contains($0.id) && !isLeftOut($0.folderID) },
      openTabs: keepsOpenTabs ? openTabs : [])
  }

  fileprivate static let defaultTint = SpaceTint.ocean

  /// Made from the identity in the other browser, so that a second import knows its Spaces. Two
  /// browsers can use the same identity, so the name of the browser is part of it.
  fileprivate var stableID: UUID {
    var bytes = Array(
      SHA256.hash(data: Data("shaar.imported-space:\(source.rawValue):\(id)".utf8)).prefix(16))
    bytes[6] = bytes[6] & 0x0F | 0x80
    bytes[8] = bytes[8] & 0x3F | 0x80
    return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
  }

  /// Other browsers have profiles where Arc has Spaces, so a person stands for them.
  private var defaultSymbol: String { source == .arc ? "square.stack.3d.up" : "person" }

  private func look(id: UUID, profileID: UUID) -> BrowserSpace {
    BrowserSpace(
      id: id, profileID: profileID, name: name, symbol: symbol ?? defaultSymbol,
      tint: source == .arc ? Self.defaultTint : .forest, customRGB: color)
  }

  /// Folders and tabs get new identities, because the same Space can arrive more than once.
  fileprivate func space(id: UUID, profileID: UUID) -> BrowserSpace {
    let folderIDs = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, UUID()) })
    var space = look(id: id, profileID: profileID)
    space.folders = folders.compactMap { folder in
      folderIDs[folder.id].map {
        BrowserFolder(
          id: $0, name: folder.name, parentID: folder.parentID.flatMap { folderIDs[$0] })
      }
    }
    space.tabs = pinnedTabs.map {
      BrowserTab(
        url: $0.url, title: $0.title, isPinned: true,
        folderID: $0.folderID.flatMap { folderIDs[$0] }, givenName: $0.givenName)
    }
    return space
  }
}
