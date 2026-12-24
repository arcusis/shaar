// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct HistoryKeepTimeTests {
  private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private var preferencesFile: URL { folder.appending(path: "preferences.json") }

  @Test func historyIsKeptForAYearUntilSomebodyChooses() throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    #expect(BrowserPreferencesStore().historyKeepTimeChoice == .oneYear)

    let preferences = BrowserPreferencesStore(fileURL: preferencesFile)
    try preferences.setHistoryKeepTime(.forever)
    #expect(BrowserPreferencesStore(fileURL: preferencesFile).historyKeepTimeChoice == .forever)
  }

  @Test func preferencesOfAnOlderVersionKeepHistoryForAYear() throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(#"{"version":2,"sidebarInitiallyVisible":false,"profileSearchEngines":[]}"#.utf8)
      .write(to: preferencesFile)

    let preferences = BrowserPreferencesStore(fileURL: preferencesFile)
    #expect(!preferences.sidebarInitiallyVisible)
    #expect(preferences.historyKeepTimeChoice == .oneYear)
  }

  @Test func aChoiceThatCannotBeSavedIsNotTaken() throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("{".utf8).write(to: preferencesFile)

    let preferences = BrowserPreferencesStore(fileURL: preferencesFile)
    #expect(throws: CocoaError.self) { try preferences.setHistoryKeepTime(.threeMonths) }
    #expect(preferences.historyKeepTime == .oneYear)
  }

  /// A folder has the name of the file, so nothing can be written there.
  @Test func aChoiceThatFailsToSaveIsTakenBack() throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let preferences = BrowserPreferencesStore(fileURL: preferencesFile)
    try preferences.setHistoryKeepTime(.forever)
    try FileManager.default.removeItem(at: preferencesFile)
    try FileManager.default.createDirectory(at: preferencesFile, withIntermediateDirectories: true)

    #expect(throws: CocoaError.self) { try preferences.setHistoryKeepTime(.threeMonths) }
    #expect(preferences.historyKeepTime == .forever)
  }

  /// It has neither the file nor its backup.
  @Test func aFreshInstallKeepsHistoryForAYear() {
    #expect(BrowserPreferencesStore(fileURL: preferencesFile).historyKeepTimeChoice == .oneYear)
  }

  @Test(arguments: HistoryKeepTime.allCases)
  func aLostFileDoesNotLoseTheChoice(_ time: HistoryKeepTime) throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    try BrowserPreferencesStore(fileURL: preferencesFile).setHistoryKeepTime(time)
    try FileManager.default.removeItem(at: preferencesFile)

    let preferences = BrowserPreferencesStore(fileURL: preferencesFile)
    #expect(preferences.historyKeepTimeChoice == time)
    preferences.setSidebarInitiallyVisible(false)
    #expect(BrowserPreferencesStore(fileURL: preferencesFile).historyKeepTimeChoice == time)
  }

  @Test func aLostFileWithADamagedBackupKeepsEverything() throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("{".utf8).write(to: preferencesFile.appendingPathExtension("backup"))

    #expect(
      BrowserPreferencesStore(fileURL: preferencesFile).historyKeepTimeChoice == .forever)
  }

  @Test func theEngineAndTheClosedTabsFollowTheChoice() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = HistoryKeepRuntime()
    let (workspace, archive) = try BrowserWorkspaceStore.withClosedTabs(
      ofDaysAgo: [400, 100, 1], in: folder)
    let state = BrowserSettingsState(
      workspace: workspace, preferences: BrowserPreferencesStore(), runtime: runtime)

    try await state.setHistoryKeepTime(runtime: runtime, .forever)
    #expect(try await archive.pages() == ["1", "100", "400"])
    try await state.setHistoryKeepTime(runtime: runtime, .threeMonths)
    #expect(runtime.days == [36_500, 90])
    #expect(try await archive.pages() == ["1"])
    let store = try #require(workspace.stores.values.first)
    #expect(store.session.closedTabs.map(\.tab.url.lastPathComponent) == ["1"])
  }

  /// The first day has a failure, which must not end the next ones.
  @Test func closedTabsThatGetTooOldGoWhileTheAppStaysOpen() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = HistoryKeepRuntime()
    let (workspace, archive) = try BrowserWorkspaceStore.withClosedTabs(
      ofDaysAgo: [400, 1], in: folder)
    let preferences = BrowserPreferencesStore()
    runtime.failure = CocoaError(.fileWriteUnknown)
    let (days, nextDay) = AsyncStream<Void>.makeStream()
    let applying = Task {
      await HistoryKeepTime.apply(
        from: preferences, runtime: runtime, workspace: workspace, everyDay: days)
    }
    while runtime.days.isEmpty { await Task.yield() }
    #expect(Set(try await archive.pages()) == ["400", "1"])

    runtime.failure = nil
    nextDay.yield()
    nextDay.finish()
    await applying.value
    #expect(runtime.days == [365, 365])
    #expect(try await archive.pages() == ["1"])
  }

  /// Engine 72 deletes visits after 90 days by itself, so nothing may change with it.
  @Test func anEngineWithATimeOfItsOwnChangesNothing() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = HistoryKeepRuntime(isSupported: false)
    let (workspace, archive) = try BrowserWorkspaceStore.withClosedTabs(
      ofDaysAgo: [400], in: folder)

    try await HistoryKeepTime.apply(
      from: BrowserPreferencesStore(), runtime: runtime, workspace: workspace)
    #expect(runtime.days.isEmpty)
    #expect(try await archive.pages() == ["400"])
  }

  /// The file may say "Forever".
  @Test func unreadablePreferencesDeleteNothing() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = HistoryKeepRuntime()
    let (workspace, archive) = try BrowserWorkspaceStore.withClosedTabs(
      ofDaysAgo: [400], in: folder)
    try Data("{".utf8).write(to: preferencesFile)

    try await HistoryKeepTime.apply(
      from: BrowserPreferencesStore(fileURL: preferencesFile), runtime: runtime,
      workspace: workspace)
    #expect(runtime.days.isEmpty)
    #expect(try await archive.pages() == ["400"])
  }

  @Test func aFailureOfTheEngineIsReported() async throws {
    let runtime = HistoryKeepRuntime()
    runtime.failure = CocoaError(.fileWriteUnknown)
    let state = BrowserSettingsState(
      workspace: try BrowserWorkspaceStore(), preferences: BrowserPreferencesStore(),
      runtime: runtime)

    await #expect(throws: CocoaError.self) {
      try await state.setHistoryKeepTime(runtime: runtime, .threeMonths)
    }
  }
}

@MainActor
private final class HistoryKeepRuntime: ARCChromiumRuntime {
  private let isSupported: Bool
  var days: [Int] = []
  var failure: CocoaError?

  init(isSupported: Bool = true) {
    self.isSupported = isSupported
    super.init()
  }

  override var keepsHistoryForChosenTime: Bool { isSupported }

  override func keepHistory(
    forDays days: Int, completion: @escaping @MainActor @Sendable (Error?) -> Void
  ) {
    self.days.append(days)
    completion(failure)
  }
}
