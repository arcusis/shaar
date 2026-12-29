// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// The real sidebar in a window that is never shown.
/// Wheel events and animations need a screen that is on, so the list is moved directly here and
/// Reduce Motion is on where a test waits for a reveal.
@MainActor
private final class OffscreenSidebar {
  private final class Reported {
    var frames = SidebarRevealFrames()
  }

  let store: BrowserStore
  let tabs: [BrowserTab]
  private let window: NSWindow
  private let host: NSHostingView<AnyView>
  private let reported = Reported()

  init(
    tabCount: Int, reduceMotion: Bool, folderCount: Int = 0, pinnedCount: Int = 0,
    otherSpaces: Int = 1
  ) throws {
    _ = NSApplication.shared
    let profileID = UUID()
    let folders = (0..<folderCount).map { BrowserFolder(name: "Folder \($0)", isPinned: false) }
    tabs = (1...tabCount).map { number in
      let folder =
        folders.isEmpty || number % 10 > 0 ? nil : folders[number / 10 % folders.count].id
      return BrowserTab(
        url: URL(string: "https://site\(number).example")!, title: "Tab \(number)",
        isPinned: number <= pinnedCount, folderID: number <= pinnedCount ? nil : folder
      )
    }
    let space = BrowserSpace(
      profileID: profileID, name: "Work", symbol: "briefcase", tint: .ocean, tabs: tabs,
      selectedTabID: tabs[0].id, folders: folders)
    let others = (0..<otherSpaces).map {
      BrowserSpace(profileID: profileID, name: "Home \($0)", symbol: "house", tint: .forest)
    }
    store = BrowserStore(
      sessionFile: nil,
      session: try BrowserSession(
        profiles: [BrowserProfile(id: profileID, name: "Work")], spaces: [space] + others,
        selectedSpaceID: space.id))
    let reported = reported
    let view = BrowserSidebar(store: store)
      .onPreferenceChange(SidebarOrdinaryRevealFramesPreferenceKey.self) { reported.frames = $0 }
      .environment(
        \.browserChromeAccessibilityOverrides,
        BrowserChromeAccessibilityOverrides(reduceMotion: reduceMotion))
    let size = NSSize(width: BrowserChromeLayout.sidebarWidth, height: 700)
    host = NSHostingView(rootView: AnyView(view))
    window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    host.frame = NSRect(origin: .zero, size: size)
  }

  func close() { window.close() }

  /// The list shows the selected tab when it appears; that has to be over before a test moves it.
  func waitForTheFirstReveal() async {
    _ = await eventually { showsInFull(tabs[0]) }
    await wait(.milliseconds(200))
  }

  /// Looked up each time, because a rebuilt list has a new scroll view.
  var list: NSScrollView? {
    host.layoutSubtreeIfNeeded()
    return host.firstDescendant(of: NSScrollView.self)
  }
  /// Where the list begins, from the upper edge of the sidebar.
  var listTop: CGFloat {
    guard let list else { return -1 }
    let frame = list.convert(list.bounds, to: host)
    return host.isFlipped ? frame.minY : host.bounds.height - frame.maxY
  }
  var offset: CGFloat { list?.contentView.bounds.minY ?? -1 }
  var contentHeight: CGFloat { list?.documentView?.frame.height ?? 0 }
  var viewportHeight: CGFloat { list?.contentView.bounds.height ?? 0 }
  var endOffset: CGFloat { contentHeight - viewportHeight }

  func select(_ tab: BrowserTab) {
    store.perform(.tab(space: store.session.selectedSpaceID, tab: tab.id))
  }

  /// Whether the selected tab stands in the list in full, clear of both faded edges.
  func showsInFull(_ tab: BrowserTab) -> Bool {
    host.layoutSubtreeIfNeeded()
    let row = reported.frames.selected.offsetBy(dx: 0, dy: -offset)
    let clearance = SidebarScrollTracker.edgeClearance - 0.5
    return reported.frames.selectedID == tab.id && row.height == SidebarRowGroup.rowHeight
      && row.minY >= clearance && row.maxY <= viewportHeight - clearance
  }

  /// Waits for the time and for enough layouts: on a busy Mac the time alone can hold only one.
  func wait(_ time: Duration) async {
    let end = ContinuousClock.now + time
    var layouts = 0
    while ContinuousClock.now < end || layouts < 15 {
      layouts += 1
      host.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
      try? await Task.sleep(for: .milliseconds(8))
    }
  }

