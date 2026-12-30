// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

enum SessionFolderValidation {
  static func folderItemsMatch(
    _ space: BrowserSpace, makeItems: () -> [PinnedSidebarItem]
  ) -> Bool {
    guard !space.folders.isEmpty else { return true }
    return makeItems().count(where: {
      if case .folder = $0 { return true }
      return false
    }) == space.folders.count
  }

  static func membershipIsValid(folders: [BrowserFolder], tabs: [BrowserTab]) -> Bool {
    let pinStateByFolderID = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0.isPinned) })
    return folders.allSatisfy { folder in
      !folder.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        && (folder.parentID.map { pinStateByFolderID[$0] == folder.isPinned } ?? true)
    }
      && tabs.allSatisfy { tab in
        tab.folderID.map { pinStateByFolderID[$0] == tab.isPinned } ?? true
      }
  }
}

public struct BrowserProfile: Codable, Identifiable, Equatable, Sendable {
  public let id: UUID
  public var name: String
  public var tint: SpaceTint?
  public var customRGB: SpaceRGBColor?
  /// SF Symbol shown for the profile; nil uses the default person glyph.
  public var symbol: String?

  public init(
    id: UUID = UUID(), name: String, tint: SpaceTint? = nil, customRGB: SpaceRGBColor? = nil,
    symbol: String? = nil
  ) {
    self.id = id
    self.name = name
    self.tint = tint
    self.customRGB = customRGB
    self.symbol = Self.usableSymbol(symbol)
  }

  private static func usableSymbol(_ value: String?) -> String? {
    let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed?.isEmpty == true ? nil : trimmed
  }

  private enum CodingKeys: String, CodingKey { case id, name, tint, customRGB, symbol }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decode(UUID.self, forKey: .id)
    name = try values.decode(String.self, forKey: .name)
    tint = try values.decodeIfPresent(SpaceTint.self, forKey: .tint)
    customRGB = try values.decodeIfPresent(SpaceRGBColor.self, forKey: .customRGB)
    symbol = Self.usableSymbol(try values.decodeIfPresent(String.self, forKey: .symbol))
  }

  public func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encode(id, forKey: .id)
    try values.encode(name, forKey: .name)
    try values.encodeIfPresent(tint, forKey: .tint)
    try values.encodeIfPresent(customRGB, forKey: .customRGB)
    try values.encodeIfPresent(symbol, forKey: .symbol)
  }
}

public enum SpaceTint: String, Codable, CaseIterable, Sendable {
  case lavender, ocean, rose, forest
}

public struct BrowserTab: Codable, Identifiable, Equatable, Sendable {
  public let id: UUID
  public var url: URL
  public var title: String
  /// The name the user gave to this tab. The page keeps changing `title` behind it. Nil without one.
  public internal(set) var givenName: String?
  public var isPinned: Bool
  public var keepAlive: Bool
  /// The user muted this tab, and its page is in WebKit. It stays silent after a restart. Where
  /// WebKit cannot mute a page, sound waits for a press on play instead.
  public var soundNeedsPress: Bool
  public var folderID: UUID?
  /// Security-scoped bookmark for a `file:` tab, so access survives relaunch in the App Sandbox.
  public var fileBookmark: Data?

  public init(
    id: UUID = UUID(), url: URL, title: String? = nil, isPinned: Bool = false,
    folderID: UUID? = nil, keepAlive: Bool = false, fileBookmark: Data? = nil,
    soundNeedsPress: Bool = false, givenName: String? = nil
  ) {
    self.id = id
    self.url = url
    if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      self.title = title
    } else {
      self.title = Self.fallbackTitle(for: url)
    }
    self.givenName = Self.usableName(givenName)
    self.isPinned = isPinned
    self.keepAlive = keepAlive
    self.soundNeedsPress = soundNeedsPress
    self.folderID = folderID
    self.fileBookmark = NavigationInput.isLocalFileURL(url) ? fileBookmark : nil
  }

  /// Title used until the page reports one: the host, or the file name for a local file.
  public static func fallbackTitle(for url: URL) -> String {
    if NavigationInput.isLocalFileURL(url) { return url.lastPathComponent }
    return url.host() ?? url.absoluteString
  }

  /// What the user sees as the name of the tab.
  public var displayName: String { givenName ?? title }

  /// The title of the page while the tab shows a name of its own. Nil without one.
  public var titleBehindName: String? { givenName == nil ? nil : title }

  static func usableName(_ name: String?) -> String? {
    let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed?.isEmpty == true ? nil : trimmed
  }

  private enum CodingKeys: String, CodingKey {
    case id, url, title, givenName, isPinned, folderID, keepAlive, fileBookmark, soundNeedsPress
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decode(UUID.self, forKey: .id)
    url = try values.decode(URL.self, forKey: .url)
    title = try values.decode(String.self, forKey: .title)
    givenName = Self.usableName(try values.decodeIfPresent(String.self, forKey: .givenName))
    isPinned = try values.decode(Bool.self, forKey: .isPinned)
    folderID = try values.decodeIfPresent(UUID.self, forKey: .folderID)
    keepAlive = try values.decodeIfPresent(Bool.self, forKey: .keepAlive) ?? false
    soundNeedsPress = try values.decodeIfPresent(Bool.self, forKey: .soundNeedsPress) ?? false
    let bookmark = try values.decodeIfPresent(Data.self, forKey: .fileBookmark)
    fileBookmark = NavigationInput.isLocalFileURL(url) ? bookmark : nil
  }

  public func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encode(id, forKey: .id)
    try values.encode(url, forKey: .url)
    try values.encode(title, forKey: .title)
    try values.encodeIfPresent(givenName, forKey: .givenName)
    try values.encode(isPinned, forKey: .isPinned)
    try values.encodeIfPresent(folderID, forKey: .folderID)
    if keepAlive { try values.encode(true, forKey: .keepAlive) }
    if soundNeedsPress { try values.encode(true, forKey: .soundNeedsPress) }
    try values.encodeIfPresent(fileBookmark, forKey: .fileBookmark)
  }
}

