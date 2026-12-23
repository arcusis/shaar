// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// The real sidebar with many Spaces, in a window that is never shown. It counts what is built.
@MainActor
final class CountedSidebar {
  let store: BrowserStore
  let work = SidebarWork()
  private let window: NSWindow
  private let host: NSHostingView<AnyView>

  init(
    tabCount: Int, spaceCount: Int = 30, reduceMotion: Bool = false,
    pagerState: SpacePagerState? = nil
  ) throws {
    _ = NSApplication.shared
    store = BrowserStore(
      sessionFile: nil, session: try Self.session(tabCount: tabCount, spaceCount: spaceCount))
    let view = BrowserSidebar(store: store, pagerState: pagerState)
      .environment(\.sidebarWork, work)
      .environment(
        \.browserChromeAccessibilityOverrides,
        BrowserChromeAccessibilityOverrides(reduceMotion: reduceMotion))
    let size = NSSize(width: BrowserChromeLayout.sidebarWidth, height: 900)
    host = NSHostingView(rootView: AnyView(view))
    window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    host.frame = NSRect(origin: .zero, size: size)
  }

  func close() { window.close() }

  /// Half of the tabs stand in the first Space, and the others are spread over the rest.
  static func session(tabCount: Int, spaceCount: Int) throws -> BrowserSession {
    let profileID = UUID()
    let others = max(1, tabCount / 2 / max(1, spaceCount - 1))
    let spaces = (0..<spaceCount).map {
      space($0, profileID: profileID, tabCount: $0 == 0 ? tabCount / 2 : others)
    }
    return try BrowserSession(
      profiles: [BrowserProfile(id: profileID, name: "Work")], spaces: spaces,
      selectedSpaceID: spaces[0].id)
  }

  /// A tenth of the tabs is pinned, a tenth stands in folders, and there is one split.
  private static func space(_ number: Int, profileID: UUID, tabCount: Int) -> BrowserSpace {
    let folders = (0..<3).map { BrowserFolder(name: "Folder \($0)", isPinned: $0 == 0) }
    let tabs = (0..<tabCount).map { index in
      let isPinned = index % 10 == 1
      let folder =
        index % 20 == 11 ? folders[0].id : index % 10 == 5 ? folders[1 + index / 10 % 2].id : nil
      return BrowserTab(
        url: URL(string: "https://site\(index).space\(number).example")!,
        title: "Tab \(index) of \(number)", isPinned: isPinned, folderID: folder)
    }
    return BrowserSpace(
      profileID: profileID, name: "Space \(number)", symbol: "briefcase", tint: .ocean, tabs: tabs,
      selectedTabID: tabs.first?.id, folders: folders,
      splits: tabCount > 8 ? [BrowserSplit(tabIDs: [tabs[3].id, tabs[4].id])] : [])
  }

  /// Lets everything that waits be drawn, until nothing is built any more.
  func settle() async {
    var quiet = 0
    while quiet < 12 {
      let before = (work.lists, work.rows)
      draw()
      try? await Task.sleep(for: .milliseconds(8))
      quiet = before == (work.lists, work.rows) ? quiet + 1 : 0
    }
  }

  private func draw() {
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
  }

  struct Cost {
    var lists = 0
    var rows = 0
    var milliseconds = 0.0
  }

  /// What one change makes the sidebar build, and the processor time of the main thread.
  func cost(of change: () -> Void) async -> Cost {
    await settle()
    (work.lists, work.rows) = (0, 0)
    let start = Self.threadMilliseconds
    change()
    draw()
    let first = Self.threadMilliseconds - start
    await settle()
    return Cost(lists: work.lists, rows: work.rows, milliseconds: first)
  }

  static var threadMilliseconds: Double {
    Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6
  }
}

/// Work is counted here and not timed, so the tests hold on any machine.
@Suite(.serialized) @MainActor
struct SidebarWorkTests {
  /// All tabs of the first Space are in view: 0 is selected, 3 and 4 are a split.
  private func sidebar() async throws -> CountedSidebar {
    let sidebar = try CountedSidebar(tabCount: 24, spaceCount: 4)
    // SwiftUI compares nothing yet on the first update after the start.
    let store = sidebar.store
    for space in store.session.spaces {
      _ = await sidebar.cost {
        _ = store.session.updateTab(space.tabs[2].id, url: space.tabs[2].url, title: "Warm")
      }
    }
    return sidebar
  }

