// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import Foundation
import Observation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct BrowserEngineTabSwitchPerfTests {
  @Test func reconcileSkipsRedundantActivationAndExtensionListIPCWhenSelectionIsUnchanged()
    async throws
  {
    let profileA = BrowserProfile(name: "A")
    let profileB = BrowserProfile(name: "B")
    let tabA1 = BrowserTab(url: URL(string: "https://example.com/a1")!)
    let tabA2 = BrowserTab(url: URL(string: "https://example.com/a2")!)
    let tabB1 = BrowserTab(url: URL(string: "https://example.com/b1")!)
    let spaceA = BrowserSpace(
      profileID: profileA.id, name: "Space A", symbol: "house", tint: .ocean, tabs: [tabA1, tabA2],
      selectedTabID: tabA1.id)
    let spaceB = BrowserSpace(
      profileID: profileB.id, name: "Space B", symbol: "folder", tint: .forest, tabs: [tabB1],
      selectedTabID: tabB1.id)
    let session = try BrowserSession(
      profiles: [profileA, profileB], spaces: [spaceA, spaceB], selectedSpaceID: spaceA.id)
    let store = BrowserStore(session: session)
    let runtime = TabSwitchPerfRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "perf-window", store: store,
      presentsNativePanels: false)
    defer {
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
      engine.memoryPressureSource = nil
    }
    store.library.onLoad = nil

    engine.reconcile()
    #expect(
      await eventually { engine.liveTabs.contains(tabA1.id) && engine.liveTabs.contains(tabB1.id) })
    try await Task.sleep(for: .milliseconds(20))

    let initialProfileActivations = runtime.activatedProfiles.count
    let initialTabActivations = runtime.activatedTabs.count
    let initialExtensionLists = runtime.extensionListQueries.count
    #expect(initialProfileActivations >= 1)
    #expect(initialTabActivations >= 1)
    #expect(initialExtensionLists >= 1)
    // Find must still see the selected browser after the other profile's delayed placement.
    #expect(runtime.boundProfile == profileA.id.uuidString)
    #expect(runtime.activatedTabs.last == tabA1.id.uuidString)

    // Repeated no-op reconciles must not re-activate profile/tab or query extensions.
    engine.reconcile()
    engine.reconcile()
    engine.reconcile()
    #expect(runtime.activatedProfiles.count == initialProfileActivations)
    #expect(runtime.activatedTabs.count == initialTabActivations)
    #expect(runtime.extensionListQueries.count == initialExtensionLists)

    // Switching tab within the same profile activates only the new tab.
    #expect(store.selectTabByShortcutIndex(1))
    #expect(runtime.activatedProfiles.count == initialProfileActivations)
    #expect(runtime.activatedTabs.count == initialTabActivations + 1)
    #expect(runtime.activatedTabs.last == tabA2.id.uuidString)
    #expect(runtime.extensionListQueries.count == initialExtensionLists)

    // Switching to another profile activates profile, tab, and refreshes extensions once.
    store.cycleSpace(by: 1)
    #expect(runtime.activatedProfiles.count == initialProfileActivations + 1)
    #expect(runtime.activatedProfiles.last == profileB.id.uuidString)
    #expect(runtime.activatedTabs.count == initialTabActivations + 2)
    #expect(runtime.activatedTabs.last == tabB1.id.uuidString)
    #expect(runtime.extensionListQueries.count == initialExtensionLists + 1)
    #expect(runtime.extensionListQueries.last == profileB.id.uuidString)

    // Another no-op reconcile stays silent.
    engine.reconcile()
    #expect(runtime.activatedProfiles.count == initialProfileActivations + 1)
    #expect(runtime.activatedTabs.count == initialTabActivations + 2)
    #expect(runtime.extensionListQueries.count == initialExtensionLists + 1)
  }

  @Test func onTabChangedSkipsFaviconFetchOnLoadingTicksWhenCachedAndDeduplicatesPageState() throws
  {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://example.com/start")!))
    let tabID = try #require(store.session.selectedPage?.tab.id)
    let profileID = store.session.selectedSpace.profileID
    let runtime = TabSwitchPerfRuntime()
    runtime.tabOwners[tabID.uuidString] = ("perf-window", profileID.uuidString)
    runtime.stubFavicon = NSImage(size: NSSize(width: 16, height: 16))
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "perf-window", store: store,
      presentsNativePanels: false)
    defer {
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
      engine.memoryPressureSource = nil
    }
    #expect(engine.events.router.bindTab(tabID.uuidString, windowID: "perf-window"))

    // Initial loading tick fetches favicon once because favicons[id] == nil.
    runtime.onTabChanged?(
      tabID.uuidString, "https://example.com/start", "Loading", true, false, false)
    #expect(runtime.faviconQueries == 1)
    #expect(engine.favicons[tabID] != nil)

    // Subsequent loading ticks with identical PageState do not re-fetch favicon or churn pages.
    let pagesMutated = SendableFlag()
    withObservationTracking {
      _ = engine.pages[tabID]
    } onChange: {
      pagesMutated.value = true
    }
    for index in 0..<5 {
      runtime.onTabChanged?(
        tabID.uuidString, "https://example.com/start", "Loading \(index)", true, false, false)
    }
    #expect(runtime.faviconQueries == 1)
    #expect(!pagesMutated.value)

    // Load completion fetches favicon once more and updates PageState.
    runtime.onTabChanged?(
      tabID.uuidString, "https://example.com/start", "Done", false, true, false)
    #expect(runtime.faviconQueries == 2)
    #expect(engine.pages[tabID] == PageState(loading: false, canGoBack: true, canGoForward: false))
  }

  @Test func applyManagedSessionSkipsNoOpSessionAssignment() throws {
    let session = BrowserSession.fresh()
    let store = BrowserStore(managedSession: session, notice: nil) { submitted, _ in
      ManagedSessionSaveResult(session: submitted, notice: nil)
    }
    let sessionChanged = SendableFlag()
    withObservationTracking {
      _ = store.session
    } onChange: {
      sessionChanged.value = true
    }

    store.applyManagedSession(session, notice: nil)
    #expect(!sessionChanged.value)
  }

  @Test func setGeometryDefersSaveAndSkipsCrossWindowBroadcast() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = WorkspaceFile(
      url: directory.appending(path: "workspace.json"),
      legacySessionURL: directory.appending(path: "session.json"))
    var initial = BrowserSession.fresh()
    _ = initial.open(URL(string: "https://example.com/one")!)
    let manager = try BrowserWorkspaceStore(file: file, initialSession: initial)
    let firstID = manager.workspace.windows[0].id
    let secondID = try manager.newWindow(from: firstID)
    let secondStore = try #require(manager.stores[secondID])

    var siblingNotified = false
    secondStore.onSessionChanged = { siblingNotified = true }
    let geometry = WorkspaceWindowGeometry(x: 40, y: 50, width: 1000, height: 700)
    try manager.setGeometry(geometry, for: firstID)

    #expect(!siblingNotified)
    #expect(manager.workspace.window(firstID)?.geometry == geometry)
    try manager.flushSaves()
    #expect(try file.load()?.window(firstID)?.geometry == geometry)
  }

  @Test func tabSwitchAndMetadataUpdateUseDeferredSave() throws {
    var session = BrowserSession.fresh()
    let openedFirst = session.open(URL(string: "https://example.com/1")!)
    let openedSecond = session.open(URL(string: "https://example.com/2")!)
    let first = try #require(openedFirst)
    let second = try #require(openedSecond)
    var recordedDeferred: [Bool] = []
    let store = BrowserStore(managedSession: session, notice: nil) { submitted, deferred in
      recordedDeferred.append(deferred)
      return ManagedSessionSaveResult(session: submitted, notice: nil)
    }

    #expect(store.selectTabByShortcutIndex(0))
    #expect(store.selectAdjacentTab(by: 1))
    store.perform(.tab(space: store.session.selectedSpaceID, tab: first))
    store.nativeTabChanged(
      second, url: URL(string: "https://example.com/2-updated")!, title: "Updated")

    #expect(recordedDeferred == [true, true, true, true])
  }

  @Test func historyChangeWhileSurfacesClosedMarksDirtyAndRefreshesWhenOpened() throws {
    let store = BrowserStore()
    let profileID = store.session.selectedSpace.profileID
    let runtime = TabSwitchPerfRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "perf-window", store: store,
      presentsNativePanels: false)
    defer {
      engine.suspensionTask?.cancel()
      engine.memoryPressureSource?.cancel()
      engine.memoryPressureSource = nil
    }
    var historyLoadCount = 0
    store.library.onLoad = { key, _, done in
      if key.section == .history { historyLoadCount += 1 }
      done(.success([]))
    }

    // History change while Command Bar and Library drawer/sheet are closed marks dirty only.
    runtime.onLibraryChanged?(profileID.uuidString, "history")
    #expect(historyLoadCount == 0)
    #expect(store.library.isDirty(profileID, section: .history))

    // Opening Command Bar immediately refreshes dirty history once.
    store.showCommand()
    #expect(historyLoadCount == 1)
    #expect(!store.library.isDirty(profileID, section: .history))

    // Closing and reopening Command Bar when clean does not re-fetch.
    store.dismissCommand()
    store.showCommand()
    #expect(historyLoadCount == 1)
    store.dismissCommand()

    // Once history has already been loaded for a profile, change events stay live (needed by LibraryProbe).
    runtime.onLibraryChanged?(profileID.uuidString, "history")
    #expect(!store.library.isDirty(profileID, section: .history))

    // For a fresh profile whose history has not been loaded yet, opening Library drawer refreshes dirty history.
    let secondSpace = try #require(store.session.spaces.first { $0.profileID != profileID })
    let secondProfileID = secondSpace.profileID
    store.perform(.space(secondSpace.id))
    runtime.onLibraryChanged?(secondProfileID.uuidString, "history")
    #expect(historyLoadCount == 1)
    #expect(store.library.isDirty(secondProfileID, section: .history))
    #expect(store.showLibraryDrawer(.downloads))
    #expect(historyLoadCount == 2)
    #expect(!store.library.isDirty(secondProfileID, section: .history))
  }
}