public struct BrowserSplit: Codable, Identifiable, Equatable, Sendable {
  /// Arc's limit: up to four tabs in one split.
  public static let maxPanes = 4

  public let id: UUID
  public internal(set) var root: SplitNode
  public var tabIDs: [UUID] { root.paneIDs }

  public init(id: UUID = UUID(), root: SplitNode) {
    self.id = id
    self.root = root
  }

  public init(id: UUID = UUID(), tabIDs: [UUID], ratio: Double = 0.5) {
    let weights = tabIDs.count == 2 ? [ratio, 1 - ratio] : nil
    let panes = tabIDs.map(SplitNode.pane)
    self.init(
      id: id,
      root: weights.map { .group(.columns, panes, $0) } ?? .evenly(.columns, panes))
  }

  private enum CodingKeys: String, CodingKey {
    case id, root, tabIDs, ratio
  }

  /// Older sessions stored two side-by-side tabs and a divider ratio.
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let id = try c.decode(UUID.self, forKey: .id)
    if let root = try c.decodeIfPresent(SplitNode.self, forKey: .root) {
      self.init(id: id, root: root)
    } else {
      self.init(
        id: id, tabIDs: try c.decode([UUID].self, forKey: .tabIDs),
        ratio: try c.decodeIfPresent(Double.self, forKey: .ratio) ?? 0.5)
    }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(id, forKey: .id)
    try c.encode(root, forKey: .root)
  }

  var isValid: Bool {
    (2...Self.maxPanes).contains(tabIDs.count) && root.isValid
  }
}

public struct BrowserSpace: Codable, Identifiable, Equatable, Sendable {
  public let id: UUID
  public internal(set) var profileID: UUID
  public var name: String
  public var symbol: String
  public var tint: SpaceTint
  public var customRGB: SpaceRGBColor?
  public var tabs: [BrowserTab]
  public var selectedTabID: UUID?
  public var selectedFavoriteID: UUID?
  public var folders: [BrowserFolder]
  public var splits: [BrowserSplit]

  public init(
    id: UUID = UUID(), profileID: UUID, name: String, symbol: String,
    tint: SpaceTint, customRGB: SpaceRGBColor? = nil, tabs: [BrowserTab] = [],
    selectedTabID: UUID? = nil, selectedFavoriteID: UUID? = nil,
    folders: [BrowserFolder] = [], splits: [BrowserSplit] = []
  ) {
    self.id = id
    self.profileID = profileID
    self.name = name
    self.symbol = Self.usableSymbol(symbol)
    self.tint = tint
    self.customRGB = customRGB
    self.tabs = tabs
    self.selectedTabID = selectedTabID ?? tabs.first?.id
    self.selectedFavoriteID = selectedFavoriteID
    self.folders = folders
    self.splits = splits
  }

  private static func usableSymbol(_ value: String) -> String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? "square.stack" : trimmed
  }

  private enum CodingKeys: String, CodingKey {
    case id, profileID, name, symbol, tint, customRGB, tabs, selectedTabID, selectedFavoriteID,
      folders, splits
  }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(UUID.self, forKey: .id)
    profileID = try c.decode(UUID.self, forKey: .profileID)
    name = try c.decode(String.self, forKey: .name)
    symbol = Self.usableSymbol(try c.decode(String.self, forKey: .symbol))
    tint = try c.decode(SpaceTint.self, forKey: .tint)
    customRGB = try c.decodeIfPresent(SpaceRGBColor.self, forKey: .customRGB)
    tabs = try c.decode([BrowserTab].self, forKey: .tabs)
    selectedTabID = try c.decodeIfPresent(UUID.self, forKey: .selectedTabID)
    selectedFavoriteID = try c.decodeIfPresent(UUID.self, forKey: .selectedFavoriteID)
    folders = try c.decode([BrowserFolder].self, forKey: .folders)
    splits = try c.decodeIfPresent([BrowserSplit].self, forKey: .splits) ?? []
  }

  public mutating func reconcileSplits() {
    let ids = Set(tabs.map(\.id))
    splits = splits.compactMap { split in
      var root: SplitNode? = split.root
      for id in split.tabIDs where !ids.contains(id) { root = root?.removing(id) }
      guard let root, root.paneIDs.count >= 2 else { return nil }
      return BrowserSplit(id: split.id, root: root)
    }
  }

  public var selectedTab: BrowserTab? { tabs.first { $0.id == selectedTabID } }
}

