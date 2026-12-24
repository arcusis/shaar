// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

struct WorkspaceSidebarImportTests {
  private let own = BrowserProfile(name: "Personal")

  @Test func everythingArrivesInEveryWindowAndNothingElseChanges() throws {
    var workspace = try usedWorkspace()
    try workspace.addWindow()
    let before = workspace
    let receipt = try workspace.importSidebar([
      part(.existing(own.id), favorites: ["https://mail.example/"], spaces: [garden]),
      part(.new(name: "Studio"), favorites: ["https://drive.example/"], spaces: [clients]),
    ])

    #expect(workspace.catalog.profiles.map(\.name) == ["Personal", "Studio"])
    #expect(workspace.catalog.spaces.map(\.name) == ["Mine", "Garden", "Clients"])
    #expect(workspace.catalog.spaces[0] == before.catalog.spaces[0])
    #expect(workspace.catalog.favorites.map(\.title) == ["Kept", "mail.example", "drive.example"])
    #expect(receipt.profileIDs == [workspace.catalog.profiles[1].id])
    #expect(receipt.targetProfileIDs == [own.id, receipt.profileIDs[0]])
    #expect(receipt.spaces == Array(workspace.catalog.spaces.dropFirst()))
    #expect(receipt.favorites == Array(workspace.catalog.favorites.dropFirst()))
    #expect(workspace.windows.count == 2)
    for (window, old) in zip(workspace.windows, before.windows) {
      let space = window.session.spaces[1]
      #expect(window.session.spaces[0] == old.session.spaces[0])
      #expect(window.session.selectedSpaceID == old.session.selectedSpaceID)
      #expect(space.tabs.map(\.title) == ["Plan", "Plants"])
      #expect(space.tabs.map(\.givenName) == ["Our plan", nil])
      #expect(space.tabs.allSatisfy { $0.isPinned })
      #expect(space.selectedTabID == nil)
      #expect(space.folders.map(\.isCollapsed) == [true, true])
      #expect(space.folders[1].parentID == space.folders[0].id)
      #expect(space.tabs[1].folderID == space.folders[1].id)
      #expect(window.session.favoritePages.count == 3)
    }
  }

  @Test func looksComeAlongOrGetTheUsualOnes() throws {
    var workspace = try usedWorkspace()
    let receipt = try workspace.importSidebar([
      part(.existing(own.id), spaces: [garden, clients])
    ])

    #expect(receipt.spaces.map(\.symbol) == ["leaf.fill", "square.stack.3d.up"])
    #expect(receipt.spaces.map { $0.customRGB?.hex } == ["#336699", nil])
  }

  @Test func theFirstNewSpaceShowsOnlyInAnEmptyShaar() throws {
    var workspace = try BrowserWorkspace(session: .fresh())
    let profile = workspace.catalog.profiles[0].id
    let first = try workspace.importSidebar([part(.existing(profile), spaces: [garden, clients])])
    #expect(workspace.windows[0].session.selectedSpaceID == first.spaces[0].id)

    try workspace.importSidebar([part(.existing(profile), spaces: [clients])])
    #expect(workspace.windows[0].session.selectedSpaceID == first.spaces[0].id)
  }

  @Test func aWindowWithAnOpenPageStaysWhereItIs() throws {
    var session = BrowserSession.fresh()
    session.open(URL(string: "https://open.example/")!)
    let selected = session.selectedSpaceID
    var workspace = try BrowserWorkspace(session: session)
    let profile = workspace.catalog.profiles[0].id
    try workspace.importSidebar([part(.existing(profile), spaces: [garden])])

    #expect(workspace.windows[0].session.selectedSpaceID == selected)
  }

  @Test func aSecondImportIsRecognizedAndCanBeAddedOnceMore() throws {
    var workspace = try usedWorkspace()
    #expect(workspace.earlierImport(of: garden) == nil)
    let first = try workspace.importSidebar([part(.existing(own.id), spaces: [garden])])
    #expect(workspace.earlierImport(of: garden)?.id == first.spaces[0].id)
    #expect(workspace.earlierImport(of: clients) == nil)

    let second = try workspace.importSidebar([part(.existing(own.id), spaces: [garden])])
    #expect(second.spaces[0].id != first.spaces[0].id)
    #expect(workspace.catalog.spaces.map(\.name) == ["Mine", "Garden", "Garden"])
    #expect(workspace.earlierImport(of: garden)?.id == first.spaces[0].id)
  }

  @Test func theSameIdentityInAnotherBrowserIsAnotherSpace() throws {
    var workspace = try usedWorkspace()
    try workspace.importSidebar([part(.existing(own.id), spaces: [clients(of: .arc)])])

    #expect(workspace.earlierImport(of: clients(of: .arc)) != nil)
    #expect(workspace.earlierImport(of: clients(of: .chrome)) == nil)
  }

