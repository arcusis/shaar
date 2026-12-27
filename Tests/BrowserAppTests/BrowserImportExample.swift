// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ArcusisBrowser
@testable import BrowserCore

/// Takes what the import sends, and fails as told.
@MainActor
final class FakeImportLibrary: BrowserImportLibrary {
  var answers: [BrowserImportDelivery]
  var undoWorks = true
  var onAdd: (() async -> Void)?
  private(set) var wasCancelled = false
  private(set) var parts: [(profileID: UUID, batch: BrowserImportBatch)] = []
  private(set) var retries = 0
  private(set) var undone = false

  init(_ answers: [BrowserImportDelivery] = []) { self.answers = answers }

  func add(_ parts: [(profileID: UUID, batch: BrowserImportBatch)]) async -> BrowserImportDelivery {
    self.parts = parts
    await onAdd?()
    wasCancelled = Task.isCancelled
    return answers.removeFirst()
  }

  func addWhatIsMissing() async -> BrowserImportDelivery {
    retries += 1
    return answers.removeFirst()
  }

  func undoBookmarks() async -> Bool {
    undone = true
    return undoWorks
  }
}

/// Browsers and people in these examples are invented.
@MainActor
enum BrowserImportExample {
  /// A Shaar with one Space and two profiles.
  static func model(
    library: FakeImportLibrary? = nil, sources: [BrowserImportSource] = BrowserImportSource.offered,
    isInstalled: @escaping (BrowserImportSource) -> Bool = { _ in true },
    usualPlace: URL? = nil,
    tell: @escaping (String) -> Void = { _ in },
    deleteProfile: ((UUID) async throws -> Void)? = nil
  ) throws -> BrowserImportModel {
    let own = BrowserProfile(name: "Personal")
    let space = BrowserSpace(profileID: own.id, name: "Mine", symbol: "house", tint: .rose)
    let manager = try BrowserWorkspaceStore(
      initialSession: BrowserSession(
        profiles: [own, BrowserProfile(name: "Work")], spaces: [space], selectedSpaceID: space.id))
    var actions = BrowserImportActions(
      workspace: manager, windowID: manager.workspace.windows[0].id
    ) { id in
      if let deleteProfile { return try await deleteProfile(id) }
      try manager.deleteProfile(id, movingSpacesTo: nil)
    }
    if let library { actions.makeLibrary = { library } }
    actions.tell = tell
    let model = BrowserImportModel(
      actions: actions, frontProfileID: own.id, sources: sources, isInstalled: isInstalled,
      usualPlace: { _ in usualPlace })
    model.announce = { _ in }
    return model
  }

  /// Two Spaces of Arc in two profiles.
  static let arc = BrowserImportFinding(sidebar: sidebar, areProfiles: false)

  static let sidebar: ImportedSidebar = {
    var notes = ImportedSidebar.Notes()
    notes.refusedAddresses = 3
    notes.unknownEntries = 2
    return ImportedSidebar(
      profiles: [
        ImportedSidebarProfile(
          id: "Default", name: "Private", favorites: [page("Mail"), page("Calendar")],
          spaces: [space("home", "🏡", 0xEE7486)]),
        ImportedSidebarProfile(
          id: "Profile 1", name: "Studio", favorites: [],
          spaces: [space("clients", "leaf.fill", 0x22A376)]),
      ], notes: notes, openTabNotes: .init())
  }()

  /// Profiles as Chrome and its relatives have them, each with three bookmarks and two visits.
  static func profiles(_ ids: [String], tabs: Bool = true, withoutTabs: Set<String> = [])
    -> BrowserImportFinding
  {
    BrowserImportFinding(
      sidebar: ImportedSidebar(
        profiles: ids.map { profile($0, tabs: tabs) }, notes: .init(), openTabNotes: .init()),
      areProfiles: true,
      libraries: Dictionary(uniqueKeysWithValues: ids.map { ($0, batch) }),
      profilesWithoutTabs: withoutTabs)
  }

