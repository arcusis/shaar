// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore

/// What the user hears about an export. A complete export says nothing.
enum BookmarkExportNotice: Equatable {
  case nothingToExport, unreadable, notSaved
  case leftOut(Int)

  var title: String {
    switch self {
    case .nothingToExport: ShellL10n.string("There are no bookmarks to export")
    case .unreadable: ShellL10n.string("The bookmarks could not be read")
    case .notSaved: ShellL10n.string("The bookmarks could not be saved")
    case .leftOut(let count): ShellL10n.plural("%d bookmarks were left out", count: count)
    }
  }

  var detail: String {
    switch self {
    case .nothingToExport: ShellL10n.string("This profile has no bookmarks yet.")
    case .unreadable: ShellL10n.string("Nothing was exported. Try again.")
    case .notSaved:
      ShellL10n.string(
        "No file was written. Check that the disk has space and that you can save in this folder, then try again."
      )
    case .leftOut:
      ShellL10n.string("Only web addresses can be exported. Everything else was saved.")
    }
  }

  @MainActor var alert: NSAlert {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = detail
    alert.addButton(withTitle: ShellL10n.string("OK"))
    return alert
  }
}

/// Bookmarks > Export Bookmarks…: reads the bookmarks of one profile, asks for a place and writes
/// the file.
@MainActor
struct BookmarkExportCommand {
  var choosePlace: @MainActor (NSSavePanel, NSWindow) async -> URL? = { panel, window in
    await panel.beginSheetModal(for: window) == .OK ? panel.url : nil
  }
  var show: @MainActor (NSAlert, NSWindow) async -> Void = {
    _ = await $0.beginSheetModal(for: $1)
  }

  /// `mayAsk` tells whether the window is still there and free once the bookmarks are read.
  func run(
    profileName: String, in window: NSWindow, mayAsk: @MainActor () -> Bool,
    read: @MainActor () async throws -> BookmarkTree
  ) async {
    let file = try? await Self.file(for: read())
    guard mayAsk() else { return }
    guard let file else { return await tell(.unreadable, in: window) }
    guard !file.isEmpty else { return await tell(.nothingToExport, in: window) }
    let panel = NSSavePanel()
    Self.configure(panel, profileName: profileName)
    guard let place = await choosePlace(panel, window) else { return }
    do { try await Self.write(file, to: place) } catch { return await tell(.notSaved, in: window) }
    if file.leftOutCount > 0 { await tell(.leftOut(file.leftOutCount), in: window) }
  }

  static func configure(_ panel: NSSavePanel, profileName: String) {
    panel.canCreateDirectories = true
    panel.isExtensionHidden = false
    panel.allowedContentTypes = [.html]
    panel.nameFieldStringValue = PrintDocumentTitle.make(
      pageTitle: "\(ShellL10n.string("Bookmarks")) - \(profileName)")
    panel.prompt = ShellL10n.string("Export")
    panel.message = ShellL10n.format(
      "The bookmarks of the profile %@ are saved in one file. Other browsers can import it.",
      arguments: [.string(profileName)])
  }

  @concurrent
  private static func file(for tree: BookmarkTree) async -> BookmarkFile { BookmarkFile(tree) }

  /// Writes beside the place and then moves the file there, so a failure leaves no partial file.
  @concurrent
  static func write(_ file: BookmarkFile, to place: URL) async throws {
    try Data(file.html.utf8).write(to: place, options: .atomic)
  }

  private func tell(_ notice: BookmarkExportNotice, in window: NSWindow) async {
    await show(notice.alert, window)
  }
}
