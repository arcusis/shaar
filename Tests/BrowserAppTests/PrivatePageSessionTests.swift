// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct PrivatePageSessionTests {
  @Test func reloadRejectsQuittingRuntimeAndRetiredPrivateSession() throws {
    let tabID = UUID()
    let store = BrowserStore(
      privateSession: try BrowserSession.privateWindow(
        sourceProfileID: UUID(), firstTabID: tabID))
    let runtime = PrivateReloadRuntime()
    let page = PrivatePageSession(
      runtime: runtime, contextID: UUID().uuidString,
      windowID: UUID().uuidString, firstTabID: tabID, store: store)
    defer { page.stopSleepingTabWatch() }

    #expect(store.canReloadTab(tabID))
    #expect(store.reloadTab(tabID))
    runtime.quittingForTest = true
    #expect(!store.canReloadTab(tabID))
    #expect(!page.reload(tabID))
    runtime.quittingForTest = false
    page.retireInspectors()
    #expect(!store.canReloadTab(tabID))
    #expect(!page.reload(tabID))
    #expect(runtime.reloads == [tabID.uuidString])
  }

  @Test func printRequestMustMatchItsCallbackTab() throws {
    let tabID = UUID()
    let store = BrowserStore(
      privateSession: try BrowserSession.privateWindow(
        sourceProfileID: UUID(), firstTabID: tabID))
    let runtime = PrivatePrintRequestRuntime()
    let page = PrivatePageSession(
      runtime: runtime, contextID: UUID().uuidString,
      windowID: UUID().uuidString, firstTabID: tabID, store: store)
    defer { page.stopSleepingTabWatch() }
    page.tabChanged(
      tabID, url: "https://private.example/", title: "Private page",
      loading: false, back: false, forward: false)
    let requestID = UUID().uuidString
    let payload: [String: Any] = [
      "schemaVersion": 1,
      "id": requestID,
      "profileID": store.session.selectedSpace.profileID.uuidString,
      "tabID": tabID.uuidString,
      "pageURL": "https://private.example/",
      "origin": "https://private.example",
      "frameID": "0123456789abcdef0123456789abcdef",
      "title": "Private page",
    ]

    page.receivePrintRequest(payload, tabID: UUID().uuidString)

    #expect(runtime.printDecisions.map(\.0) == [requestID])
    #expect(runtime.printDecisions.map(\.1) == [false])
    #expect(store.sheet == nil)
  }

  @Test func liveTabOwnershipRequiresThePrivateProfileAndAnOpenSession() throws {
    let tabID = UUID()
    let store = BrowserStore(
      privateSession: try BrowserSession.privateWindow(
        sourceProfileID: UUID(), firstTabID: tabID))
    let page = PrivatePageSession(
      runtime: ARCChromiumRuntime(), contextID: UUID().uuidString,
      windowID: UUID().uuidString, firstTabID: tabID, store: store)
    defer { page.stopSleepingTabWatch() }
    let profileID = store.session.selectedSpace.profileID

    #expect(page.ownsLiveTab(tabID, profileID: profileID))
    #expect(!page.ownsLiveTab(tabID, profileID: UUID()))
    page.retireInspectors()
    #expect(!page.ownsLiveTab(tabID, profileID: profileID))
  }

  @Test func retiredSessionRejectsReconcileAndTabSelection() throws {
    let tabID = UUID()
    let store = BrowserStore(
      privateSession: try BrowserSession.privateWindow(
        sourceProfileID: UUID(), firstTabID: tabID))
    let page = PrivatePageSession(
      runtime: ARCChromiumRuntime(), contextID: UUID().uuidString,
      windowID: UUID().uuidString, firstTabID: tabID, store: store)
    defer { page.stopSleepingTabWatch() }

    page.retireInspectors()
    page.reconcile()
    page.tabSelected(tabID)
    #expect(!page.showRequestedTab(tabID))

    #expect(page.isClosed)
    #expect(!page.ownsLiveTab(tabID, profileID: store.session.selectedSpace.profileID))
  }

  @Test func showRequestedTabSelectsOnlyLiveOwnedPrivateTabs() throws {
    let firstTab = UUID()
    let store = BrowserStore(
      privateSession: try BrowserSession.privateWindow(
        sourceProfileID: UUID(), firstTabID: firstTab))
    let runtime = PrivateSelectionRuntime()
    let page = PrivatePageSession(
      runtime: runtime, contextID: UUID().uuidString,
      windowID: UUID().uuidString, firstTabID: firstTab, store: store)
    defer { page.stopSleepingTabWatch() }

    store.openTab()
    let secondTab = try #require(store.session.selectedPage?.tab.id)
    #expect(secondTab != firstTab)
    #expect(!page.showRequestedTab(UUID()))
    #expect(store.session.selectedPage?.tab.id == secondTab)

    #expect(page.showRequestedTab(firstTab))
    #expect(store.session.selectedPage?.tab.id == firstTab)

    page.tabClosed(secondTab)
    #expect(!page.showRequestedTab(secondTab))

    page.retireInspectors()
    #expect(!page.showRequestedTab(firstTab))
  }

  @Test func failureRemainsVisibleUntilANonBlankURLArrives() throws {
    let tabID = UUID()
    let store = BrowserStore(
      privateSession: try BrowserSession.privateWindow(
        sourceProfileID: UUID(), firstTabID: tabID))
    let page = PrivatePageSession(
      runtime: ARCChromiumRuntime(), contextID: UUID().uuidString,
      windowID: UUID().uuidString, firstTabID: tabID, store: store)
    defer { page.stopSleepingTabWatch() }

    page.navigationFailed("Connection failed")
    page.tabChanged(
      tabID, url: "about:blank", title: "", loading: false, back: false, forward: false)
    #expect(page.failure == "Connection failed")

    page.tabChanged(
      tabID, url: "https://recovered.example/", title: "Recovered",
      loading: true, back: false, forward: false)
    #expect(page.failure == nil)
  }
}

private final class PrivateReloadRuntime: ARCChromiumRuntime {
  nonisolated(unsafe) var quittingForTest = false
  nonisolated(unsafe) var reloads: [String] = []
  override var isQuitting: Bool { quittingForTest }

  override func reloadPrivateTabID(
    _ tabID: String, windowID: String, contextID: String, mode: ARCPageReloadMode
  ) -> Bool {
    reloads.append(tabID)
    return true
  }
}

@MainActor
private final class PrivatePrintRequestRuntime: ARCChromiumRuntime {
  var printDecisions: [(String, Bool)] = []

  override func resolvePrintRequestID(_ requestID: String, accepted: Bool) {
    printDecisions.append((requestID, accepted))
  }
}

private final class PrivateSelectionRuntime: ARCChromiumRuntime {
  override func openPrivateTabID(
    _ tabID: String, windowID: String, contextID: String, url: String
  ) throws {}

  override func selectPrivateTabID(_ tabID: String, windowID: String, contextID: String) -> Bool {
    true
  }
}
