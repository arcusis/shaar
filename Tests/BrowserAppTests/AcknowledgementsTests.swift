// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Testing

@testable import ArcusisBrowser

@MainActor
struct AcknowledgementsTests {
  @Test(arguments: DistributionChannel.allCases)
  func aboutIsAvailableInBothEditions(channel: DistributionChannel) throws {
    _ = NSApplication.shared
    let target = NSObject()
    let menu = NativeBrowserHost.makeMenu(target: target, channel: channel)
    let about = try #require(menu.items.first?.submenu?.items.first)
    #expect(about.target === target)
    #expect(about.action == NSSelectorFromString("showAbout:"))
    let window = AboutWindow()
    defer { window.close() }
    #expect(window.title == about.title)
    let button = try #require(window.initialFirstResponder as? NSButton)
    #expect(button.title == ShellL10n.string("Acknowledgements"))
    #expect(button.keyEquivalent == "\r")
  }

  @Test func theReaderKeepsDuplicateNamesAndResetsAfterSearch() throws {
    _ = NSApplication.shared
    let window = AcknowledgementsWindow(
      index: Acknowledgements(
        distribution: "developerid", components: [.init(name: "Shaar", text: "MPL")],
        chromium: [.init(name: "Lit", text: "First"), .init(name: "Lit", text: "Second")]))
    defer { window.close() }
    window.contentView?.layoutSubtreeIfNeeded()
    #expect(window.initialFirstResponder === window.search)
    #expect(window.search.nextKeyView === window.table)
    #expect(window.table.nextKeyView === window.detail)
    let tab = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "\t",
        charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
    #expect(window.makeFirstResponder(window.search))
    window.sendEvent(tab)
    #expect(window.firstResponder === window.table)
    window.sendEvent(tab)
    #expect(window.firstResponder === window.detail)
    #expect(window.table.accessibilityLabel() == ShellL10n.string("Components"))
    #expect(window.detail.isSelectable && !window.detail.isEditable)
    #expect(window.detail.frame.width > 200)
    #expect(window.table.numberOfRows == 3)
    #expect(window.detail.string.hasSuffix("MPL"))
    func search(_ value: String) {
      window.search.stringValue = value
      window.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    }
    search("lit")
    #expect(window.table.numberOfRows == 2)
    #expect(window.detail.string.hasSuffix("First"))
    window.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    #expect(window.detail.string.hasSuffix("Second"))
    #expect(window.detail.accessibilityLabel() == "Lit")
    search("unknown")
    #expect(window.detail.string == ShellL10n.string("No matching components"))
    search("")
    #expect(window.detail.string.hasSuffix("MPL"))
  }

  @Test func invalidOrMissingIndexHasAnAccessibleFailureMessage() throws {
    _ = NSApplication.shared
    let window = AcknowledgementsWindow(index: nil)
    defer { window.close() }
    #expect(window.detail.string == ShellL10n.string("The bundled notices could not be opened."))
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let json = """
      {"distribution":"appstore","components":[{"name":"Shaar","text":"MPL"}],"chromium":[]}
      """
    try Data(json.utf8).write(to: file)
    #expect(try Acknowledgements.load(file, channel: .appStore).components.count == 1)
    #expect(throws: CocoaError.self) { try Acknowledgements.load(file, channel: .developerID) }
  }

  @Test func controlsHaveEnglishAndHebrewLabels() {
    for key in [
      "Acknowledgements", "Search components", "Components", "No matching components",
      "The bundled notices could not be opened.",
    ] {
      #expect(BrowserLocalization.string(key, table: "Shell", language: .english) == key)
      let hebrew = BrowserLocalization.string(key, table: "Shell", language: .hebrew)
      #expect(hebrew.contains { $0 >= "א" && $0 <= "ת" })
    }
  }
}
