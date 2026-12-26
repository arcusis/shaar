// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ArcusisBrowser
@testable import BrowserCore

/// The way from Arc, whose Spaces, folders and pinned tabs become the same in Shaar.
@MainActor
struct BrowserImportModelTests {
  @Test func theFoundSpacesAreReadyToImport() async throws {
    let folder = try TemporaryFolder()
    defer { folder.remove() }
    try folder.write(BrowserImportExample.arcFile, to: ArcSidebar.fileName)
    let model = try BrowserImportExample.model(usualPlace: folder.url)
    #expect(model.step == .start && model.places.isEmpty)
    await model.choose(.arc)

    #expect(model.step == .found && !model.isSecondImport && !model.areProfiles)
    #expect(model.places.map(\.preview.name) == ["Home", "Clients"])
    #expect(model.places.map(\.isChosen) == [true, true])
    #expect(model.counts == BrowserImportCounts(spaces: 2, tabs: 2, favorites: 1))
    #expect(model.targets["Default"] == .existing(model.profiles[0].id))
    #expect(model.targets["Profile 1"] == .new(name: "Profile 1"))
  }

  /// Arc keeps the history of each profile in a folder beside its Spaces.
  @Test func theHistoryOfArcComesWithItsSpaces() async throws {
    let folder = try TemporaryFolder()
    defer { folder.remove() }
    try folder.write(BrowserImportExample.arcFile, to: ArcSidebar.fileName)
    let bookmark = #"{"type":"url","name":"Kept","url":"https://kept.example/"}"#
    try folder.write(
      #"{"roots":{"other":{"children":[\#(bookmark)]}}}"#, to: "User Data/Profile 1/Bookmarks")
    let library = FakeImportLibrary([BrowserImportDelivery(bookmarks: 1)])
    let model = try BrowserImportExample.model(library: library, usualPlace: folder.url)
    await model.choose(.arc)

    #expect(model.amount(of: .bookmarks) == 1 && model.counts.bookmarks == 1)
    model.bringOver()
    await settle(model)
    #expect(library.parts.map(\.profileID) == [model.profiles[2].id])
  }

  @Test func aProfileOfArcCanBeChosenByHand() async throws {
    let folder = try TemporaryFolder()
    defer { folder.remove() }
    let bookmark = #"{"type":"url","name":"Kept","url":"https://kept.example/"}"#
    try folder.write(#"{"roots":{"other":{"children":[\#(bookmark)]}}}"#, to: "Bookmarks")
    let library = FakeImportLibrary([BrowserImportDelivery(bookmarks: 1)])
    let model = try BrowserImportExample.model(library: library, usualPlace: folder.url)
    await model.choose(.arc)
    #expect(model.step == .missing(.notFound))
    await model.readChosen(folder.url)
    #expect(model.step == .found && model.areProfiles && model.counts.bookmarks == 1)
  }

  @Test func nothingFoundAndOtherFilesAreSaid() async throws {
    let folder = try TemporaryFolder()
    defer { folder.remove() }
    try folder.write("{}", to: ArcSidebar.fileName)
    let model = try BrowserImportExample.model(usualPlace: folder.url)
    await model.choose(.arc)
    #expect(model.step == .missing(.notFound))
    await model.readChosen(folder.url)
    #expect(model.step == .missing(.unreadable))
    model.goBack()
    #expect(model.step == .start)
    model.goBack()
    #expect(model.step == .start)
  }

  /// Safari everywhere, and every browser in the App Store version.
  @Test func withoutAUsualPlaceThePersonIsAskedFirst() async throws {
    let model = try BrowserImportExample.model(usualPlace: nil)
    await model.choose(.safari)
    #expect(model.step == .permission && !model.isChoosingFile && model.source == .safari)
    model.goBack()
    #expect(model.step == .start)

    let place = BrowserImportModel.usualPlace(of:channel:)
    #expect(place(.arc, .developerID)?.lastPathComponent == "Arc")
    #expect(place(.chrome, .developerID)?.lastPathComponent == "Chrome")
    #expect(place(.brave, .developerID)?.lastPathComponent == "Brave-Browser")
    #expect(place(.safari, .developerID) == nil)
    for source in BrowserImportSource.offered {
      #expect(place(source, .appStore) == nil)
      #expect(source.panelFolder != nil, "The file panel starts somewhere for \(source)")
    }
    #expect(BrowserImportSource.safari.panelFolder?.path.hasSuffix("/Library/Safari") == true)
  }

  @Test func goingBackLeavesNothingBehind() async throws {
    let model = try BrowserImportExample.model()
    model.show(BrowserImportExample.arc)
    model.goBack()
    #expect(model.step == .start && model.places.isEmpty && model.targets.isEmpty)
    model.show(BrowserImportExample.arc)
    await model.readChosen(URL(filePath: "/nowhere/\(UUID().uuidString)"))
    #expect(model.step == .missing(.unreadable) && model.places.isEmpty)
  }

  /// What comes late belongs to a browser that the person has left.
  @Test func goingBackWhileReadingIgnoresTheResult() async throws {
    let folder = try TemporaryFolder()
    defer { folder.remove() }
    try folder.write(BrowserImportExample.arcFile, to: ArcSidebar.fileName)
    let model = try BrowserImportExample.model(usualPlace: folder.url)
    let reading = Task { await model.choose(.arc) }
    while model.step != .reading { await Task.yield() }
    model.goBack()
    #expect(model.step == .start)
    await reading.value
    #expect(model.step == .start && model.places.isEmpty)
  }

  @Test func whatIsLeftOutDoesNotCountAndDoesNotArrive() throws {
    let model = try BrowserImportExample.model()
    model.show(BrowserImportExample.arc)
    let home = try #require(model.places.first)
    let folders = home.preview.folders.map(\.id)
    #expect(home.tabCounts == [folders[0]: 2, folders[1]: 1])
    model.toggleEntry(folders[0], in: home.id)
    #expect(model.counts.tabs == 6 && model.places[0].isLeftOut(folder: folders[1]))
    model.toggleEntry(folders[0], in: home.id)
    #expect(model.counts.tabs == 8)
    model.toggleEntry(folders[1], in: home.id)
    model.take(.openTabs, true)
    model.updatePlace("clients") { $0.isChosen = false }
    model.updatePlace("unknown") { _ in Issue.record("There is no such Space") }
    #expect(
      model.counts == BrowserImportCounts(spaces: 1, tabs: 3, favorites: 2, openTabs: 1))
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

  @Test func withoutPinnedTabsOnlyTheSpacesArrive() throws {
    let model = try BrowserImportExample.model()
    model.show(BrowserImportExample.arc)
    #expect(model.amount(of: .pinnedTabs) == 8 && model.amount(of: .openTabs) == 2)
    #expect(model.amount(of: .bookmarks) == 0)
    model.take(.pinnedTabs, false)
    #expect(model.counts == BrowserImportCounts(spaces: 2))
    model.bringOver()
    let catalog = model.actions.workspace.workspace.catalog
    #expect(catalog.spaces.map(\.name) == ["Mine", "Home", "Clients"])
    #expect(catalog.spaces.allSatisfy { $0.tabs.isEmpty } && catalog.favorites.isEmpty)
  }

  @Test func aTargetHoldsForAllSpacesOfItsProfile() throws {
    let model = try BrowserImportExample.model()
    model.show(BrowserImportExample.arc)
    let clients = model.places[1]
    let choices = model.targetChoices(for: clients)
    #expect(choices.count == model.profiles.count + 1)
    #expect(choices.last == .new(name: "Studio"))
    model.setTarget(.new(name: "Studio"), for: clients)
    model.bringOver()
    #expect(model.profiles.map(\.name) == ["Personal", "Work", "Studio"])
  }

  @Test func aSecondImportShowsWhatIsNew() throws {
    let first = try BrowserImportExample.model()
    first.show(BrowserImportExample.arc)
    first.updatePlace("home") { $0.isChosen = false }
    first.bringOver()
    let second = BrowserImportModel(
      actions: first.actions, frontProfileID: first.profiles[0].id, usualPlace: { _ in nil })
    second.show(BrowserImportExample.arc)

    #expect(second.isSecondImport)
    #expect(second.places.map(\.isKnown) == [false, true])
    #expect(second.chosen.map(\.id) == ["home"])
    second.updatePlace("home") { $0.isChosen = false }
    second.bringOver()
    #expect(second.step == .found)
  }

  @Test func undoGoesBackToWhatWasFound() async throws {
    let model = try BrowserImportExample.model()
    let before = model.actions.workspace.workspace
    model.show(BrowserImportExample.arc)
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
    let first = try BrowserImportExample.model()
    let manager = first.actions.workspace
    let before = manager.workspace.catalog
    let second = BrowserImportModel(
      actions: BrowserImportActions(workspace: manager, windowID: try manager.newWindow()) {
        try manager.deleteProfile($0, movingSpacesTo: nil)
      }, frontProfileID: first.profiles[0].id, usualPlace: { _ in nil })
    for (model, own) in [(first, "home"), (second, "clients")] {
      model.show(BrowserImportExample.arc)
      for place in model.places where place.id != own {
        model.updatePlace(place.id) { $0.isChosen = false }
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
    let model = try BrowserImportExample.model(deleteProfile: { _ in
      deletions += 1
      await Task.yield()
    })
    model.show(BrowserImportExample.arc)
    model.setTarget(.new(name: "Studio"), for: model.places[1])
    model.bringOver()
    async let once: Void = model.undo()
    async let twice: Void = model.undo()
    _ = await (once, twice)
    #expect(deletions == 1 && !model.asksBeforeUndo && model.step == .found)
    #expect(model.actions.workspace.workspace.catalog.spaces.map(\.name) == ["Mine"])
  }

  @Test func undoAsksWhenTheImportWasUsed() async throws {
    let model = try BrowserImportExample.model()
    model.show(BrowserImportExample.arc)
    model.bringOver()
    let store = try #require(model.actions.workspace.stores.values.first)
    store.perform(.open(try #require(URL(string: "https://new.example/"))))
    await model.undo()
    #expect(model.asksBeforeUndo && model.wasUsed)
    #expect(model.actions.workspace.workspace.catalog.spaces.count == 3)
    await model.undoWithoutAsking()
    #expect(model.actions.workspace.workspace.catalog.spaces.count == 1)
  }

  @Test func whatFailsIsSaidAndChangesNothing() async throws {
    let model = try BrowserImportExample.model(deleteProfile: { _ in
      throw CocoaError(.featureUnsupported)
    })
    model.show(BrowserImportExample.arc)
    let before = model.actions.workspace.workspace
    model.setTarget(.existing(UUID()), for: model.places[0])
    model.bringOver()
    #expect(model.step == .found && model.failure == .importing)
    #expect(model.actions.workspace.workspace == before)

    model.show(BrowserImportExample.arc)
    #expect(model.failure == nil)
    model.setTarget(.new(name: "Studio"), for: model.places[1])
    model.bringOver()
    await model.undo()
    #expect(model.failure == .undoing && model.step == .found)
    #expect(model.actions.workspace.workspace.catalog.spaces.count == 1)
  }

  /// Nobody sees a step change with VoiceOver, so the result is spoken.
  @Test func theResultIsAnnounced() async throws {
    let library = FakeImportLibrary([BrowserImportDelivery(bookmarks: 3, historyPages: 2)])
    let model = try BrowserImportExample.model(library: library)
    var spoken: [String] = []
    model.announce = { spoken.append($0) }
    model.show(BrowserImportExample.profiles(["Default"]))
    model.bringOver()
    #expect(spoken.isEmpty, "Bookmarks and history are still on their way")
    await settle(model)
    #expect(spoken.count == 1)
    await model.undoWithoutAsking()
    #expect(spoken.last == PanelsL10n.string("The import is undone."))
  }

  private func settle(_ model: BrowserImportModel) async {
    while model.isDelivering { await Task.yield() }
  }
}
