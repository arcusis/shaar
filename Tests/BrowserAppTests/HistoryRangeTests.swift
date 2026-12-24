// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct HistoryRangeTests {
  private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

  @Test func eachRangeStartsWhereItsNameSays() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "Asia/Jerusalem"))
    func date(_ day: Int, _ hour: Int, _ minute: Int = 0) throws -> Date {
      try #require(
        calendar.date(
          from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)))
    }
    let now = try date(24, 0, 30)

    #expect(HistoryRange.lastHour.start(at: now, calendar: calendar) == (try date(23, 23, 30)))
    #expect(HistoryRange.today.start(at: now, calendar: calendar) == (try date(24, 0)))
    #expect(HistoryRange.lastSevenDays.start(at: now, calendar: calendar) == (try date(17, 0, 30)))
    #expect(HistoryRange.everything.start(at: now, calendar: calendar) == nil)
  }

  @Test func eachRangeHasItsOwnName() {
    #expect(Set(HistoryRange.allCases.map(\.title)).count == HistoryRange.allCases.count)
  }

  @Test(arguments: [
    (HistoryRange.lastSevenDays, ["30", "8"]), (.everything, []),
  ])
  func aRangeReachesTheEngineAndTheClosedTabs(_ range: HistoryRange, _ kept: [String])
    async throws
  {
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = HistoryRangeRuntime()
    let (workspace, archive) = try BrowserWorkspaceStore.withClosedTabs(
      ofDaysAgo: [30, 8, 6, 0], in: folder)
    let state = BrowserSettingsState(
      workspace: workspace, preferences: BrowserPreferencesStore(), runtime: runtime)
    let store = try #require(workspace.stores.values.first)

    try await state.clearHistory(
      runtime: runtime, profileID: store.session.selectedSpace.profileID, range: range)

    #expect(runtime.starts.count == 1)
    #expect((runtime.starts.first == .some(nil)) == (range == .everything))
    #expect(store.session.closedTabs.map(\.tab.url.lastPathComponent) == kept)
    #expect(Set(try await archive.pages()) == Set(kept))
  }

  @Test func theClosedTabsOfAnotherProfileStay() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let (workspace, archive) = try BrowserWorkspaceStore.withClosedTabs(
      ofDaysAgo: [0], in: folder)

    try await workspace.clearClosedTabs(ofProfile: UUID(), since: .distantPast)

    #expect(try await archive.pages() == ["0"])
  }

  @Test func nothingOfTheTimeStaysInTheLastClosedWindow() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let (workspace, archive) = try BrowserWorkspaceStore.withClosedTabs(
      ofDaysAgo: [30], in: folder)
    let window = try #require(workspace.workspace.windows.first)
    let store = try #require(workspace.stores[window.id])
    store.perform(.open(try #require(URL(string: "https://example.com/open"))))
    workspace.recordClosedWindow(try #require(workspace.workspace.window(window.id)))
    #expect(workspace.lastClosedWindow != nil)

    try await workspace.clearClosedTabs(
      ofProfile: store.session.selectedSpace.profileID, since: Date(timeIntervalSinceNow: -60))

    #expect(workspace.lastClosedWindow == nil)
    #expect(try await archive.pages() == ["30"])
  }
}

@MainActor
private final class HistoryRangeRuntime: ARCChromiumRuntime {
  /// Nil for everything.
  var starts: [Date?] = []

  override var clearsWholeHistory: Bool { true }
  override var clearsRecentHistory: Bool { true }

  override func clearHistory(
    forProfileID profileID: String, completion: @escaping @MainActor @Sendable (Error?) -> Void
  ) {
    starts.append(nil)
    completion(nil)
  }

  override func clearHistory(
    forProfileID profileID: String, since start: Date,
    completion: @escaping @MainActor @Sendable (Error?) -> Void
  ) {
    starts.append(start)
    completion(nil)
  }
}
