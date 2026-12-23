// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// Three Spaces: two that share a profile, and one of another profile.
@MainActor
struct LibraryMovesFixture {
  let store: BrowserStore
  let source: UUID
  let shared: UUID
  let foreign: UUID
  let tabs: [UUID]

  init(tabCount: Int = 4, pinned: Int = 1) throws {
    let profile = BrowserProfile(name: "Daily")
    let other = BrowserProfile(name: "Account")
    let tabs = (0..<tabCount).map {
      BrowserTab(
        url: URL(string: "https://tab\($0).example")!, title: "Tab \($0)", isPinned: $0 < pinned)
    }
    let spaces = [
      BrowserSpace(
        profileID: profile.id, name: "Source", symbol: "tray", tint: .ocean, tabs: tabs,
        selectedTabID: tabs.last?.id),
      BrowserSpace(profileID: profile.id, name: "Shared", symbol: "tray", tint: .rose),
      BrowserSpace(profileID: other.id, name: "Foreign", symbol: "tray", tint: .lavender),
    ]
    store = BrowserStore(
      session: try BrowserSession(
        profiles: [profile, other], spaces: spaces, selectedSpaceID: spaces[0].id))
    (source, shared, foreign) = (spaces[0].id, spaces[1].id, spaces[2].id)
    self.tabs = tabs.map(\.id)
  }

  func transfer(_ tab: UUID) -> SidebarTransfer {
    .tab(sessionID: store.dragSessionID, sourceSpaceID: source, tabID: tab)
  }

  func space(_ id: UUID) throws -> BrowserSpace {
    try #require(store.session.spaces.first { $0.id == id })
  }
}

@Suite @MainActor
struct LibrarySpaceMovesTests {
  @Test func tabMovesToAnotherCardAndKeepsItsSection() throws {
    let fixture = try LibraryMovesFixture()
    let store = fixture.store
    #expect(store.acceptLibraryDrop(fixture.transfer(fixture.tabs[0]), into: fixture.shared))
    #expect(store.acceptLibraryDrop(fixture.transfer(fixture.tabs[1]), into: fixture.shared))
    let moved = try fixture.space(fixture.shared).tabs
    #expect(moved.map(\.id) == Array(fixture.tabs.prefix(2)))
    #expect(moved.map(\.isPinned) == [true, false])
    #expect(store.session.selectedSpaceID == fixture.source)
    try store.session.validate()
  }

  @Test func ownCardIsNoDestination() throws {
    let fixture = try LibraryMovesFixture()
    let before = fixture.store.session
    let item = fixture.transfer(fixture.tabs[1])
    #expect(!fixture.store.librarySpaceCard(fixture.source, takes: item))
    #expect(!fixture.store.acceptLibraryDrop(item, into: fixture.source))
    #expect(fixture.store.session == before)
  }