  @Test func favoritesAreNotDoubledAndTheRestBecomesPinnedTabs() throws {
    var workspace = try usedWorkspace()
    let addresses = (0..<14).map { "https://page\($0).example/" }
    let receipt = try workspace.importSidebar([
      part(
        .existing(own.id), favorites: ["https://kept.example/"] + addresses, spaces: [garden])
    ])

    #expect(
      workspace.favorites(for: own.id).count == BrowserSession.maximumFavoritesPerProfile)
    #expect(receipt.knownFavorites == 1)
    #expect(receipt.favoritesAsTabs == 3)
    let space = receipt.spaces[0]
    #expect(space.folders.last?.name == BrowserLocalization.string("Favorites"))
    #expect(
      space.tabs.filter { $0.folderID == space.folders.last?.id }.map(\.title)
        == ["page11.example", "page12.example", "page13.example"])
  }

  @Test func aNewProfileWithOnlyFavoritesGetsASpaceForThem() throws {
    var workspace = try usedWorkspace()
    let receipt = try workspace.importSidebar([
      part(.new(name: "Studio"), favorites: ["https://drive.example/"]),
      part(.existing(own.id), favorites: ["https://mail.example/"]),
    ])

    #expect(receipt.spaces.map(\.name) == [BrowserLocalization.string("Favorites")])
    #expect(receipt.spaces[0].profileID == receipt.profileIDs[0])
    #expect(workspace.windows[0].session.favoritePages.count == 3)
  }

  @Test func nothingChosenChangesNothing() throws {
    var workspace = try usedWorkspace()
    let before = workspace
    let receipt = try workspace.importSidebar([
      part(.new(name: "Studio")), part(.existing(own.id), favorites: ["https://kept.example/"]),
    ])

    #expect(receipt.isEmpty)
    #expect(receipt.targetProfileIDs == [nil, own.id])
    #expect(receipt.knownFavorites == 1)
    #expect(workspace == before)
  }

  @Test func anImportThatCannotFinishChangesNothing() throws {
    var workspace = try usedWorkspace()
    let before = workspace
    #expect(throws: WorkspaceError.self) {
      try workspace.importSidebar([
        part(.existing(own.id), spaces: [garden]), part(.existing(UUID()), spaces: [clients]),
      ])
    }
    #expect(throws: WorkspaceError.self) {
      try workspace.importSidebar([part(.new(name: " "), spaces: [garden])])
    }
    #expect(workspace == before)
  }

  @Test func undoTakesOutExactlyWhatCameIn() throws {
    var workspace = try usedWorkspace()
    try workspace.addWindow()
    let before = workspace
    let receipt = try workspace.importSidebar([
      part(.existing(own.id), favorites: ["https://mail.example/"], spaces: [garden]),
      part(.new(name: "Studio"), favorites: ["https://drive.example/"], spaces: [clients]),
    ])
    #expect(!workspace.hasChanges(since: receipt))
    #expect(workspace.emptyProfiles(of: receipt).isEmpty)

    try workspace.undoSidebarImport(receipt)
    #expect(workspace.emptyProfiles(of: receipt) == receipt.profileIDs)
    try workspace.deleteProfile(receipt.profileIDs[0], movingSpacesTo: nil)
    #expect(workspace == before)
    #expect(workspace.emptyProfiles(of: receipt).isEmpty)
  }

  @Test func undoKeepsANewProfileThatIsUsed() throws {
    var workspace = try usedWorkspace()
    let receipt = try workspace.importSidebar([part(.new(name: "Studio"), spaces: [clients])])
    let mine = workspace.catalog.spaces[0].id
    #expect(try workspace.setSpaceProfile(mine, to: receipt.profileIDs[0]))

    try workspace.undoSidebarImport(receipt)
    #expect(workspace.catalog.spaces.map(\.id) == [mine])
    #expect(workspace.emptyProfiles(of: receipt).isEmpty)
  }

  @Test func undoLeavesOneSpaceWhenTheOthersAreGone() throws {
    var workspace = try usedWorkspace()
    let receipt = try workspace.importSidebar([part(.new(name: "Studio"), spaces: [clients])])
    let removed = try workspace.removeSpace(
      workspace.catalog.spaces[0].id, windowID: workspace.windows[0].id,
      favoriteDisposition: .closePage)
    #expect(removed)

    try workspace.undoSidebarImport(receipt)
    #expect(workspace.catalog.spaces.map(\.name) == ["Personal"])
    #expect(workspace.catalog.spaces[0].profileID == own.id)
    #expect(workspace.windows[0].session.spaces[0].tabs.isEmpty)
  }

  @Test func undoWorksWhenOnlyTheNewProfileIsLeft() throws {
    var workspace = try usedWorkspace()
    let receipt = try workspace.importSidebar([part(.new(name: "Studio"), spaces: [clients])])
    try workspace.deleteProfile(own.id, movingSpacesTo: nil)

    try workspace.undoSidebarImport(receipt)
    #expect(workspace.catalog.spaces.map(\.name) == ["Studio"])
    #expect(workspace.emptyProfiles(of: receipt).isEmpty)
  }

  @Test(arguments: Use.allCases)
  func useOfTheImportIsSeen(_ use: Use) throws {
    var workspace = try usedWorkspace()
    let receipt = try workspace.importSidebar([
      part(.existing(own.id), favorites: ["https://mail.example/"], spaces: [garden])
    ])
    let window = workspace.windows[0]
    var session = window.session
    let page = try #require(URL(string: "https://other.example/"))
    switch use {
    case .newTab: session.spaces[1].tabs.append(BrowserTab(url: page))
    case .browsedTab: session.spaces[1].tabs[0].url = page
    case .renamedTab:
      let tab = session.spaces[1].tabs[0]
      session.spaces[1].tabs[0] = BrowserTab(
        id: tab.id, url: tab.url, title: tab.title, isPinned: true, givenName: "Balcony plan")
    case .movedTab: session.spaces[1].tabs.swapAt(0, 1)
    case .renamedSpace: session.spaces[1].name = "Balcony"
    case .browsedFavorite: session.favoritePages[1].tab.url = page
    case .removedFavorite:
      let removed = session.removeFavorite(receipt.favorites[0].id, disposition: .closePage)
      #expect(removed)
    }
    try workspace.updateWindow(window.id, session: session)

    #expect(workspace.hasChanges(since: receipt))
  }

  @Test func openingAPageOrAFolderIsNotAChange() throws {
    var workspace = try usedWorkspace()
    let receipt = try workspace.importSidebar([part(.existing(own.id), spaces: [garden])])
    var session = workspace.windows[0].session
    session.spaces[1].selectedTabID = session.spaces[1].tabs[0].id
    session.spaces[1].tabs[0].title = "The page says so"
    session.spaces[1].folders[0].isCollapsed = false
    try workspace.updateWindow(workspace.windows[0].id, session: session)

    #expect(!workspace.hasChanges(since: receipt))
  }

  @Test func theWholeSurvivesSaving() throws {
    var workspace = try usedWorkspace()
    try workspace.importSidebar([part(.new(name: "Studio"), spaces: [garden, clients])])
    let saved = try JSONEncoder().encode(workspace)

    #expect(try JSONDecoder().decode(BrowserWorkspace.self, from: saved) == workspace)
  }

  // MARK: - Example data

  enum Use: CaseIterable {
    case newTab, browsedTab, renamedTab, movedTab, renamedSpace, browsedFavorite, removedFavorite
  }

  private var garden: ImportedSpace {
    let outer = BrowserFolder(name: "Garden")
    let inner = BrowserFolder(name: "Raised beds", parentID: outer.id)
    return ImportedSpace(
      source: .arc, id: "garden", name: "Garden", symbol: "leaf.fill",
      color: SpaceRGBColor(red: 0x33, green: 0x66, blue: 0x99), folders: [outer, inner],
      pinnedTabs: [
        BrowserTab(
          url: URL(string: "https://garden.example/plan")!, title: "Plan", givenName: "Our plan"),
        BrowserTab(
          url: URL(string: "https://garden.example/plants")!, title: "Plants", folderID: inner.id),
      ], openTabs: [])
  }

  private var clients: ImportedSpace { clients(of: .arc) }

  private func clients(of source: BrowserImportSource) -> ImportedSpace {
    ImportedSpace(
      source: source, id: "clients", name: "Clients", symbol: nil, color: nil, folders: [],
      pinnedTabs: [],
      openTabs: [])
  }

  private func part(
    _ target: SidebarImportPart.Target, favorites: [String] = [], spaces: [ImportedSpace] = []
  ) -> SidebarImportPart {
    SidebarImportPart(
      target: target, favorites: favorites.map { BrowserTab(url: URL(string: $0)!) },
      spaces: spaces)
  }

  /// One Space with a pinned tab, an open tab and a Favorite.
  private func usedWorkspace() throws -> BrowserWorkspace {
    let pinned = BrowserTab(url: URL(string: "https://pinned.example/")!, isPinned: true)
    let open = BrowserTab(url: URL(string: "https://open.example/")!)
    let space = BrowserSpace(
      profileID: own.id, name: "Mine", symbol: "house", tint: .rose, tabs: [pinned, open])
    var session = try BrowserSession(
      profiles: [own], spaces: [space], selectedSpaceID: space.id)
    session.addFavorite(
      profileID: own.id, originalURL: URL(string: "https://kept.example/")!, title: "Kept")
    return try BrowserWorkspace(session: session)
  }
}
