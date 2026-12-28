// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI
import Testing

@testable import ArcusisBrowser
@testable import BrowserCore

@MainActor
struct BrowserImportViewTests {
  private let english = BrowserImportText(language: .english)
  private let hebrew = BrowserImportText(language: .hebrew)

  // MARK: - Words

  /// The name of the browser is always the one that was chosen.
  @Test(arguments: BrowserImportSource.offered)
  func everyStepNamesTheChosenBrowser(_ source: BrowserImportSource) {
    let steps: [BrowserImportModel.Step] = [
      .permission, .reading, .found, .missing(.notFound),
    ]
    for step in steps {
      for text in [english, hebrew] {
        #expect(readable(text.title(step, source: source)).contains(source.title))
      }
    }
  }

  @Test func theTitleOfEachStep() {
    let title = { (step: BrowserImportModel.Step, new: Int?) in
      readable(english.title(step, source: .arc, newPlaces: new))
    }
    #expect(title(.start, nil) == "Import from another browser")
    #expect(title(.found, nil) == "Ready to import from Arc")
    #expect(title(.found, 0) == "Everything is already in Shaar.")
    #expect(title(.found, 1) == "One Space is new.")
    #expect(title(.found, 3) == "3 Spaces are new.")
    #expect(
      english.title(.found, source: .chrome, newPlaces: 1, areProfiles: true)
        == "One profile is new.")
    #expect(title(.arrived(SidebarImportReceipt()), nil) == "Import complete")
    #expect(title(.missing(.notFound), nil) == "No Arc data on this Mac.")
    #expect(title(.missing(.unreadable), nil) == "Shaar cannot read this file.")
    #expect(title(.refused(isLastWay: true), nil) == "Shaar needs your permission.")
    #expect(
      english.title(.found, source: .arc, failure: .importing) == "The import did not work.")
    #expect(
      english.title(.found, source: .arc, failure: .undoing) == "Not everything was undone.")
  }

  @Test func theSentencesOfTheFirstImport() {
    let counts = BrowserImportCounts(spaces: 6, tabs: 132, favorites: 9)
    #expect(
      readable(english.found(counts, from: .arc))
        == "Shaar will copy 6 Spaces with 132 pinned tabs and 9 Favorites from Arc.")
    #expect(
      readable(hebrew.found(counts, from: .arc))
        == "שער יעתיק 6 מרחבים עם 132 לשוניות נעוצות ו־9 מועדפים מ־Arc.")
    #expect(
      readable(english.found(BrowserImportCounts(spaces: 1), from: .arc))
        == "Shaar will copy 1 Space from Arc.")
    #expect(english.importButton(counts) == "Import 6 Spaces")
    #expect(english.importButton(BrowserImportCounts(spaces: 1)) == "Import 1 Space")
    #expect(english.importButton(BrowserImportCounts()) == "Import")
    #expect(english.amount(1, of: .openTabs) == "1 open tab")
    #expect(english.amount(12, of: .openTabs) == "12 open tabs")
    #expect(hebrew.amount(2, of: .openTabs) == "שתי לשוניות פתוחות")
    #expect(hebrew.amount(12, of: .openTabs) == "12 לשוניות פתוחות")
  }

  @Test func theSentencesOfASecondImport() {
    #expect(
      readable(english.added([], in: .arc)) == "Nothing was added in Arc after your last import.")
    #expect(
      readable(english.added(["Garden"], in: .arc)).hasPrefix("Garden was added in Arc after"))
    #expect(readable(english.added(["A", "B"], in: .arc)).hasPrefix("They were added in Arc"))
  }

  @Test func whatCannotComeAlongIsNamed() {
    var notes = ImportedSidebar.Notes()
    #expect(english.leftOut(notes) == nil)
    notes.refusedAddresses = 3
    notes.unknownEntries = 1
    notes.entriesOverLimit = 2
    #expect(
      readable(english.leftOut(notes) ?? "")
        == "Cannot be copied: 3 addresses that are not websites, 1 unknown item and 2 items over the limit."
    )
    #expect(readable(hebrew.list(["אחד", "Arc"])) == "אחד ו־Arc")
    #expect(readable(hebrew.list(["אחד", "שניים"])) == "אחד ושניים")
    #expect(english.list([nil]).isEmpty && english.list(["A", nil]) == "A")
  }

  @Test func aPartialReadIsSaidInBothLanguages() {
    #expect(
      english.warning(.historyUnavailable)
        == "History could not be read, so only bookmarks will be imported.")
    #expect(
      hebrew.warning(.historyUnavailable)
        == "לא ניתן לקרוא את ההיסטוריה, ולכן ייובאו רק סימניות.")
    #expect(hebrew.warning(.historyTruncated).hasPrefix("ההיסטוריה ארוכה"))
    #expect(
      hebrew.warning(.accountBookmarksUnavailable)
        == "לא ניתן לקרוא את הסימניות של החשבון בדפדפן האחר.")
  }

  @Test func theEndSaysWhatArrived() throws {
    let model = try BrowserImportExample.model()
    model.show(BrowserImportExample.arc)
    model.bringOver()
    guard case .arrived(let receipt) = model.step else {
      Issue.record("The import did not end")
      return
    }
    #expect(
      readable(english.sentence(for: model))
        == "Now in Shaar: 2 Spaces, 8 pinned tabs and 2 Favorites. Your websites will ask you to sign in again."
    )
    #expect(english.roomForFavorites(receipt) == nil)
    #expect(
      english.arrived(SidebarImportReceipt(), delivery: nil, areProfiles: false)
        == "Your websites will ask you to sign in again.")
    let target = SidebarImportPart.Target.existing(model.profiles[0].id)
    #expect(english.target(target, among: model.profiles) == "Personal")
    #expect(english.target(target, among: []).isEmpty)
    #expect(readable(english.target(.new(name: "Studio"), among: [])) == "New profile: Studio")
  }

  @Test func aLibraryOnlyImportNamesWhatArrivedWithoutASignInWarning() {
    func summary(_ delivery: BrowserImportDelivery) -> String {
      readable(english.arrived(SidebarImportReceipt(), delivery: delivery, areProfiles: true))
    }
    #expect(summary(.init(bookmarks: 4)) == "Now in Shaar: 4 bookmarks")
    #expect(summary(.init(historyPages: 5001)) == "Now in Shaar: your history")
  }

  @Test func everyKindOfFailureHasItsWords() {
    let said = { (delivery: BrowserImportDelivery) in english.failed(delivery) ?? "" }
    #expect(said(BrowserImportDelivery()).isEmpty)
    #expect(
      said(BrowserImportDelivery(failed: [.bookmarks, .history])).hasSuffix("tabs are here."))
    #expect(said(BrowserImportDelivery(bookmarks: 1, failed: [.bookmarks])).hasPrefix("Some bookm"))
    #expect(said(BrowserImportDelivery(failed: [.history])).hasPrefix("Your history"))
    #expect(
      said(BrowserImportDelivery(historyPages: 1, failed: [.history])).hasPrefix("Some of your"))
    let room = { (text: BrowserImportText, count: Int) in
      readable(
        text.withoutRoom(BrowserImportDelivery(bookmarksWithoutRoom: count), from: .chrome) ?? "")
    }
    #expect(room(english, 0).isEmpty)
    #expect(room(english, 300) == "There was no room for 300 bookmarks. They are still in Chrome.")
    #expect(room(english, 1) == "There was no room for 1 bookmark. It is still in Chrome.")
    #expect(room(hebrew, 2) == "לא היה מקום לשתי סימניות. הן עדיין ב־Chrome.")
  }

  /// Both buttons of the question began with the same Hebrew word (#4414).
  @Test func theTwoAnswersToUndoAreNotAlike() {
    let undo = hebrew.string("Undo Import")
    let keep = hebrew.string("Keep Imported Data")
    #expect(undo == "ביטול הייבוא" && keep == "להשאיר את מה שיובא")
    #expect(undo.split(separator: " ").first != keep.split(separator: " ").first)
  }

  /// Safari exports its data itself, which needs less than access to the whole disk.
  @Test func safariLeadsToItsOwnExport() {
    #expect(english.refused(.safari) == english.missing(.safari))
    #expect(english.missing(.safari).contains("Export Browsing Data"))
    #expect(english.profileFolderWorks(.safari) == nil && english.profileFolderWorks(.arc) == nil)
    #expect(english.profileFolderWorks(.brave) != nil)
    #expect(english.brings(.safari, isAbsent: false) == "Bookmarks and history")
    #expect(english.brings(.arc, isAbsent: false) == "Spaces, folders and tabs")
    #expect(english.brings(.chrome, isAbsent: true) == "Not on this Mac. Use a file…")
  }

  /// A Latin word at the start would turn the whole sentence around, with its full stop.
  @Test func hebrewSentencesRunFromTheRight() async throws {
    #expect(hebrew.refused(.arc).hasPrefix("\u{200F}macOS"))
    #expect(hebrew.missing(.arc).hasPrefix("\u{2068}Arc\u{2069}"))
    #expect(hebrew.locksTabs(.edge).hasPrefix("\u{2068}Edge\u{2069}"))
    let model = try BrowserImportExample.model()
    await model.choose(.safari)
    #expect(hebrew.sentence(for: model).hasPrefix("\u{200F}macOS"))
  }

  // MARK: - The store

  @Test func theStoreShowsOneImportAtATime() throws {
    let store = BrowserStore()
    store.showBrowserImport()
    #expect(store.sheet == nil, "Without a host there is nothing to import into")
    store.importActions = try BrowserImportExample.model().actions
    #expect(store.makeBrowserImport()?.sources == [.arc], "Bookmarks would have nowhere to go")
    let library = LibraryImport(library: store.library) { _ in }
    store.importActions?.makeLibrary = { EngineBrowserImportLibrary(library) }

    store.showLibrary(.bookmarks)
    store.showBrowserImport()
    guard case .browserImport(let model) = store.sheet else {
      Issue.record("The Library did not make room for the import")
      return
    }
    #expect(Set(model.sources) == Set(BrowserImportSource.allCases) && !model.isClosed)
    store.showBrowserImport()
    guard case .browserImport(let same) = store.sheet else { return }
    #expect(same === model)
    store.sheet = nil
    #expect(model.isClosed, "What fails from now on is told in the window")
  }

  // MARK: - Pictures

  @Test(arguments: [BrowserLanguage.english, .hebrew], [NSAppearance.Name.aqua, .darkAqua])
  func everyStepIsDrawn(_ language: BrowserLanguage, _ appearance: NSAppearance.Name) async throws {
    let folder = try TemporaryFolder(permissions: 0)
    defer { folder.remove() }
    let pictures = ImportPictures(language: language, appearance: appearance)
    let delivery = BrowserImportDelivery(
      bookmarks: 3, historyPages: 2, bookmarksWithoutRoom: 300, failed: [.bookmarks])

    let model = try BrowserImportExample.model(library: FakeImportLibrary([delivery]))
    try pictures.draw(model, "browsers")
    await model.choose(.safari)
    try pictures.draw(model, "permission")
    model.show(BrowserImportExample.profiles(["Ada", "Studio"], withoutTabs: ["Studio"]))
    try pictures.draw(model, "found")
    model.bringOver()
    try pictures.draw(model, "delivering")
    while model.isDelivering { await Task.yield() }
    try pictures.draw(model, "arrived")

    let arc = try BrowserImportExample.model(usualPlace: folder.url)
    await arc.choose(.arc)
    try pictures.draw(arc, "refused")
    await arc.readChosen(URL(filePath: "/nowhere/\(UUID().uuidString)"))
    try pictures.draw(arc, "missing")
    arc.show(BrowserImportExample.arc)
    try pictures.draw(arc, "found-arc")
    try pictures.draw(
      BrowserImportItemList(model: arc, place: arc.places[0]), "items",
      size: CGSize(width: 340, height: 360))
  }
}