  @Test func aNewTitleBuildsOneRow() async throws {
    let sidebar = try await sidebar()
    defer { sidebar.close() }
    let tabs = sidebar.store.session.selectedSpace.tabs
    for tab in [tabs[1], tabs[4], tabs[6]] {
      let cost = await sidebar.cost {
        _ = sidebar.store.session.updateTab(tab.id, url: tab.url, title: "New title")
      }
      #expect(cost.rows == 1, "\(tab.title)")
    }
  }

  @Test func aTabThatFallsAsleepBuildsOneRow() async throws {
    let sidebar = try await sidebar()
    defer { sidebar.close() }
    let tab = sidebar.store.session.selectedSpace.tabs[6]
    #expect(await sidebar.cost { sidebar.store.noteTabSleeping(tab.id) }.rows == 1)
    #expect(await sidebar.cost { sidebar.store.noteTabAwake(tab.id) }.rows == 1)
  }

  @Test func aSelectionBuildsTheRowItLeavesAndTheRowItReaches() async throws {
    let sidebar = try await sidebar()
    defer { sidebar.close() }
    let store = sidebar.store
    let space = store.session.selectedSpace
    let cost = await sidebar.cost {
      store.perform(.tab(space: space.id, tab: space.tabs[6].id))
    }
    #expect(cost.rows == 2)
  }

  @Test func aTabThatOpensOrClosesLeavesTheOtherRowsAlone() async throws {
    let sidebar = try await sidebar()
    defer { sidebar.close() }
    let store = sidebar.store
    let opened = await sidebar.cost {
      _ = store.session.insertNativeTab(
        BrowserTab(url: URL(string: "https://opened.example")!, title: "Opened"),
        profileID: store.session.selectedSpace.profileID, openerID: nil, foreground: false)
    }
    #expect(opened.rows == 1)
    let tab = store.session.selectedSpace.tabs[6]
    #expect(await sidebar.cost { store.closeTab(tab.id) }.rows == 0)
  }

  @Test func aChangeInOneSpaceBuildsTheListOfThatSpace() async throws {
    let sidebar = try await sidebar()
    defer { sidebar.close() }
    let store = sidebar.store
    let spaces = store.session.spaces
    for (space, lists) in [(spaces[0], 1), (spaces[1], 1), (spaces[2], 0)] {
      let tab = space.tabs[2]
      let title = await sidebar.cost {
        _ = store.session.updateTab(tab.id, url: tab.url, title: "New title")
      }
      #expect(title.lists == lists)
    }
    let selection = await sidebar.cost {
      store.perform(.tab(space: spaces[0].id, tab: spaces[0].tabs[6].id))
    }
    #expect(selection.lists == 1)
    let sleep = await sidebar.cost { store.noteTabSleeping(spaces[0].tabs[6].id) }
    #expect(sleep.lists == 0)
  }

  @Test func onlySpacesThatCanComeIntoViewHaveAList() async throws {
    let sidebar = try CountedSidebar(tabCount: 60, spaceCount: 12)
    defer { sidebar.close() }
    await sidebar.settle()
    #expect(sidebar.work.lists == 2)
    let store = sidebar.store
    // The list it leaves, the one it goes to, and one new neighbour, however far it goes.
    for number in [1, 6, 11, 0] {
      let id = store.session.spaces[number].id
      #expect(await sidebar.cost { store.perform(.space(id)) }.lists <= 3)
    }
  }

  @Test func aSwipeBetweenSpacesBuildsNoList() async throws {
    let pager = SpacePagerState()
    let sidebar = try CountedSidebar(tabCount: 24, spaceCount: 4, pagerState: pager)
    defer { sidebar.close() }
    let cost = await sidebar.cost {
      pager.begin()
      pager.move(delta: -40, timestamp: 1, index: 0, count: 4)
    }
    #expect(pager.offset != 0)
    #expect(cost.lists == 0)
  }

  @Test func aDragOverTheListBuildsNoRow() async throws {
    let sidebar = try await sidebar()
    defer { sidebar.close() }
    let store = sidebar.store
    let space = store.session.selectedSpace
    let cost = await sidebar.cost {
      _ = store.beginTabDrag(space.tabs[6].id, spaceID: space.id, fromSplitPane: false)
    }
    #expect(cost.rows == 0)
  }
}

