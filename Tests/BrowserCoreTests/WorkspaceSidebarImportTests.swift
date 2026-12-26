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

  @Test func theWindowThatAskedGoesToTheFirstNewSpaceAndBack() throws {
    var workspace = try usedWorkspace()
    let other = workspace.windows[0].id
    let asking = try workspace.addWindow()
    let mine = workspace.catalog.spaces[0].id
    let second = try workspace.importSidebar([part(.existing(own.id), spaces: [clients])])
    var session = try #require(workspace.window(asking)?.session)
    session.selectedSpaceID = second.spaces[0].id
    try workspace.updateWindow(asking, session: session)
    let before = workspace

    let receipt = try workspace.importSidebar(
      [part(.existing(own.id), spaces: [garden])], arrivingIn: asking)
    #expect(workspace.window(asking)?.session.selectedSpaceID == receipt.spaces[0].id)
    #expect(workspace.window(asking)?.session.selectedSpace.selectedTabID == nil)
    #expect(workspace.window(other)?.session.selectedSpaceID == mine)
    #expect(!workspace.hasChanges(since: receipt))

    var kept = workspace
    try kept.undoSidebarImport(receipt)
    #expect(kept == before)

    var moved = workspace
    session = try #require(moved.window(asking)?.session)
    session.selectedSpaceID = mine
    try moved.updateWindow(asking, session: session)
    try moved.undoSidebarImport(receipt)
    #expect(moved.window(asking)?.session.selectedSpaceID == mine)
  }

  @Test func undoStaysWithTheOthersWhenTheSpaceFromBeforeIsGone() throws {
    var workspace = try usedWorkspace()
    let window = workspace.windows[0].id
    let mine = workspace.catalog.spaces[0].id
    try workspace.importSidebar([part(.existing(own.id), spaces: [clients])])
    let receipt = try workspace.importSidebar(
      [part(.existing(own.id), spaces: [garden])], arrivingIn: window)
    let removed = try workspace.removeSpace(
      mine, windowID: window, favoriteDisposition: .closePage)
    #expect(removed)

    try workspace.undoSidebarImport(receipt)
    #expect(workspace.windows[0].session.selectedSpace.name == "Clients")
  }

  @Test func withoutAWindowOpenTabsStayOut() throws {
    var workspace = try usedWorkspace()
    let receipt = try workspace.importSidebar([part(.existing(own.id), spaces: [withOpenTabs])])

    #expect(receipt.openTabs.isEmpty && receipt.spaceBefore == nil)
    #expect(workspace.windows[0].session.spaces[1].tabs.isEmpty)
    #expect(!workspace.hasChanges(since: receipt))
  }

  @Test func onlyFavoritesLeaveTheWindowWhereItIs() throws {
    var workspace = try usedWorkspace()
    let window = workspace.windows[0]
    let receipt = try workspace.importSidebar(
      [part(.existing(own.id), favorites: ["https://mail.example/"])], arrivingIn: window.id)

    #expect(receipt.spaceBefore == nil)
    #expect(workspace.windows[0].session.selectedSpaceID == window.session.selectedSpaceID)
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

  @Test func openTabsComeOnlyWhenAskedForAndOnlyIntoTheWindowThatAsked() throws {
    var workspace = try usedWorkspace()
    let asking = try workspace.addWindow()
    let quiet = try workspace.importSidebar(
      [part(.existing(own.id), spaces: [withOpenTabs.keeping(allBut: [], openTabs: false)])],
      arrivingIn: asking)
    #expect(quiet.openTabs.isEmpty)
    #expect(workspace.windows.allSatisfy { $0.session.spaces.last?.tabs.isEmpty == true })
    try workspace.undoSidebarImport(quiet)
    let before = workspace

    let chosen = part(.existing(own.id), spaces: [withOpenTabs, clients])
    let receipt = try workspace.importSidebar([chosen], arrivingIn: asking)
    let front = try #require(workspace.window(asking))
    let space = front.session.spaces[1]
    #expect(space.tabs.map(\.title) == ["Weather", "News"])
    #expect(space.tabs.allSatisfy { !$0.isPinned })
    #expect(space.selectedTabID == nil)
    #expect(
      workspace.windows.filter { $0.id != front.id }.allSatisfy {
        $0.session.spaces[1].tabs.isEmpty
      })
    #expect(!workspace.hasChanges(since: receipt))

    var used = workspace
    var session = front.session
    session.spaces[1].tabs[0].url = try #require(URL(string: "https://other.example/"))
    try used.updateWindow(front.id, session: session)
    #expect(used.hasChanges(since: receipt))

    try workspace.undoSidebarImport(receipt)
    #expect(workspace == before)
  }

  @Test func whatIsLeftOutDoesNotArrive() throws {
    let outer = garden.folders[0]
    #expect(garden.folders.count == 2 && garden.pinnedTabs.count == 2)
    let source = garden
    let withoutFolder = source.keeping(allBut: [source.folders[0].id], openTabs: true)
    #expect(withoutFolder.folders.isEmpty)
    #expect(withoutFolder.pinnedTabs.map(\.title) == ["Plan"])
    let withoutTab = source.keeping(allBut: [source.pinnedTabs[0].id], openTabs: true)
    #expect(withoutTab.folders.map(\.name) == [outer.name, "Raised beds"])
    #expect(withoutTab.pinnedTabs.map(\.title) == ["Plants"])
    #expect(source.keeping(allBut: [], openTabs: true) == source)

    var workspace = try usedWorkspace()
    let receipt = try workspace.importSidebar([part(.existing(own.id), spaces: [withoutFolder])])
    #expect(receipt.spaces[0].folders.isEmpty && receipt.spaces[0].tabs.count == 1)
    #expect(workspace.earlierImport(of: source) != nil)
  }

  @Test func duplicateFolderIDsKeepTheFirstFolderAndItsAncestry() throws {
    let original = garden
    let duplicate = BrowserFolder(id: original.folders[1].id, name: "Duplicate")
    let source = ImportedSpace(
      source: .arc, id: original.id, name: original.name, symbol: nil, color: nil,
      folders: original.folders + [duplicate], pinnedTabs: original.pinnedTabs, openTabs: [])

    let kept = source.keeping(allBut: [], openTabs: true)
    #expect(kept.folders == original.folders)
    #expect(kept.pinnedTabs == original.pinnedTabs)
    let excluded = source.keeping(allBut: [original.folders[0].id], openTabs: true)
    #expect(excluded.folders.isEmpty)
    #expect(excluded.pinnedTabs.map(\.title) == ["Plan"])
    var workspace = try usedWorkspace()
    try workspace.importSidebar([part(.existing(own.id), spaces: [kept])])
    try workspace.validate()
  }

  @Test func aFolderCycleExcludesOnlyItsBranchAndTheTabsInsideIt() throws {
    let original = garden
    var folders = original.folders
    folders[0].parentID = folders[1].id
    let healthy = BrowserFolder(name: "Orchard")
    let source = ImportedSpace(
      source: .arc, id: original.id, name: original.name, symbol: nil, color: nil,
      folders: folders + [healthy], pinnedTabs: original.pinnedTabs, openTabs: [])

    let kept = source.keeping(allBut: [], openTabs: true)
    #expect(kept.folders == [healthy])
    #expect(kept.pinnedTabs.map(\.title) == ["Plan"])
    var workspace = try usedWorkspace()
    try workspace.importSidebar([part(.existing(own.id), spaces: [kept])])
    try workspace.validate()
  }

  @Test func thePreviewLooksLikeTheSpaceAndKeepsItsParts() {
    let source = garden
    let preview = source.preview
    #expect(preview.name == "Garden" && preview.symbol == "leaf.fill")
    #expect(preview.tabs.map(\.id) == source.pinnedTabs.map(\.id))
    #expect(preview.folders.map(\.id) == source.folders.map(\.id))
    #expect(preview.selectedTabID == nil)
  }

  @Test func favoritesWithoutASpaceGetOneToChoose() {
    let page = BrowserTab(url: URL(string: "https://mail.example/")!)
    let lonely = ImportedSidebarProfile(id: "One", name: nil, favorites: [page], spaces: [])
    #expect(
      lonely.choices(from: .arc).map(\.name) == [BrowserLocalization.string("Favorites")])
    #expect(lonely.choices(from: .arc) == lonely.choices(from: .arc))
    let empty = ImportedSidebarProfile(id: "Two", name: nil, favorites: [], spaces: [])
    #expect(empty.choices(from: .arc).isEmpty)
    let full = ImportedSidebarProfile(id: "Three", name: nil, favorites: [page], spaces: [garden])
    #expect(full.choices(from: .arc).map(\.name) == ["Garden"])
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
    #expect(throws: WorkspaceError.unknownWindow) {
      try workspace.importSidebar(
        [part(.existing(own.id), spaces: [garden])], arrivingIn: UUID())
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

  private var withOpenTabs: ImportedSpace {
    ImportedSpace(
      source: .arc, id: "today", name: "Today", symbol: nil, color: nil, folders: [],
      pinnedTabs: [],
      openTabs: [
        BrowserTab(url: URL(string: "https://weather.example/")!, title: "Weather"),
        BrowserTab(url: URL(string: "https://news.example/")!, title: "News"),
      ])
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