  @Test func cardOfAnotherProfileRefusesTheTabAndSaysWhy() throws {
    let fixture = try LibraryMovesFixture()
    let before = fixture.store.session
    #expect(
      !fixture.store.acceptLibraryDrop(fixture.transfer(fixture.tabs[1]), into: fixture.foreign))
    #expect(fixture.store.session == before)
    #expect(
      fixture.store.sidebarNotice == "Tabs can move only between spaces sharing a profile.")
  }

  @Test func markedTabsMoveTogetherInTheirOrder() throws {
    let fixture = try LibraryMovesFixture(tabCount: 5)
    let marked = Set([fixture.tabs[3], fixture.tabs[0], fixture.tabs[2]])
    #expect(
      fixture.store.acceptLibraryDrop(
        fixture.transfer(fixture.tabs[3]), into: fixture.shared, marked: marked))
    #expect(
      try fixture.space(fixture.shared).tabs.map(\.id)
        == [fixture.tabs[0], fixture.tabs[2], fixture.tabs[3]])
    #expect(
      try fixture.space(fixture.source).tabs.map(\.id) == [fixture.tabs[1], fixture.tabs[4]])
    try fixture.store.session.validate()
  }

  @Test func unmarkedTabMovesAlone() throws {
    let fixture = try LibraryMovesFixture()
    #expect(
      fixture.store.acceptLibraryDrop(
        fixture.transfer(fixture.tabs[1]), into: fixture.shared, marked: [fixture.tabs[2]]))
    #expect(try fixture.space(fixture.shared).tabs.map(\.id) == [fixture.tabs[1]])
  }

  @Test func markedTabsOfSeveralSpacesMoveAllOrNone() throws {
    let fixture = try LibraryMovesFixture()
    let store = fixture.store
    #expect(store.moveTabs([fixture.tabs[1]], to: fixture.shared))
    let before = store.session
    #expect(!store.moveTabs([fixture.tabs[1], fixture.tabs[2]], to: fixture.foreign))
    #expect(store.session == before)
    #expect(store.sidebarNotice == "Tabs can move only between spaces sharing a profile.")
    #expect(store.moveTabs([fixture.tabs[1], fixture.tabs[2]], to: fixture.shared))
    #expect(store.sidebarNotice == nil)
    #expect(
      try fixture.space(fixture.shared).tabs.map(\.id) == [fixture.tabs[1], fixture.tabs[2]])
    #expect(!store.moveTabs([fixture.tabs[1]], to: fixture.shared))
  }

  @Test func wholeSplitStaysASplitAndPartOfOneLeavesIt() throws {
    let whole = try LibraryMovesFixture()
    whole.store.splitTabs(whole.tabs[1], whole.tabs[2])
    let split = try #require(whole.store.session.selectedSpace.splits.first)
    #expect(whole.store.moveTabs(Set(whole.tabs.dropFirst()), to: whole.shared))
    #expect(try whole.space(whole.shared).splits == [split])
    #expect(try whole.space(whole.shared).tabs.count == 3)
    try whole.store.session.validate()

    let part = try LibraryMovesFixture()
    part.store.splitTabs(part.tabs[1], part.tabs[2])
    #expect(part.store.moveTabs([part.tabs[2], part.tabs[3]], to: part.shared))
    #expect(part.store.session.spaces.flatMap(\.splits).isEmpty)
    try part.store.session.validate()
  }

  @Test func folderMovesWithItsTabsAndRefusesAnotherProfile() throws {
    let fixture = try LibraryMovesFixture()
    let store = fixture.store
    let folder = try #require(
      store.createFolder(name: "Projects", in: fixture.source, section: .today))
    #expect(
      store.moveTab(
        fixture.tabs[1], from: fixture.source, to: fixture.source, folderID: folder))
    let item = SidebarTransfer.folder(
      sessionID: store.dragSessionID, sourceSpaceID: fixture.source, folderID: folder)
    let before = store.session
    #expect(!store.acceptLibraryDrop(item, into: fixture.source))
    #expect(!store.acceptLibraryDrop(item, into: fixture.foreign))
    #expect(store.session == before)
    #expect(
      store.sidebarNotice == "Folders can move only between spaces sharing a profile.")
    #expect(store.acceptLibraryDrop(item, into: fixture.shared))
    let shared = try fixture.space(fixture.shared)
    #expect(shared.folders.map(\.id) == [folder])
    #expect(shared.tabs.map(\.folderID) == [folder])
    try store.session.validate()
  }

  @Test func cardGoesBeforeOrAfterTheOneItIsDroppedOn() throws {
    let fixture = try LibraryMovesFixture()
    let store = fixture.store
    let (source, shared, foreign) = (fixture.source, fixture.shared, fixture.foreign)
    let item = SidebarTransfer.space(sessionID: store.dragSessionID, spaceID: source)
    #expect(!store.acceptLibraryDrop(item, into: source))
    #expect(store.acceptLibraryDrop(item, into: shared, before: false))
    #expect(store.session.spaces.map(\.id) == [shared, source, foreign])
    #expect(store.acceptLibraryDrop(item, into: foreign, before: false))
    #expect(store.session.spaces.map(\.id) == [shared, foreign, source])
    #expect(store.acceptLibraryDrop(item, into: shared, before: true))
    #expect(store.session.spaces.map(\.id) == [source, shared, foreign])
    #expect(store.session.selectedSpaceID == source)
  }

  @Test func menuShiftsASpaceByOnePlaceAndStopsAtTheEnds() throws {
    let fixture = try LibraryMovesFixture()
    let store = fixture.store
    let (source, shared, foreign) = (fixture.source, fixture.shared, fixture.foreign)
    store.shiftSpace(source, by: -1)
    #expect(store.session.spaces.map(\.id) == [source, shared, foreign])
    store.shiftSpace(source, by: 1)
    #expect(store.session.spaces.map(\.id) == [shared, source, foreign])
    store.shiftSpace(source, by: 1)
    #expect(store.session.spaces.map(\.id) == [shared, foreign, source])
    #expect(!store.canShiftSpace(source, by: 1))
    store.shiftSpace(source, by: -1)
    #expect(store.session.spaces.map(\.id) == [shared, source, foreign])
  }

  @Test func nativeDropOnTheFarHalfPutsTheCardAfter() async throws {
    let fixture = try LibraryMovesFixture()
    let mounted = OffscreenOverviewMount(store: fixture.store)
    defer { mounted.close() }
    try await mounted.settle()
    let item = SidebarTransfer.space(
      sessionID: fixture.store.dragSessionID, spaceID: fixture.source)
    #expect(try mounted.drop(item, onCard: 1, fraction: 0.8))
    #expect(
      await eventually {
        fixture.store.session.spaces.map(\.id)
          == [fixture.shared, fixture.source, fixture.foreign]
      })
  }

  @Test func selectionTogglesAndExtendsWithinACard() {
    let selection = LibraryTabSelection()
    let tabs = (0..<5).map { _ in UUID() }
    selection.toggle(tabs[3])
    selection.extend(to: tabs[1], in: tabs)
    #expect(selection.tabIDs == Set(tabs[1...3]))
    selection.toggle(tabs[2])
    #expect(selection.moving(tabs[1]) == [tabs[1], tabs[3]])
    #expect(selection.moving(tabs[2]) == [tabs[2]])
    selection.clear()
    selection.extend(to: tabs[4], in: tabs)
    #expect(selection.tabIDs == [tabs[4]])
  }

  /// Prints only: 30 Spaces with 3,000 tabs, then a move of 300 tabs.
  @Test func overviewMovesBenchmark() throws {
    let profile = BrowserProfile(name: "Scale")
    let spaces = (0..<30).map { index in
      BrowserSpace(
        profileID: profile.id, name: "Space \(index)", symbol: "tray", tint: .ocean,
        tabs: (0..<100).map {
          BrowserTab(url: URL(string: "https://example.test/\(index)/\($0)")!, title: "Tab \($0)")
        })
    }
    let store = BrowserStore(
      session: try BrowserSession(
        profiles: [profile], spaces: spaces, selectedSpaceID: spaces[0].id))
    let clock = ContinuousClock()
    let cards = clock.measure {
      _ = LibrarySpacesOverviewModel.cards(in: store.session, query: "")
    }
    let marked = Set(spaces[1...3].flatMap(\.tabs).map(\.id))
    var moved = false
    let move = clock.measure { moved = store.moveTabs(marked, to: spaces[9].id) }
    #expect(moved)
    print("overviewMovesBenchmark: cards \(cards), move of 300 tabs \(move)")
  }

  @Test func nativeDropOnACardMovesTheTab() async throws {
    let fixture = try LibraryMovesFixture()
    let mounted = OffscreenOverviewMount(store: fixture.store)
    defer { mounted.close() }
    try await mounted.settle()
    #expect(try mounted.drop(fixture.transfer(fixture.tabs[1]), onCard: 1))
    #expect(
      await eventually {
        fixture.store.session.spaces[1].tabs.map(\.id) == [fixture.tabs[1]]
      })
  }

  /// macOS stops scrolling the strip under a drag as soon as nothing under the pointer takes it.
  /// The card for a new Space, the last one, is no destination either.
  @Test func dropOutsideTheCardsChangesNothing() async throws {
    let fixture = try LibraryMovesFixture()
    let mounted = OffscreenOverviewMount(store: fixture.store)
    defer { mounted.close() }
    try await mounted.settle()
    let before = fixture.store.session
    let space = SidebarTransfer.space(
      sessionID: fixture.store.dragSessionID, spaceID: fixture.source)
    let places: [CGFloat] = [316, 966]  // The first gap, and the card for a new Space.
    for item in [fixture.transfer(fixture.tabs[1]), space] {
      for place in places {
        _ = try mounted.drop(item, at: place)
        try await mounted.settle()
        #expect(fixture.store.session == before)
      }
    }
  }

  @Test func draggedSpaceShowsALineOnTheSideWhereItGoes() async throws {
    let fixture = try LibraryMovesFixture()
    fixture.store.dragCleanupDelay = .seconds(60)
    let mounted = OffscreenOverviewMount(store: fixture.store)
    defer { mounted.close() }
    try await mounted.settle()
    let card: CGFloat = 24 + 304
    let left = card + 1.5
    let right = card + 278.5
    let plain = try (mounted.color(atX: left), mounted.color(atX: right))
    let item = fixture.store.beginSpaceDrag(fixture.source)
    for isLeft in [false, true] {
      try mounted.hold(item, at: NSPoint(x: card + (isLeft ? 50 : 230), y: 300))
      try await mounted.settle()
      #expect(try (mounted.color(atX: left) != plain.0) == isLeft)
      #expect(try (mounted.color(atX: right) != plain.1) != isLeft)
    }
  }

  /// As in Hebrew: the first card stands on the right, and "after" is on the left.
  @Test func dropsWorkFromRightToLeft() async throws {
    let fixture = try LibraryMovesFixture()
    let (source, shared, foreign) = (fixture.source, fixture.shared, fixture.foreign)
    let store = fixture.store
    let mounted = OffscreenOverviewMount(store: store, direction: .rightToLeft)
    defer { mounted.close() }
    try await mounted.settle()
    let card: CGFloat = 1_000 - 24 - 304 - 280  // The left edge of the second card.

    #expect(try mounted.drop(fixture.transfer(fixture.tabs[1]), at: card + 140))
    #expect(await eventually { store.session.spaces[1].tabs.map(\.id) == [fixture.tabs[1]] })

    let item = SidebarTransfer.space(sessionID: store.dragSessionID, spaceID: source)
    #expect(try mounted.drop(item, at: card + 230))
    try await mounted.settle()
    #expect(store.session.spaces.map(\.id) == [source, shared, foreign])
    #expect(try mounted.drop(item, at: card + 50))
    #expect(await eventually { store.session.spaces.map(\.id) == [shared, source, foreign] })
  }

  @Test func dropWorksTheSameWithReduceMotion() async throws {
    let fixture = try LibraryMovesFixture()
    let mounted = OffscreenOverviewMount(
      Color.clear.modifier(
        LibrarySpaceDropTarget(
          store: fixture.store, spaceID: fixture.shared, selection: LibraryTabSelection(),
          edgeScroll: LibraryEdgeScroll(), reduceMotion: true)))
    defer { mounted.close() }
    try await mounted.settle()
    #expect(try mounted.drop(fixture.transfer(fixture.tabs[1]), at: 500))
    #expect(
      await eventually {
        fixture.store.session.spaces[1].tabs.map(\.id) == [fixture.tabs[1]]
      })
  }
}