  /// Moves the list as far as a person can: not above its start and not below its end.
  func scroll(to target: CGFloat) async {
    guard let list else { return }
    list.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, target), endOffset)))
    list.reflectScrolledClipView(list.contentView)
    await wait(.milliseconds(50))
  }
}

@Suite(.serialized) @MainActor
struct SidebarTabScrollTests {
  /// A tab that is let go where it was taken would land on another row (and make a split) if the
  /// list moved in between.
  @Test func theListStaysInPlaceWhenADragBegins() async throws {
    let sidebar = try OffscreenSidebar(tabCount: 12, reduceMotion: true)
    defer { sidebar.close() }
    await sidebar.waitForTheFirstReveal()
    let (store, top, height) = (sidebar.store, sidebar.listTop, sidebar.contentHeight)
    #expect(top > 0 && height > 0 && store.profileFavorites.isEmpty)
    #expect(!sidebar.tabs.contains { $0.isPinned })

    // The places for the first favorite and for the first pinned tab listen to one of these each.
    store.tabDrag = .init(tabID: sidebar.tabs[3].id, fromSplitPane: false)
    store.sidebarDrag = .tab(
      sessionID: store.dragSessionID, sourceSpaceID: store.session.selectedSpaceID,
      tabID: sidebar.tabs[3].id)
    await sidebar.wait(.milliseconds(400))
    #expect(sidebar.listTop == top && sidebar.contentHeight == height)

    store.tabDrag = nil
    store.sidebarDrag = nil
    await sidebar.wait(.milliseconds(400))
    #expect(sidebar.listTop == top && sidebar.contentHeight == height)
  }

  @Test(arguments: [21, 60, 200])
  func theLastTabIsInFullViewAtTheEndOfTheList(tabCount: Int) async throws {
    let sidebar = try OffscreenSidebar(tabCount: tabCount, reduceMotion: true)
    defer { sidebar.close() }
    await sidebar.waitForTheFirstReveal()
    let end = sidebar.endOffset
    await sidebar.scroll(to: end)
    // The tab already stands in full view, so selecting it leaves the list alone.
    sidebar.select(sidebar.tabs[tabCount - 1])
    #expect(await eventually { sidebar.showsInFull(sidebar.tabs[tabCount - 1]) })
    #expect(sidebar.offset == end)
    #expect(sidebar.endOffset == end)
  }

  /// Mixed lists contain both LazyVStack tab runs and non-run folder groups; without Reduce Motion
  /// the list still renders both branches and preserves its exact height across scrolling.
  @Test func aMixedListWithoutReduceMotionPreservesHeight() async throws {
    let sidebar = try OffscreenSidebar(tabCount: 60, reduceMotion: false, folderCount: 2)
    defer { sidebar.close() }
    await sidebar.wait(.milliseconds(200))
    let height = sidebar.contentHeight
    #expect(height > sidebar.viewportHeight)
    await sidebar.scroll(to: sidebar.endOffset)
    #expect(sidebar.contentHeight == height)
    await sidebar.scroll(to: 0)
    #expect(sidebar.contentHeight == height)
  }

  /// The list once stopped above its last tabs after this, because it took itself for shorter.
  @Test(arguments: [21, 60, 200])
  func aFarSelectionLeavesTheHeightOfTheListRight(tabCount: Int) async throws {
    let sidebar = try OffscreenSidebar(tabCount: tabCount, reduceMotion: true)
    defer { sidebar.close() }
    let height = sidebar.contentHeight
    for index in [tabCount - 6, tabCount - 1, 0] {
      sidebar.select(sidebar.tabs[index])
      #expect(await eventually { sidebar.showsInFull(sidebar.tabs[index]) }, "tab \(index + 1)")
      #expect(sidebar.contentHeight == height)
    }
  }

