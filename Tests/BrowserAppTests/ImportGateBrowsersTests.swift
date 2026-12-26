// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI
import Testing

@testable import ArcusisBrowser
@testable import BrowserCore

/// Takes what the gate sends, and fails as told.
@MainActor
private final class FakeLibrary: ImportGateLibrary {
  var answers: [ImportGateDelivery]
  var undoWorks = true
  var onAdd: (() async -> Void)?
  private(set) var wasCancelled = false
  private(set) var parts: [(profileID: UUID, batch: BrowserImportBatch)] = []
  private(set) var retries = 0
  private(set) var undone = false

  init(_ answers: [ImportGateDelivery]) { self.answers = answers }

  func add(_ parts: [(profileID: UUID, batch: BrowserImportBatch)]) async -> ImportGateDelivery {
    self.parts = parts
    await onAdd?()
    wasCancelled = Task.isCancelled
    return answers.removeFirst()
  }

  func addWhatIsMissing() async -> ImportGateDelivery {
    retries += 1
    return answers.removeFirst()
  }

  func undoBookmarks() async -> Bool {
    undone = true
    return undoWorks
  }
}

/// Chrome, Edge and Firefox bring profiles with bookmarks and history. All names are invented.
@MainActor
struct ImportGateBrowsersTests {
  private let english = ImportGateText(language: .english)
  private let hebrew = ImportGateText(language: .hebrew)

