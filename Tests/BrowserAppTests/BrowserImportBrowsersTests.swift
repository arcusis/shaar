// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ArcusisBrowser
@testable import BrowserCore

/// Chrome, Edge, Brave, Firefox and Safari bring profiles with bookmarks and history.
@MainActor
struct BrowserImportBrowsersTests {
  private let english = BrowserImportText(language: .english)
  private let hebrew = BrowserImportText(language: .hebrew)

  @Test func oneProfileSaysWhatComesAndNotHowMany() throws {
    let model = try model(FakeImportLibrary([BrowserImportDelivery()]), ["Default"])

    #expect(model.counts == counts(tabs: 1, groups: 1, bookmarks: 3))
    #expect(
      readable(english.found(model.counts, from: .chrome))
        == "Shaar will copy 3 bookmarks, your history, 1 pinned tab and 1 tab group from Chrome.")
    #expect(
      readable(hebrew.found(model.counts, from: .chrome))
        == "שער יעתיק 3 סימניות, ההיסטוריה שלכם, לשונית נעוצה אחת וקבוצת לשוניות אחת מ־Chrome.")
    #expect(english.importButton(model.counts) == "Import")
    let place = try #require(model.places.first)
    #expect(place.preview.symbol == "person")
    let group = try #require(place.preview.folders.first)
    #expect(place.tabCounts[group.id] == 2)
    model.toggleEntry(group.id, in: place.id)
    #expect(model.counts == counts(tabs: 1, groups: 0, bookmarks: 3))
    model.toggleEntry(group.id, in: place.id)
    model.bringOver()
    guard case .arrived(let receipt) = model.step else {
      Issue.record("The import did not end")
      return
    }
    #expect(receipt.spaces[0].tabs.count == 3)
    #expect(
      readable(english.arrived(receipt, delivery: nil, areProfiles: true)).hasPrefix(
        "Now in Shaar: 1 pinned tab and 1 tab group."))
  }

  @Test func moreProfilesAreCounted() throws {
    let model = try model(FakeImportLibrary(), ["Default", "Profile 1"])
    #expect(english.importButton(model.counts) == "Import 2 Profiles")
    #expect(
      readable(english.found(model.counts, from: .chrome)).hasPrefix(
        "Shaar will copy 2 profiles with 6 bookmarks"))
    model.updatePlace("Profile 1") { $0.isChosen = false }
    #expect(model.amount(of: .bookmarks) == 3 && english.importButton(model.counts) == "Import")
  }

  @Test func whatIsSwitchedOffDoesNotCome() async throws {
    let library = FakeImportLibrary([BrowserImportDelivery(bookmarks: 3)])
    let model = try model(library, ["Default"])
    model.take(.history, false)
    #expect(!model.counts.hasHistory && !model.counts.isEmpty)
    #expect(model.amount(of: .history) == 2, "The switch stays, so that it can come back")
    model.bringOver()
    await settle(model)

    #expect(library.parts.map(\.batch.items.count) == [3])
    #expect(library.parts[0].profileID == model.profiles[0].id)
    #expect(model.delivery?.bookmarks == 3)
  }

  @Test func withNothingLeftThereIsNoImport() throws {
    let model = try model(FakeImportLibrary(), ["Default", "Profile 1"])
    for content in BrowserImportModel.Content.allCases { model.take(content, false) }
    #expect(model.counts.isEmpty)
    #expect(english.found(model.counts, from: .chrome).hasPrefix("Nothing is selected."))
    model.bringOver()
    #expect(model.step == .found)
  }

  /// Bookmarks and history need no Space, so none stands empty in the sidebar.
  @Test func aProfileWithoutTabsLeavesNoEmptySpace() async throws {
    let library = FakeImportLibrary([BrowserImportDelivery(bookmarks: 6, historyPages: 4)])
    let model = try BrowserImportExample.model(library: library)
    model.show(BrowserImportExample.profiles(["Default", "Profile 1"], tabs: false))
    model.bringOver()
    await settle(model)

    let catalog = model.actions.workspace.workspace.catalog
    #expect(
      catalog.spaces.map(\.name) == ["Mine", "Profile 1"], "A new profile needs a Space of its own")
    #expect(library.parts.map(\.profileID) == [model.profiles[0].id, model.profiles[2].id])
    let window = try #require(model.actions.workspace.workspace.windows.first)
    #expect(window.session.selectedSpace.name == "Profile 1")
  }

  @Test func eachProfileKeepsItsOwnBookmarks() async throws {
    let library = FakeImportLibrary([BrowserImportDelivery(bookmarks: 6, historyPages: 4)])
    let model = try model(library, ["Default", "Profile 1"])
    model.bringOver()
    await settle(model)

    #expect(model.profiles.map(\.name) == ["Personal", "Work", "Profile 1"])
    #expect(library.parts.map(\.profileID) == [model.profiles[0].id, model.profiles[2].id])
  }

  @Test func undoWaitsForTheLastReceiptAndStopsDelivery() async throws {
    let library = FakeImportLibrary([BrowserImportDelivery(bookmarks: 2, failed: [.history])])
    let model = try model(library, ["Default"])
    library.onAdd = {
      while !Task.isCancelled { await Task.yield() }
      #expect(!library.undone)
      #expect(model.isWorking)
    }
    defer { library.onAdd = nil }
    model.bringOver()
    while library.parts.isEmpty { await Task.yield() }
    await model.undo()
    #expect(model.asksBeforeUndo && model.isDelivering)
    await model.undoWithoutAsking()
    #expect(library.wasCancelled && library.undone)
    #expect(model.step == .found && !model.isDelivering && model.delivery == nil)
    #expect(model.actions.workspace.workspace.catalog.spaces.count == 1)
  }

  @Test(arguments: [true, false])
  func aKnownProfileCanReceiveJustItsLibrary(history: Bool) async throws {
    let library = FakeImportLibrary([BrowserImportDelivery(), BrowserImportDelivery()])
    let model = try model(library, ["Default"])
    model.bringOver()
    await settle(model)
    let workspace = model.actions.workspace.workspace
    let destination = try #require(library.parts.first?.profileID)
    model.show(BrowserImportExample.profiles(["Default"]))
    #expect(model.places.first?.libraryOnly != nil && model.counts.isEmpty)
    model.bringOver()
    #expect(model.step == .found)
    model.updatePlace("Default") {
      $0.libraryOnly?.selection = [history ? .history : .bookmarks]
    }
    #expect(model.counts.hasHistory == history && model.counts.bookmarks == (history ? 0 : 3))
    #expect(!model.counts.isEmpty && model.counts.spaces == 0 && model.counts.tabs == 0)
    model.bringOver()
    await settle(model)
    guard case .arrived(let receipt) = model.step else {
      Issue.record("A library-only import should reach the result")
      return
    }
    #expect(receipt.isEmpty && receipt.targetProfileIDs == [destination])
    #expect(library.parts.map(\.profileID) == [destination])
    let expected = BrowserImportExample.batch.keeping(bookmarks: !history, history: history)
    #expect(library.parts.first?.batch == expected)
    #expect(model.actions.workspace.workspace == workspace)
  }

  @Test func returningProfilesKeepTheirOwnChoicesAlongsideNewProfiles() async throws {
    let library = FakeImportLibrary([BrowserImportDelivery(), BrowserImportDelivery()])
    let model = try model(library, ["Default"])
    model.bringOver()
    await settle(model)
    let destination = try #require(library.parts.first?.profileID)
    model.show(BrowserImportExample.profiles(["Default", "Profile 1"]))
    model.take(.history, false)
    model.updatePlace("Default") { $0.libraryOnly?.selection = [.history] }
    #expect(model.counts == counts(tabs: 1, groups: 1, bookmarks: 3))
    model.bringOver()
    await settle(model)
    #expect(
      model.actions.workspace.workspace.catalog.spaces.map(\.name) == [
        "Mine", "Default", "Profile 1",
      ])
    #expect(library.parts.map(\.profileID) == [destination, model.profiles[2].id])
    #expect(
      library.parts.map(\.batch.items) == [
        BrowserImportExample.batch.history, BrowserImportExample.batch.bookmarks,
      ])
  }

  @Test func aRemovedDestinationStopsTheImportBeforeAnyDelivery() async throws {
    let library = FakeImportLibrary([BrowserImportDelivery()])
    let model = try model(library, ["Default"])
    model.bringOver()
    await settle(model)
    guard case .arrived(let receipt) = model.step else {
      Issue.record("The first import did not arrive")
      return
    }
    model.show(BrowserImportExample.profiles(["Default", "Profile 1"]))
    model.updatePlace("Default") { $0.libraryOnly?.selection = [.history] }
    _ = try model.actions.workspace.undoSidebarImport(receipt)
    model.bringOver()
    #expect(model.step == .found && model.failure == .importing && !model.isDelivering)
    #expect(model.actions.workspace.workspace.catalog.spaces.map(\.name) == ["Mine"])
  }

  @Test func aCleanQuitDuringDeliveryStillOffersRecovery() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = WorkspaceFile(
      url: directory.appending(path: "workspace.json"),
      legacySessionURL: directory.appending(path: "session.json"))
    let first = try BrowserWorkspaceStore(file: file)
    first.beginHistoryImport()
    first.beginHistoryImport()
    first.endHistoryImport()
    first.markCleanShutdown()
    let restarted = try BrowserWorkspaceStore(file: file)
    #expect(!restarted.previousExitWasUnclean && restarted.historyImportWasInterrupted)
    restarted.beginHistoryImport()
    restarted.acknowledgeInterruptedImport()
    #expect(file.hasPendingHistoryImport)
    restarted.endHistoryImport()
    #expect(!file.hasPendingHistoryImport)
    #expect(try !BrowserWorkspaceStore(file: file).historyImportWasInterrupted)
  }

  @Test func whatFailedIsSaidAndTriedAgain() async throws {
    let library = FakeImportLibrary([
      BrowserImportDelivery(historyPages: 2, failed: [.bookmarks]),
      BrowserImportDelivery(bookmarks: 3, historyPages: 2),
    ])
    let model = try model(library, ["Default"])
    model.deliverWhatIsMissing()
    model.bringOver()
    #expect(model.isDelivering)
    await model.undo()
    #expect(model.asksBeforeUndo && model.keptHistory == .all)
    model.asksBeforeUndo = false
    await settle(model)
    #expect(
      model.delivery.flatMap(english.failed)
        == "Your bookmarks could not be added. Everything else is here.")
    model.deliverWhatIsMissing()
    await settle(model)
    #expect(library.retries == 1 && model.delivery?.failed.isEmpty == true)
    model.deliverWhatIsMissing()
    #expect(library.retries == 1 && !model.isDelivering)
  }

  @Test func afterTheImportIsClosedAFailureIsToldInTheWindow() async throws {
    var told: [String] = []
    let library = FakeImportLibrary([BrowserImportDelivery(failed: [.history])])
    let model = try BrowserImportExample.model(library: library, tell: { told.append($0) })
    model.show(BrowserImportExample.profiles(["Default"]))
    model.bringOver()
    model.isClosed = true
    await settle(model)
    #expect(told.count == 1)
  }

  @Test(arguments: [true, false])
  func undoAsksBecauseHistoryStays(_ works: Bool) async throws {
    let library = FakeImportLibrary([BrowserImportDelivery(bookmarks: 3, historyPages: 2)])
    library.undoWorks = works
    let model = try model(library, ["Default"])
    model.bringOver()
    await settle(model)
    await model.undo()
    #expect(model.asksBeforeUndo && model.keptHistory == .all && !model.wasUsed)
    #expect(
      english.undoQuestion(kept: .all, wasUsed: false)
        == "Bookmarks and tabs are removed. The imported history stays.")
    await model.undoWithoutAsking()
    #expect(library.undone && model.step == .found && model.delivery == nil)
    #expect(model.failure == (works ? nil : .undoing))
    #expect(model.amount(of: .bookmarks) == 3)
  }

  /// The history of a new profile goes with the profile, so nobody is told that it stays.
  @Test func historyOfANewProfileGoesWithIt() async throws {
    for (oldComes, kept) in [
      (true, BrowserImportModel.KeptHistory.inOldProfiles), (false, .none),
    ] {
      let library = FakeImportLibrary([BrowserImportDelivery(bookmarks: 3, historyPages: 2)])
      let model = try model(library, ["Default", "Profile 1"])
      model.updatePlace("Default") { $0.isChosen = oldComes }
      model.bringOver()
      await settle(model)
      #expect(model.keptHistory == kept)
      await model.undo()
      #expect(model.asksBeforeUndo == oldComes)
      if oldComes { await model.undoWithoutAsking() }
      #expect(model.step == .found && model.profiles.map(\.name) == ["Personal", "Work"])
    }
    #expect(
      english.undoQuestion(kept: .inOldProfiles, wasUsed: false).hasSuffix(
        "stays in the profiles that you had before."))
    #expect(english.undoQuestion(kept: .none, wasUsed: false).isEmpty)
  }

  @Test func browsersOnThisMacComeFirst() throws {
    let model = try BrowserImportExample.model(isInstalled: { $0 == .firefox || $0 == .safari })
    #expect(model.sources == [.safari, .firefox, .arc, .chrome, .edge, .brave])
    #expect(model.absentSources == [.arc, .chrome, .edge, .brave])
  }

  /// macOS can refuse the folder of Arc as well, and then its data is not missing.
  @Test(arguments: [BrowserImportSource.chrome, .firefox, .edge, .brave, .arc])
  func aClosedFolderLeadsToSystemSettings(_ source: BrowserImportSource) async throws {
    let folder = try TemporaryFolder(permissions: 0)
    defer { folder.remove() }
    let model = try BrowserImportExample.model(usualPlace: folder.url)
    await model.choose(source)
    #expect(model.step == .refused(isLastWay: false))
    await model.readChosen(folder.url)
    #expect(model.step == .refused(isLastWay: true))
    var opened: [URL] = []
    model.openURL = { opened.append($0) }
    model.openSystemSettings()
    #expect(opened.first?.query() == "Privacy_FilesAndFolders")
    await model.tryAgain()
    #expect(model.step == .refused(isLastWay: false))
    model.goBack()
    #expect(model.step == .start)
  }

  @Test func aFileWithBookmarksIsEnough() async throws {
    let folder = try TemporaryFolder()
    defer { folder.remove() }
    try folder.write(#"<DL><DT><A HREF="https://news.example/">News</A></DL>"#, to: "saved.html")
    let model = try BrowserImportExample.model()
    await model.choose(.firefox)
    #expect(model.step == .permission)
    await model.readChosen(folder.url.appending(path: "saved.html"))
    #expect(model.step == .found && model.amount(of: .bookmarks) == 1 && !model.locksTabs)
  }

  /// The folder that the person chose, with the files that Safari has there.
  @Test func theFolderOfSafariBringsBookmarks() async throws {
    let folder = try TemporaryFolder()
    defer { folder.remove() }
    let bookmarks: [String: Any] = [
      "Children": [
        [
          "Title": "BookmarksBar",
          "Children": [
            [
              "URLString": "https://kept.example/", "WebBookmarkType": "WebBookmarkTypeLeaf",
              "URIDictionary": ["title": "Kept"],
            ]
          ],
        ]
      ]
    ]
    try PropertyListSerialization.data(fromPropertyList: bookmarks, format: .xml, options: 0)
      .write(to: folder.url.appending(path: "Bookmarks.plist"))
    let library = FakeImportLibrary([BrowserImportDelivery(bookmarks: 1)])
    let model = try BrowserImportExample.model(library: library)
    await model.choose(.safari)
    await model.readChosen(folder.url)
    #expect(model.step == .found && model.counts.bookmarks == 1)
    model.bringOver()
    await settle(model)
    #expect(library.parts.first?.batch.source == .safari)
    #expect(model.actions.workspace.workspace.catalog.spaces.map(\.name) == ["Mine"])
  }

  /// The data folder of Brave has the form of Chrome's.
  @Test func theFolderOfBraveBringsItsProfiles() async throws {
    let folder = try TemporaryFolder()
    defer { folder.remove() }
    try folder.write(
      #"{"profile":{"info_cache":{"Default":{"name":"Ada"}}}}"#, to: "Local State")
    try folder.write(
      #"{"pinned_tabs":[{"url":"https://pinned.example/"}]}"#, to: "Default/Preferences")
    let bookmark = #"{"type":"url","name":"Kept","url":"https://kept.example/"}"#
    try folder.write(#"{"roots":{"other":{"children":[\#(bookmark)]}}}"#, to: "Default/Bookmarks")
    let model = try BrowserImportExample.model(
      library: FakeImportLibrary(), usualPlace: folder.url)
    await model.choose(.brave)
    #expect(model.step == .found && model.places.map(\.preview.name) == ["Ada"])
    #expect(model.counts == counts(tabs: 1, groups: 0, bookmarks: 1, hasHistory: false))
  }

  // MARK: - Help

  private func model(_ library: FakeImportLibrary, _ profiles: [String]) throws
    -> BrowserImportModel
  {
    let model = try BrowserImportExample.model(library: library)
    model.show(BrowserImportExample.profiles(profiles))
    return model
  }

  private func counts(tabs: Int, groups: Int, bookmarks: Int, hasHistory: Bool = true)
    -> BrowserImportCounts
  {
    BrowserImportCounts(
      spaces: 1, tabs: tabs, groups: groups, bookmarks: bookmarks, hasHistory: hasHistory,
      areProfiles: true)
  }

  private func settle(_ model: BrowserImportModel) async {
    while model.isDelivering { await Task.yield() }
  }
}