  @Test func theHeightOfTheListIsNeverAGuess() async throws {
    let sidebar = try OffscreenSidebar(tabCount: 120, reduceMotion: true, folderCount: 2)
    defer { sidebar.close() }
    let store = sidebar.store
    let spaceID = store.session.selectedSpaceID
    let otherID = store.session.spaces[1].id
    let folderID = store.session.selectedSpace.folders[0].id
    let changes: [(String, () -> Void)] = [
      ("select", { sidebar.select(sidebar.tabs[60]) }),
      ("open", { for _ in 0..<6 { Self.openTab(in: store) } }),
      ("close", { for tab in sidebar.tabs[20..<26] { store.closeTab(tab.id) } }),
      ("pin", { store.togglePin(sidebar.tabs[2].id) }),
      (
        "move",
        { store.moveTab(sidebar.tabs[3].id, from: spaceID, to: spaceID, folderID: folderID) }
      ),
      ("fold", { store.toggleFolder(folderID, in: spaceID) }),
      ("unfold", { store.toggleFolder(folderID, in: spaceID) }),
      ("player", { Self.playMedia(in: store, tab: sidebar.tabs[5]) }),
      (
        "Space",
        {
          store.perform(.space(otherID))
          store.perform(.space(spaceID))
        }
      ),
    ]
    for (name, change) in changes {
      change()
      await sidebar.wait(.milliseconds(400))
      let height = sidebar.contentHeight
      for part in [0.25, 0.5, 0.75, 1, 0] {
        await sidebar.scroll(to: sidebar.endOffset * part)
        #expect(sidebar.contentHeight == height, "after: \(name)")
      }
    }
  }

  @Test(arguments: [false, true])
  func theListStaysWhereItIsWhenTabsChange(reduceMotion: Bool) async throws {
    let sidebar = try OffscreenSidebar(tabCount: 60, reduceMotion: reduceMotion)
    defer { sidebar.close() }
    let store = sidebar.store
    let tab = sidebar.tabs[9]
    await sidebar.waitForTheFirstReveal()
    await sidebar.scroll(to: 300)
    let list = sidebar.list
    let changes: [(String, () -> Void)] = [
      ("title", { _ = store.session.updateTab(tab.id, url: tab.url, title: "New title") }),
      ("sleep", { store.noteTabSleeping(tab.id) }),
      ("wake", { store.noteTabAwake(tab.id) }),
      ("player appears", { Self.playMedia(in: store, tab: tab) }),
      ("player goes", { store.media.update(tab.id, state: nil) }),
      ("tab opens", { Self.openTab(in: store) }),
      ("tab closes", { store.closeTab(sidebar.tabs[50].id) }),
    ]
    for (name, change) in changes {
      change()
      await sidebar.wait(.milliseconds(400))
      #expect(sidebar.offset == 300, "\(name)")
      #expect(sidebar.list === list, "the list was built again: \(name)")
    }
  }

  /// Tab 1 is selected and out of view.
  @Test(arguments: [false, true])
  func theListStaysWhereItIsWhenAnotherSpaceWasInFront(reduceMotion: Bool) async throws {
    let sidebar = try OffscreenSidebar(tabCount: 60, reduceMotion: reduceMotion)
    defer { sidebar.close() }
    await sidebar.waitForTheFirstReveal()
    await sidebar.scroll(to: 600)
    for _ in 1...2 {
      for space in sidebar.store.session.spaces.reversed() {
        sidebar.store.perform(.space(space.id))
        await sidebar.wait(.milliseconds(800))
      }
      #expect(sidebar.offset == 600)
    }
  }

  /// The list of a Space that is far from the one in front is gone, and is built again later.
  @Test(arguments: [false, true])
  func aListThatIsBuiltAgainStandsWhereItWas(reduceMotion: Bool) async throws {
    let sidebar = try OffscreenSidebar(tabCount: 60, reduceMotion: reduceMotion, otherSpaces: 8)
    defer { sidebar.close() }
    let store = sidebar.store
    let spaces = store.session.spaces.map(\.id)
    await sidebar.waitForTheFirstReveal()
    await sidebar.scroll(to: 600)
    let list = sidebar.list
    for tabsComeInAbove in [false, true] {
      for id in [spaces[5], spaces[7]] {
        store.perform(.space(id))
        await sidebar.wait(.milliseconds(50))
      }
      if tabsComeInAbove {
        for tab in sidebar.tabs[50...52] {
          let moved = store.session.moveTab(
            tab.id, from: spaces[0], to: spaces[0], before: sidebar.tabs[1].id)
          #expect(moved)
        }
      }
      store.perform(.space(spaces[0]))
      // Longer than the list waits before it moves on its own.
      await sidebar.wait(.milliseconds(700))
      #expect(sidebar.offset == 600)
    }
    #expect(sidebar.list !== list)
  }