private final class SendableFlag: @unchecked Sendable {
  var value = false
}

private final class TabSwitchPerfRuntime: ARCChromiumRuntime, @unchecked Sendable {
  nonisolated(unsafe) var boundProfile: String?
  nonisolated(unsafe) var activatedProfiles: [String] = []
  nonisolated(unsafe) var activatedTabs: [String] = []
  nonisolated(unsafe) var extensionListQueries: [String] = []
  nonisolated(unsafe) var faviconQueries = 0
  nonisolated(unsafe) var stubFavicon: NSImage?
  nonisolated(unsafe) var tabOwners: [String: (windowID: String, profileID: String)] = [:]

  override func isWindowOpenID(_ windowID: String) -> Bool { true }

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    completion(nil)
  }

  override func openTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) throws {
    tabOwners[tabID] = (windowID, profileID)
  }

  override func windowID(forTabID tabID: String) -> String? { tabOwners[tabID]?.windowID }

  override func profileID(forTabID tabID: String) -> String? { tabOwners[tabID]?.profileID }

  override func activateProfileID(_ profileID: String, windowID: String) {
    boundProfile = profileID
    activatedProfiles.append(profileID)
  }

  override func activateTabID(_ tabID: String) {
    activatedTabs.append(tabID)
  }

  override func extensions(forProfileID profileID: String) -> [[String: Any]] {
    extensionListQueries.append(profileID)
    return []
  }

  override func favicon(
    forTabID tabID: String, profileID: String, windowID: String
  ) -> NSImage? {
    faviconQueries += 1
    return stubFavicon
  }

  override func placeTabIDs(
    _ tabIDs: [String], pinnedIDs: [String], profileID: String, windowID: String
  ) -> Bool {
    boundProfile = profileID
    return true
  }

  override func refreshDownloads(forProfileID profileID: String) {}
}
