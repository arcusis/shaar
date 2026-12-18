// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Testing
import UniformTypeIdentifiers

@testable import ArcusisBrowser

@Test func savePageNeedsAWebOrLocalPageAndEngineSupport() {
  let web = URL(string: "https://example.com/article")!
  let file = URL(fileURLWithPath: "/tmp/page.html")

  #expect(
    SavePageCommand.isAvailable(pageURL: web, commandIsOpen: false, engineSupportsSavePage: true))
  #expect(
    SavePageCommand.isAvailable(pageURL: file, commandIsOpen: false, engineSupportsSavePage: true))
  #expect(
    !SavePageCommand.isAvailable(pageURL: nil, commandIsOpen: false, engineSupportsSavePage: true))
  #expect(
    !SavePageCommand.isAvailable(pageURL: web, commandIsOpen: false, engineSupportsSavePage: false))
  #expect(
    !SavePageCommand.isAvailable(pageURL: web, commandIsOpen: true, engineSupportsSavePage: true))
  #expect(
    !SavePageCommand.isAvailable(
      pageURL: URL(string: "chrome://settings")!, commandIsOpen: false, engineSupportsSavePage: true
    ))
}

@Test func savePageFormatsMatchTheEngineValues() {
  #expect(SavePageFormat.singleFile.engineFormat == .singleFile)
  #expect(SavePageFormat.htmlOnly.engineFormat == .htmlOnly)
  #expect(ARCSavePageFormat.htmlOnly.rawValue == 1)
  #expect(ARCSavePageFormat.singleFile.rawValue == 2)
  #expect(
    SavePageFormat.singleFile.contentType.tags[.filenameExtension]?.contains("mhtml") == true)
  #expect(SavePageFormat.htmlOnly.contentType == .html)
}

@Test @MainActor func savePanelSuggestsThePageTitleAndDefaultsToOneFile() {
  let panel = NSSavePanel()
  let accessory = SavePageCommand.configure(panel, pageTitle: "Release notes / 0.3")

  #expect(panel.nameFieldStringValue == "Release notes 0.3")
  #expect(panel.canCreateDirectories)
  #expect(!panel.isExtensionHidden)
  #expect(accessory.format == .singleFile)
  #expect(panel.allowedContentTypes == [SavePageFormat.singleFile.contentType])
  #expect(accessory.popup.itemTitles == SavePageFormat.allCases.map(\.title))
  #expect(panel.accessoryView?.subviews.contains(accessory.popup) == true)

  accessory.popup.selectItem(at: 1)
  accessory.formatChanged(accessory.popup)
  #expect(accessory.format == .htmlOnly)
  #expect(panel.allowedContentTypes == [.html])
}

@Test @MainActor func savePanelFallsBackToTheProductNameWithoutATitle() {
  let panel = NSSavePanel()
  _ = SavePageCommand.configure(panel, pageTitle: "")
  #expect(panel.nameFieldStringValue == ProductIdentity.name)
}

@Test func savePageStringsHaveHebrew() {
  func hebrew(_ key: String) -> String {
    BrowserLocalization.string(key, table: "Shell", language: .hebrew)
  }
  #expect(hebrew("Save Page As…") == "שמירת העמוד בשם…")
  #expect(hebrew("Format:") == "פורמט:")
  #expect(hebrew("Web Page, Single File") == "דף אינטרנט, קובץ יחיד")
  #expect(hebrew("Web Page, HTML Only") == "דף אינטרנט, HTML בלבד")
  #expect(hebrew("Could not save the page") == "לא ניתן לשמור את העמוד")
}

@Test @MainActor func savePageStaysOutOfPrivateWindowsAndUsesControlCommandS() {
  #expect(!PrivateBrowserHost.supportsPrivateCommand(.savePage))
  let shortcut = ShortcutCatalog.shortcut(for: .savePage)
  #expect(shortcut?.key == "s")
  #expect(shortcut?.modifiers == [.command, .control])
  #expect(ShortcutCatalog.shortcut(for: .sidebar)?.modifiers == .command)
}