/// With SHAAR_IMPORT_CAPTURE the pictures stay in that folder.
@MainActor
private struct ImportPictures {
  let language: BrowserLanguage
  let appearance: NSAppearance.Name

  func draw(_ model: BrowserImportModel, _ name: String) throws {
    try draw(BrowserImportSheet(model: model, close: {}), name, size: BrowserImportSheet.size)
  }

  func draw(_ view: some View, _ name: String, size: CGSize) throws {
    let capture = ProcessInfo.processInfo.environment["SHAAR_IMPORT_CAPTURE"]
    let folder = capture.map { URL(filePath: $0) } ?? FileManager.default.temporaryDirectory
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let look = appearance == .aqua ? "light" : "dark"
    let file = folder.appending(
      path: "import-\(name)-\(language.localeIdentifier)-\(look).png")
    defer { if capture == nil { try? FileManager.default.removeItem(at: file) } }
    let picture = try VisualCapture.renderOffscreen(
      view.environment(\.importText, BrowserImportText(language: language))
        .environment(\.locale, Locale(identifier: language.localeIdentifier))
        .environment(\.layoutDirection, language.isRightToLeft ? .rightToLeft : .leftToRight)
        .background(Color(nsColor: .windowBackgroundColor)),
      size: size, appearance: appearance, to: file)
    #expect(picture.size == size)
  }
}
