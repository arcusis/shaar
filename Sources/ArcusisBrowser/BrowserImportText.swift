// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import SwiftUI

extension EnvironmentValues {
  /// The words of the import, in the language of the app.
  @Entry var importText = BrowserImportText()
}

/// Every word that the import says, on the screen and to VoiceOver.
struct BrowserImportText {
  var language = BrowserLanguage.currentLaunchLanguage

  // MARK: - Titles

  /// `newPlaces` is nil for the first import.
  func title(
    _ step: BrowserImportModel.Step, source: BrowserImportSource, newPlaces: Int? = nil,
    failure: BrowserImportModel.Failure? = nil, areProfiles: Bool = false
  ) -> String {
    switch step {
    case .found where failure == .importing: string("The import did not work.")
    case .found where failure == .undoing: string("Not everything was undone.")
    case .start: string("Import from another browser")
    case .permission: format("Choose the folder of %@", source.title)
    case .reading: format("Reading %@…", source.title)
    case .found:
      newPlaces.map { newTitle($0, areProfiles: areProfiles) }
        ?? format("Ready to import from %@", source.title)
    case .arrived: string("Import complete")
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

  @MainActor func sentence(for model: BrowserImportModel) -> String {
    switch model.step {
    case .start:
      string(
        "Choose one, and Shaar shows you what it can copy. Nothing changes in your old browser.")
    case .permission:
      string(
        "macOS lets Shaar read it only after you choose it. The next window opens in the right place. Click Import there."
      )
    case .reading: ""
    case .found where model.failure == .importing:
      string("Nothing was changed in Shaar. Try again, or go back and choose once more.")
    case .found where model.failure == .undoing:
      string("Some of the import is still in your sidebar. You can delete it there.")
    case .found where model.areProfiles && model.isSecondImport:
      found(model.counts, from: model.source)
    case .found where model.isSecondImport:
      added(model.places.filter { !$0.isKnown }.map(\.preview.name), in: model.source)
    case .found: found(model.counts, from: model.source)
    case .arrived(let receipt):
      arrived(receipt, delivery: model.delivery, areProfiles: model.areProfiles)
    case .missing(.notFound): missing(model.source)
    case .missing(.unreadable): unreadable(model.source)
    case .refused: refused(model.source)
    }
  }

  func found(_ counts: BrowserImportCounts, from source: BrowserImportSource) -> String {
    guard !counts.isEmpty else {
      return string("Nothing is selected. Choose below what to import.")
    }
    let rest = things(counts)
    // One profile alone needs no number: its contents say what comes.
    let owner = counts.areProfiles ? "%d profile" : "%d Space"
    let isCounted = !counts.areProfiles || counts.spaces > 1
    let spaces = plural(owner, counts.spaces)
    let things = !isCounted ? rest : rest.isEmpty ? spaces : format("%@ with %@", spaces, rest)
    return format("Shaar will copy %@ from %@.", things, source.title)
  }

  private func things(_ counts: BrowserImportCounts) -> String {
    list([
      counts.bookmarks > 0 ? plural("%d bookmark", counts.bookmarks) : nil,
      counts.hasHistory ? string("your history") : nil,
      counts.tabs > 0 ? plural("%d pinned tab", counts.tabs) : nil,
      counts.groups > 0 ? plural("%d tab group", counts.groups) : nil,
      counts.openTabs > 0 ? plural("%lld open tab", counts.openTabs) : nil,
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

  func arrived(
    _ receipt: SidebarImportReceipt, delivery: BrowserImportDelivery?, areProfiles: Bool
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
  func failed(_ delivery: BrowserImportDelivery) -> String? {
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

  func withoutRoom(_ delivery: BrowserImportDelivery, from source: BrowserImportSource) -> String? {
    guard delivery.bookmarksWithoutRoom > 0 else { return nil }
    return plural(
      "There was no room for %d bookmarks. They are still in %@.", delivery.bookmarksWithoutRoom,
      source.title)
  }

  /// Safari has an export of its own, which needs less than access to the whole disk.
  func refused(_ source: BrowserImportSource) -> String {
    guard source != .safari else { return missing(.safari) }
    return format(
      "macOS protects the data of %@. In System Settings, open Privacy & Security, then Files & Folders, and allow Shaar.",
      source.title)
  }

  func missing(_ source: BrowserImportSource) -> String {
    switch source {
    case .arc:
      format(
        "Is %@ on another Mac? Bring its file StorableSidebar.json or its Export Data list to this Mac, and choose it here.",
        source.title)
    case .safari:
      string(
        "In Safari, open the File menu and choose Export Browsing Data to File. Then choose the exported bookmarks here."
      )
    case .chrome, .edge, .brave, .firefox:
      format(
        "Is %@ on another Mac? Export the bookmarks there to a file, bring it to this Mac and choose it here.",
        source.title)
    }
  }

  private func unreadable(_ source: BrowserImportSource) -> String {
    guard source != .arc else { return missing(.arc) }
    return string(
      "No bookmarks or history were found there. Choose the folder of a profile or a file with bookmarks."
    )
  }

  /// Chrome and its relatives have a folder for each profile, which holds more than a file.
  func profileFolderWorks(_ source: BrowserImportSource) -> String? {
    guard source != .arc, source != .safari else { return nil }
    return format(
      "The folder of a profile in %@ works too. It also has history and tabs.", source.title)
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

  func warning(_ warning: BrowserImportWarning) -> String {
    switch warning {
    case .historyUnavailable:
      string("History could not be read, so only bookmarks will be imported.")
    case .accountBookmarksUnavailable:
      string("The bookmarks of the account in the other browser could not be read.")
    case .historyTruncated:
      string("History is too long to import in full. Only the most recent visits will be imported.")
    }
  }

  // MARK: - Buttons and rows

  func importButton(_ counts: BrowserImportCounts) -> String {
    if counts.spaces == 0 || counts.areProfiles && counts.spaces == 1 { return string("Import") }
    return plural(counts.areProfiles ? "Import %d Profiles" : "Import %d Spaces", counts.spaces)
  }

  /// What a browser brings, for its row in the first step.
  func brings(_ source: BrowserImportSource, isAbsent: Bool) -> String {
    if isAbsent { return string("Not on this Mac. Use a file…") }
    return switch source {
    case .arc: string("Spaces, folders and tabs")
    case .safari: string("Bookmarks and history")
    case .chrome, .edge, .brave, .firefox: string("Bookmarks, history and tabs")
    }
  }

  func locksTabs(_ source: BrowserImportSource) -> String {
    format(
      "%@ locks its tabs, so Shaar cannot copy them. Bookmarks and history are copied.",
      source.title)
  }

  func amount(_ count: Int, of content: BrowserImportModel.Content) -> String {
    switch content {
    case .bookmarks: plural("%d bookmark", count)
    case .history: plural("%d pages of history", count)
    case .pinnedTabs: plural("%d pinned tab", count)
    case .openTabs: plural("%lld open tab", count)
    }
  }

  func pinnedTabs(_ count: Int) -> String { plural("%d pinned tab", count) }

  private func afterUndo(_ history: BrowserImportModel.KeptHistory) -> String? {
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
    kept history: BrowserImportModel.KeptHistory, wasUsed: Bool, libraryOnly: Bool = false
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

  func target(_ target: SidebarImportPart.Target, among profiles: [BrowserProfile]) -> String {
    switch target {
    case .existing(let id): profiles.first { $0.id == id }?.name ?? ""
    case .new(let name): format("New profile: %@", name)
    }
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