public enum SessionError: Error, LocalizedError, Equatable {
  case unsupportedVersion, invalidState

  public var errorDescription: String? {
    switch self {
    case .unsupportedVersion:
      BrowserLocalization.string("This session was saved by an unsupported browser version.")
    case .invalidState:
      BrowserLocalization.string("The saved session contains invalid spaces, profiles, or tabs.")
    }
  }
}

public struct BrowserSession: Codable, Equatable, Sendable {
  /// Private sessions exist only in memory and cannot join the saved workspace.
  private(set) var isPrivateWindow = false
  public static let currentVersion = 4
  public let version: Int
  public private(set) var profiles: [BrowserProfile]
  public internal(set) var spaces: [BrowserSpace]
  public internal(set) var selectedSpaceID: UUID
  public internal(set) var closedTabs: [ClosedBrowserTab]
  public internal(set) var favorites: [BrowserFavorite]
  public internal(set) var favoritePages: [BrowserFavoritePage]

  public init(
    profiles: [BrowserProfile], spaces: [BrowserSpace], selectedSpaceID: UUID,
    favorites: [BrowserFavorite] = [], favoritePages: [BrowserFavoritePage] = []
  ) throws {
    self.version = Self.currentVersion
    self.profiles = profiles
    self.spaces = spaces
    self.selectedSpaceID = selectedSpaceID
    closedTabs = []
    self.favorites = favorites
    self.favoritePages = favoritePages
    try validate()
  }

  private enum CodingKeys: String, CodingKey {
    case version, profiles, spaces, selectedSpaceID, closedTabs, favorites, favoritePages
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let sourceVersion = try values.decode(Int.self, forKey: .version)
    guard [1, 2, 3, 4].contains(sourceVersion) else { throw SessionError.unsupportedVersion }
    version = Self.currentVersion
    profiles = try values.decode([BrowserProfile].self, forKey: .profiles)
    spaces =
      sourceVersion == 1
      ? try values.decode([LegacySpace].self, forKey: .spaces).map(\.value)
      : try values.decode([BrowserSpace].self, forKey: .spaces)
    selectedSpaceID = try values.decode(UUID.self, forKey: .selectedSpaceID)
    if sourceVersion >= 3 {
      closedTabs = try values.decode([ClosedBrowserTab].self, forKey: .closedTabs)
    } else {
      guard
        try values.decodeIfPresent([ClosedBrowserTab].self, forKey: .closedTabs)?.isEmpty != false
      else { throw SessionError.invalidState }
      closedTabs = []
    }
    if sourceVersion == Self.currentVersion {
      favorites = try values.decode([BrowserFavorite].self, forKey: .favorites)
      favoritePages = try values.decode([BrowserFavoritePage].self, forKey: .favoritePages)
    } else {
      guard
        try values.decodeIfPresent([BrowserFavorite].self, forKey: .favorites)?.isEmpty != false,
        try values.decodeIfPresent([BrowserFavoritePage].self, forKey: .favoritePages)?.isEmpty
          != false
      else { throw SessionError.invalidState }
      favorites = []
      favoritePages = []
    }
    try validate()
  }

  public var selectedSpace: BrowserSpace { spaces.first { $0.id == selectedSpaceID }! }

  public static func fresh() -> BrowserSession {
    fresh(language: BrowserLanguage.currentLaunchLanguage)
  }

  /// A window-local model for an off-the-record profile. It must never be passed to a SessionFile.
  public static func privateWindow(
    sourceProfileID: UUID, firstTabID: UUID, firstTabTitle: String? = nil,
    language: BrowserLanguage = .currentLaunchLanguage
  ) throws -> BrowserSession {
    let name = BrowserLocalization.string("Private", table: "Core", language: language)
    let profile = BrowserProfile(id: sourceProfileID, name: name, symbol: "eye.slash")
    let first = BrowserTab(
      id: firstTabID, url: URL(string: "about:blank")!, title: firstTabTitle)
    let space = BrowserSpace(
      profileID: sourceProfileID, name: name, symbol: "eye.slash",
      tint: .lavender, tabs: [first], selectedTabID: firstTabID)
    var session = try BrowserSession(
      profiles: [profile], spaces: [space], selectedSpaceID: space.id)
    session.isPrivateWindow = true
    return session
  }

  /// What a new user starts with: one Space, which setup lets them name. They add the others.
  public static func newUser(language: BrowserLanguage = .currentLaunchLanguage) -> BrowserSession {
    let name = BrowserLocalization.string("Personal", table: "Core", language: language)
    let profile = BrowserProfile(name: name)
    let space = BrowserSpace(profileID: profile.id, name: name, symbol: "house", tint: .lavender)
    // These values are constructed together and satisfy the session invariants.
    return try! BrowserSession(profiles: [profile], spaces: [space], selectedSpaceID: space.id)
  }

  /// Two Spaces with a profile each, for previews and tests.
  static func fresh(language: BrowserLanguage) -> BrowserSession {
    let personalName = BrowserLocalization.string("Personal", table: "Core", language: language)
    let workName = BrowserLocalization.string("Work", table: "Core", language: language)
    let personal = BrowserProfile(name: personalName)
    let work = BrowserProfile(name: workName)
    let spaces = [
      BrowserSpace(profileID: personal.id, name: personalName, symbol: "house", tint: .lavender),
      BrowserSpace(profileID: work.id, name: workName, symbol: "briefcase", tint: .ocean),
    ]
    // These values are constructed together and satisfy the session invariants.
    return try! BrowserSession(
      profiles: [personal, work], spaces: spaces, selectedSpaceID: spaces[0].id)
  }

