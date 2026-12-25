// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ArcusisBrowser
@testable import BrowserCore

/// The sidebar in these tests is invented and lies in a temporary folder.
@MainActor
struct ImportGateModelTests {
  @Test func theFoundSidebarIsReadyToImport() async throws {
    let folder = try arcFolder(ImportGateExample.file)
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = try ImportGateExample.model(usualPlace: folder)
    #expect(model.step == .start && model.sources == [.arc] && model.absentSources.isEmpty)
    await model.choose(.arc)

    #expect(model.step == .found && !model.isSecondImport)
    #expect(model.places.map(\.preview.name) == ["Home", "Clients"])
    #expect(model.places.map(\.isChosen) == [true, true])
    #expect(model.front?.id == "home")
    #expect(model.counts == ImportGateCounts(spaces: 2, tabs: 2, favorites: 1))
    #expect(model.frontFavorites.map(\.title) == ["Mail"])
    #expect(model.frontTarget == .existing(model.profiles[0].id))
    model.showPlace("clients")
    #expect(model.frontTarget == .new(name: "Profile 1"))
    #expect(model.frontFavorites.isEmpty)
  }

  @Test func nothingFoundAndOtherFilesAreSaid() async throws {
    let folder = try arcFolder("{}")
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = try ImportGateExample.model(usualPlace: folder)
    await model.choose(.arc)
    #expect(model.step == .missing(.notFound))
    await model.readChosen(folder)
    #expect(model.step == .missing(.unreadable))
    model.goBack()
    #expect(model.step == .start)
    model.goBack()
    #expect(model.step == .start)
  }

  @Test func withoutAUsualPlaceThePersonChooses() async throws {
    let model = try ImportGateExample.model(usualPlace: nil)
    await model.choose(.arc)
    #expect(model.isChoosingFile && model.step == .start)
    let place = ImportGateModel.usualPlace(of:channel:)
    #expect(place(.arc, .developerID)?.lastPathComponent == "Arc")
    #expect(place(.arc, .appStore) == nil && place(.chrome, .appStore) == nil)
    #expect(place(.chrome, .developerID)?.lastPathComponent == "Chrome")
  }

  @Test func goingBackEmptiesTheGate() async throws {
    let model = try ImportGateExample.model()
    model.show(ImportGateExample.sidebar)
    model.startChoosing()
    model.goBack()
    #expect(model.step == .found && model.places.count == 2)
    model.goBack()
    #expect(model.step == .start && model.places.isEmpty && model.front == nil)
    model.show(ImportGateExample.sidebar)
    await model.readChosen(URL(filePath: "/nowhere/\(UUID().uuidString)"))
    #expect(model.step == .missing(.unreadable) && model.places.isEmpty)
  }

  @Test func stonesTurnInACircle() throws {
    let model = try ImportGateExample.model()
    model.turn(by: 1)
    #expect(model.front == nil)
    model.show(ImportGateExample.sidebar)
    model.turn(by: 1)
    #expect(model.front?.id == "clients")
    model.turn(by: 1)
    #expect(model.front?.id == "home")
    model.turn(by: -1)
    #expect(model.front?.id == "clients")
    model.showPlace("unknown")
    #expect(model.front?.id == "clients")
  }

  @Test func whatIsLeftOutDoesNotCountAndDoesNotArrive() throws {
    let model = try ImportGateExample.model()
    model.show(ImportGateExample.sidebar)
    model.startChoosing()
    #expect(model.step == .choosing)
    let front = try #require(model.front)
    #expect(front.tabCounts == [front.preview.folders[0].id: 2, front.preview.folders[1].id: 1])
    model.toggleEntry(front.preview.folders[0].id)
    #expect(model.counts.tabs == 6)
    model.toggleEntry(front.preview.folders[0].id)
    #expect(model.counts.tabs == 8)
    model.toggleEntry(front.preview.folders[1].id)
    model.updateFront { $0.takesOpenTabs = true }
    model.showPlace("clients")
    model.updateFront { $0.isChosen = false }
    model.endChoosing()
    #expect(model.counts == ImportGateCounts(spaces: 1, tabs: 3, favorites: 2))
    model.bringOver()

    let catalog = model.actions.workspace.workspace.catalog
    #expect(catalog.spaces.map(\.name) == ["Mine", "Home"])
    #expect(catalog.spaces[1].folders.map(\.name) == ["Garden"])
    let window = try #require(model.actions.workspace.workspace.windows.first)
    #expect(window.session.selectedSpace.name == "Home")
    #expect(window.session.selectedSpace.tabs.filter { !$0.isPinned }.map(\.title) == ["Weather"])
    guard case .arrived(let receipt) = model.step else {
      Issue.record("The import did not end")
      return
    }
    #expect(receipt.favorites.count == 2)
  }