/// The overview in a window that is never shown.
@MainActor
final class OffscreenOverviewMount {
  private let host: NSHostingView<AnyView>
  private let window: NSWindow

  convenience init(
    store: BrowserStore, edgeScroll: LibraryEdgeScroll = LibraryEdgeScroll(),
    direction: LayoutDirection = .leftToRight
  ) {
    self.init(
      LibrarySpacesOverview(
        store: store, query: "", onSelectSpace: { _ in }, onSelectTab: { _, _ in },
        onEditSpace: { _ in }, onCreateSpace: {}, edgeScroll: edgeScroll
      ).environment(\.layoutDirection, direction))
  }

  init(_ view: some View) {
    _ = NSApplication.shared
    host = NSHostingView(rootView: AnyView(view))
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
  }

  func settle() async throws {
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(150))
    host.layoutSubtreeIfNeeded()
    #expect(!window.isVisible && !window.isKeyWindow)
  }

  /// Drops at a part of the width of a card: 280 points wide, 24 apart, 24 from the edge.
  func drop(_ item: SidebarTransfer, onCard index: Int, fraction: CGFloat = 0.5) throws -> Bool {
    try drop(item, at: 24 + CGFloat(index) * 304 + 280 * fraction)
  }

  func drop(_ item: SidebarTransfer, at pointX: CGFloat) throws -> Bool {
    let point = NSPoint(x: pointX, y: 300)
    let receiver = try #require(
      receivers(host).last { $0.convert($0.bounds, to: host).contains(point) })
    let info = try OffscreenSidebarDrag(window: window, item: item)
    info.location = host.convert(point, to: nil)
    let operation = receiver.draggingEntered(info)
    _ = receiver.draggingUpdated(info)
    return !operation.isEmpty && receiver.prepareForDragOperation(info)
      && receiver.performDragOperation(info)
  }

  /// Holds a drag at this place of the window, without a drop.
  func hold(_ item: SidebarTransfer, at point: NSPoint) throws {
    let receiver = try #require(
      receivers(host).last { $0.convert($0.bounds, to: host).contains(point) })
    let info = try OffscreenSidebarDrag(window: window, item: item)
    info.location = host.convert(point, to: nil)
    _ = receiver.draggingEntered(info)
    _ = receiver.draggingUpdated(info)
  }

  /// Halfway up the overview.
  func color(atX pointX: CGFloat) throws -> NSColor {
    let picture = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: picture)
    let scale = CGFloat(picture.pixelsWide) / host.bounds.width
    return try #require(picture.colorAt(x: Int(pointX * scale), y: picture.pixelsHigh / 2))
  }

  func close() { window.close() }

  private func receivers(_ view: NSView) -> [NSView] {
    (view.registeredDraggedTypes.isEmpty ? [] : [view]) + view.subviews.flatMap(receivers)
  }
}