  public func validate() throws {
    guard version == Self.currentVersion else { throw SessionError.unsupportedVersion }
    let profileIDs = Set(profiles.map(\.id))
    let spaceIDs = Set(spaces.map(\.id))
    let tabIDs = spaces.flatMap { $0.tabs.map(\.id) }
    let folderIDs = spaces.flatMap { $0.folders.map(\.id) }
    let closedIDs = closedTabs.map(\.id)
    let favoriteIDs = favorites.map(\.id)
    let favoritePageIDs = favoritePages.map(\.tab.id)
    let favoritePageFavoriteIDs = Set(favoritePages.map(\.favoriteID))
    guard !profiles.isEmpty, !spaces.isEmpty,
      profileIDs.count == profiles.count,
      spaceIDs.count == spaces.count,
      Set(tabIDs).count == tabIDs.count,
      Set(folderIDs).count == folderIDs.count,
      Set(closedIDs).count == closedIDs.count,
      Set(closedIDs).isDisjoint(with: tabIDs + favoritePageIDs),
      Set(tabIDs).isDisjoint(with: favoritePageIDs),
      Set(favoritePageIDs).count == favoritePageIDs.count,
      Set(favoriteIDs).count == favoriteIDs.count,
      favoritePageFavoriteIDs.count == favoritePages.count,
      spaceIDs.contains(selectedSpaceID),
      profiles.allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
      spaces.allSatisfy({ space in
        profileIDs.contains(space.profileID)
          && !space.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          && (space.selectedTabID == nil || space.tabs.contains { $0.id == space.selectedTabID })
          && space.tabs.allSatisfy(Self.canHoldTab)
      })
    else { throw SessionError.invalidState }
    let favoritesByID = Dictionary(uniqueKeysWithValues: favorites.map { ($0.id, $0) })
    let spaceProfileIDs = Set(spaces.map(\.profileID))
    guard
      favorites.allSatisfy({ favorite in
        profileIDs.contains(favorite.profileID) && Self.isPersistableURL(favorite.originalURL)
          && !favorite.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      }), favoritePageFavoriteIDs.isSubset(of: Set(favoriteIDs)),
      favoritePages.allSatisfy({ page in
        guard let favorite = favoritesByID[page.favoriteID] else { return false }
        return Self.canHoldFavoritePage(page.tab) && spaceProfileIDs.contains(favorite.profileID)
      }),
      spaces.allSatisfy({ space in
        space.selectedFavoriteID.map { id in
          favoritesByID[id]?.profileID == space.profileID
            && favoritePageFavoriteIDs.contains(id)
        } ?? true
      })
    else { throw SessionError.invalidState }
    let spacesByID = Dictionary(uniqueKeysWithValues: spaces.map { ($0.id, $0) })
    let closedCounts = Dictionary(grouping: closedTabs, by: \.spaceID)
    guard closedCounts.values.allSatisfy({ $0.count <= Self.closedTabLimitPerSpace }),
      closedTabs.allSatisfy({ entry in
        spacesByID[entry.spaceID]?.profileID == entry.profileID && entry.index >= 0
          && Self.isPersistableTabURL(entry.tab.url)
      })
    else { throw SessionError.invalidState }
    for space in spaces {
      if !space.splits.isEmpty {
        let splitIDs = space.splits.flatMap(\.tabIDs)
        guard Set(splitIDs).count == splitIDs.count,
          Set(space.splits.map(\.id)).count == space.splits.count,
          space.splits.allSatisfy(\.isValid),
          Set(splitIDs).isSubset(of: Set(space.tabs.map(\.id)))
        else { throw SessionError.invalidState }
      }
      guard
        SessionFolderValidation.membershipIsValid(folders: space.folders, tabs: space.tabs),
        SessionFolderValidation.folderItemsMatch(
          space,
          makeItems: {
            space.items(isPinned: true, includingCollapsed: true)
              + space.items(isPinned: false, includingCollapsed: true)
          })
      else { throw SessionError.invalidState }
    }
  }

  public mutating func selectSpace(_ id: UUID) {
    guard spaces.contains(where: { $0.id == id }) else { return }
    selectedSpaceID = id
  }

  public mutating func cycleSpace(by offset: Int) {
    guard let index = spaces.firstIndex(where: { $0.id == selectedSpaceID }) else { return }
    let step = offset % spaces.count
    let next = ((index + step) % spaces.count + spaces.count) % spaces.count
    selectedSpaceID = spaces[next].id
  }

  @discardableResult
  public mutating func moveSpace(_ id: UUID, before targetID: UUID?) -> Bool {
    guard id != targetID, let source = spaces.firstIndex(where: { $0.id == id }),
      targetID == nil || spaces.contains(where: { $0.id == targetID })
    else { return false }
    var reordered = spaces
    let space = reordered.remove(at: source)
    let destination = reordered.firstIndex { $0.id == targetID } ?? reordered.endIndex
    reordered.insert(space, at: destination)
    guard reordered != spaces else { return false }
    spaces = reordered
    return true
  }