  @Test func aTabChosenRightBeforeLeavingIsShownLater() async throws {
    let sidebar = try OffscreenSidebar(tabCount: 60, reduceMotion: true, otherSpaces: 8)
    defer { sidebar.close() }
    let store = sidebar.store
    let spaces = store.session.spaces.map(\.id)
    await sidebar.waitForTheFirstReveal()
    sidebar.select(sidebar.tabs[50])
    for id in [spaces[4], spaces[7]] {
      _ = sidebar.list
      store.perform(.space(id))
    }
    await sidebar.wait(.milliseconds(300))
    store.perform(.space(spaces[0]))
    #expect(await eventually { sidebar.showsInFull(sidebar.tabs[50]) })
  }

  @Test(arguments: [0, 40], [1, 8])
  func aTabChosenFromAnotherSpaceIsShown(index: Int, otherSpaces: Int) async throws {
    let sidebar = try OffscreenSidebar(
      tabCount: 60, reduceMotion: true, otherSpaces: otherSpaces)
    defer { sidebar.close() }
    let store = sidebar.store
    let home = store.session.spaces[0].id
    let tab = sidebar.tabs[index]
    await sidebar.waitForTheFirstReveal()
    // Each time counts, also when the tab was the selected one before.
    for _ in 1...2 {
      await sidebar.scroll(to: index == 0 ? 600 : 0)
      for space in store.session.spaces.suffix(2) where space.id != home {
        store.perform(.space(space.id))
        await sidebar.wait(.milliseconds(50))
      }
      store.perform(.tab(space: home, tab: tab.id))
      #expect(await eventually { sidebar.showsInFull(tab) })
    }
  }

  @Test(arguments: [0, 25])
  func aSelectedTabIsShownClearOfTheFades(pinnedCount: Int) async throws {
    let sidebar = try OffscreenSidebar(
      tabCount: 60, reduceMotion: true, pinnedCount: pinnedCount)
    defer { sidebar.close() }
    for index in [59, 0, 30, 31, 58, 59] {
      sidebar.select(sidebar.tabs[index])
      #expect(
        await eventually { sidebar.showsInFull(sidebar.tabs[index]) }, "tab \(index + 1)")
    }
  }

  private static func openTab(in store: BrowserStore) {
    _ = store.session.insertNativeTab(
      BrowserTab(url: URL(string: "https://opened.example")!, title: "Opened"),
      profileID: store.session.selectedSpace.profileID, openerID: nil, foreground: false)
  }

  private static func playMedia(in store: BrowserStore, tab: BrowserTab) {
    store.media.update(
      tab.id,
      state: MediaSessionState(
        playbackState: .playing, title: "Song", artist: "Band", actions: [.play, .pause]))
  }
}

@Suite @MainActor
struct SidebarScrollTrackerTests {
  @Test func deletingASpaceReleasesOnlyItsScrollTracker() {
    let places = SidebarScrollPlaces()
    let removed = UUID()
    let kept = UUID()
    weak var released: SidebarScrollTracker?
    released = places.tracker(for: removed)
    let original = places.tracker(for: kept)
    #expect(released != nil)
    places.keepSpaces([kept])
    #expect(released == nil)
    #expect(places.tracker(for: kept) === original)
  }

  private let tab = BrowserTab(url: URL(string: "https://site.example")!, title: "Tab")

  /// A list 400 pt high that has scrolled to `offset`, with one tab whose place is not known yet.
  private func tracker(offset: CGFloat) -> SidebarScrollTracker {
    let tracker = SidebarScrollTracker()
    tracker.visibleAreaChanged(to: CGRect(x: 0, y: offset, width: 180, height: 400))
    tracker.groupsChanged(
      to: SidebarRowGroup.groups(
        [.tab(tab, depth: 0)], in: .today, tabIndex: SidebarTabIndex(tabs: [tab])))
    return tracker
  }

  private func place(_ tracker: SidebarScrollTracker, at top: CGFloat) {
    tracker.groupMoved("today-after-start", to: top)
  }

  @Test func aRowInFullViewDoesNotMoveTheList() {
    let tracker = tracker(offset: 100)
    #expect(tracker.offsetRevealing(rowTop: 120) == nil)
    #expect(tracker.offsetRevealing(rowTop: 446) == nil)
  }