@Suite(.serialized) @MainActor
struct SidebarWorkBenchmark {
  /// The number of tabs to measure with. Nothing is measured without it.
  nonisolated private static let tabCount = ProcessInfo.processInfo.environment[
    "SIDEBAR_BENCHMARK_TABS"
  ]
  .flatMap(Int.init)

  @Test(.enabled(if: tabCount != nil))
  func sidebarChangeBenchmark() async throws {
    let tabCount = try #require(Self.tabCount)
    let pager = SpacePagerState()
    let start = CountedSidebar.threadMilliseconds
    let sidebar = try CountedSidebar(tabCount: tabCount, pagerState: pager)
    defer { sidebar.close() }
    await sidebar.settle()
    print(
      "SIDEBAR tabs=\(tabCount) start: lists=\(sidebar.work.lists) rows=\(sidebar.work.rows)"
        + " ms=\(CountedSidebar.threadMilliseconds - start)")
    let store = sidebar.store
    let home = store.session.selectedSpace
    let hidden = store.session.spaces[7]
    let ordinary = home.tabs.filter { !$0.isPinned && $0.folderID == nil }
    var number = 0
    let changes: [(String, () -> Void)] = [
      (
        "title of a visible tab",
        {
          number += 1
          _ = store.session.updateTab(ordinary[0].id, url: ordinary[0].url, title: "T\(number)")
        }
      ),
      (
        "title of a tab out of view",
        {
          number += 1
          _ = store.session.updateTab(
            ordinary.last!.id, url: ordinary.last!.url, title: "T\(number)")
        }
      ),
      (
        "title in another Space",
        {
          number += 1
          _ = store.session.updateTab(
            hidden.tabs[0].id, url: hidden.tabs[0].url, title: "T\(number)")
        }
      ),
      (
        "sleep or wake",
        {
          let id = ordinary[5].id
          store.sleepingTabIDs.contains(id) ? store.noteTabAwake(id) : store.noteTabSleeping(id)
        }
      ),
      (
        "sound starts or stops",
        {
          let id = ordinary[6].id
          store.media.update(
            id,
            state: store.media.sessions[id] != nil
              ? nil
              : MediaSessionState(
                playbackState: .playing, title: "Song", artist: "Band", actions: [.play, .pause]))
        }
      ),
      (
        "select",
        {
          number += 1
          store.perform(.tab(space: home.id, tab: ordinary[number % 6].id))
        }
      ),
      (
        "open",
        {
          _ = store.session.insertNativeTab(
            BrowserTab(url: URL(string: "https://opened.example")!, title: "Opened"),
            profileID: home.profileID, openerID: nil, foreground: false)
        }
      ),
      (
        "close",
        {
          if let last = store.session.selectedSpace.tabs.last(where: { !$0.isPinned }) {
            store.closeTab(last.id)
          }
        }
      ),
      (
        "move",
        {
          number += 1
          let before = number.isMultiple(of: 2) ? ordinary[2].id : ordinary[6].id
          store.moveTab(ordinary[5].id, from: home.id, to: home.id, before: before)
        }
      ),
      (
        "search a letter",
        {
          if !store.commandIsOpen { store.showCommand() }
          store.commandQuery += "t"
        }
      ),
      (
        "command bar opens or closes",
        {
          if store.commandIsOpen { store.commandIsOpen = false } else { store.showCommand() }
        }
      ),
      (
        "drag starts",
        { _ = store.beginTabDrag(ordinary[1].id, spaceID: home.id, fromSplitPane: false) }
      ),
      (
        "swipe step",
        {
          number += 1
          pager.move(delta: -3, timestamp: Double(number), index: 0, count: 30)
        }
      ),
      ("swipe back", { pager.finish(store: store, cancelled: true) }),
      (
        "switch Space",
        {
          let next = store.session.selectedSpaceID == home.id ? hidden.id : home.id
          store.perform(.space(next))
        }
      ),
    ]
    for (name, change) in changes {
      var costs: [CountedSidebar.Cost] = []
      for _ in 0..<3 { costs.append(await sidebar.cost(of: change)) }
      let last = costs[2]
      let time = costs.map(\.milliseconds).sorted()[1]
      print("SIDEBAR tabs=\(tabCount) \(name): lists=\(last.lists) rows=\(last.rows) ms=\(time)")
    }
  }
}