  /// Moving a live tab never changes its engine profile or document identity.
  @discardableResult
  public mutating func moveTab(
    _ id: UUID, from sourceID: UUID, to destinationID: UUID,
    before targetID: UUID? = nil, pinned: Bool? = nil, folderID: UUID? = nil
  ) -> Bool {
    guard id != targetID, let source = spaces.firstIndex(where: { $0.id == sourceID }),
      let destination = spaces.firstIndex(where: { $0.id == destinationID }),
      spaces[source].profileID == spaces[destination].profileID,
      let position = spaces[source].tabs.firstIndex(where: { $0.id == id })
    else { return false }
    var tab = spaces[source].tabs[position]
    if let folderID {
      guard let folder = spaces[destination].folders.first(where: { $0.id == folderID }),
        pinned == nil || pinned == folder.isPinned
      else { return false }
      tab.folderID = folderID
      tab.isPinned = folder.isPinned
    } else if source != destination || pinned != nil {
      tab.folderID = nil
      tab.isPinned = pinned ?? tab.isPinned
    }
    guard Self.canHoldTab(tab) else { return false }
    if let targetID {
      guard let target = spaces[destination].tabs.first(where: { $0.id == targetID }),
        target.isPinned == tab.isPinned, target.folderID == tab.folderID
      else { return false }
    }
    let followsSelection =
      sourceID == selectedSpaceID
      && spaces[source].selectedFavoriteID == nil && spaces[source].selectedTabID == id
    let staysInSection =
      source == destination && tab.isPinned == spaces[source].tabs[position].isPinned
      && tab.folderID == spaces[source].tabs[position].folderID
    let targetInSameSplit = spaces[source].splits.contains { split in
      split.tabIDs.contains(id) && targetID.map(split.tabIDs.contains) == true
    }
    var updated = spaces
    updated[source].tabs.remove(at: position)
    if !staysInSection || !targetInSameSplit {
      // A tab payload always moves one page, including when its drag presentation expired.
      updated[source].splits = updated[source].splits.compactMap { split in
        guard split.tabIDs.contains(id) else { return split }
        guard let root = split.root.removing(id), root.paneIDs.count >= 2 else { return nil }
        return BrowserSplit(id: split.id, root: root)
      }
    }
    if source != destination { updated[source].reconcileSplits() }
    let tabs = updated[destination].tabs
    let insertion =
      targetID.flatMap { target in tabs.firstIndex { $0.id == target } }
      ?? tabs.lastIndex(where: { $0.isPinned == tab.isPinned && $0.folderID == tab.folderID }).map {
        $0 + 1
      }
      ?? (tab.isPinned ? tabs.startIndex : tabs.endIndex)
    updated[destination].tabs.insert(tab, at: insertion)
    updated[destination].expandFolderPath(tab.folderID)
    if source != destination {
      if updated[source].selectedTabID == id {
        let remaining = updated[source].tabs
        updated[source].selectedTabID =
          remaining.isEmpty ? nil : remaining[min(position, remaining.count - 1)].id
        let fallbackFolder = updated[source].selectedTab?.folderID
        updated[source].expandFolderPath(fallbackFolder)
      }
      if followsSelection || updated[destination].selectedTabID == nil {
        updated[destination].selectedTabID = id
      }
      if followsSelection { updated[destination].selectedFavoriteID = nil }
    }
    guard updated != spaces else { return false }
    spaces = updated
    if followsSelection { selectedSpaceID = destinationID }
    return true
  }

