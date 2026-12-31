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

  @Test func borderlessCaptionPopUpMenuHitsAcrossFullBoundsAndSpeaksCountedName() throws {
    let view = PopUpMenuButton(
      style: .borderlessCaption(title: "In use", symbol: "camera.fill", color: .systemRed),
      spokenName: "2 active capture tabs",
      help: "Active capture",
      identifier: "media.capture"
    ) {
      [.action(title: "Work: Meet — Camera") {}]
    }
    .fixedSize()
    let page = UnseenPage(view, size: NSSize(width: 240, height: 48))
    defer { page.close() }
    #expect(page.menuNames == [["2 active capture tabs"]])
    let popUp = try #require(Self.popUpButton(in: page.host))
    let visibleFrame = popUp.alignmentRect(forFrame: popUp.convert(popUp.bounds, to: page.host))
    #expect(visibleFrame.width >= 40)
    let leftPoint = page.host.convert(
      NSPoint(x: visibleFrame.minX + 3, y: visibleFrame.midY), to: page.host.superview)
    let rightPoint = page.host.convert(
      NSPoint(x: visibleFrame.maxX - 3, y: visibleFrame.midY), to: page.host.superview)
    #expect(page.host.hitTest(leftPoint)?.isDescendant(of: popUp) == true)
    #expect(page.host.hitTest(rightPoint)?.isDescendant(of: popUp) == true)
    let menu = try #require(popUp.menu)
    menu.update()
    #expect(menu.items.contains { $0.title == "Work: Meet — Camera" })
  }

  @Test func openPopUpMenuDoesNotMutateWhileOpenAndInvokesOriginalAction() async throws {
    var invoked: [String] = []
    let coordinator = PopUpMenuButton.Coordinator {
      [
        .action(title: "Tab A") { invoked.append("Tab A") },
        .action(title: "Tab B") { invoked.append("Tab B") },
      ]
    }
    let menu = NSMenu()
    menu.delegate = coordinator
    coordinator.sync(menu)
    #expect(menu.items.dropFirst().map(\.title) == ["Tab A", "Tab B"])

    coordinator.menuWillOpen(menu)
    coordinator.items = {
      [
        .action(title: "Tab C") { invoked.append("Tab C") },
        .action(title: "Tab D") { invoked.append("Tab D") },
      ]
    }
    coordinator.sync(menu)
    #expect(menu.items.dropFirst().map(\.title) == ["Tab A", "Tab B"])

    coordinator.menuDidClose(menu)
    // AppKit dispatches the chosen item by index after menuDidClose, before the next run loop turn.
    menu.performActionForItem(at: 1)
    #expect(invoked == ["Tab A"])

    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
    #expect(menu.items.dropFirst().map(\.title) == ["Tab C", "Tab D"])
  }

  private static func popUpButton(in view: NSView) -> NSPopUpButton? {
    if let button = view as? NSPopUpButton { return button }
    return view.subviews.lazy.compactMap(popUpButton(in:)).first
  }

  private func menu(_ label: some View) -> some View {
    Menu {
      Button("One") {}
    } label: {
      label
    }
  }
}
