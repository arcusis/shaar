// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Foundation
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Test func browserImportPreviewSummaryUsesHebrewDualForms() {
  func readable(_ value: String) -> String {
    value.replacingOccurrences(of: "\u{2068}", with: "")
      .replacingOccurrences(of: "\u{2069}", with: "")
  }
  #expect(
    readable(
      BrowserImportPreviewCounts.summary(
        bookmarks: 1, history: 1, profileName: "Work", language: .hebrew))
      == "סימנייה אחת ו־פריט היסטוריה אחד מוכנים לייבוא לפרופיל Work.")
  #expect(
    readable(
      BrowserImportPreviewCounts.summary(
        bookmarks: 2, history: 2, profileName: "Work", language: .hebrew))
      == "שתי סימניות ו־שני פריטי היסטוריה מוכנים לייבוא לפרופיל Work.")
}

@Test func browserImportWarningsExplainPartialHistoryInEachLanguage() {
  #expect(
    BrowserImportWarningCopy.message(.historyUnavailable, language: .english)
      == "History could not be read, so only bookmarks will be imported.")
  #expect(
    BrowserImportWarningCopy.message(.historyTruncated, language: .english)
      == "History is too long to import in full. Only the most recent visits will be imported.")
  #expect(
    BrowserImportWarningCopy.message(.accountBookmarksUnavailable, language: .english)
      == "The bookmarks of the account in the other browser could not be read.")
  #expect(
    BrowserImportWarningCopy.message(.accountBookmarksUnavailable, language: .hebrew)
      == "לא ניתן לקרוא את הסימניות של החשבון בדפדפן האחר.")
  #expect(
    BrowserImportWarningCopy.message(.historyUnavailable, language: .hebrew)
      == "לא ניתן לקרוא את ההיסטוריה, ולכן ייובאו רק סימניות.")
  #expect(
    BrowserImportWarningCopy.message(.historyTruncated, language: .hebrew)
      == "ההיסטוריה ארוכה מכדי לייבא את כולה. ייובאו רק הביקורים האחרונים.")
}

@Test func bookmarksWithoutRoomAreToldAndNotCountedAsReady() {
  func message(_ count: Int, _ language: BrowserLanguage) -> String {
    BrowserImportWarningCopy.withoutRoom(count, language: language)
  }
  #expect(
    message(1, .english)
      == "There is no room for 1 bookmark in this profile. It will not be imported.")
  #expect(message(300, .english).contains("300 bookmarks"))
  #expect(message(1, .hebrew) == "אין מקום לסימנייה אחת בפרופיל הזה. היא לא תיובא.")
  #expect(message(2, .hebrew) == "אין מקום לשתי סימניות בפרופיל הזה. הן לא ייובאו.")
  #expect(message(300, .hebrew).contains("300"))
  let items = [
    BrowserImportItem(title: "One", address: "https://one.example"),
    BrowserImportItem(title: "Two", address: "https://two.example"),
    BrowserImportItem(kind: .history, title: "Visited", address: "https://visited.example"),
  ]
  let arriving = BrowserImportPreviewCounts.arriving(items, withoutRoom: 2)
  #expect(arriving.bookmarks == 0 && arriving.history == 1)
}

@MainActor @Test func browserImportPreviewTitleIsVoiceOverHeading() {
  #expect(BrowserImportPreviewView.headingTraits == .isHeader)
}

@Test func foldersAreNeitherBookmarksNorHistoryInThePreview() {
  let counts = BrowserImportPreviewCounts.count([
    BrowserImportItem(kind: .folder, title: "Work", address: ""),
    BrowserImportItem(title: "Page", address: "https://example.com"),
    BrowserImportItem(kind: .history, title: "Visited", address: "https://example.com"),
  ])
  #expect(counts.bookmarks == 1 && counts.history == 1)
}

