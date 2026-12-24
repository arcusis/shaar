// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

/// The example in Fixtures is invented. It has the shape that public readers of the file describe.
struct ArcSidebarTests {
  @Test func exampleArrivesWithProfilesSpacesAndFavorites() throws {
    let sidebar = try ArcSidebar.read(exampleFolder)

    #expect(sidebar.profiles.map(\.id) == ["Default", "Profile 1"])
    #expect(sidebar.profiles.map { $0.spaces.map(\.name) } == [["Home"], ["Clients"]])
    #expect(
      sidebar.profiles.map { $0.favorites.map(\.displayName) } == [["Post", "Maps"], ["Drive"]])
    #expect(sidebar.profiles.flatMap(\.favorites).allSatisfy { !$0.isPinned })
    #expect(sidebar.profiles.allSatisfy { $0.name == nil })
    #expect(!sidebar.isEmpty)
    #expect(sidebar.notes.refusedAddresses == 1)
    #expect(sidebar.notes.leftOut == 1)
    #expect(sidebar.openTabNotes == ImportedSidebar.Notes())
  }

  @Test func foldersStayInsideFoldersAndTabsInOrder() throws {
    let home = try #require(try ArcSidebar.read(exampleFolder).profiles.first?.spaces.first)

    #expect(home.id == "space-home")
    #expect(home.folders.map(\.name) == ["Garden", "Raised beds"])
    #expect(home.folders.map(\.parentID) == [nil, home.folders[0].id])
    #expect(
      home.pinnedTabs.map(\.displayName)
        == ["Recipes for a week", "Plants A to Z", "Plan of the beds", "Our calendar"])
    #expect(
      home.pinnedTabs.map(\.folderID) == [nil, home.folders[0].id, home.folders[1].id, nil])
    #expect(home.pinnedTabs.allSatisfy { $0.isPinned })
    #expect(home.pinnedTabs.map(\.givenName) == [nil, nil, nil, "Our calendar"])
    #expect(home.pinnedTabs.last?.title == "Calendar")
    #expect(home.openTabs.map(\.title) == ["Weather"])
    #expect(home.openTabs.allSatisfy { !$0.isPinned })
  }

  @Test func iconsAndColorsComeAlong() throws {
    let spaces = try ArcSidebar.read(exampleFolder).profiles.flatMap(\.spaces)

    #expect(spaces.map(\.symbol) == ["🏡", "leaf.fill"])
    #expect(spaces.map { $0.color?.hex } == ["#CC6633", "#3399FF"])
  }

  @Test func pagesOfASplitViewStayBesideEachOther() throws {
    let clients = try #require(try ArcSidebar.read(exampleFolder).profiles.last?.spaces.first)

    #expect(clients.pinnedTabs.map(\.title) == ["Board", "Notes"])
    #expect(clients.folders.map(\.name) == ["Contracts"])
  }

  @Test func namesOfProfilesComeFromTheListOfTheEngine() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.copyItem(
      at: exampleFolder.appending(path: ArcSidebar.fileName),
      to: folder.appending(path: ArcSidebar.fileName))
    let engineFolder = folder.appending(path: "User Data")
    try FileManager.default.createDirectory(at: engineFolder, withIntermediateDirectories: true)
    let names =
      #"{"profile":{"info_cache":{"Default":{"name":"Me"},"Profile 1":{"name":" "},"Profile 2":4}}}"#
    try Data(names.utf8).write(to: engineFolder.appending(path: "Local State"))

    #expect(try ArcSidebar.read(folder).profiles.map(\.name) == ["Me", nil])
    let file = folder.appending(path: ArcSidebar.fileName)
    #expect(try await ArcSidebar.readOffMain(file).profiles.map(\.name) == ["Me", nil])
    #expect(ArcSidebarReader.profileNames(localState: Data("[]".utf8)).isEmpty)
  }

  @Test(arguments: [
    "", "[]", "{}", #"{"sidebar":{}}"#, #"{"sidebar":{"containers":[]}}"#,
    #"{"sidebar":{"containers":[{"global":{}},{"spaces":[]}]}}"#,
    #"{"sidebar":{"containers":[{"littleBrowser":{}},{"items":[]}]}}"#,
  ])
  func otherFilesAreRefused(_ text: String) {
    #expect(throws: BrowserImport.ImportError.self) {
      try ArcSidebarReader.read(Data(text.utf8))
    }
  }

  @Test func missingFileIsRefused() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    #expect(throws: BrowserImport.ImportError.self) { try ArcSidebar.read(folder) }
  }

  @Test func brokenEntriesDoNotStopTheOthers() throws {
    let sidebar = try read(
      items: [
        box("pinned", ["loop", "gone", "easel", "page", "page", "password", 7]),
        ["id": "loop", "childrenIds": ["loop", "inner"], "title": " \n ", "data": ["list": [:]]],
        tab("inner", "https://inner.example/", title: "Two\nlines"),
        ["id": "easel", "childrenIds": ["beside"], "data": ["easel": [:]]],
        tab("beside", "https://beside.example/", title: ""),
        tab("page", "https://page.example/", title: "Page"),
        tab("page", "https://second.example/", title: "Same identity"),
        tab("password", "https://name:secret@page.example/", title: "Refused"),
        ["childrenIds": []], "loose text", 12,
      ],
      spaces: [
        ["id": "one", "title": "", "containerIDs": ["pinned", "pinned"]],
        ["id": "one", "title": "Again", "containerIDs": ["pinned", "pinned"]],
        ["title": "No identity", "containerIDs": ["pinned", 5]], "loose text",
      ])
    let spaces = sidebar.profiles.flatMap(\.spaces)

    #expect(spaces.map(\.name) == [BrowserLocalization.string("Untitled Space"), "No identity"])
    #expect(spaces[0].folders.map(\.name) == [BrowserLocalization.string("Untitled folder")])
    #expect(spaces[0].pinnedTabs.map(\.title) == ["Two lines", "beside.example", "Page"])
    #expect(spaces[1].pinnedTabs.isEmpty)
    #expect(spaces.map(\.symbol) == [nil, nil])
    #expect(spaces.map(\.color) == [nil, nil])
    #expect(sidebar.notes.unknownEntries == 1)
    #expect(sidebar.notes.refusedAddresses == 1)
    #expect(sidebar.notes.leftOut == 2)
  }

  @Test func childrenAreFoundByTheirParentWhenItListsNone() throws {
    var page = tab("page", "https://page.example/", title: "Page")
    page["parentID"] = "pinned"
    let sidebar = try read(
      items: [page],
      spaces: [["id": "one", "title": "One", "newContainerIDs": [["pinned": [:]], "pinned"]]])

    #expect(sidebar.profiles.first?.spaces.first?.pinnedTabs.map(\.title) == ["Page"])
  }

  @Test func aFavoriteIsNotRepeatedInASpace() throws {
    let sidebar = try read(
      items: [
        box("top", ["mail"]), box("pinned", ["mail"]),
        tab("mail", "https://mail.example/", title: "Mail"),
      ],
      spaces: [["id": "one", "title": "One", "containerIDs": ["pinned", "pinned"]]],
      favorites: [["custom": ["_0": ["directoryBasename": "Profile 9"]]], "top"])

    #expect(sidebar.profiles.map(\.id) == ["Default", "Profile 9"])
    #expect(sidebar.profiles[0].spaces[0].pinnedTabs.isEmpty)
    #expect(sidebar.profiles[1].favorites.map(\.title) == ["Mail"])
  }

  @Test func profilesAreKnownByFolderOrIdentity() throws {
    let markers: [Any] = [
      ["custom": ["_0": ["id": "ABC"]]], ["custom": ["_0": "Profile 4"]], ["custom": [:]],
    ]
    let sidebar = try read(
      items: [],
      spaces: markers.enumerated().map { ["id": "s\($0)", "title": "S", "profile": $1] })

    #expect(sidebar.profiles.map(\.id) == ["ABC", "Profile 4", "Default"])
    #expect(sidebar.profiles.allSatisfy { $0.favorites.isEmpty })
    #expect(!sidebar.isEmpty)
    #expect(try read(items: [], spaces: []).isEmpty)
  }

  @Test func veryDeepFoldersEndAtTheLastLevel() throws {
    let depth = 2_000
    var items: [Any] = (0..<depth).map { level in
      [
        "id": "f\(level)", "title": "Level \(level)",
        "childrenIds": [level + 1 < depth ? "f\(level + 1)" : "page"], "data": ["list": [:]],
      ] as [String: Any]
    }
    items += [box("pinned", ["f0"]), tab("page", "https://page.example/", title: "Page")]
    let sidebar = try read(
      items: items,
      spaces: [["id": "one", "title": "One", "containerIDs": ["pinned", "pinned"]]])
    let space = try #require(sidebar.profiles.first?.spaces.first)

    #expect(space.folders.count == ImportedSidebarIntake.maximumDepth)
    #expect(space.pinnedTabs.first?.folderID == space.folders.last?.id)
  }

  @Test func entriesOverTheLimitsAreCounted() throws {
    let spaces = ImportedSidebarIntake.maximumSpaces + 2
    let tabs = ImportedSidebarIntake.maximumTabs + 3
    let folders = ImportedSidebarIntake.maximumFolders + 4
    var items: [Any] = (0..<tabs).map { tab("t\($0)", "https://page.example/\($0)", title: "") }
    items += (0..<folders).map {
      ["id": "f\($0)", "title": "F", "data": ["list": [:]]] as [String: Any]
    }
    items.append(box("pinned", (0..<tabs).map { "t\($0)" } + (0..<folders).map { "f\($0)" }))
    let sidebar = try read(
      items: items,
      spaces: (0..<spaces).map {
        ["id": "s\($0)", "title": "S", "containerIDs": ["pinned", $0 == 0 ? "pinned" : "none"]]
      })
    let arrived = sidebar.profiles.flatMap(\.spaces)

    #expect(arrived.count == ImportedSidebarIntake.maximumSpaces)
    #expect(arrived[0].pinnedTabs.count == ImportedSidebarIntake.maximumTabs)
    #expect(arrived[0].folders.count == ImportedSidebarIntake.maximumFolders)
    #expect(sidebar.notes.entriesOverLimit == 9)
  }

  @Test func whatIsWrongWithOpenTabsIsCountedApart() throws {
    let sidebar = try read(
      items: [
        box("open", ["list", "file"]),
        ["id": "list", "childrenIds": ["page"], "title": "Group", "data": ["tabGroup": [:]]],
        tab("page", "https://page.example/", title: "Page", name: "Mine"),
        tab("file", "file:///etc/hosts", title: "File"),
      ],
      spaces: [["id": "one", "title": "One", "containerIDs": ["unpinned", "open"]]])

    #expect(sidebar.profiles.first?.spaces.first?.openTabs.map(\.givenName) == ["Mine"])
    #expect(sidebar.profiles.first?.spaces.first?.folders.isEmpty == true)
    #expect(sidebar.notes == ImportedSidebar.Notes())
    #expect(sidebar.openTabNotes.refusedAddresses == 1)
  }

  @Test func iconsThatCannotBeShownAreLeftOut() {
    #expect(ArcSpaceLook.symbol(["emoji": 128_640]) == "🚀")
    #expect(ArcSpaceLook.symbol(["emoji": "👩‍🔬"]) == "👩‍🔬")
    #expect(ArcSpaceLook.symbol(["icon": "flash"]) == "bolt.fill")
    #expect(ArcSpaceLook.symbol(["icon": ["_0": "star"]]) == "star.fill")
    let refused: [Any?] = [
      nil, "🚀", [:], ["emoji_v2": "🚀🚀"], ["emoji_v2": "A"], ["emoji_v2": "7"], ["emoji": 65],
      ["emoji": -1], ["emoji": 0xD800], ["icon": "unheard-of"],
    ]
    for icon in refused { #expect(ArcSpaceLook.symbol(icon) == nil) }
  }

  @Test func colorsStayInTheirRange() {
    let color: [String: Any] = ["red": -0.5, "green": 0.5, "blue": 7]
    #expect(ArcSpaceLook.color(["b": 1, "a": [["red": 1], color]])?.hex == "#0080FF")
    #expect(ArcSpaceLook.color(["a": ["red": "1", "green": 1, "blue": 1]]) == nil)
    #expect(ArcSpaceLook.color("blue") == nil)
  }

  @Test func namesAreOneShortLine() {
    #expect(ImportedSidebarIntake.cleanName(" a\u{0}b\u{2028}c ") == "a b c")
    #expect(ImportedSidebarIntake.cleanName("\t") == nil)
    #expect(ImportedSidebarIntake.cleanName(nil) == nil)
    #expect(
      ImportedSidebarIntake.cleanName(String(repeating: "ש", count: 900))?.count
        == ImportedSidebarIntake.maximumNameLength)
  }

  // MARK: - Example data

  private func read(items: [Any], spaces: [Any], favorites: [Any] = []) throws -> ImportedSidebar {
    let main: [String: Any] = [
      "items": items, "spaces": spaces, "topAppsContainerIDs": favorites,
    ]
    let root = ["sidebar": ["containers": ["loose text", ["global": [:]], main]]]
    return try ArcSidebarReader.read(JSONSerialization.data(withJSONObject: root))
  }

  private func box(_ id: String, _ children: [Any]) -> [String: Any] {
    ["id": id, "childrenIds": children, "data": ["itemContainer": [:]]]
  }

  private func tab(_ id: String, _ address: String, title: String, name: String? = nil)
    -> [String: Any]
  {
    ["id": id, "title": name ?? "", "data": ["tab": ["savedURL": address, "savedTitle": title]]]
  }

  private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  private var exampleFolder: URL {
    Bundle.module.resourceURL!.appending(path: "BrowserImport/Arc")
  }
}