  @Test func aRowUnderAFadeMovesTheListByTheSmallestDistance() {
    let tracker = tracker(offset: 100)
    #expect(tracker.offsetRevealing(rowTop: 119) == 99)
    #expect(tracker.offsetRevealing(rowTop: 447) == 101)
    #expect(tracker.offsetRevealing(rowTop: 5) == 0)
  }

  @Test func aRevealThatItsListDidNotLiveToSeeIsAskedForAgain() async {
    let tracker = tracker(offset: 0)
    var movedTheOldList = false
    tracker.noteShown(tab.id, arrival: nil)
    tracker.scheduleReveal(of: tab.id) { _ in movedTheOldList = true }
    tracker.disappeared()
    try? await Task.sleep(for: .milliseconds(100))
    place(tracker, at: 900)
    #expect(tracker.appeared(selecting: tab.id, arrival: nil))
    #expect(!movedTheOldList)
    #expect(tracker.offset == 0)
    #expect(!tracker.appeared(selecting: tab.id, arrival: nil))
  }

  @Test func aRevealWaitsUntilTheRowHasAPlace() async {
    let tracker = tracker(offset: 0)
    var target: UnitPoint?
    tracker.scheduleReveal(of: tab.id) { target = $0 }
    try? await Task.sleep(for: .milliseconds(100))
    #expect(target == nil)
    place(tracker, at: 1000)
    #expect(await eventually { target != nil })
    // The row starts 346 pt below the top of the view, which leaves 20 pt under it.
    #expect(target == UnitPoint(x: 0, y: 346.0 / 362.0))
  }

  /// The field for a new folder has the keyboard, so nothing holds the list back.
  @Test func theFieldForANewFolderIsShownOnceItHasAPlace() {
    let tracker = tracker(offset: 600)
    tracker.scrollPhaseChanged(to: .interacting)
    var target: UnitPoint?
    tracker.revealNewFolder { target = $0 }
    #expect(target == nil)
    tracker.groupMoved(SidebarScrollTracker.newFolderPlace, to: 46)
    // 20 pt below the top of the view, clear of the fade.
    #expect(target == UnitPoint(x: 0, y: 20.0 / 368.0))
    #expect(tracker.offset == 26)

    target = nil
    tracker.revealNewFolder { target = $0 }
    #expect(target == nil, "It already is in full view")
  }

  /// The list reports its new place late on a busy Mac, and passes others while it is animated.
  @Test(arguments: [nil, 300.0])
  func aRevealCountsFromWhereTheLastOneTakesTheList(reported: CGFloat?) async {
    let tabs = (1...40).map {
      BrowserTab(url: URL(string: "https://site\($0).example")!, title: "Tab \($0)")
    }
    let tracker = tracker(offset: 0)
    tracker.groupsChanged(
      to: SidebarRowGroup.groups(
        tabs.map { .tab($0, depth: 0) }, in: .today, tabIndex: SidebarTabIndex(tabs: tabs)))
    place(tracker, at: 50)
    var target: UnitPoint?
    tracker.scheduleReveal(of: tabs[39].id) { target = $0 }
    #expect(await eventually { target != nil })
    target = nil
    if let reported {
      tracker.visibleAreaChanged(to: CGRect(x: 0, y: reported, width: 180, height: 400))
    }
    // Tab 9 is in full view where the list was reported last, but not where it goes.
    tracker.scheduleReveal(of: tabs[8].id) { target = $0 }
    #expect(await eventually(within: .seconds(5)) { target != nil })
    #expect(abs((target?.y ?? 0) - 20.0 / 362.0) < 0.001)
  }

  /// A swipe over the list can keep the end of the gesture from it.
  @Test func aGestureWithoutAnEndDoesNotHoldTheListForGood() async {
    let tracker = tracker(offset: 0)
    place(tracker, at: 1000)
    tracker.scrollPhaseChanged(to: .interacting)
    let start = ContinuousClock.now
    var target: UnitPoint?
    tracker.scheduleReveal(of: tab.id) { target = $0 }
    #expect(await eventually { target != nil })
    #expect(ContinuousClock.now - start >= .milliseconds(500))
  }

