// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import SwiftUI

extension EnvironmentValues {
  /// The words of the gate, in the language of the app.
  @Entry var gateText = ImportGateText()
}

/// The words beside the gate, for each step.
struct ImportGateText {
  var language = BrowserLanguage.currentLaunchLanguage

  // MARK: - Titles

  /// `newSpaces` is nil for the first import. `front` is the Space that shows in the gate.
  func title(
    _ step: ImportGateModel.Step, source: BrowserImportSource, newSpaces: Int?, front: String,
    failure: ImportGateModel.Failure? = nil, areProfiles: Bool = false
  ) -> String {
    switch step {
    case .found where failure == .importing: string("The import did not work.")
    case .found where failure == .undoing: string("Not everything was undone.")
    case .start, .reading: string("Which browser are you coming from?")
    case .found:
      newSpaces.map { newTitle($0, areProfiles: areProfiles) }
        ?? string("You have reached the gate.")
    case .choosing: front
    case .walking, .arrived: string("Welcome to Shaar.")
    case .missing(.notFound): format("No %@ data on this Mac.", source.title)
    case .missing(.unreadable): string("Shaar cannot read this file.")
    case .refused: string("Shaar needs your permission.")
    }
  }

  private func newTitle(_ count: Int, areProfiles: Bool) -> String {
    guard count > 0 else {
      return string(
        areProfiles ? "These profiles are already in Shaar." : "Everything is already in Shaar.")
    }
    return plural(areProfiles ? "%d profiles are new." : "%d Spaces are new.", count)
  }

  // MARK: - Sentences

  func found(_ counts: ImportGateCounts, from source: BrowserImportSource) -> String {
    guard !counts.isEmpty else {
      return string(
        "Everything is left out right now. Click Choose Items to add something again.")
    }
    let rest = things(counts)
    // One profile alone needs no number: its contents say what comes.
    let owner = counts.areProfiles ? "%d profile" : "%d Space"
    let isCounted = !counts.areProfiles || counts.spaces > 1
    let spaces = plural(owner, counts.spaces)
    let things = !isCounted ? rest : rest.isEmpty ? spaces : format("%@ with %@", spaces, rest)
    return format("Shaar will copy %@ from %@.", things, source.title)
  }

  private func things(_ counts: ImportGateCounts) -> String {
    list([
      counts.bookmarks > 0 ? plural("%d bookmark", counts.bookmarks) : nil,
      counts.hasHistory ? string("your history") : nil,
      counts.tabs > 0 ? plural("%d pinned tab", counts.tabs) : nil,
      counts.groups > 0 ? plural("%d tab group", counts.groups) : nil,
      counts.favorites > 0 ? plural("%d Favorite", counts.favorites) : nil,
    ])
  }

  func added(_ names: [String], in source: BrowserImportSource) -> String {
    switch names.count {
    case 0: format("Nothing was added in %@ after your last import.", source.title)
    case 1:
      format(
        "%@ was added in %@ after your last import. Everything else is already in Shaar.",
        names[0], source.title)
    default:
      format(
        "They were added in %@ after your last import. Everything else is already in Shaar.",
        source.title)
    }
  }

  /// For VoiceOver, while the walk shows it.
  func imported(_ receipt: SidebarImportReceipt) -> String {
    format("Imported: %@", receipt.spaces.map(\.name).joined(separator: ", "))
  }

  func arrived(
    _ receipt: SidebarImportReceipt, delivery: ImportGateDelivery?, areProfiles: Bool
  ) -> String {
    // The tabs of a group come with the group.
    let tabs = receipt.spaces.flatMap(\.tabs).filter { !areProfiles || $0.folderID == nil }.count
    let bookmarks = delivery?.bookmarks ?? 0
    let groups = receipt.spaces.reduce(0) { $0 + $1.folders.count }
    let spaces = receipt.spaces.count
    let things = list([
      spaces > 1 ? plural(areProfiles ? "%d profile" : "%d Space", spaces) : nil,
      bookmarks > 0 ? plural("%d bookmark", bookmarks) : nil,
      (delivery?.historyPages ?? 0) > 0 ? string("your history") : nil,
      tabs > 0 ? plural("%d pinned tab", tabs) : nil,
      areProfiles && groups > 0 ? plural("%d tab group", groups) : nil,
      receipt.favorites.isEmpty ? nil : plural("%d Favorite", receipt.favorites.count),
    ])
    if areProfiles, receipt.isEmpty {
      return things.isEmpty
        ? string("Your Space and tabs are unchanged.") : format("Now in Shaar: %@", things)
    }
    guard !things.isEmpty else { return string("Your websites will ask you to sign in again.") }
    return format("Now in Shaar: %@. Your websites will ask you to sign in again.", things)
  }

  /// What did not arrive, with what did, or nil when all of it is here.
  func failed(_ delivery: ImportGateDelivery) -> String? {
    switch (delivery.failed.contains(.bookmarks), delivery.failed.contains(.history)) {
    case (true, true):
      string("Your bookmarks and history could not be added. Your tabs are here.")
    case (true, false):
      string(
        delivery.bookmarks > 0
          ? "Some bookmarks could not be added. Everything else is here."
          : "Your bookmarks could not be added. Everything else is here.")
    case (false, true):
      string(
        delivery.historyPages > 0
          ? "Some of your history could not be added. Everything else is here."
          : "Your history could not be added. Everything else is here.")
    case (false, false): nil
    }
  }

  func withoutRoom(_ delivery: ImportGateDelivery, from source: BrowserImportSource) -> String? {
    guard delivery.bookmarksWithoutRoom > 0 else { return nil }
    return plural(
      "There was no room for %d bookmarks. They are still in %@.", delivery.bookmarksWithoutRoom,
      source.title)
  }

