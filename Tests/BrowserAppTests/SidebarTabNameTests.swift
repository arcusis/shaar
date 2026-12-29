// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Testing

@testable import ArcusisBrowser

/// "Rename Tab…" from the menu of a row to the name in the saved tab.
@Suite(.serialized, .keyboardTurn) @MainActor
struct SidebarTabNameTests {
  /// Tabs 1 and 11 are pinned, 11 stands in Folder 0, and 3 and 4 are a split.
  private struct Sidebar {
    let store: BrowserStore
    let page: UnseenPage
    let ids: [UUID]

    @MainActor init() throws {
      store = BrowserStore(
        sessionFile: nil, session: try CountedSidebar.session(tabCount: 24, spaceCount: 3))
      ids = store.session.selectedSpace.tabs.map(\.id)
      page = UnseenPage(
        BrowserSidebar(store: store),
        size: NSSize(width: BrowserChromeLayout.sidebarWidth, height: 1000), pause: 0.01)
    }

    @MainActor func tab(_ number: Int) -> BrowserTab? {
      store.session.selectedSpace.tabs.first { $0.id == ids[number] }
    }

    @MainActor func row(_ number: Int) -> UnseenPage.Element? {
      page.element("sidebar-tab-select-\(ids[number])")
        ?? page.elements.first { $0.text.contains("Tab \(number) of 0") }
    }

    /// Chooses the entry and returns the field, which has the keyboard.
    @MainActor func rename(_ number: Int) throws -> NSTextView {
      #expect(page.choose("Rename Tab…", fromMenuOf: try #require(row(number))))
      return try #require(page.host.window?.firstResponder as? NSTextView)
    }

    @MainActor var showsField: Bool { page.element("sidebar-name-field") != nil }

    @MainActor func type(_ name: String, into field: NSTextView) {
      field.selectAll(nil)
      field.insertText(name, replacementRange: field.selectedRange())
    }
  }

  @Test(arguments: [1, 11])
  func returnKeepsTheName(number: Int) throws {
    let sidebar = try Sidebar()
    defer { sidebar.page.close() }
    let title = try #require(sidebar.tab(number)?.title)

    let field = try sidebar.rename(number)
    #expect(field.string == title)
    #expect(sidebar.page.element("sidebar-name-field")?.text == "Tab name")
    sidebar.type("Mail", into: field)
    field.insertNewline(nil)
    for _ in 0..<3 { sidebar.page.settle() }

    #expect(sidebar.tab(number)?.givenName == "Mail")
    #expect(!sidebar.showsField)
    #expect(sidebar.page.elements.contains { $0.text.hasPrefix("Mail, \(title)") })
  }

  /// Tab 4 stands in a split, and 6 has a row of its own.
  @Test(arguments: [4, 6])
  func anOrdinaryTabCanOnlyChangeTheNameItHas(number: Int) throws {
    let sidebar = try Sidebar()
    defer { sidebar.page.close() }
    #expect(!sidebar.page.choose("Rename Tab…", fromMenuOf: try #require(sidebar.row(number))))
    sidebar.store.renameTab(sidebar.ids[number], to: "Mail")
    sidebar.page.settle()

    let field = try sidebar.rename(number)
    #expect(field.string == "Mail")
    sidebar.type("Post", into: field)
    field.insertNewline(nil)
    for _ in 0..<3 { sidebar.page.settle() }

    #expect(sidebar.tab(number)?.givenName == "Post")
    #expect(!sidebar.showsField)
  }

  @Test func escapeLeavesTheTabAsItWas() throws {
    let sidebar = try Sidebar()
    defer { sidebar.page.close() }

    let field = try sidebar.rename(1)
    sidebar.type("Mail", into: field)
    field.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    for _ in 0..<3 { sidebar.page.settle() }

    #expect(sidebar.tab(1)?.givenName == nil)
    #expect(!sidebar.showsField)
  }

  @Test func anEmptyNameBringsBackTheTitle() throws {
    let sidebar = try Sidebar()
    defer { sidebar.page.close() }
    sidebar.store.renameTab(sidebar.ids[1], to: "Mail")
    sidebar.page.settle()

    let field = try sidebar.rename(1)
    #expect(field.string == "Mail")
    sidebar.type("", into: field)
    field.insertNewline(nil)
    for _ in 0..<3 { sidebar.page.settle() }

    #expect(sidebar.tab(1)?.givenName == nil)
    #expect(!sidebar.showsField)
  }

  @Test func aDraftIsOnlyGoodWhileItsTabIsInTheSpaceInFront() throws {
    let sidebar = try Sidebar()
    defer { sidebar.page.close() }
    let store = sidebar.store
    let space = store.session.selectedSpaceID
    let draft = SidebarNameDraft(tab: try #require(sidebar.tab(1)), spaceID: space)

    #expect(draft.isValid(in: store.session))
    #expect(draft.editingFolderID == nil)
    #expect(draft.cancelAccessibilityLabel == ShellL10n.string("Cancel"))
    store.cycleSpace(by: 1)
    #expect(!draft.isValid(in: store.session))
    store.perform(.space(space))
    store.closeTab(sidebar.ids[1])
    #expect(!draft.isValid(in: store.session))
  }

  @Test func theTooltipAndVoiceOverSayTheNameAndTheTitle() {
    #expect(
      SidebarTabTitle.tooltip(title: "Mail", pageTitle: "Inbox (3)") == "Mail\nInbox (3)")
    #expect(SidebarTabTitle.tooltip(title: "Inbox (3)", pageTitle: nil) == nil)
    #expect(
      SidebarTabTitle.accessibilityLabel(
        title: "Mail", pageTitle: "Inbox (3)", address: "https://mail.example", isSleeping: false,
        isPinned: true, language: .english) == "Mail, Inbox (3), Pinned")
  }
}