@Test func browserImportPreviewCountBenchmark() {
  let items = (0..<50_000).map { index in
    BrowserImportItem(
      kind: index.isMultiple(of: 2) ? .bookmark : .history,
      title: "Item \(index)", address: "https://example.com/\(index)")
  }
  let filterStart = ContinuousClock.now
  var filterCount = 0
  for _ in 0..<10 {
    filterCount += items.filter { $0.kind == .bookmark }.count
    filterCount += items.filter { $0.kind == .history }.count
  }
  let filterDuration = filterStart.duration(to: .now)
  let reduceStart = ContinuousClock.now
  var reduceCount = 0
  for _ in 0..<10 {
    let counts = BrowserImportPreviewCounts.count(items)
    reduceCount += counts.bookmarks + counts.history
  }
  let reduceDuration = reduceStart.duration(to: .now)
  print("browserImportPreviewCountBenchmark: filters=\(filterDuration), reduce=\(reduceDuration)")
  #expect(filterCount == reduceCount && reduceCount == 500_000)
}

@Test @MainActor func browserImportPreviewRendersReadyAndErrorStatesOffscreen() throws {
  let item = BrowserImportItem(title: "Research", address: "https://example.com", folder: "Work")
  let destination = FileManager.default.temporaryDirectory.appendingPathComponent(
    "import-preview.png")
  defer { try? FileManager.default.removeItem(at: destination) }
  let ready = BrowserImportPreviewView(
    items: [item], profileName: "Work", error: nil, canImport: true,
    onCancel: {}, onImport: {})
  let readyImage = try VisualCapture.renderOffscreen(
    ready, size: NSSize(width: 520, height: 440), appearance: .aqua, to: destination)
  #expect(readyImage.size == NSSize(width: 520, height: 440))

  let partial = BrowserImportPreviewView(
    items: [item], warnings: [.historyUnavailable], profileName: "Work", error: nil,
    canImport: true, onCancel: {}, onImport: {})
  #expect(partial.warnings == [.historyUnavailable])
  let partialImage = try VisualCapture.renderOffscreen(
    partial, size: NSSize(width: 520, height: 440), appearance: .aqua, to: destination)
  #expect(partialImage.size == NSSize(width: 520, height: 440))

  let withoutRoom = BrowserImportPreviewView(
    items: [item], bookmarksWithoutRoom: 1, profileName: "Work", error: nil, canImport: true,
    onCancel: {}, onImport: {})
  let withoutRoomImage = try VisualCapture.renderOffscreen(
    withoutRoom, size: NSSize(width: 520, height: 440), appearance: .aqua, to: destination)
  #expect(withoutRoomImage.size == NSSize(width: 520, height: 440))

  let failed = BrowserImportPreviewView(
    items: [], profileName: "Work", error: "Unsupported file", canImport: false,
    onCancel: {}, onImport: {})
  let failedImage = try VisualCapture.renderOffscreen(
    failed, size: NSSize(width: 520, height: 440), appearance: .aqua, to: destination)
  #expect(failedImage.size == NSSize(width: 520, height: 440))

  let store = BrowserStore()
  let library = LibraryPanel(
    store: store, profileID: store.session.selectedSpace.profileID, section: .bookmarks)
  let libraryImage = try VisualCapture.renderOffscreen(
    library, size: NSSize(width: 600, height: 480), appearance: .aqua, to: destination)
  #expect(libraryImage.size == NSSize(width: 600, height: 480))
}

/// The preview says why there is nothing to import. It never offers an empty import.
@Test @MainActor func anImportWithNothingInItSaysSo() {
  let empty = LibraryImportOffer(BrowserImportBatch(source: .brave, items: []), language: .english)
  #expect(empty.error?.hasPrefix("No bookmarks or history were found there.") == true)
  let folder = BrowserImportItem(kind: .folder, title: "Work", address: "")
  #expect(LibraryImportOffer(BrowserImportBatch(source: .brave, items: [folder])).error != nil)

  let page = BrowserImportItem(
    kind: .history, title: "Page", address: "https://example.com", visitTimes: [Date()])
  let batch = BrowserImportBatch(source: .brave, items: [page], warnings: [.historyTruncated])
  let offer = LibraryImportOffer(batch)
  #expect(offer.items == [page] && offer.warnings == [.historyTruncated] && offer.error == nil)
}