  @Test func aTargetHoldsForAllSpacesOfItsProfile() throws {
    let model = try ImportGateExample.model()
    model.show(ImportGateExample.sidebar)
    model.showPlace("clients")
    #expect(model.targetChoices.count == model.profiles.count + 1)
    #expect(model.targetChoices.last == .new(name: "Studio"))
    model.frontTarget = .new(name: "Studio")
    model.bringOver()
    #expect(model.profiles.map(\.name) == ["Personal", "Work", "Studio"])
  }

  @Test func aSecondImportShowsWhatIsNew() throws {
    let first = try ImportGateExample.model()
    first.show(ImportGateExample.sidebar)
    first.updateFront { $0.isChosen = false }
    first.bringOver()
    let second = ImportGateModel(
      actions: first.actions, frontProfileID: first.profiles[0].id, usualPlace: { _ in nil })
    second.show(ImportGateExample.sidebar)

    #expect(second.isSecondImport)
    #expect(second.places.map(\.isKnown) == [false, true])
    #expect(second.chosen.map(\.id) == ["home"] && second.front?.id == "home")
    #expect(ImportGateText(language: .english).status(second.places[1]) == "In Shaar")
    #expect(ImportGateText().status(second.places[0]) == nil)
    second.updateFront { $0.isChosen = false }
    #expect(ImportGateText(language: .english).status(second.places[0]) == "Left out")
    second.bringOver()
    #expect(second.step == .found)
  }

  @Test func undoGoesBackToTheGate() async throws {
    let model = try ImportGateExample.model()
    let before = model.actions.workspace.workspace
    model.show(ImportGateExample.sidebar)
    await model.undo()
    #expect(model.step == .found)
    model.bringOver()
    await model.undo()

    #expect(!model.asksBeforeUndo && model.failure == nil)
    #expect(model.step == .found && !model.isSecondImport)
    #expect(model.actions.workspace.workspace == before)
  }

