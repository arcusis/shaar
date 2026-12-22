// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor struct BrowserEnginePendingReloadTests {
  @Test func restartingPendingNavigationStopsBeforeNavigatingToDestination() {
    var operations: [String] = []

    let accepted = BrowserEngine.restartPendingNavigation(
      stop: {
        operations.append("stop")
        return true
      },
      navigate: {
        operations.append("navigate")
        return true
      })

    #expect(accepted)
    #expect(operations == ["stop", "navigate"])
  }

  @Test func rejectedStopDoesNotSubmitReplacementNavigation() {
    var navigateCalled = false

    let accepted = BrowserEngine.restartPendingNavigation(
      stop: { false },
      navigate: {
        navigateCalled = true
        return true
      })

    #expect(!accepted)
    #expect(!navigateCalled)
  }

  @Test func tabScopedOpenFailureClearsWhenSwitchingTabsOrClosing() async throws {
    let firstURL = try #require(URL(string: "https://one.example"))
    let secondURL = try #require(URL(string: "https://two.example"))
    var session = BrowserSession.fresh()
    let spaceID = session.selectedSpaceID
    let maybeFirstID = session.open(firstURL)
    let firstID = try #require(maybeFirstID)
    let maybeSecondID = session.open(secondURL)
    let secondID = try #require(maybeSecondID)
    session.selectTab(firstID, in: spaceID)
    let store = BrowserStore(session: session)
    let runtime = OpenFailureRuntime(failingTabID: firstID)
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime),
      windowID: "notice-window", store: store)
    defer { engine.suspensionTask?.cancel() }

    engine.reconcile()
    for _ in 0..<40 where engine.notice == nil {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(engine.notice == ShellL10n.string("This tab could not be opened. Try reloading it."))

    // Switching to another tab clears the tab-scoped notice.
    store.session.selectTab(secondID, in: spaceID)
    engine.reconcile()
    #expect(engine.notice == nil)

    // Window-level notices persist across tab switches.
    let windowNotice = ShellL10n.string("Could not load this profile. Try again.")
    engine.reportNotice(windowNotice)
    store.session.selectTab(firstID, in: spaceID)
    engine.reconcile()
    #expect(engine.notice == windowNotice)
  }

  @Test func midLoadReloadOfFileTabUsesReloadNotNavigate() async throws {
    let fileURL = URL(fileURLWithPath: "/tmp/example-3993.html")
    var session = BrowserSession.fresh()
    let spaceID = session.selectedSpaceID
    let maybeTabID = session.open(fileURL)
    let tabID = try #require(maybeTabID)
    session.selectTab(tabID, in: spaceID)
    let store = BrowserStore(session: session)
    let runtime = ReloadSpyRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime),
      windowID: "file-reload-window", store: store)
    defer { engine.suspensionTask?.cancel() }
    engine.reconcile()
    for _ in 0..<40 where !engine.liveTabs.contains(tabID) {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(engine.liveTabs.contains(tabID))

    // Simulate the file tab still loading when the user hits Reload.
    let client = try #require(
      engine.events.router.client(
        forTab: tabID.uuidString, nativeWindowID: "file-reload-window"))
    client.onTabChanged?(
      tabID.uuidString, fileURL.absoluteString, "example-3993.html", true, false, false)

    #expect(store.reloadTab(tabID))
    #expect(runtime.openedFileURLs == [fileURL.absoluteString])
    #expect(runtime.openedTabURLs.isEmpty)
    #expect(runtime.navigatedURLs.isEmpty)
    #expect(runtime.reloadedTabIDs == [tabID.uuidString])
  }
}

@MainActor
private class PendingReloadTestRuntimeBase: ARCChromiumRuntime {
  var tabOwners: [String: (windowID: String, profileID: String)] = [:]

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    completion(nil)
  }

  override func bookmarks(
    forProfileID profileID: String,
    completion: @escaping @MainActor ([AnyHashable: Any]?, Error?) -> Void
  ) {
    completion(nil, nil)
  }

  override func history(
    forProfileID profileID: String, limit: Int,
    completion: @escaping @MainActor ([[AnyHashable: Any]]?, Error?) -> Void
  ) {
    completion([], nil)
  }

  override func refreshDownloads(forProfileID profileID: String) {}
  override func activateProfileID(_ profileID: String, windowID: String) {}
  override func activateTabID(_ tabID: String) {}
  override func window(forID windowID: String) -> NSWindow? { nil }
  override func view(forTabID tabID: String) -> NSView? { nil }
  override func windowID(forTabID tabID: String) -> String? { tabOwners[tabID]?.windowID }
  override func profileID(forTabID tabID: String) -> String? { tabOwners[tabID]?.profileID }
  override func extensions(forProfileID profileID: String) -> [[String: Any]] { [] }
  override func favicon(
    forTabID tabID: String, profileID: String, windowID: String
  ) -> NSImage? {
    nil
  }
  override func placeTabIDs(
    _ tabIDs: [String], pinnedIDs: [String], profileID: String, windowID: String
  ) -> Bool {
    true
  }
  override func endDeveloperSession(forTabID tabID: String, profileID: String, windowID: String) {}
  override func isWindowOpenID(_ windowID: String) -> Bool { false }
}

@MainActor
private final class OpenFailureRuntime: PendingReloadTestRuntimeBase {
  let failingTabID: UUID

  init(failingTabID: UUID) {
    self.failingTabID = failingTabID
    super.init()
  }

  override func isWindowOpenID(_ windowID: String) -> Bool {
    windowID == "notice-window"
  }

  override func openTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) throws {
    if tabID == failingTabID.uuidString {
      throw NSError(domain: "OpenFailureTest", code: 1)
    }
    tabOwners[tabID] = (windowID, profileID)
  }
}

@MainActor
private final class ReloadSpyRuntime: PendingReloadTestRuntimeBase {
  var openedTabURLs: [String] = []
  var openedFileURLs: [String] = []
  var navigatedURLs: [String] = []
  var reloadedTabIDs: [String] = []

  override func isWindowOpenID(_ windowID: String) -> Bool {
    windowID == "file-reload-window"
  }

  override func openTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) throws {
    openedTabURLs.append(url)
    tabOwners[tabID] = (windowID, profileID)
  }

  override func openFileTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) throws {
    openedFileURLs.append(url)
    tabOwners[tabID] = (windowID, profileID)
  }

  override func stopTabID(_ tabID: String, profileID: String) -> Bool { true }

  override func navigateTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) -> Bool {
    navigatedURLs.append(url)
    return true
  }

  override func reloadTabID(
    _ tabID: String, profileID: String, mode: ARCPageReloadMode
  ) -> Bool {
    reloadedTabIDs.append(tabID)
    return true
  }
}