  @Test func scrollingThatStartsAfterASelectionDropsTheReveal() async {
    let tracker = tracker(offset: 0)
    place(tracker, at: 1000)
    var target: UnitPoint?
    tracker.scheduleReveal(of: tab.id) { target = $0 }
    tracker.scrollPhaseChanged(to: .interacting)
    tracker.scrollPhaseChanged(to: .idle)
    try? await Task.sleep(for: SidebarScrollTracker.personHold + .milliseconds(200))
    #expect(target == nil)
  }
}

@Suite struct SidebarRowGroupTests {
  private func tab(_ number: Int) -> BrowserTab {
    BrowserTab(url: URL(string: "https://site\(number).example")!, title: "Tab \(number)")
  }

  @Test func foldersAndSplitsStandBetweenRunsOfOrdinaryTabs() {
    let tabs = (0..<6).map(tab)
    let folder = BrowserFolder(name: "Folder")
    let split = BrowserSplit(tabIDs: [tabs[2].id, tabs[3].id])
    let items: [PinnedSidebarItem] =
      tabs[0..<5].map { .tab($0, depth: 0) } + [.folder(folder, depth: 0), .tab(tabs[5], depth: 1)]
    let groups = SidebarRowGroup.groups(
      items, in: .today, tabIndex: SidebarTabIndex(tabs: tabs, splits: [split]))

    #expect(groups.map(\.isRun) == [true, false, true, false, true])
    #expect(groups.map(\.items.count) == [2, 1, 1, 1, 1])
    #expect(Set(groups.map(\.id)).count == groups.count)
    #expect(groups[0].runHeight == 72)
    #expect(groups[0].rowOffset(of: tabs[1].id) == 38)
    #expect(groups[0].rowOffset(of: tabs[4].id) == nil)
  }

  /// A run with another name is another view: its rows would go and come instead of moving.
  @Test func aRunKeepsItsNameWhenAFolderAboveItChanges() {
    let tabs = (0..<4).map(tab)
    let (work, specs, plans) = (
      BrowserFolder(name: "Work"), BrowserFolder(name: "Specs"), BrowserFolder(name: "Plans")
    )
    func names(_ inner: [PinnedSidebarItem]) -> [String] {
      let items =
        [.tab(tabs[0], depth: 0), .folder(work, depth: 0)] + inner + [.tab(tabs[1], depth: 1)]
      return SidebarRowGroup.groups(items, in: .pinned, tabIndex: SidebarTabIndex(tabs: tabs))
        .map(\.id)
    }
    let closed = names([.folder(specs, depth: 1)])
    let open = names([.folder(specs, depth: 1), .tab(tabs[2], depth: 2), .tab(tabs[3], depth: 2)])
    let more = names([.folder(specs, depth: 1), .folder(plans, depth: 1)])
    #expect(closed.count == 4 && open.count == 5 && Set(open).count == 5)
    #expect([closed.last, open.last, more.last] == Array(repeating: names([]).last, count: 3))
  }

  @Test func theHeightOfEachGroupIsKnown() {
    let tabs = (0..<5).map(tab)
    let (full, empty) = (BrowserFolder(name: "Full"), BrowserFolder(name: "Empty"))
    var inside = tabs[4]
    inside.folderID = full.id
    let space = BrowserSpace(
      profileID: UUID(), name: "Home", symbol: "house", tint: .ocean,
      tabs: tabs.dropLast() + [inside], folders: [full, empty],
      splits: [BrowserSplit(tabIDs: [tabs[2].id, tabs[3].id])])
    let items: [PinnedSidebarItem] =
      tabs[0..<4].map { .tab($0, depth: 0) } + [.folder(full, depth: 0), .folder(empty, depth: 0)]
    let groups = SidebarRowGroup.groups(
      items, in: .today, tabIndex: SidebarTabIndex(tabs: tabs, splits: space.splits),
      folderRowIndex: SidebarFolderRowIndex(space: space, activeFolderID: nil))
    #expect(groups.map(\.height) == [72, 36, 32, 47])
  }

  @Test func aRunKeepsItsNameWhenItsFirstTabCloses() {
    let tabs = (0..<3).map(tab)
    func name(_ tabs: [BrowserTab]) -> String? {
      SidebarRowGroup.groups(
        tabs.map { .tab($0, depth: 0) }, in: .today, tabIndex: SidebarTabIndex(tabs: tabs)
      ).first?.id
    }
    #expect(name(tabs) == name(Array(tabs.dropFirst())))
  }
}