  static let batch: BrowserImportBatch = {
    let bookmarks = [("News", "a"), ("Recipes", "b"), ("News", "c")].map { folder, host in
      BrowserImportItem(
        source: .chrome, title: host, address: "https://\(host).example/", folder: folder)
    }
    let history = ["x", "y"].map {
      BrowserImportItem(
        kind: .history, source: .chrome, title: $0, address: "https://\($0).example/")
    }
    return BrowserImportBatch(source: .chrome, items: bookmarks + history)
  }()

  private static func profile(_ id: String, tabs: Bool) -> ImportedSidebarProfile {
    let group = BrowserFolder(name: "Holiday")
    let page = { (host: String, folder: UUID?) in
      BrowserTab(url: URL(string: "https://\(host).example/")!, isPinned: true, folderID: folder)
    }
    let space = ImportedSpace(
      source: .chrome, id: id, name: id, symbol: nil, color: nil, folders: tabs ? [group] : [],
      pinnedTabs: tabs
        ? [page("mail", nil), page("hotel", group.id), page("train", group.id)] : [],
      openTabs: [])
    return ImportedSidebarProfile(id: id, name: nil, favorites: [], spaces: [space])
  }

  private static func page(_ title: String) -> BrowserTab {
    BrowserTab(url: URL(string: "https://\(title.lowercased()).example/")!, title: title)
  }

  private static func pinned(_ title: String, in folder: BrowserFolder? = nil) -> BrowserTab {
    let host = title.lowercased().replacing(" ", with: "-")
    return BrowserTab(
      url: URL(string: "https://\(host).example/")!, title: title, isPinned: true,
      folderID: folder?.id)
  }

  private static func space(_ id: String, _ symbol: String, _ color: UInt32) -> ImportedSpace {
    let folder = BrowserFolder(name: "Garden")
    let inner = BrowserFolder(name: "Raised beds", parentID: folder.id)
    return ImportedSpace(
      source: .arc, id: id, name: id.capitalized, symbol: symbol,
      color: SpaceRGBColor(
        red: UInt8(color >> 16 & 0xFF), green: UInt8(color >> 8 & 0xFF), blue: UInt8(color & 0xFF)),
      folders: [folder, inner],
      pinnedTabs: [
        pinned("Recipes"), pinned("Bus times"), pinned("Plants", in: folder),
        pinned("Beds", in: inner),
      ], openTabs: [page("Weather")])
  }

  /// The same as Arc writes it: two Spaces, a Favorite and one tab each.
  static let arcFile = """
    {"sidebar":{"containers":[{"global":{}},{
      "topAppsContainerIDs":[{"default":true},"top"],
      "spaces":[
        {"id":"home","title":"Home","containerIDs":["pinned","p1"],"profile":{"default":true}},
        {"id":"clients","title":"Clients","containerIDs":["pinned","p2"],
         "profile":{"custom":{"_0":{"directoryBasename":"Profile 1"}}}}],
      "items":[
        {"id":"top","childrenIds":["mail"]},
        {"id":"p1","childrenIds":["plants"]},
        {"id":"p2","childrenIds":["board"]},
        {"id":"mail","data":{"tab":{"savedURL":"https://mail.example/","savedTitle":"Mail"}}},
        {"id":"plants","data":{"tab":{"savedURL":"https://plants.example/","savedTitle":"Plants"}}},
        {"id":"board","data":{"tab":{"savedURL":"https://board.example/","savedTitle":"Board"}}}]
    }]}}
    """
}

/// A folder for one test, which removes it at its end.
struct TemporaryFolder {
  let url: URL

  init(permissions: Int? = nil) throws {
    url = FileManager.default.temporaryDirectory.appending(
      path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(
      at: url, withIntermediateDirectories: true,
      attributes: permissions.map { [.posixPermissions: $0] })
  }

  func write(_ text: String, to name: String) throws {
    let file = url.appending(path: name)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: file)
  }

  func remove() {
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    try? FileManager.default.removeItem(at: url)
  }
}

/// Without the invisible marks that keep a name apart from the words around it.
func readable(_ value: String) -> String {
  value.replacing("\u{2068}", with: "").replacing("\u{2069}", with: "")
}