  func refused(_ source: BrowserImportSource) -> String {
    format(
      "macOS protects the data of %@. In System Settings, open Privacy & Security, then Files & Folders, and allow Shaar.",
      source.title)
  }

  func missing(_ source: BrowserImportSource) -> String {
    guard source == .arc else {
      return format(
        "Is %@ on another Mac? Export the bookmarks there to a file, bring it to this Mac and choose it here.",
        source.title)
    }
    return format(
      "Is %@ on another Mac? Bring its file StorableSidebar.json or its Export Data list to this Mac, and choose it here.",
      source.title)
  }

  func nothingChanges(in source: BrowserImportSource) -> String {
    format("Nothing changes in %@, and nothing you have in Shaar is replaced.", source.title)
  }

  func roomForFavorites(_ receipt: SidebarImportReceipt) -> String? {
    guard receipt.favoritesAsTabs > 0 else { return nil }
    return plural(
      "%d Favorites had no room. They are in the folder Favorites.", receipt.favoritesAsTabs)
  }

  func leftOut(_ notes: ImportedSidebar.Notes) -> String? {
    let things = list([
      notes.refusedAddresses > 0
        ? plural("%d addresses that are not websites", notes.refusedAddresses) : nil,
      notes.unknownEntries > 0 ? plural("%d unknown items", notes.unknownEntries) : nil,
      notes.entriesOverLimit > 0
        ? plural("%d items over the limit", notes.entriesOverLimit) : nil,
    ])
    return things.isEmpty ? nil : format("Cannot be copied: %@.", things)
  }

  // MARK: - Buttons and rows

  func importButton(_ counts: ImportGateCounts) -> String {
    if counts.spaces == 0 || counts.areProfiles && counts.spaces == 1 { return string("Import") }
    return plural(counts.areProfiles ? "Import %d Profiles" : "Import %d Spaces", counts.spaces)
  }

  /// What a browser brings, for its row in the first step.
  func brings(_ source: BrowserImportSource, isAbsent: Bool) -> String {
    if isAbsent { return string("Not on this Mac. Use a file…") }
    return string(source == .arc ? "Spaces, folders and tabs" : "Bookmarks, history and tabs")
  }

  func locksTabs(_ source: BrowserImportSource) -> String {
    format(
      "%@ locks its tabs, so Shaar cannot copy them. Bookmarks and history are copied.",
      source.title)
  }

  func profileFolderWorks(_ source: BrowserImportSource) -> String {
    format(
      "The folder of a profile in %@ works too. It also has history and tabs.", source.title)
  }

  func bookmarks(_ count: Int) -> String { plural("%d bookmark", count) }
  func historyPages(_ count: Int) -> String { plural("%d pages of history", count) }

  func number(_ value: Int) -> String {
    value.formatted(.number.locale(PanelsL10n.formattingLocale(for: language)))
  }

  private func afterUndo(_ history: ImportGateModel.KeptHistory) -> String? {
    switch history {
    case .none: nil
    case .all: string("Bookmarks and tabs are removed. The imported history stays.")
    case .inOldProfiles:
      string(
        "Bookmarks and tabs are removed. The imported history stays in the profiles that you had before."
      )
    }
  }

  /// Before Undo: what goes, and what stays.
  func undoQuestion(
    kept history: ImportGateModel.KeptHistory, wasUsed: Bool, libraryOnly: Bool = false
  ) -> String {
    if libraryOnly {
      return string("Any bookmarks added by this import are removed. History already added stays.")
    }
    return [
      wasUsed
        ? string(
          "You used what was imported since. Undo removes the imported Spaces and Favorites with everything in them now."
        ) : nil,
      afterUndo(history),
    ].compactMap(\.self).joined(separator: " ")
  }

  func openTabs(_ count: Int) -> String { plural("Also import %d open tabs", count) }

  func target(_ target: SidebarImportPart.Target, among profiles: [BrowserProfile]) -> String {
    switch target {
    case .existing(let id): profiles.first { $0.id == id }?.name ?? ""
    case .new(let name): format("New profile: %@", name)
    }
  }

  /// Why a Space does not come along, or nil when it does.
  func status(_ place: ImportGateModel.Place) -> String? {
    guard !place.includesItems else { return nil }
    return string(place.isKnown ? "In Shaar" : "Left out")
  }

  func fold(_ name: String, isOpen: Bool) -> String {
    format(isOpen ? "Close %@" : "Open %@", name)
  }

  func string(_ key: String) -> String { PanelsL10n.string(key, language: language) }

  // MARK: - Help

  /// "A, B and C". In Hebrew the word for "and" is part of the next word, with a line before a
  /// digit or a Latin letter.
  func list(_ parts: [String?]) -> String {
    let parts = parts.compactMap(\.self)
    guard parts.count > 1, let last = parts.last else { return parts.first ?? "" }
    let first = parts.dropLast().joined(separator: ", ")
    let needsLine =
      language.isRightToLeft && last.unicodeScalars.first { $0 != "\u{2068}" }?.isASCII == true
    return format("%@ and %@", first, needsLine ? "־" + last : last)
  }

  private func plural(_ key: String, _ count: Int, _ values: String...) -> String {
    BrowserLocalization.plural(
      key, count: count, table: "Panels", language: language,
      arguments: values.map { .string($0) })
  }

  private func format(_ key: String, _ values: String...) -> String {
    BrowserLocalization.format(
      key, table: "Panels", language: language, arguments: values.map { .string($0) })
  }
}