  @discardableResult
  public mutating func addSpace(
    name: String, sharingProfile profileID: UUID? = nil, tint: SpaceTint? = nil,
    customRGB: SpaceRGBColor? = nil
  ) -> UUID? {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return nil }
    let profile: BrowserProfile
    if let profileID {
      guard let existing = profiles.first(where: { $0.id == profileID }) else { return nil }
      profile = existing
    } else {
      profile = BrowserProfile(name: name)
      profiles.append(profile)
    }
    let color = tint ?? SpaceTint.allCases[spaces.count % SpaceTint.allCases.count]
    let space = BrowserSpace(
      profileID: profile.id, name: name, symbol: "square.stack", tint: color,
      customRGB: customRGB)
    spaces.append(space)
    selectedSpaceID = space.id
    return space.id
  }

  @discardableResult
  public mutating func updateSpace(
    _ id: UUID, name: String, tint: SpaceTint, customRGB: SpaceRGBColor? = nil
  ) -> Bool {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, let index = spaces.firstIndex(where: { $0.id == id }) else {
      return false
    }
    spaces[index].name = name
    spaces[index].tint = tint
    spaces[index].customRGB = customRGB
    return true
  }

  @discardableResult
  public mutating func createProfile(name: String) -> UUID? {
    let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanName.isEmpty else { return nil }
    let profile = BrowserProfile(name: cleanName)
    profiles.append(profile)
    return profile.id
  }

  /// Explicitly reassign a Space; profile-owned Favorites stay with their original profile.
  @discardableResult
  public mutating func setSpaceProfile(_ id: UUID, to profileID: UUID) -> Bool {
    guard profiles.contains(where: { $0.id == profileID }),
      let index = spaces.firstIndex(where: { $0.id == id })
    else { return false }
    let oldProfile = spaces[index].profileID
    guard oldProfile != profileID else { return true }
    spaces[index].profileID = profileID
    spaces[index].selectedFavoriteID = nil
    closedTabs.removeAll { $0.spaceID == id }
    if !spaces.contains(where: { $0.profileID == oldProfile }) {
      let oldFavorites = Set(favorites.filter { $0.profileID == oldProfile }.map(\.id))
      favoritePages.removeAll { oldFavorites.contains($0.favoriteID) }
    }
    return true
  }

  @discardableResult
  public mutating func removeSpace(_ id: UUID) -> Bool {
    guard let index = spaces.firstIndex(where: { $0.id == id }), spaces.count > 1 else {
      return false
    }
    let profileID = spaces[index].profileID
    if !spaces.contains(where: { $0.profileID == profileID && $0.id != id }),
      favoritePages.contains(where: { page in
        favorites.first(where: { $0.id == page.favoriteID })?.profileID == profileID
      })
    {
      return false
    }
    return removeSpace(id, favoriteDisposition: .closePage)
  }

  @discardableResult
  public mutating func removeSpace(
    _ id: UUID, favoriteDisposition: FavoritePageDisposition
  ) -> Bool {
    guard spaces.count > 1, let index = spaces.firstIndex(where: { $0.id == id }) else {
      return false
    }
    let profileID = spaces[index].profileID
    let lastProfileSpace = !spaces.contains { $0.profileID == profileID && $0.id != id }
    if lastProfileSpace {
      let ownedPages = favoritePages.filter { page in
        favorites.first(where: { $0.id == page.favoriteID })?.profileID == profileID
      }
      if !ownedPages.isEmpty {
        switch favoriteDisposition {
        case .closePage:
          favoritePages.removeAll { page in
            favorites.first(where: { $0.id == page.favoriteID })?.profileID == profileID
          }
        case .preserveAsTab:
          return false
        }
        for spaceIndex in spaces.indices where spaces[spaceIndex].profileID == profileID {
          spaces[spaceIndex].selectedFavoriteID = nil
        }
      }
    }
    spaces.remove(at: index)
    closedTabs.removeAll { $0.spaceID == id }
    if selectedSpaceID == id {
      selectedSpaceID = spaces[min(index, spaces.count - 1)].id
    }
    // Removing a space must not delete a profile or its future engine-owned data.
    return true
  }

  @discardableResult
  public mutating func open(
    _ url: URL, in spaceID: UUID? = nil, fileBookmark: Data? = nil, foreground: Bool = true
  ) -> UUID? {
    guard NavigationInput.isWebURL(url) || NavigationInput.isLocalFileURL(url) else { return nil }
    return appendTab(
      BrowserTab(url: url, fileBookmark: fileBookmark), in: spaceID ?? selectedSpaceID,
      foreground: foreground)
  }

  /// A new tab that must have its network policy set before it loads any address.
  package mutating func openBlankTab(in spaceID: UUID, foreground: Bool) -> UUID? {
    appendTab(BrowserTab(url: URL(string: "about:blank")!), in: spaceID, foreground: foreground)
  }

  private mutating func appendTab(_ tab: BrowserTab, in spaceID: UUID, foreground: Bool) -> UUID? {
    guard let index = spaces.firstIndex(where: { $0.id == spaceID }) else { return nil }
    spaces[index].tabs.append(tab)
    if foreground || (spaces[index].selectedTabID == nil && spaces[index].selectedFavoriteID == nil)
    {
      spaces[index].selectedTabID = tab.id
      spaces[index].selectedFavoriteID = nil
    }
    return tab.id
  }

  public mutating func selectTab(_ tabID: UUID, in spaceID: UUID) {
    guard let index = spaces.firstIndex(where: { $0.id == spaceID }),
      spaces[index].tabs.contains(where: { $0.id == tabID })
    else { return }
    selectedSpaceID = spaceID
    spaces[index].selectedTabID = tabID
    spaces[index].selectedFavoriteID = nil
    spaces[index].expandFolderPath(spaces[index].tabs.first { $0.id == tabID }?.folderID)
  }

  public mutating func closeTab(_ tabID: UUID) {
    guard let index = spaces.firstIndex(where: { $0.tabs.contains { $0.id == tabID } }),
      let tabIndex = spaces[index].tabs.firstIndex(where: { $0.id == tabID })
    else { return }
    let splitPeer = spaces[index].splits.first { $0.tabIDs.contains(tabID) }?.tabIDs.first {
      $0 != tabID
    }
    if !NavigationInput.isTemporaryPageURL(spaces[index].tabs[tabIndex].url) {
      recordClosedTab(at: tabIndex, inSpaceAt: index)
    }
    spaces[index].tabs.remove(at: tabIndex)
    spaces[index].reconcileSplits()
    if spaces[index].selectedTabID == tabID {
      let tabs = spaces[index].tabs
      spaces[index].selectedTabID =
        splitPeer ?? (tabs.isEmpty ? nil : tabs[min(tabIndex, tabs.count - 1)].id)
      let fallbackFolder = spaces[index].selectedTab?.folderID
      spaces[index].expandFolderPath(fallbackFolder)
    }
  }

  private mutating func recordClosedTab(at tabIndex: Int, inSpaceAt index: Int) {
    closedTabs.append(
      ClosedBrowserTab(
        tab: spaces[index].tabs[tabIndex], spaceID: spaces[index].id,
        profileID: spaces[index].profileID, index: tabIndex))
    if closedTabs.filter({ $0.spaceID == spaces[index].id }).count > Self.closedTabLimitPerSpace,
      let oldest = closedTabs.firstIndex(where: { $0.spaceID == spaces[index].id })
    {
      closedTabs.remove(at: oldest)
    }
  }

  /// The session to write to disk. A later launch cannot open these pages again.
  func withoutTemporaryTabs() -> BrowserSession {
    var saved = self
    for tab in spaces.flatMap(\.tabs) where NavigationInput.isTemporaryPageURL(tab.url) {
      saved.closeTab(tab.id)
    }
    return saved
  }

  /// Moves one tab between window sessions while preserving its identity and document record.
  @discardableResult
  public mutating func transferTab(
    _ tabID: UUID, from sourceSpaceID: UUID, to destination: inout BrowserSession,
    in destinationSpaceID: UUID, before targetID: UUID? = nil,
    pinned: Bool? = nil, folderID: UUID? = nil
  ) -> Bool {
    guard let sourceSpace = spaces.first(where: { $0.id == sourceSpaceID }),
      let tab = sourceSpace.tabs.first(where: { $0.id == tabID }),
      !favoritePages.contains(where: { $0.tab.id == tabID }),
      let targetSpace = destination.spaces.first(where: { $0.id == destinationSpaceID }),
      sourceSpace.profileID == targetSpace.profileID,
      destination.page(forTabID: tabID) == nil,
      !destination.closedTabs.contains(where: { $0.id == tabID })
    else { return false }

    let targetFolder = folderID.flatMap { id in targetSpace.folders.first { $0.id == id } }
    if folderID != nil && targetFolder == nil { return false }
    if let targetFolder, let pinned, pinned != targetFolder.isPinned { return false }
    let isPinned = targetFolder?.isPinned ?? pinned ?? tab.isPinned
    let movedTab = BrowserTab(
      id: tab.id, url: tab.url, title: tab.title,
      isPinned: isPinned, folderID: folderID, keepAlive: tab.keepAlive,
      fileBookmark: tab.fileBookmark, soundNeedsPress: tab.soundNeedsPress,
      givenName: tab.givenName)
    guard Self.canHoldTab(movedTab) else { return false }
    if let targetID {
      guard let target = targetSpace.tabs.first(where: { $0.id == targetID }),
        target.isPinned == isPinned, target.folderID == folderID
      else { return false }
    }
    var sourceDraft = self
    var destinationDraft = destination
    // A move is not a close: it must not record this tab or evict an older closed one.
    sourceDraft.closeTab(tabID)
    sourceDraft.closedTabs = closedTabs
    guard
      let destinationIndex = destinationDraft.spaces.firstIndex(where: {
        $0.id == destinationSpaceID
      })
    else { return false }
    var destinationTabs = destinationDraft.spaces[destinationIndex].tabs
    let insertion =
      targetID.flatMap { target in destinationTabs.firstIndex { $0.id == target } }
      ?? destinationTabs.lastIndex(where: {
        $0.isPinned == isPinned && $0.folderID == folderID
      }).map { $0 + 1 }
      ?? (isPinned ? destinationTabs.startIndex : destinationTabs.endIndex)
    destinationTabs.insert(movedTab, at: insertion)
    destinationDraft.spaces[destinationIndex].tabs = destinationTabs
    destinationDraft.spaces[destinationIndex].selectedTabID = tabID
    destinationDraft.spaces[destinationIndex].selectedFavoriteID = nil
    destinationDraft.spaces[destinationIndex].expandFolderPath(folderID)
    destinationDraft.selectedSpaceID = destinationSpaceID
    self = sourceDraft
    destination = destinationDraft
    return true
  }

  /// Native navigation changes metadata, never the immutable space/profile assignment.
  @discardableResult
  public mutating func updateTab(
    _ id: UUID, url: URL, title: String, allowLocalFileTransition: Bool = false
  ) -> Bool {
    guard let space = spaces.firstIndex(where: { $0.tabs.contains { $0.id == id } }),
      let tab = spaces[space].tabs.firstIndex(where: { $0.id == id }),
      Self.isPersistableURL(url)
        || (NavigationInput.isTemporaryPageURL(url) && !spaces[space].tabs[tab].isPinned)
        || (NavigationInput.isLocalFileURL(url)
          && (allowLocalFileTransition
            || NavigationInput.isLocalFileURL(spaces[space].tabs[tab].url)))
    else { return false }
    let title =
      title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? BrowserTab.fallbackTitle(for: url) : title
    guard spaces[space].tabs[tab].url != url || spaces[space].tabs[tab].title != title else {
      return false
    }
    // A bookmark names one file; navigating elsewhere leaves it pointing at the old document.
    if spaces[space].tabs[tab].url != url { spaces[space].tabs[tab].fileBookmark = nil }
    spaces[space].tabs[tab].url = url
    spaces[space].tabs[tab].title = title
    return true
  }

  /// Gives a tab a name of its own. An empty name brings back the title of the page. The name it
  /// already shows changes nothing, so the title of the page stays free to change.
  @discardableResult
  public mutating func renameTab(_ id: UUID, to name: String) -> Bool {
    guard let space = spaces.firstIndex(where: { $0.tabs.contains { $0.id == id } }),
      let tab = spaces[space].tabs.firstIndex(where: { $0.id == id })
    else { return false }
    let givenName = BrowserTab.usableName(name)
    guard givenName != spaces[space].tabs[tab].givenName,
      givenName != spaces[space].tabs[tab].displayName
    else { return false }
    spaces[space].tabs[tab].givenName = givenName
    return true
  }

  /// Popups and links inherit their engine profile. Unknown profiles are never reassigned.
  @discardableResult
  public mutating func insertNativeTab(
    _ tab: BrowserTab, profileID: UUID, openerID: UUID?, foreground: Bool
  ) -> UUID? {
    guard Self.canHoldTab(tab), !NavigationInput.isLocalFileURL(tab.url),
      !closedTabs.contains(where: { $0.id == tab.id }),
      !spaces.contains(where: { $0.tabs.contains { $0.id == tab.id } }),
      !favoritePages.contains(where: { $0.tab.id == tab.id })
    else { return nil }
    let openerSpace = spaces.firstIndex {
      $0.profileID == profileID && $0.tabs.contains { $0.id == openerID }
    }
    let currentSpace = spaces.firstIndex { $0.id == selectedSpaceID && $0.profileID == profileID }
    guard
      let index = openerSpace ?? currentSpace
        ?? spaces.firstIndex(where: { $0.profileID == profileID })
    else { return nil }
    if let folderID = tab.folderID {
      guard
        spaces[index].folders.contains(where: {
          $0.id == folderID && $0.isPinned == tab.isPinned
        })
      else { return nil }
    }
    spaces[index].tabs.append(tab)
    if foreground {
      selectedSpaceID = spaces[index].id
      spaces[index].selectedFavoriteID = nil
      spaces[index].expandFolderPath(tab.folderID)
    }
    if foreground || spaces[index].selectedTabID == nil {
      spaces[index].selectedTabID = tab.id
    }
    return spaces[index].id
  }

  static func isPersistableURL(_ url: URL) -> Bool {
    NavigationInput.isWebURL(url) || NavigationInput.isDevToolsFrontendURL(url)
      || url.absoluteString == "about:blank"
  }

  /// Ordinary tabs may also hold a local file; favorites and native popups stay web-only.
  static func isPersistableTabURL(_ url: URL) -> Bool {
    isPersistableURL(url) || NavigationInput.isLocalFileURL(url)
  }

  /// An open tab may also show a temporary page, but a pin must be able to load again.
  static func canHoldTab(_ tab: BrowserTab) -> Bool {
    isPersistableTabURL(tab.url) || (NavigationInput.isTemporaryPageURL(tab.url) && !tab.isPinned)
  }

  static func canHoldFavoritePage(_ tab: BrowserTab) -> Bool {
    !tab.isPinned && tab.folderID == nil && isPersistableURL(tab.url)
      && !tab.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /// Stores a fresh bookmark for a local-file tab; false when the tab is not one or nothing changed.
  @discardableResult
  public mutating func setFileBookmark(_ bookmark: Data?, for tabID: UUID) -> Bool {
    guard let space = spaces.firstIndex(where: { $0.tabs.contains { $0.id == tabID } }),
      let tab = spaces[space].tabs.firstIndex(where: { $0.id == tabID }),
      NavigationInput.isLocalFileURL(spaces[space].tabs[tab].url),
      spaces[space].tabs[tab].fileBookmark != bookmark
    else { return false }
    spaces[space].tabs[tab].fileBookmark = bookmark
    return true
  }

  public mutating func togglePin(_ tabID: UUID) {
    guard let index = spaces.firstIndex(where: { $0.id == selectedSpaceID }),
      let tabIndex = spaces[index].tabs.firstIndex(where: { $0.id == tabID })
    else { return }
    let space = spaces[index]
    moveTab(tabID, from: space.id, to: space.id, pinned: !space.tabs[tabIndex].isPinned)
  }

  @discardableResult
  public mutating func setKeepAlive(_ enabled: Bool, for tabID: UUID) -> Bool {
    guard let space = spaces.firstIndex(where: { $0.tabs.contains { $0.id == tabID } }),
      let tab = spaces[space].tabs.firstIndex(where: { $0.id == tabID }),
      spaces[space].tabs[tab].keepAlive != enabled
    else { return false }
    spaces[space].tabs[tab].keepAlive = enabled
    return true
  }

  @discardableResult
  public mutating func setSoundNeedsPress(_ needed: Bool, for tabID: UUID) -> Bool {
    guard let page = page(forTabID: tabID), page.tab.soundNeedsPress != needed else { return false }
    if let favorite = favoritePages.firstIndex(where: { $0.tab.id == tabID }) {
      favoritePages[favorite].tab.soundNeedsPress = needed
    }
    for space in spaces.indices {
      guard let tab = spaces[space].tabs.firstIndex(where: { $0.id == tabID }) else { continue }
      spaces[space].tabs[tab].soundNeedsPress = needed
    }
    return true
  }
}
