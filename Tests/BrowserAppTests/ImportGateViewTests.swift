// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI
import Testing

@testable import ArcusisBrowser
@testable import BrowserCore

@MainActor
struct ImportGateViewTests {
  private let english = ImportGateText(language: .english)
  private let hebrew = ImportGateText(language: .hebrew)

  @Test func theSentencesOfTheFirstImport() {
    let counts = ImportGateCounts(spaces: 6, tabs: 132, favorites: 9)
    #expect(
      readable(english.found(counts, from: .arc))
        == "Shaar will copy 6 Spaces with 132 pinned tabs and 9 Favorites from Arc.")
    #expect(
      readable(hebrew.found(counts, from: .arc))
        == "שער יעתיק 6 מרחבים עם 132 לשוניות נעוצות ו־9 מועדפים מ־Arc.")
    #expect(
      readable(english.found(ImportGateCounts(spaces: 1), from: .arc))
        == "Shaar will copy 1 Space from Arc.")
    #expect(
      english.found(ImportGateCounts(), from: .arc)
        == "Everything is left out right now. Click Choose Items to add something again.")
    #expect(english.importButton(counts) == "Import 6 Spaces")
    #expect(english.importButton(ImportGateCounts(spaces: 1)) == "Import 1 Space")
    #expect(english.importButton(ImportGateCounts()) == "Import")
    #expect(hebrew.openTabs(2) == "גם שתי לשוניות פתוחות")
  }

  @Test func theTitleOfEachStep() {
    let title = { (step: ImportGateModel.Step, new: Int?) in
      readable(english.title(step, source: .arc, newSpaces: new, front: "Home"))
    }
    #expect(title(.start, nil) == "Which browser are you coming from?")
    #expect(title(.reading, nil) == title(.start, nil))
    #expect(title(.found, nil) == "You have reached the gate.")
    #expect(title(.found, 0) == "Everything is already in Shaar.")
    #expect(title(.found, 1) == "One Space is new.")
    #expect(title(.found, 3) == "3 Spaces are new.")
    #expect(title(.choosing, nil) == "Home")
    for (failure, words) in [
      (ImportGateModel.Failure.importing, "The import did not work."),
      (.undoing, "Not everything was undone."),
    ] {
      let said = english.title(
        .found, source: .arc, newSpaces: 2, front: "Home", failure: failure)
      #expect(said == words)
    }
    #expect(title(.missing(.notFound), nil) == "No Arc data on this Mac.")
    #expect(title(.missing(.unreadable), nil) == "Shaar cannot read this file.")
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

  @Test func theWelcomeSaysWhatArrived() throws {
    let model = try ImportGateExample.model()
    model.show(ImportGateExample.sidebar)
    model.bringOver()
    guard case .arrived(let receipt) = model.step else {
      Issue.record("The import did not end")
      return
    }
    #expect(
      readable(english.arrived(receipt, delivery: nil, areProfiles: false))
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

  @Test func wordsAndGateHaveTheirOwnRoom() {
    for size in [
      CGSize(width: 760, height: 520), CGSize(width: 1118, height: 760),
      CGSize(width: 1200, height: 760), CGSize(width: 1512, height: 900),
      CGSize(width: 2560, height: 1300), CGSize(width: 900, height: 1300),
    ] {
      let layout = GateLayout(size: size)
      let words = ImportGateColumn.Measures(layout)
      let gate = layout.axis - (GateShape.rimRadius + 30) * layout.unit
      #expect(words.leading + words.width <= gate + 8, "The words reach the gate at \(size)")
      #expect(words.top >= 80)
    }
  }

  @Test(
    arguments: [CGSize(width: 1200, height: 760), CGSize(width: 760, height: 520)],
    [BrowserLanguage.english, .hebrew])
  func everyStepIsDrawn(_ size: CGSize, _ language: BrowserLanguage) throws {
    let draw = { (model, name, size, appearance) in
      try self.draw(model, name, size, appearance: appearance, language: language)
    }
    let model = try ImportGateExample.model()
    try draw(model, "start", size, .aqua)
    model.show(ImportGateExample.sidebar)
    let found = try draw(model, "found", size, .aqua)
    #expect(found.size == size)
    try draw(model, "found-night", size, .darkAqua)
    model.startChoosing()
    if let tab = model.front?.preview.tabs.first { model.toggleEntry(tab.id) }
    try draw(model, "choosing", size, .aqua)
    try draw(model, "choosing-night", size, .darkAqua)
    model.endChoosing()
    let target = model.frontTarget
    model.frontTarget = .existing(UUID())
    model.bringOver()
    #expect(model.failure == .importing)
    try draw(model, "failed", size, .aqua)
    model.frontTarget = target
    model.bringOver()
    try draw(model, "arrived", size, .aqua)
    let again = ImportGateModel(
      actions: model.actions, frontProfileID: model.profiles[0].id, usualPlace: { _ in nil })
    again.show(ImportGateExample.sidebar)
    try draw(again, "again", size, .aqua)
  }

  @Test func theStepWithoutDataIsDrawn() async throws {
    let model = try ImportGateExample.model()
    await model.readChosen(URL(filePath: "/nowhere/\(UUID().uuidString)"))
    #expect(model.step == .missing(.unreadable))
    try draw(model, "missing", CGSize(width: 1200, height: 760))
  }

  @Test func theStoreOpensAndClosesTheGate() throws {
    let store = BrowserStore()
    store.openImportGate()
    #expect(store.importGate == nil)
    store.importGateActions = try ImportGateExample.model().actions
    store.openImportGate()
    let gate = store.importGate
    #expect(gate?.sources == [.arc] && store.importGateSources == [.arc])
    store.openImportGate()
    #expect(store.importGate === gate)
    store.closeImportGate()
    #expect(store.importGate == nil)
    let library = LibraryImport(library: store.library) { _ in }
    store.importGateActions?.makeLibrary = { EngineImportGateLibrary(library) }
    store.openImportGate()
    #expect(Set(store.importGate?.sources ?? []) == [.arc, .chrome, .firefox, .edge])
  }

  @Test func theGateLeavesNothingBehind() throws {
    let store = BrowserStore()
    store.importGateActions = try ImportGateExample.model().actions
    store.openImportGate()
    weak var model = store.importGate
    weak var pictures: GatePictures?
    try autoreleasepool {
      let kept = GatePictures()
      pictures = kept
      let gate = try #require(store.importGate)
      let stage = ImportGateStage(
        model: gate, pictures: kept, layout: GateLayout(size: CGSize(width: 760, height: 520)),
        page: .zero, frames: ImportGateFrames(), motion: GateMotion())
      let png = try VisualCapture.pngOffscreen(stage, size: NSSize(width: 760, height: 520))
      #expect(!png.isEmpty)
    }
    store.closeImportGate()
    #expect(model == nil && pictures == nil)
  }

  // MARK: - Help

  /// With SHAAR_GATE_CAPTURE the pictures stay in that folder.
  @discardableResult private func draw(
    _ model: ImportGateModel, _ name: String, _ size: CGSize,
    appearance: NSAppearance.Name = .aqua, language: BrowserLanguage = .english
  ) throws -> NSBitmapImageRep {
    let capture = ProcessInfo.processInfo.environment["SHAAR_GATE_CAPTURE"]
    let folder = capture.map { URL(filePath: $0) } ?? FileManager.default.temporaryDirectory
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appending(
      path: "import-\(name)-\(Int(size.width))-\(language.localeIdentifier).png")
    defer { if capture == nil { try? FileManager.default.removeItem(at: file) } }
    let page = CGRect(x: 208, y: 40, width: size.width - 216, height: size.height - 48)
    let view = ImportGateView(model: model, pageFrame: page, onClose: {})
      .environment(\.colorScheme, appearance == .aqua ? .light : .dark)
      .environment(\.gateText, ImportGateText(language: language))
      .environment(\.layoutDirection, language.isRightToLeft ? .rightToLeft : .leftToRight)
      .frame(width: size.width, height: size.height)
    return try VisualCapture.renderOffscreen(view, size: size, appearance: appearance, to: file)
  }

  private func readable(_ value: String) -> String {
    value.replacingOccurrences(of: "\u{2068}", with: "")
      .replacingOccurrences(of: "\u{2069}", with: "")
  }
}
