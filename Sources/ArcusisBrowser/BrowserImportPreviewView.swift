// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

enum BrowserImportPreviewCounts {
  static func count(_ items: [BrowserImportItem]) -> (bookmarks: Int, history: Int) {
    items.reduce(into: (bookmarks: 0, history: 0)) { counts, item in
      switch item.kind {
      case .bookmark: counts.bookmarks += 1
      case .history: counts.history += 1
      case .folder: break
      }
    }
  }

  static func arriving(_ items: [BrowserImportItem], withoutRoom: Int) -> (
    bookmarks: Int, history: Int
  ) {
    let counts = count(items)
    return (counts.bookmarks - withoutRoom, counts.history)
  }

  static func summary(
    bookmarks: Int, history: Int, profileName: String,
    language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    let bookmarkCount = BrowserLocalization.plural(
      "%d bookmark", count: bookmarks, table: "Panels", language: language)
    let historyCount = BrowserLocalization.plural(
      "%d history entry", count: history, table: "Panels", language: language)
    return BrowserLocalization.format(
      "%@ and %@ are ready to import into %@.", table: "Panels", language: language,
      arguments: [.string(bookmarkCount), .string(historyCount), .string(profileName)])
  }
}

/// Explains why an import preview holds less history than the selected profile.
enum BrowserImportWarningCopy {
  static func withoutRoom(
    _ bookmarks: Int, language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    BrowserLocalization.plural(
      "There is no room for %d bookmarks in this profile.", count: bookmarks, table: "Panels",
      language: language)
  }

  static func message(
    _ warning: BrowserImportWarning, language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    switch warning {
    case .historyUnavailable:
      PanelsL10n.string(
        "History could not be read, so only bookmarks will be imported.", language: language)
    case .accountBookmarksUnavailable:
      PanelsL10n.string(
        "The bookmarks of the account in the other browser could not be read.", language: language)
    case .historyTruncated:
      PanelsL10n.string(
        "History is too long to import in full. Only the most recent visits will be imported.",
        language: language)
    }
  }
}

struct BrowserImportPreviewView: View {
  static let headingTraits: AccessibilityTraits = .isHeader
  let items: [BrowserImportItem]
  let warnings: [BrowserImportWarning]
  let bookmarksWithoutRoom: Int
  let source: BrowserImportSource
  let profileName: String
  let error: String?
  let canImport: Bool
  let onCancel: () -> Void
  let onImport: () -> Void

  init(
    items: [BrowserImportItem], warnings: [BrowserImportWarning] = [],
    bookmarksWithoutRoom: Int = 0, source: BrowserImportSource = .chrome, profileName: String,
    error: String?, canImport: Bool,
    onCancel: @escaping () -> Void, onImport: @escaping () -> Void
  ) {
    self.items = items
    self.warnings = warnings
    self.bookmarksWithoutRoom = bookmarksWithoutRoom
    self.source = source
    self.profileName = profileName
    self.error = error
    self.canImport = canImport
    self.onCancel = onCancel
    self.onImport = onImport
  }

  var body: some View {
    let counts =
      error == nil
      ? BrowserImportPreviewCounts.arriving(items, withoutRoom: bookmarksWithoutRoom)
      : (bookmarks: 0, history: 0)

    VStack(alignment: .leading, spacing: 14) {
      Text(PanelsL10n.string("Import from another browser")).font(.title2.weight(.semibold))
        .accessibilityAddTraits(Self.headingTraits)
      if let error {
        Text(error).foregroundStyle(.secondary)
      } else {
        Text(PanelsL10n.format("From %@", .string(source.title)))
          .font(.caption).foregroundStyle(.secondary)
        Text(
          BrowserImportPreviewCounts.summary(
            bookmarks: counts.bookmarks, history: counts.history, profileName: profileName))
        ForEach(warnings, id: \.self) { warning in
          warningLabel(BrowserImportWarningCopy.message(warning))
        }
        if bookmarksWithoutRoom > 0 {
          warningLabel(BrowserImportWarningCopy.withoutRoom(bookmarksWithoutRoom))
        }
        List(Array(items.lazy.filter { $0.kind != .folder }.prefix(40))) { item in
          VStack(alignment: .leading) {
            HStack {
              Text(item.title).lineLimit(1)
              Spacer()
              Text(PanelsL10n.string(item.kind == .bookmark ? "Bookmark" : "History"))
                .font(.caption).foregroundStyle(.secondary)
            }
            Text(item.address).font(.caption).foregroundStyle(.secondary).lineLimit(1)
              .environment(\.layoutDirection, .leftToRight)
          }
        }
      }
      HStack {
        Spacer()
        Button(PanelsL10n.string("Cancel"), role: .cancel, action: onCancel)
        if error == nil {
          Button(PanelsL10n.string("Import Data"), action: onImport)
            .keyboardShortcut(.defaultAction)
            .disabled(!canImport || counts.bookmarks + counts.history == 0)
        }
      }
    }
    .padding(24).frame(width: 520, height: 440)
  }

  private func warningLabel(_ message: String) -> some View {
    Label(message, systemImage: "exclamationmark.triangle")
      .font(.callout).foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }
}
