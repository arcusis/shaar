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
  @discardableResult
  public mutating func importSidebar(_ parts: [SidebarImportPart]) throws -> SidebarImportReceipt {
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
      draft.addSpaces(part.spaces, overflow: overflow, to: profileID, receipt: &receipt)
    }
    guard !receipt.isEmpty else { return receipt }
    try draft.projectAllWindows()
    let wasEmpty = catalog.isUntouched
    let folderIDs = Set(receipt.spaces.flatMap(\.folders).map(\.id))
    for index in draft.windows.indices {
      draft.windows[index].session.collapseFolders(folderIDs)
      if wasEmpty, windows[index].tabsOfItsOwn.isEmpty, let first = receipt.spaces.first {
        draft.windows[index].session.selectedSpaceID = first.id
      }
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
    let spaceIDs = Set(spaces.map(\.id))
    return windows.contains { window in
      let pins = Dictionary(uniqueKeysWithValues: window.pins.map { ($0.tabID, $0.pinID) })
      let tabs = window.session.spaces.filter { spaceIDs.contains($0.id) }.flatMap(\.tabs)
      return tabs.contains { tab in pins[tab.id].flatMap { addresses[$0] } != tab.url }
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
    _ spaces: [ImportedSpace], overflow: [BrowserTab], to profileID: UUID,
    receipt: inout SidebarImportReceipt
  ) {
    let title = BrowserLocalization.string("Favorites")
    var added = spaces.map { source in
      let isKnown = catalog.spaces.contains { $0.id == source.stableID }
      return source.space(id: isKnown ? UUID() : source.stableID, profileID: profileID)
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
}

extension WorkspaceCatalog {
  /// Nothing is saved in any Space, as at the first start of Shaar.
  fileprivate var isUntouched: Bool {
    favorites.isEmpty && spaces.allSatisfy { $0.tabs.isEmpty && $0.folders.isEmpty }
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

  /// Folders and tabs get new identities, because the same Space can arrive more than once.
  fileprivate func space(id: UUID, profileID: UUID) -> BrowserSpace {
    let folderIDs = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, UUID()) })
    var space = BrowserSpace(
      id: id, profileID: profileID, name: name, symbol: symbol ?? "square.stack.3d.up",
      tint: Self.defaultTint, customRGB: color)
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
