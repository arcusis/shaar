// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// What VoiceOver reads. A button with a menu says what it is for; three dots alone say "More".
@Suite(.serialized) @MainActor
struct SpokenNameTests {
  private func names(
    in view: some View, size: NSSize = NSSize(width: 300, height: 80)
  ) -> [[String]] {
    let page = UnseenPage(view, size: size)
    defer { page.close() }
    return page.menuNames
  }

  @Test func theMenuOfEachSpaceSaysWhichSpace() throws {
    let store = BrowserStore(session: BrowserSession.fresh())
    let overview = LibrarySpacesOverview(
      store: store, query: "", onSelectSpace: { _ in }, onSelectTab: { _, _ in },
      onEditSpace: { _ in }, onCreateSpace: {})
    let expected = store.session.spaces.map {
      [PanelsL10n.format("Space options for %@", .string($0.name))]
    }
    #expect(expected.count > 1)
    #expect(names(in: overview, size: NSSize(width: 900, height: 600)) == expected)
  }

  @Test func theMenusOfTheSidebarAndOfAPaneSayWhatTheyAreFor() throws {
    var session = BrowserSession.fresh()
    let one = session.open(URL(string: "https://one.example/")!)
    let two = session.open(URL(string: "https://two.example/")!)
    let (first, second) = (try #require(one), try #require(two))
    let store = BrowserStore(session: session)
    let sidebar = names(in: BrowserSidebar(store: store), size: NSSize(width: 260, height: 600))
    #expect(sidebar.contains([ShellL10n.string("Add Folder or Space")]), "\(sidebar)")
    store.splitTabs(first, second)
    let pane = names(in: SplitPaneToolbar(store: store, tabID: first, engine: nil))
    #expect(pane == [[ShellL10n.string("Pane options")]])
  }

  @Test func theSignOfAPrivateWindowIsOneElement() {
    let page = UnseenPage(
      BrowserChromeSurface(store: BrowserStore(privateSession: .fresh()), engine: nil),
      size: NSSize(width: 900, height: 44))
    defer { page.close() }
    let signs = page.elements.filter { $0.identifier == "browser.private.marker" }
    #expect(signs.map(\.text) == [ShellL10n.string("Private browsing")])
  }

  /// The text of a label may come second. The name of its symbol never comes.
  @Test func theNameComesBeforeTheTextOfTheLabel() {
    let filter = menu(Label("Filter", systemImage: "circle").spoken(as: "Filter downloads"))
    #expect(names(in: filter.menuStyle(.borderlessButton)) == [["Filter downloads", "Filter"]])
    #expect(names(in: filter.menuStyle(.button).buttonStyle(.plain)) == [["Filter downloads"]])
    let page = DevelopmentPage.detect(url: URL(string: "http://localhost:3000/")!)
    let actions = menu(DevelopmentModeLabel(page: page).spoken(as: "Page actions"))
    #expect(names(in: actions.menuStyle(.borderlessButton)).first?.first == "Page actions")
  }

  private func menu(_ label: some View) -> some View {
    Menu {
      Button("One") {}
    } label: {
      label
    }
  }
}