  /// Each window takes back what it brought itself, in both orders.
  @Test(arguments: [true, false])
  func twoWindowsUndoTheirOwnImport(_ firstGoesFirst: Bool) async throws {
    let first = try ImportGateExample.model()
    let manager = first.actions.workspace
    let before = manager.workspace.catalog
    let second = ImportGateModel(
      actions: ImportGateActions(workspace: manager, windowID: try manager.newWindow()) {
        try manager.deleteProfile($0, movingSpacesTo: nil)
      }, frontProfileID: first.profiles[0].id, usualPlace: { _ in nil })
    for (model, own) in [(first, "home"), (second, "clients")] {
      model.show(ImportGateExample.sidebar)
      for place in model.places where place.id != own {
        model.showPlace(place.id)
        model.updateFront { $0.isChosen = false }
      }
      model.bringOver()
    }
    #expect(manager.workspace.catalog.spaces.map(\.name) == ["Mine", "Home", "Clients"])

    let (early, late) = firstGoesFirst ? (first, second) : (second, first)
    await early.undo()
    #expect(!early.asksBeforeUndo && early.step == .found && early.failure == nil)
    #expect(
      manager.workspace.catalog.spaces.map(\.name) == ["Mine", firstGoesFirst ? "Clients" : "Home"])
    await early.undo()
    #expect(manager.workspace.catalog.spaces.count == 2)
    await late.undo()
    #expect(!late.asksBeforeUndo && late.step == .found)
    #expect(manager.workspace.catalog == before)
  }

  @Test func undoPressedTwiceAtOnceWorksOnce() async throws {
    var deletions = 0
    let model = try ImportGateExample.model { _ in
      deletions += 1
      await Task.yield()
    }
    model.show(ImportGateExample.sidebar)
    model.showPlace("clients")
    model.frontTarget = .new(name: "Studio")
    model.bringOver()
    async let once: Void = model.undo()
    async let twice: Void = model.undo()
    _ = await (once, twice)
    #expect(deletions == 1 && !model.asksBeforeUndo && model.step == .found)
    #expect(model.actions.workspace.workspace.catalog.spaces.map(\.name) == ["Mine"])
  }

  @Test func undoAsksWhenTheImportWasUsed() async throws {
    let model = try ImportGateExample.model()
    model.show(ImportGateExample.sidebar)
    model.bringOver()
    let store = try #require(model.actions.workspace.stores.values.first)
    store.perform(.open(try #require(URL(string: "https://new.example/"))))
    await model.undo()
    #expect(model.asksBeforeUndo)
    #expect(model.actions.workspace.workspace.catalog.spaces.count == 3)
    await model.undoWithoutAsking()
    #expect(model.actions.workspace.workspace.catalog.spaces.count == 1)
  }

  @Test func aPageInFrontEndsTheImportButNotItsOwnChanges() async throws {
    var duringUndo: Bool?
    var gate: ImportGateModel?
    let model = try ImportGateExample.model { _ in
      duringUndo = gate?.isOver(whenShowing: UUID())
    }
    gate = model
    #expect(model.isOver(whenShowing: UUID()) && !model.isOver(whenShowing: nil))
    model.show(ImportGateExample.sidebar)
    model.showPlace("clients")
    model.frontTarget = .new(name: "Studio")
    model.bringOver(withWalk: true)
    #expect(!model.isOver(whenShowing: UUID()) && model.coversWindow)
    model.arrive()
    #expect(!model.coversWindow)
    let session = model.actions.workspace.workspace.windows[0].session
    #expect(session.selectedPage == nil && !model.isOver(whenShowing: nil))
    await model.undo()
    #expect(duringUndo == false)
  }

  @Test func aBrowserChosenBeforeIsReadWhenTheGateOpens() async throws {
    let folder = try arcFolder(ImportGateExample.file)
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = ImportGateModel(
      actions: try ImportGateExample.model().actions, frontProfileID: UUID(), firstChoice: .arc,
      usualPlace: { _ in folder })
    #expect(model.step == .start)
    await model.begin()
    #expect(model.step == .found)
    model.goBack()
    await model.begin()
    #expect(model.step == .start)
  }

  @Test func whatFailsIsSaidAndChangesNothing() async throws {
    let model = try ImportGateExample.model { _ in throw CocoaError(.featureUnsupported) }
    model.show(ImportGateExample.sidebar)
    let before = model.actions.workspace.workspace
    model.frontTarget = .existing(UUID())
    model.bringOver()
    #expect(model.step == .found && model.failure == .importing)
    #expect(model.actions.workspace.workspace == before)

    model.show(ImportGateExample.sidebar)
    #expect(model.failure == nil)
    model.showPlace("clients")
    model.frontTarget = .new(name: "Studio")
    model.bringOver()
    await model.undo()
    #expect(model.failure == .undoing && model.step == .found)
    #expect(model.actions.workspace.workspace.catalog.spaces.count == 1)
  }

  private func arcFolder(_ text: String) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(text.utf8).write(to: folder.appending(path: ArcSidebar.fileName))
    return folder
  }
}

@MainActor
enum ImportGateExample {
  /// A Shaar with one Space and two profiles.
  static func model(
    usualPlace: URL? = nil, deleteProfile: ((UUID) async throws -> Void)? = nil
  ) throws -> ImportGateModel {
    let own = BrowserProfile(name: "Personal")
    let space = BrowserSpace(profileID: own.id, name: "Mine", symbol: "house", tint: .rose)
    let manager = try BrowserWorkspaceStore(
      initialSession: BrowserSession(
        profiles: [own, BrowserProfile(name: "Work")], spaces: [space], selectedSpaceID: space.id))
    let actions = ImportGateActions(
      workspace: manager, windowID: manager.workspace.windows[0].id
    ) { id in
      if let deleteProfile { return try await deleteProfile(id) }
      try manager.deleteProfile(id, movingSpacesTo: nil)
    }
    return ImportGateModel(
      actions: actions, frontProfileID: own.id, sources: [.arc], isInstalled: { _ in true },
      usualPlace: { _ in usualPlace })
  }

  static let sidebar: ImportedSidebar = {
    var notes = ImportedSidebar.Notes()
    notes.refusedAddresses = 3
    notes.unknownEntries = 2
    let pages = [page("Mail"), page("Calendar")]
    return ImportedSidebar(
      profiles: [
        ImportedSidebarProfile(
          id: "Default", name: "Private", favorites: pages, spaces: [space("home", "🏡", 0xEE7486)]),
        ImportedSidebarProfile(
          id: "Profile 1", name: "Studio", favorites: [],
          spaces: [space("clients", "leaf.fill", 0x22A376)]),
      ], notes: notes, openTabNotes: .init())
  }()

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

  static let file = """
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
