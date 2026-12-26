// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct SettingsServicesTests {
  @Test func historyClearDeletesEveryDistinctURLAcrossBatches() async throws {
    let runtime = HistoryClearRuntime(rows: [
      historyRow("https://one.example/"), historyRow("https://one.example/"),
      historyRow("https://two.example/"),
    ])
    let profileID = UUID()

    try await SettingsHistory.clear(runtime: runtime, profileID: profileID)

    #expect(runtime.requestedProfiles == [profileID.uuidString, profileID.uuidString])
    #expect(runtime.requestedLimits == [500, 500])
    #expect(Set(runtime.deletedURLs) == ["https://one.example/", "https://two.example/"])
    #expect(runtime.deletedProfiles == [profileID.uuidString, profileID.uuidString])
  }

  @Test func historyClearRejectsMalformedRowsBeforeDeletingAnything() async {
    let runtime = HistoryClearRuntime(rows: [["title": "No URL"]])

    await #expect(throws: (any Error).self) {
      try await SettingsHistory.clear(runtime: runtime, profileID: UUID())
    }

    #expect(runtime.deletedURLs.isEmpty)
  }

  /// The rows of these tests have the form that Library reads from the engine.
  @Test func theRowsOfTheseTestsAreRealHistoryRows() throws {
    let entries = try LibraryHistoryRows.parse(
      profileID: UUID(), rows: [historyRow("https://one.example/")])
    #expect(entries.map(\.address) == ["https://one.example/"])
  }

  /// Engine 71 deletes the visits that it does not list too, so the app must not go through the list.
  @Test func historyClearAsksANewEngineOnceForEverything() async throws {
    let runtime = HistoryClearRuntime(
      rows: [historyRow("file:///tmp/page.html")], canClearWholeHistory: true)
    let profileID = UUID()

    try await SettingsHistory.clear(runtime: runtime, profileID: profileID)

    #expect(runtime.clearedProfiles == [profileID.uuidString])
    #expect(runtime.requestedProfiles.isEmpty)
    #expect(runtime.deletedURLs.isEmpty)
  }

  @Test func historyClearReportsAFailureOfANewEngine() async {
    let runtime = HistoryClearRuntime(rows: [], canClearWholeHistory: true)
    runtime.clearError = CocoaError(.fileWriteUnknown)

    await #expect(throws: CocoaError.self) {
      try await SettingsHistory.clear(runtime: runtime, profileID: UUID())
    }
  }

  /// An engine before 71 refuses to delete an address that is not on the web.
  @Test func historyClearDeletesTheWebAddressesAndThenReportsTheRest() async {
    let runtime = HistoryClearRuntime(rows: [
      historyRow("file:///tmp/page.html"), historyRow("https://one.example/"),
    ])

    await #expect(throws: CocoaError.self) {
      try await SettingsHistory.clear(runtime: runtime, profileID: UUID())
    }

    #expect(runtime.deletedURLs == ["https://one.example/"])
  }

  @Test func clearingHistoryReachesTheWindowsTheEngineAndTheClosedTabs() async throws {
    let runtime = HistoryClearRuntime(rows: [historyRow("https://one.example/")])
    let workspace = try BrowserWorkspaceStore()
    let store = try #require(workspace.stores.values.first)
    store.perform(.open(try #require(URL(string: "https://closed.example/"))))
    store.nativeTabClosed(try #require(store.session.selectedSpace.selectedTabID))
    #expect(store.session.closedTabs.count == 1)
    let state = BrowserSettingsState(
      workspace: workspace, preferences: BrowserPreferencesStore(), runtime: runtime)
    var heard: [(profileID: UUID, readBefore: Int)] = []
    state.onClearHistory = { heard.append(($0, runtime.requestedLimits.count)) }
    let profileID = store.session.selectedSpace.profileID

    try await state.clearHistory(runtime: runtime, profileID: profileID)

    #expect(heard.map(\.profileID) == [profileID])
    #expect(heard.map(\.readBefore) == [0], "The windows drop their visits first")
    #expect(store.session.closedTabs.isEmpty)
    #expect(runtime.deletedURLs == ["https://one.example/"])
  }
}

private func historyRow(_ address: String) -> [String: Any] {
  ["u": address, "t": "A page", "n": 1, "v": [1_700_000_000_000]]
}

@Test @MainActor func browserSettingsAppearanceMapsKnownAndUnknownValues() {
  let app = NSApplication.shared
  let original = app.appearance
  defer { app.appearance = original }

  BrowserSettingsAppearance.apply("light")
  #expect(app.appearance?.name == .aqua)
  BrowserSettingsAppearance.apply("dark")
  #expect(app.appearance?.name == .darkAqua)
  BrowserSettingsAppearance.apply("system")
  #expect(app.appearance == nil)
}

/// Made, but never shown. The app is left to right in every language, and only views can differ.
@Test @MainActor func aFolderPanelFollowsTheDirectionOfTheLanguage() {
  for (language, direction) in [
    (BrowserLanguage.english, NSUserInterfaceLayoutDirection.leftToRight), (.hebrew, .rightToLeft),
  ] {
    let panel = SettingsFolderPanel.make(message: "Choose", language: language)
    #expect(panel.contentView?.userInterfaceLayoutDirection == direction)
    #expect(panel.canChooseDirectories && !panel.canChooseFiles && !panel.allowsMultipleSelection)
    #expect(panel.message == "Choose")
  }
}

@MainActor
private final class HistoryClearRuntime: ARCChromiumRuntime {
  private var rows: [[AnyHashable: Any]]
  var requestedProfiles: [String] = []
  var requestedLimits: [Int] = []
  var deletedURLs: [String] = []
  var deletedProfiles: [String] = []
  nonisolated let canClearWholeHistory: Bool
  var clearedProfiles: [String] = []
  var clearError: CocoaError?

  init(rows: [[AnyHashable: Any]], canClearWholeHistory: Bool = false) {
    self.canClearWholeHistory = canClearWholeHistory
    self.rows = rows
    super.init()
  }

  override var clearsWholeHistory: Bool { canClearWholeHistory }

  override func clearHistory(
    forProfileID profileID: String, completion: @escaping @MainActor @Sendable (Error?) -> Void
  ) {
    clearedProfiles.append(profileID)
    completion(clearError)
  }

  override func history(
    forProfileID profileID: String, limit: Int,
    completion: @escaping @MainActor @Sendable ([[AnyHashable: Any]]?, Error?) -> Void
  ) {
    requestedProfiles.append(profileID)
    requestedLimits.append(limit)
    completion(rows, nil)
  }

  override func deleteHistoryURL(
    _ url: String, profileID: String,
    completion: @escaping @MainActor @Sendable (Error?) -> Void
  ) {
    deletedURLs.append(url)
    deletedProfiles.append(profileID)
    rows.removeAll { $0["u"] as? String == url }
    completion(nil)
  }
}

@Test @MainActor func settingsHistoryDeletesEveryBatchUntilTheStoreIsEmpty() async throws {
  let runtime = SettingsHistoryTestRuntime(batches: [
    [historyRow("https://example.com/one"), historyRow("https://example.com/two")],
    [historyRow("https://example.com/three")],
    [],
  ])
  let profileID = UUID()

  try await SettingsHistory.clear(runtime: runtime, profileID: profileID)

  #expect(
    Set(runtime.deletedURLs) == [
      "https://example.com/one", "https://example.com/two", "https://example.com/three",
    ])
  #expect(runtime.requestedLimits == [500, 500, 500])
  #expect(runtime.requestedProfiles == Array(repeating: profileID.uuidString, count: 3))
}

@Test @MainActor func settingsHistoryStopsWhenTheSameBatchRepeats() async {
  let rows = [historyRow("https://example.com/one")]
  let runtime = SettingsHistoryTestRuntime(batches: [rows, rows])

  do {
    try await SettingsHistory.clear(runtime: runtime, profileID: UUID())
    Issue.record("Expected repeated history rows to stop clearing")
  } catch let error as CocoaError {
    #expect(error.code == .fileWriteUnknown)
  } catch {
    Issue.record("Unexpected error: \(error)")
  }
  #expect(runtime.deletedURLs == ["https://example.com/one"])
}

@Test @MainActor func settingsHistoryRejectsRowsWithoutURLs() async {
  let runtime = SettingsHistoryTestRuntime(batches: [[["title": "missing URL"]]])

  do {
    try await SettingsHistory.clear(runtime: runtime, profileID: UUID())
    Issue.record("Expected a history row without a URL to be rejected")
  } catch let error as CocoaError {
    #expect(error.code == .coderInvalidValue)
  } catch {
    Issue.record("Unexpected error: \(error)")
  }
  #expect(runtime.deletedURLs.isEmpty)
}

@MainActor
private final class SettingsHistoryTestRuntime: ARCChromiumRuntime {
  var batches: [[[AnyHashable: Any]]]
  var deletedURLs: [String] = []
  var requestedLimits: [Int] = []
  var requestedProfiles: [String] = []

  init(batches: [[[AnyHashable: Any]]]) {
    self.batches = batches
    super.init()
  }

  override func history(
    forProfileID profileID: String, limit: Int,
    completion: @escaping @MainActor @Sendable ([[AnyHashable: Any]]?, Error?) -> Void
  ) {
    requestedProfiles.append(profileID)
    requestedLimits.append(limit)
    completion(batches.isEmpty ? [] : batches.removeFirst(), nil)
  }

  override func deleteHistoryURL(
    _ url: String, profileID: String,
    completion: @escaping @MainActor @Sendable (Error?) -> Void
  ) {
    deletedURLs.append(url)
    completion(nil)
  }
}
