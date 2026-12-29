// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserTestSupport
import Testing

@testable import ArcusisBrowser

@Suite(.serialized, .keyboardTurn) @MainActor
struct SidebarFolderNameTests {
  /// Whoever makes a folder types its name at once, also right after a change of the Space.
  @Test func theNameOfANewFolderHasTheKeyboard() throws {
    let store = BrowserStore(
      sessionFile: nil, session: try CountedSidebar.session(tabCount: 24, spaceCount: 4))
    let page = UnseenPage(
      BrowserSidebar(store: store),
      size: NSSize(width: BrowserChromeLayout.sidebarWidth, height: 700))
    defer { page.close() }
    func nameHasTheKeyboard() -> Bool { page.host.window?.firstResponder is NSTextView }
    for number in [0, 1, 3] {
      store.perform(.space(store.session.spaces[number].id))
      page.settle()
      #expect(!nameHasTheKeyboard(), "The field of the last Space is gone")
      page.press(
        try #require(page.element("sidebar-pinned-new-folder")), until: nameHasTheKeyboard)
      #expect(nameHasTheKeyboard())
      // It must not lose the keyboard when the lists have come to rest.
      for _ in 0..<3 { page.settle() }
      #expect(nameHasTheKeyboard())
    }
  }

  @Test(arguments: [("New tab", "New Folder"), ("Folder 1", "New Folder Inside")])
  func aFolderFromAMenuHasTheKeyboard(place: String, title: String) throws {
    let store = BrowserStore(
      sessionFile: nil, session: try CountedSidebar.session(tabCount: 24, spaceCount: 4))
    let page = UnseenPage(
      BrowserSidebar(store: store),
      size: NSSize(width: BrowserChromeLayout.sidebarWidth, height: 700), pause: 0.01)
    defer { page.close() }
    let element = try #require(page.elements.first { $0.text.hasPrefix(place) })
    #expect(page.choose(title, fromMenuOf: element))
    #expect(page.host.window?.firstResponder is NSTextView)
  }

  /// The name can come faster than the sidebar is drawn again.
  @Test(arguments: [false, true])
  func returnMakesOneFolderAndClosesTheField(withoutPause: Bool) throws {
    let store = BrowserStore(
      sessionFile: nil, session: try CountedSidebar.session(tabCount: 24, spaceCount: 4))
    let page = UnseenPage(
      BrowserSidebar(store: store),
      size: NSSize(width: BrowserChromeLayout.sidebarWidth, height: 700), pause: 0.01)
    defer { page.close() }
    let old = store.session.selectedSpace.folders.map(\.name)
    for (number, name) in ["One", "Two"].enumerated() {
      page.press(try #require(page.element("sidebar-pinned-new-folder"))) {
        page.host.window?.firstResponder is NSTextView
      }
      let field = try #require(page.host.window?.firstResponder as? NSTextView)
      field.selectAll(nil)
      for letter in name {
        field.insertText(String(letter), replacementRange: field.selectedRange())
        if !withoutPause { page.settle() }
      }
      field.insertNewline(nil)
      for _ in 0..<3 { page.settle() }
      #expect(
        store.session.selectedSpace.folders.map(\.name).filter { !old.contains($0) }
          == Array(["One", "Two"].prefix(number + 1)))
      #expect(!page.elements.contains { $0.role == .textField })
      #expect(!(page.host.window?.firstResponder is NSTextView))
    }
  }

  @Test func aSecondNewFolderTakesTheKeyboardFromTheFirst() throws {
    let store = BrowserStore(
      sessionFile: nil, session: try CountedSidebar.session(tabCount: 24, spaceCount: 4))
    let page = UnseenPage(
      BrowserSidebar(store: store),
      size: NSSize(width: BrowserChromeLayout.sidebarWidth, height: 700), pause: 0.01)
    defer { page.close() }
    let folder = try #require(page.elements.first { $0.text.hasPrefix("Folder 1") })
    #expect(page.choose("New Folder Inside", fromMenuOf: folder))
    for _ in 0..<2 {
      page.press(try #require(page.element("sidebar-pinned-new-folder")))
      for _ in 0..<3 { page.settle() }
      #expect(page.elements.count { $0.role == .textField } == 1)
      #expect(page.host.window?.firstResponder is NSTextView)
    }
  }

  /// The way to the name field must not hold on to the sidebar and its store.
  @Test func aClosedSidebarLetsGoOfItsStore() async throws {
    weak var released: BrowserStore?
    try autoreleasepool {
      let store = BrowserStore(
        sessionFile: nil, session: try CountedSidebar.session(tabCount: 24, spaceCount: 4))
      released = store
      let page = UnseenPage(
        BrowserSidebar(store: store),
        size: NSSize(width: BrowserChromeLayout.sidebarWidth, height: 700), pause: 0.01)
      page.settle()
      page.press(try #require(page.element("sidebar-pinned-new-folder")))
      page.close()
    }
    // It goes when this step of the test has ended. Other tests can come first and take long.
    #expect(await eventually(within: .seconds(120)) { released == nil })
  }
}
