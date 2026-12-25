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
    failure: ImportGateModel.Failure? = nil
  ) -> String {
    switch step {
    case .found where failure == .importing: string("The import did not work.")
    case .found where failure == .undoing: string("Not everything was undone.")
    case .start, .reading: string("Which browser are you coming from?")
    case .found: newSpaces.map(newTitle) ?? string("You have reached the gate.")
    case .choosing: front
    case .walking, .arrived: string("Welcome to Shaar.")
    case .missing(.notFound): format("No %@ data on this Mac.", source.title)
    case .missing(.unreadable): string("Shaar cannot read this file.")
    }
  }

  private func newTitle(_ count: Int) -> String {
    count == 0 ? string("Everything is already in Shaar.") : plural("%d Spaces are new.", count)
  }

  // MARK: - Sentences

  func found(_ counts: ImportGateCounts, from source: BrowserImportSource) -> String {
    guard counts.spaces > 0 else {
      return string(
        "Everything is left out right now. Click Choose Items to add something again.")
    }
    let rest = list([
      counts.tabs > 0 ? plural("%d pinned tab", counts.tabs) : nil,
      counts.favorites > 0 ? plural("%d Favorite", counts.favorites) : nil,
    ])
    let spaces = plural("%d Space", counts.spaces)
    let things = rest.isEmpty ? spaces : format("%@ with %@", spaces, rest)
    return format("Shaar will copy %@ from %@.", things, source.title)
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
    format("Imported: %@", plural("%d Space", receipt.spaces.count))
  }

  func arrived(_ receipt: SidebarImportReceipt) -> String {
    let tabs = receipt.spaces.reduce(0) { $0 + $1.tabs.count }
    let things = list([
      receipt.spaces.count > 1 ? plural("%d Space", receipt.spaces.count) : nil,
      tabs > 0 ? plural("%d pinned tab", tabs) : nil,
      receipt.favorites.isEmpty ? nil : plural("%d Favorite", receipt.favorites.count),
    ])
    guard !things.isEmpty else { return string("Your websites will ask you to sign in again.") }
    return format("Now in Shaar: %@. Your websites will ask you to sign in again.", things)
  }

  func missing(_ source: BrowserImportSource) -> String {
    format(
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
    counts.spaces == 0 ? string("Import") : plural("Import %d Spaces", counts.spaces)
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
    guard !place.isChosen else { return nil }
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

  private func plural(_ key: String, _ count: Int) -> String {
    BrowserLocalization.plural(key, count: count, table: "Panels", language: language)
  }

  private func format(_ key: String, _ values: String...) -> String {
    BrowserLocalization.format(
      key, table: "Panels", language: language, arguments: values.map { .string($0) })
  }
}
