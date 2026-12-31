// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// What VoiceOver reads. A button with a menu says what it is for; three dots alone say "More".
@Suite(.serialized) @MainActor
struct SpokenNameTests {
  private func waitForNames(
    in view: some View,
    size: NSSize = NSSize(width: 300, height: 80),
    matching predicate: @escaping ([[String]]) -> Bool
  ) async -> [[String]] {
    let page = UnseenPage(view, size: size)
    defer { page.close() }
    var latest = page.menuNames
    _ = await eventually {
      latest = page.menuNames
      return predicate(latest)
    }
    return latest
  }

  @Test func theMenuOfEachSpaceSaysWhichSpace() async throws {
    let store = BrowserStore(session: BrowserSession.fresh())
    let overview = LibrarySpacesOverview(
      store: store, query: "", onSelectSpace: { _ in }, onSelectTab: { _, _ in },
      onEditSpace: { _ in }, onCreateSpace: {})
    let expected = store.session.spaces.map {
      [PanelsL10n.format("Space options for %@", .string($0.name))]
    }
    #expect(expected.count > 1)
    let actual = await waitForNames(
      in: overview, size: NSSize(width: 900, height: 600), matching: { $0 == expected })
    #expect(actual == expected)
  }

  @Test func theMenusOfTheSidebarAndOfAPaneSayWhatTheyAreFor() async throws {
    var session = BrowserSession.fresh()
    let one = session.open(URL(string: "https://one.example/")!)
    let two = session.open(URL(string: "https://two.example/")!)
    let (first, second) = (try #require(one), try #require(two))
    let store = BrowserStore(session: session)
    let addLabel = [ShellL10n.string("Add Folder or Space")]
    let sidebar = await waitForNames(
      in: BrowserSidebar(store: store), size: NSSize(width: 260, height: 600),
      matching: { $0.contains(addLabel) })
    #expect(sidebar.contains(addLabel), "\(sidebar)")
    store.splitTabs(first, second)
    let paneExpected = [[ShellL10n.string("Pane options")]]
    let pane = await waitForNames(
      in: SplitPaneToolbar(store: store, tabID: first, engine: nil),
      matching: { $0 == paneExpected })
    #expect(pane == paneExpected)
  }

  @Test func theSignOfAPrivateWindowIsOneElement() async {
    let page = UnseenPage(
      BrowserChromeSurface(store: BrowserStore(privateSession: .fresh()), engine: nil),
      size: NSSize(width: 900, height: 44))
    defer { page.close() }
    let expected = [ShellL10n.string("Private browsing")]
    var actual: [String] = []
    _ = await eventually {
      actual = page.elements.filter { $0.identifier == "browser.private.marker" }.map(\.text)
      return actual == expected
    }
    #expect(actual == expected)
  }

  /// The text of a label may come second. The name of its symbol never comes.
  @Test func theNameComesBeforeTheTextOfTheLabel() async {
    let filter = menu(Label("Filter", systemImage: "circle").spoken(as: "Filter downloads"))
    let borderlessExpected = [["Filter downloads", "Filter"]]
    let borderless = await waitForNames(
      in: filter.menuStyle(.borderlessButton), matching: { $0 == borderlessExpected })
    #expect(borderless == borderlessExpected)
    let plainExpected = [["Filter downloads"]]
    let plain = await waitForNames(
      in: filter.menuStyle(.button).buttonStyle(.plain), matching: { $0 == plainExpected })
    #expect(plain == plainExpected)
    let page = DevelopmentPage.detect(url: URL(string: "http://localhost:3000/")!)
    let actions = menu(DevelopmentModeLabel(page: page).spoken(as: "Page actions"))
    let actionNames = await waitForNames(
      in: actions.menuStyle(.borderlessButton), matching: { $0.first?.first == "Page actions" })
    #expect(actionNames.first?.first == "Page actions")
  }

  @Test func borderlessCaptionPopUpMenuHitsAcrossFullBoundsAndSpeaksCountedName() async throws {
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
    let expected = [["2 active capture tabs"]]
    var menuNames = page.menuNames
    _ = await eventually {
      menuNames = page.menuNames
      return menuNames == expected
    }
    #expect(menuNames == expected)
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
