// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Reads the file in which Arc keeps its sidebar. The format is not documented by its maker, so
/// everything is optional here: what is missing or unknown is left out and the rest still arrives.
struct ArcSidebarReader {
  private typealias Object = [String: Any]

  private struct Content {
    var folders: [BrowserFolder] = []
    var tabs: [BrowserTab] = []
  }

  private struct Entry {
    let id: String
    let folder: UUID?
    let depth: Int
  }

  private let entries: [String: Object]
  /// For files where a parent does not list its children.
  private let entriesByParent: [String: [String]]
  private var seen: Set<String> = []
  private var intake = ImportedSidebarIntake()
  private var openTabNotes = ImportedSidebar.Notes()

  static func read(_ data: Data, profileNames: [String: String] = [:]) throws -> ImportedSidebar {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? Object,
      let sidebar = root["sidebar"] as? Object,
      let containers = sidebar["containers"] as? [Any],
      let main = mainContainer(containers.map { $0 as? Object ?? [:] })
    else { throw BrowserImport.ImportError.unsupported }
    var reader = ArcSidebarReader(items: main["items"])
    return reader.sidebar(from: main, profileNames: profileNames)
  }

  /// Names of Arc profiles by folder, from the file that lists them for the engine.
  static func profileNames(localState data: Data) -> [String: String] {
    let root = try? JSONSerialization.jsonObject(with: data) as? Object
    let profiles = (root?["profile"] as? Object)?["info_cache"] as? Object ?? [:]
    return profiles.compactMapValues {
      ImportedSidebarIntake.cleanName(($0 as? Object)?["name"] as? String)
    }
  }

  /// A key and its content follow each other in the list. Small windows have a sidebar of their own.
  private static func mainContainer(_ containers: [Object]) -> Object? {
    func holdsSidebar(_ index: Int) -> Bool { containers[index]["items"] is [Any] }
    func follows(_ key: String, _ index: Int) -> Bool {
      index > 0 && containers[index - 1][key] != nil
    }
    let index =
      containers.indices.first { holdsSidebar($0) && follows("global", $0) }
      ?? containers.indices.first { holdsSidebar($0) && !follows("littleBrowser", $0) }
    return index.map { containers[$0] }
  }

  private init(items: Any?) {
    var entries: [String: Object] = [:]
    var entriesByParent: [String: [String]] = [:]
    for case let item as Object in items as? [Any] ?? [] {
      guard let id = item["id"] as? String, entries[id] == nil else { continue }
      entries[id] = item
      if let parent = item["parentID"] as? String {
        entriesByParent[parent, default: []].append(id)
      }
    }
    self.entries = entries
    self.entriesByParent = entriesByParent
  }

  /// Reads Favorites first, so that a page that is also in a Space stays a Favorite, and open tabs
  /// last, so that they never take the room of something the person saved.
  private mutating func sidebar(from container: Object, profileNames: [String: String])
    -> ImportedSidebar
  {
    let favorites = favoritesByProfile(container["topAppsContainerIDs"])
    let spaces = uniqueSpaces(container["spaces"])
    let pinned = spaces.map { content("pinned", of: $0.value) }
    swap(&intake.notes, &openTabNotes)
    let open = spaces.map { content("unpinned", of: $0.value) }
    swap(&intake.notes, &openTabNotes)

    var spacesByProfile: [String: [ImportedSpace]] = [:]
    var profiles: [String] = []
    for (index, space) in spaces.enumerated() {
      let profile = Self.profileID(space.value["profile"])
      if spacesByProfile[profile] == nil { profiles.append(profile) }
      spacesByProfile[profile, default: []].append(
        Self.space(space.value, id: space.id, pinned: pinned[index], open: open[index]))
    }
    profiles += favorites.keys.sorted().filter { spacesByProfile[$0] == nil }
    return ImportedSidebar(
      profiles: profiles.map {
        ImportedSidebarProfile(
          id: $0, name: profileNames[$0], favorites: favorites[$0] ?? [],
          spaces: spacesByProfile[$0] ?? [])
      }, notes: intake.notes, openTabNotes: openTabNotes)
  }

  private mutating func favoritesByProfile(_ value: Any?) -> [String: [BrowserTab]] {
    var favorites: [String: [BrowserTab]] = [:]
    for (marker, id) in Self.markedIDs(value) {
      let tabs = content(of: id, isPinned: false).tabs
      if !tabs.isEmpty { favorites[Self.profileID(marker), default: []] += tabs }
    }
    return favorites
  }

