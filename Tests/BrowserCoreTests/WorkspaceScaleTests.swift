// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserTestSupport
import Darwin
import Foundation
import Testing

@testable import BrowserCore

@Suite(.serialized)
struct WorkspaceScaleTests {
  @Test func projectsPinnedSplitsAndRoundTripsCompactJSON() throws {
    let session = try ScaleWorkspaceFixture.tenThousand.session()
    #expect(try ScaleWorkspaceFixture.tenThousand.session() == session)
    let tabs = session.spaces.flatMap(\.tabs)
    #expect(session.profiles.count == 10)
    #expect(session.spaces.count == 100)
    #expect(
      session.profiles.allSatisfy { profile in
        session.spaces.count { $0.profileID == profile.id } == 10
      })
    #expect(tabs.count == 10_000)
    #expect(tabs.count(where: \.keepAlive) == 50)
    #expect(tabs.count { $0.url.host() == "localhost" } == 200)
    #expect(
      session.spaces.allSatisfy { space in
        space.tabs.count == 100 && space.tabs.count(where: \.isPinned) == 10
          && space.folders.count == 3 && space.folders[1].parentID == space.folders[0].id
          && space.folders[2].parentID == space.folders[1].id && space.splits.count == 5
      })

    var workspace = try BrowserWorkspace(session: session)
    let secondID = try timed("project window", cpuBudget: .seconds(1)) {
      try workspace.addWindow(from: workspace.windows[0].id)
    }
    try timed("validate two windows", cpuBudget: .milliseconds(500)) { try workspace.validate() }
    let second = try #require(workspace.window(secondID))
    #expect(second.session.spaces.count == 100)
    #expect(
      second.session.spaces.allSatisfy {
        $0.tabs.count == 10 && $0.tabs.allSatisfy(\.isPinned) && $0.splits.count == 5
      })
    #expect(Set(second.pins.map(\.pinID)) == Set(tabs.filter(\.isPinned).map(\.id)))
    #expect(Set(second.pins.map(\.tabID)).isDisjoint(with: tabs.map(\.id)))

    var renamed = session
    let pin = try #require(session.spaces.last?.tabs.first)
    let didRename = renamed.renameTab(pin.id, to: "Shared pin")
    #expect(didRename)
    let change = try timed("update shared pin", cpuBudget: .seconds(1)) {
      try workspace.updateWindow(workspace.windows[0].id, session: renamed)
    }
    #expect(change == .structure)
    #expect(workspace.window(secondID)?.session.spaces.last?.tabs.first?.givenName == "Shared pin")

    let data = try timed("compact encode", cpuBudget: .milliseconds(500)) {
      try JSONEncoder().encode(workspace)
    }
    #expect(!data.contains(0x0A))
    let restored = try timed("decode", cpuBudget: .seconds(1)) {
      try JSONDecoder().decode(BrowserWorkspace.self, from: data)
    }
    #expect(restored == workspace)
  }

  @Test func findsLastOpenTabAmongLibraryResults() throws {
    let session = try ScaleWorkspaceFixture.tenThousand.session()
    let profile = session.selectedSpace.profileID
    let bookmarks = (0..<5_000).map { index in
      BrowserBookmark(
        id: UUID(uuidString: String(format: "00000009-0000-4000-8000-%012X", index))!,
        profileID: profile, parentID: nil, title: "Bookmark \(index)",
        address: "https://bookmarks.example/\(index)", depth: 1, path: "Bar", isPermanent: false)
    }
    let history = try (0..<25_000).map { index in
      try BrowserHistoryEntry(
        profileID: profile,
        payload: [
          "u": "https://history.example/\(index)", "t": "History \(index)", "n": 1,
          "v": [1_000.0 + Double(index)],
        ])
    }
    let lastSpace = try #require(session.spaces.last)
    let lastTab = try #require(lastSpace.tabs.last)
    let expected = CommandAction.tab(space: lastSpace.id, tab: lastTab.id)
    let results = try timed("search", cpuBudget: .milliseconds(750)) {
      CommandSearch.results(for: lastTab.title, in: session, bookmarks: bookmarks, history: history)
    }
    #expect(results.contains { $0.action == expected })
    let sections = try timed("launcher tabs", cpuBudget: .milliseconds(250)) {
      CommandLauncher.sections(for: lastTab.title, filter: .tabs, in: session)
    }
    #expect(sections.results.map(\.action) == [expected])
  }

  @Test func scrubsTwoDevelopmentPagesPerSpace() throws {
    let original = try ScaleWorkspaceFixture.tenThousand.session()
    var workspace = try BrowserWorkspace(session: original)
    let before = workspace.openAddresses
    let forgotten = Set(before.filter { $0.value.host() == "localhost" }.keys)
    #expect(forgotten.count == 200)
    #expect(original.closedTabs.count == 100)
    #expect(original.favoritePages.count == 10)

    // Navigate one pin per Space and every Favorite away from its saved address.
    var navigated = original
    let page = URL(string: "http://localhost:8000/forgotten")!
    for space in original.spaces {
      let pin = try #require(space.tabs.first)
      #expect(pin.isPinned)
      let changed = navigated.updateTab(pin.id, url: page, title: "Forgotten")
      #expect(changed)
    }
    for favorite in original.favorites {
      let changed = navigated.updateFavoritePage(favorite.id, url: page, title: "Forgotten")
      #expect(changed)
    }
    try workspace.updateWindow(workspace.windows[0].id, session: navigated)
    #expect(workspace.openAddresses.values.count { $0 == page } == 110)
    try timed("forget pages", cpuBudget: .seconds(1)) {
      workspace.forgetPages { tab, _ in tab.url.host() == "localhost" }
    }
    #expect(workspace.openAddresses == before.filter { !forgotten.contains($0.key) })
    let restored = workspace.windows[0].session
    #expect(restored.favoritePages == original.favoritePages)
    #expect(
      restored.spaces.flatMap(\.tabs).filter(\.isPinned)
        == original.spaces.flatMap(\.tabs).filter(\.isPinned))
    #expect(restored.closedTabs.count == 50)
    #expect(
      restored.closedTabs == original.closedTabs.filter { $0.tab.url.host() == "closed.example" })
    try workspace.validate()
  }

  // Synchronous work uses thread CPU time to exclude waits for a busy host. Only the serial
  // timing pass enforces debug budgets. Sanitizers and coverage change absolute timings.
  private func timed<T>(_ label: String, cpuBudget: Duration, _ operation: () throws -> T) throws
    -> T
  {
    let start = ContinuousClock.now
    let cpuStart = try threadCPUTime()
    let value = try operation()
    let cpu = try threadCPUTime() - cpuStart
    let elapsed = start.duration(to: .now)
    print("WorkspaceScaleTests \(label) elapsed=\(elapsed) cpu=\(cpu)")
    if BrowserTestEnvironment.assertsSpeedupRatios {
      #expect(cpu < cpuBudget, "\(label)")
    }
    return value
  }

  private func threadCPUTime() throws -> Duration {
    var stamp = timespec()
    try #require(clock_gettime(CLOCK_THREAD_CPUTIME_ID, &stamp) == 0)
    return .seconds(stamp.tv_sec) + .nanoseconds(stamp.tv_nsec)
  }
}
