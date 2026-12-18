// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import UniformTypeIdentifiers

/// The file a saved page becomes. Both formats are one file, so a sandboxed app can write them to
/// the location the user picked.
enum SavePageFormat: CaseIterable {
  case singleFile, htmlOnly

  var title: String {
    switch self {
    case .singleFile: ShellL10n.string("Web Page, Single File")
    case .htmlOnly: ShellL10n.string("Web Page, HTML Only")
    }
  }

  var contentType: UTType {
    switch self {
    case .singleFile: UTType(filenameExtension: "mhtml", conformingTo: .data) ?? .data
    case .htmlOnly: .html
    }
  }

  var engineFormat: ARCSavePageFormat {
    switch self {
    case .singleFile: .singleFile
    case .htmlOnly: .htmlOnly
    }
  }
}

/// File > Save Page As…: the user picks a file and format, then the engine saves the selected tab.
enum SavePageCommand {
  static func isAvailable(pageURL: URL?, commandIsOpen: Bool, engineSupportsSavePage: Bool) -> Bool
  {
    guard let pageURL, engineSupportsSavePage, !commandIsOpen else { return false }
    return NavigationInput.isWebURL(pageURL) || NavigationInput.isLocalFileURL(pageURL)
  }

  /// Opens the save sheet on `window`. `save` starts the engine job and returns whether it started.
  @MainActor
  static func present(
    pageTitle: String, in window: NSWindow,
    save: @escaping (URL, SavePageFormat) -> Bool, failed: @escaping () -> Void
  ) {
    let panel = NSSavePanel()
    let accessory = configure(panel, pageTitle: pageTitle)
    panel.beginSheetModal(for: window) { response in
      guard response == .OK, let url = panel.url else { return }
      if !save(url, accessory.format) { failed() }
    }
  }

  /// Sets up `panel` for the page. The returned accessory owns the format choice and must live as
  /// long as the panel.
  @MainActor
  static func configure(_ panel: NSSavePanel, pageTitle: String) -> SavePageFormatAccessory {
    panel.canCreateDirectories = true
    panel.isExtensionHidden = false
    panel.nameFieldStringValue = PrintDocumentTitle.make(pageTitle: pageTitle)
    return SavePageFormatAccessory(panel: panel)
  }

  static var failureMessage: String { ShellL10n.string("Could not save the page") }
}

/// The Format pop-up in the save panel. Changing it changes the file type the panel saves.
@MainActor
final class SavePageFormatAccessory: NSObject {
  let popup = NSPopUpButton(frame: .zero, pullsDown: false)
  private weak var panel: NSSavePanel?
  private(set) var format: SavePageFormat = .singleFile

  init(panel: NSSavePanel) {
    self.panel = panel
    super.init()
    popup.addItems(withTitles: SavePageFormat.allCases.map(\.title))
    popup.target = self
    popup.action = #selector(formatChanged(_:))
    let label = NSTextField(labelWithString: ShellL10n.string("Format:"))
    let row = NSStackView(views: [label, popup])
    row.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
    panel.accessoryView = row
    select(.singleFile)
  }

  func select(_ format: SavePageFormat) {
    self.format = format
    popup.selectItem(at: SavePageFormat.allCases.firstIndex(of: format) ?? 0)
    panel?.allowedContentTypes = [format.contentType]
  }

  @objc func formatChanged(_ sender: NSPopUpButton) {
    let formats = SavePageFormat.allCases
    guard formats.indices.contains(sender.indexOfSelectedItem) else { return }
    select(formats[sender.indexOfSelectedItem])
  }
}