  private mutating func uniqueSpaces(_ value: Any?) -> [(id: String, value: Object)] {
    var spaces: [(id: String, value: Object)] = []
    var known: Set<String> = []
    for case let space as Object in value as? [Any] ?? [] {
      let id = space["id"] as? String ?? "\(known.count)"
      guard known.insert(id).inserted, intake.hasRoomForSpace() else { continue }
      spaces.append((id, space))
    }
    return spaces
  }

  private static func space(_ space: Object, id: String, pinned: Content, open: Content)
    -> ImportedSpace
  {
    let look = space["customInfo"] as? Object
    return ImportedSpace(
      source: .arc, id: id,
      name: ImportedSidebarIntake.cleanName(space["title"] as? String)
        ?? BrowserLocalization.string("Untitled Space"),
      symbol: ArcSpaceLook.symbol(look?["iconType"]),
      color: ArcSpaceLook.color(look?["windowTheme"]),
      folders: pinned.folders, pinnedTabs: pinned.tabs, openTabs: open.tabs)
  }

  private mutating func content(_ role: String, of space: Object) -> Content {
    guard let container = Self.containerID(role, in: space) else { return Content() }
    return content(of: container, isPinned: role == "pinned")
  }

  /// Walks a container in the order of the sidebar. Each entry is taken once, so circles end.
  /// Folders exist only among pinned tabs; the pages of a split view stay beside each other.
  private mutating func content(of container: String, isPinned: Bool) -> Content {
    guard seen.insert(container).inserted else { return Content() }
    var content = Content()
    var waiting = children(of: container, folder: nil, depth: 0)
    while let next = waiting.popLast() {
      guard seen.insert(next.id).inserted, let entry = entries[next.id] else { continue }
      let data = entry["data"] as? Object ?? [:]
      if let page = data["tab"] as? Object {
        let tab = intake.tab(
          address: page["savedURL"] as? String, givenName: entry["title"] as? String,
          title: page["savedTitle"] as? String, isPinned: isPinned, in: next.folder)
        if let tab { content.tabs.append(tab) }
        continue
      }
      var folder = next.folder
      if data["list"] != nil || data["tabGroup"] != nil {
        if isPinned, next.depth < ImportedSidebarIntake.maximumDepth,
          let made = intake.folder(named: entry["title"] as? String, in: next.folder)
        {
          content.folders.append(made)
          folder = made.id
        }
      } else if data["splitView"] == nil {
        intake.refuseUnknownEntry()
      }
      waiting += children(of: next.id, folder: folder, depth: next.depth + 1)
    }
    return content
  }

  /// Last child first, because the walk takes from the end.
  private func children(of id: String, folder: UUID?, depth: Int) -> [Entry] {
    let listed = (entries[id]?["childrenIds"] as? [Any])?.compactMap { $0 as? String } ?? []
    let children = listed.isEmpty ? entriesByParent[id] ?? [] : listed
    return children.reversed().map { Entry(id: $0, folder: folder, depth: depth) }
  }

  /// A list in which a marker is followed by the identity that it describes.
  private static func markedIDs(_ value: Any?) -> [(marker: Any, id: String)] {
    let list = value as? [Any] ?? []
    return zip(list, list.dropFirst()).compactMap { marker, id in
      guard marker is Object, let id = id as? String else { return nil }
      return (marker, id)
    }
  }

  private static func containerID(_ role: String, in space: Object) -> String? {
    for key in ["containerIDs", "newContainerIDs"] {
      let list = space[key] as? [Any] ?? []
      for (marker, id) in zip(list, list.dropFirst()) {
        guard marker as? String == role || (marker as? Object)?[role] != nil else { continue }
        if let id = id as? String { return id }
      }
    }
    return nil
  }

  /// The folder name of an Arc profile. The first profile has no folder name of its own.
  private static func profileID(_ marker: Any?) -> String {
    let custom = ((marker as? Object)?["custom"] as? Object)?["_0"]
    let details = custom as? Object
    let id = details?["directoryBasename"] ?? details?["id"] ?? custom
    return ImportedSidebarIntake.cleanName(id as? String) ?? ArcSidebar.firstProfileID
  }
}