  @Test func oneProfileSaysWhatComesAndNotHowMany() throws {
    let model = try model(FakeLibrary([ImportGateDelivery()]))
    show([profile("Default")], in: model)

    #expect(model.counts == counts(tabs: 1, groups: 1, bookmarks: 3))
    #expect(
      readable(english.found(model.counts, from: .chrome))
        == "Shaar will copy 3 bookmarks, your history, 1 pinned tab and 1 tab group from Chrome.")
    #expect(
      readable(hebrew.found(model.counts, from: .chrome))
        == "שער יעתיק 3 סימניות, ההיסטוריה שלכם, לשונית נעוצה אחת וקבוצת לשוניות אחת מ־Chrome.")
    #expect(english.importButton(model.counts) == "Import")
    #expect(model.front?.preview.symbol == "person")
    let group = try #require(model.front?.preview.folders.first)
    #expect(model.front?.tabCounts[group.id] == 2)
    model.toggleEntry(group.id)
    #expect(model.counts == counts(tabs: 1, groups: 0, bookmarks: 3))
    model.toggleEntry(group.id)
    model.bringOver()
    guard case .arrived(let receipt) = model.step else {
      Issue.record("The import did not end")
      return
    }
    #expect(receipt.spaces[0].tabs.count == 3)
    #expect(
      readable(english.arrived(receipt, delivery: nil, areProfiles: true)).hasPrefix(
        "Now in Shaar: 1 pinned tab and 1 tab group."))
    #expect(model.front?.library?.folders == ["News", "Recipes"])
  }

  @Test func moreProfilesAreCounted() throws {
    let model = try model(FakeLibrary([]))
    show([profile("Default"), profile("Profile 1")], in: model)
    #expect(english.importButton(model.counts) == "Import 2 Profiles")
    #expect(
      readable(english.found(model.counts, from: .chrome)).hasPrefix(
        "Shaar will copy 2 profiles with 6 bookmarks"))
    #expect(
      english.title(.found, source: .chrome, newSpaces: 1, front: "", areProfiles: true)
        == "One profile is new.")
  }

  @Test func whatIsSwitchedOffDoesNotCome() async throws {
    let library = FakeLibrary([ImportGateDelivery(bookmarks: 3)])
    let model = try model(library)
    show([profile("Default")], in: model)
    model.updateFront { $0.library?.takesHistory = false }
    #expect(!model.counts.hasHistory && !model.counts.isEmpty)
    model.bringOver()
    await settle(model)

    #expect(library.parts.map(\.batch.items.count) == [3])
    #expect(library.parts[0].profileID == model.profiles[0].id)
    #expect(model.delivery?.bookmarks == 3)
  }

  @Test func aProfileWithNothingLeftIsNotImported() throws {
    let model = try model(FakeLibrary([]))
    show([profile("Default", tabs: false)], in: model)
    #expect(model.front?.hasEntries == false)
    model.updateFront {
      $0.library?.takesHistory = false
      $0.library?.takesBookmarks = false
    }
    #expect(model.counts.isEmpty)
  }

  @Test func eachProfileKeepsItsOwnBookmarks() async throws {
    let library = FakeLibrary([ImportGateDelivery(bookmarks: 6, historyPages: 4)])
    let model = try model(library)
    show([profile("Default"), profile("Profile 1")], in: model)
    model.bringOver()
    await settle(model)

    #expect(model.profiles.map(\.name) == ["Personal", "Work", "Profile 1"])
    #expect(library.parts.map(\.profileID) == [model.profiles[0].id, model.profiles[2].id])
  }

  @Test func keepingAnImportIsUnambiguous() {
    #expect(english.string("Keep") == "Keep")
    #expect(hebrew.string("Keep") == "להשאיר")
  }

  @Test func undoWaitsForTheLastReceiptAndStopsDelivery() async throws {
    let library = FakeLibrary([ImportGateDelivery(bookmarks: 2, failed: [.history])])
    let model = try model(library)
    library.onAdd = {
      while !Task.isCancelled { await Task.yield() }
      #expect(!library.undone)
      #expect(model.isWorking)
    }
    defer { library.onAdd = nil }
    show([profile("Default")], in: model)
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
    let library = FakeLibrary([ImportGateDelivery(), ImportGateDelivery()])
    let model = try model(library)
    let source = profile("Default")
    show([source], in: model)
    model.bringOver()
    await settle(model)
    let workspace = model.actions.workspace.workspace
    let destination = try #require(library.parts.first?.profileID)
    show([source], in: model)
    #expect(model.front?.libraryOnly == true && model.counts.isEmpty)
    model.bringOver()
    #expect(model.step == .found)
    model.updateFront {
      $0.library?.takesBookmarks = !history
      $0.library?.takesHistory = history
    }
    #expect(!model.counts.isEmpty && model.counts.spaces == 0 && model.counts.tabs == 0)
    model.bringOver(withWalk: true)
    await settle(model)
    guard case .arrived(let receipt) = model.step else {
      Issue.record("A library-only import should skip the Space animation")
      return
    }
    #expect(receipt.isEmpty && receipt.targetProfileIDs == [destination])
    #expect(library.parts.map(\.profileID) == [destination])
    #expect(library.parts.first?.batch == source.1.keeping(bookmarks: !history, history: history))
    #expect(model.actions.workspace.workspace == workspace)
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
    let library = FakeLibrary([
      ImportGateDelivery(historyPages: 2, failed: [.bookmarks]),
      ImportGateDelivery(bookmarks: 3, historyPages: 2),
    ])
    let model = try model(library)
    model.deliverWhatIsMissing()
    show([profile("Default")], in: model)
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

  @Test func afterTheGateIsClosedAFailureIsToldInTheWindow() async throws {
    var told: [String] = []
    let model = try model(FakeLibrary([ImportGateDelivery(failed: [.history])])) { told.append($0) }
    show([profile("Default")], in: model)
    model.bringOver()
    model.isClosed = true
    await settle(model)
    #expect(told.count == 1)
  }

  @Test(arguments: [true, false])
  func undoAsksBecauseHistoryStays(_ works: Bool) async throws {
    let library = FakeLibrary([ImportGateDelivery(bookmarks: 3, historyPages: 2)])
    library.undoWorks = works
    let model = try model(library)
    show([profile("Default")], in: model)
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
    #expect(model.front?.library?.bookmarks == 3)
  }

  /// The history of a new profile goes with the profile, so nobody is told that it stays.
  @Test func historyOfANewProfileGoesWithIt() async throws {
    for (oldComes, kept) in [(true, ImportGateModel.KeptHistory.inOldProfiles), (false, .none)] {
      let model = try model(FakeLibrary([ImportGateDelivery(bookmarks: 3, historyPages: 2)]))
      show([profile("Default"), profile("Profile 1")], in: model)
      model.updateFront { $0.isChosen = oldComes }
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

  @Test func everyKindOfFailureHasItsWords() {
    let said = { (delivery: ImportGateDelivery) in english.failed(delivery) ?? "" }
    #expect(said(ImportGateDelivery()).isEmpty)
    #expect(said(ImportGateDelivery(failed: [.bookmarks, .history])).hasSuffix("tabs are here."))
    #expect(said(ImportGateDelivery(bookmarks: 1, failed: [.bookmarks])).hasPrefix("Some bookm"))
    #expect(said(ImportGateDelivery(failed: [.history])).hasPrefix("Your history"))
    #expect(said(ImportGateDelivery(historyPages: 1, failed: [.history])).hasPrefix("Some of your"))
    let room = { (text: ImportGateText, count: Int) in
      readable(
        text.withoutRoom(ImportGateDelivery(bookmarksWithoutRoom: count), from: .chrome) ?? "")
    }
    #expect(room(english, 0).isEmpty)
    #expect(room(english, 300) == "There was no room for 300 bookmarks. They are still in Chrome.")
    #expect(room(english, 1) == "There was no room for 1 bookmark. It is still in Chrome.")
    #expect(room(hebrew, 2) == "לא היה מקום לשתי סימניות. הן עדיין ב־Chrome.")
    #expect(room(hebrew, 300) == "לא היה מקום ל־300 סימניות. הן עדיין ב־Chrome.")
    #expect(english.brings(.chrome, isAbsent: true) == "Not on this Mac. Use a file…")
  }

  /// A Latin word at the start would turn the whole sentence around, with its full stop.
  @Test func hebrewSentencesRunFromTheRight() {
    #expect(hebrew.refused(.arc).hasPrefix("\u{200F}macOS"))
    #expect(hebrew.missing(.arc).hasPrefix("\u{2068}Arc\u{2069}"))
    #expect(hebrew.locksTabs(.edge).hasPrefix("\u{2068}Edge\u{2069}"))
  }

  @Test func browsersOnThisMacComeFirst() throws {
    let actions = try ImportGateExample.model().actions
    let model = ImportGateModel(
      actions: actions, frontProfileID: UUID(), isInstalled: { $0 == .firefox || $0 == .edge })
    #expect(model.sources == [.firefox, .edge, .arc, .chrome])
    #expect(model.absentSources == [.arc, .chrome])
  }

  /// macOS can refuse the folder of Arc as well, and then its data is not missing.
  @Test(arguments: [BrowserImportSource.chrome, .firefox, .edge, .arc])
  func aClosedFolderLeadsToSystemSettings(_ source: BrowserImportSource) async throws {
    let folder = try closedFolder()
    defer { remove(folder) }
    let model = try model(FakeLibrary([]), usualPlace: folder)
    await model.choose(source)
    #expect(model.step == .refused(isLastWay: false))
    await model.readChosen(folder)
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

  @Test(arguments: [CGSize(width: 1200, height: 760), CGSize(width: 760, height: 520)])
  func theClosedFolderIsDrawnInBothLanguages(_ size: CGSize) async throws {
    let folder = try closedFolder()
    defer { remove(folder) }
    for language in [BrowserLanguage.english, .hebrew] {
      let model = try model(FakeLibrary([]), usualPlace: folder)
      await model.choose(.arc)
      try draw(model, "refused", size, language)
      await model.readChosen(folder)
      try draw(model, "refused-again", size, language)
    }
  }

  @Test func aFileWithBookmarksIsEnough() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).html")
    defer { try? FileManager.default.removeItem(at: file) }
    try Data(#"<DL><DT><A HREF="https://news.example/">News</A></DL>"#.utf8).write(to: file)
    let model = try model(FakeLibrary([]), usualPlace: nil)
    await model.choose(.firefox)
    #expect(model.isChoosingFile)
    await model.readChosen(file)
    #expect(model.step == .found && model.front?.library?.bookmarks == 1)
    #expect(model.front?.isWithoutTabs == false)
  }

  @Test(arguments: [CGSize(width: 1200, height: 760), CGSize(width: 760, height: 520)])
  func everyStepIsDrawnInBothLanguages(_ size: CGSize) async throws {
    for language in [BrowserLanguage.english, .hebrew] {
      let delivery = ImportGateDelivery(
        bookmarks: 3, historyPages: 2, bookmarksWithoutRoom: 300, failed: [.bookmarks])
      let model = try model(FakeLibrary([delivery]))
      try draw(model, "browsers", size, language)
      show([profile("Default"), profile("Profile 1", tabs: false)], in: model)
      try draw(model, "found", size, language)
      model.startChoosing()
      try draw(model, "choosing", size, language)
      model.endChoosing()
      model.bringOver()
      try draw(model, "delivering", size, language)
      await settle(model)
      try draw(model, "arrived", size, language)
    }
  }

  // MARK: - Help

  /// A folder that cannot be read, as macOS leaves it.
  private func closedFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0])
    return folder
  }

  private func remove(_ folder: URL) {
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    try? FileManager.default.removeItem(at: folder)
  }

  private func model(
    _ library: FakeLibrary, usualPlace: URL? = nil, tell: @escaping (String) -> Void = { _ in }
  ) throws -> ImportGateModel {
    var actions = try ImportGateExample.model().actions
    actions.makeLibrary = { library }
    actions.tell = tell
    let front = actions.workspace.workspace.catalog.profiles[0].id
    return ImportGateModel(
      actions: actions, frontProfileID: front, isInstalled: { $0 != .edge },
      usualPlace: { _ in usualPlace })
  }

  private func show(
    _ found: [(ImportedSidebarProfile, BrowserImportBatch)], in model: ImportGateModel
  ) {
    model.source = .chrome
    model.show(
      ImportedSidebar(profiles: found.map(\.0), notes: .init(), openTabNotes: .init()),
      libraries: Dictionary(uniqueKeysWithValues: found.map { ($0.0.id, $0.1) }))
  }

  private func profile(_ id: String, tabs: Bool = true) -> (
    ImportedSidebarProfile, BrowserImportBatch
  ) {
    let group = BrowserFolder(name: "Holiday")
    let page = { (host: String, folder: UUID?) in
      BrowserTab(url: URL(string: "https://\(host).example/")!, isPinned: true, folderID: folder)
    }
    let space = ImportedSpace(
      source: .chrome, id: id, name: id, symbol: nil, color: nil, folders: tabs ? [group] : [],
      pinnedTabs: tabs
        ? [page("mail", nil), page("hotel", group.id), page("train", group.id)] : [],
      openTabs: [])
    let items = [("News", "a"), ("Recipes", "b"), ("News", "c")].map { folder, host in
      BrowserImportItem(
        source: .chrome, title: host, address: "https://\(host).example/", folder: folder)
    }
    let history = ["x", "y"].map {
      BrowserImportItem(
        kind: .history, source: .chrome, title: $0, address: "https://\($0).example/")
    }
    return (
      ImportedSidebarProfile(id: id, name: nil, favorites: [], spaces: [space]),
      BrowserImportBatch(source: .chrome, items: items + history)
    )
  }

  private func counts(tabs: Int, groups: Int, bookmarks: Int) -> ImportGateCounts {
    ImportGateCounts(
      spaces: 1, tabs: tabs, groups: groups, bookmarks: bookmarks, hasHistory: true,
      areProfiles: true)
  }

  private func settle(_ model: ImportGateModel) async {
    while model.isDelivering { await Task.yield() }
  }

  /// With SHAAR_GATE_CAPTURE the pictures stay in that folder.
  private func draw(
    _ model: ImportGateModel, _ name: String, _ size: CGSize, _ language: BrowserLanguage
  ) throws {
    let capture = ProcessInfo.processInfo.environment["SHAAR_GATE_CAPTURE"]
    let folder = capture.map { URL(filePath: $0) } ?? FileManager.default.temporaryDirectory
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appending(
      path: "chrome-\(name)-\(Int(size.width))-\(language.localeIdentifier).png")
    defer { if capture == nil { try? FileManager.default.removeItem(at: file) } }
    let page = CGRect(x: 208, y: 40, width: size.width - 216, height: size.height - 48)
    let view = ImportGateView(model: model, pageFrame: page, onClose: {})
      .environment(\.gateText, ImportGateText(language: language))
      .environment(\.layoutDirection, language.isRightToLeft ? .rightToLeft : .leftToRight)
      .frame(width: size.width, height: size.height)
    let picture = try VisualCapture.renderOffscreen(view, size: size, appearance: .aqua, to: file)
    #expect(picture.size == size)
  }

  private func readable(_ value: String) -> String {
    value.replacingOccurrences(of: "\u{2068}", with: "")
      .replacingOccurrences(of: "\u{2069}", with: "")
  }
}
