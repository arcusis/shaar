// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct ChromiumNewTabInterstitialRecoveryTests {
  @Test func recognizesOnlyChromiumInternalNewTabURLs() {
    let accepted = [
      "chrome://newtab",
      "chrome://newtab/",
      "chrome://new-tab-page/",
      "chrome://new-tab-page-third-party/",
      "CHROME://NEWTAB/?from=interstitial",
      "chrome://new-tab-page/#top",
    ]
    for raw in accepted {
      let url = URL(string: raw)!
      #expect(NavigationInput.isChromiumNewTabURL(url), "Expected \(raw) to match")
    }

    let rejected = [
      "chrome://version",
      "chrome://extensions/",
      "chrome://settings/",
      "https://newtab/",
      "https://new-tab-page.example/",
      "about:blank",
      "chrome://user@newtab/",
      "chrome://newtab:8080/",
    ]
    for raw in rejected {
      let url = URL(string: raw)!
      #expect(!NavigationInput.isChromiumNewTabURL(url), "Expected \(raw) not to match")
    }
  }

  @Test func backToSafetyInOnlyNewTabClosesTabAfterEngineCallbackReturns() async throws {
    let profile = BrowserProfile(name: "Work")
    let untrusted = BrowserTab(url: URL(string: "https://untrusted.example/")!)
    let space = BrowserSpace(
      profileID: profile.id, name: "Work", symbol: "globe", tint: .ocean,
      tabs: [untrusted], selectedTabID: untrusted.id)
    let store = BrowserStore(
      session: try BrowserSession(
        profiles: [profile], spaces: [space], selectedSpaceID: space.id))
    let runtime = InterstitialRecoveryRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "main-window", store: store,
      presentsNativePanels: false)
    defer { engine.suspensionTask?.cancel() }
    store.library.onLoad = nil
    engine.reconcile()
    try await waitUntilReady(engine, tabID: untrusted.id)

    let tabID = untrusted.id.uuidString
    runtime.onTabChanged?(
      tabID, "https://untrusted.example/", "Privacy error", false, false, false)
    #expect(store.session.selectedPage?.tab.title == "Privacy error")

    // Clicking "Back to safety" with no earlier page makes Chromium navigate to chrome://newtab/.
    runtime.insideEngineEvent = true
    runtime.onTabChanged?(tabID, "chrome://newtab/", "New Tab", true, false, false)
    runtime.onTabChanged?(tabID, "chrome://new-tab-page/", "New Tab", false, false, false)
    runtime.insideEngineEvent = false

    #expect(runtime.reentrantCloses == 0)
    #expect(runtime.closedTabs.isEmpty)

    for _ in 0..<40 where store.session.page(forTabID: untrusted.id) != nil {
      try await Task.sleep(for: .milliseconds(10))
    }

    #expect(runtime.reentrantCloses == 0)
    #expect(runtime.closedTabs == [tabID])
    #expect(store.session.page(forTabID: untrusted.id) == nil)
    #expect(store.session.selectedPage == nil)
  }

  @Test func backToSafetyInSecondNewTabReturnsToPreviousTab() async throws {
    let profile = BrowserProfile(name: "Work")
    let earlier = BrowserTab(
      url: URL(string: "https://safe.example/")!, title: "Safe page")
    let untrusted = BrowserTab(url: URL(string: "https://untrusted.example/")!)
    let space = BrowserSpace(
      profileID: profile.id, name: "Work", symbol: "globe", tint: .ocean,
      tabs: [earlier, untrusted], selectedTabID: untrusted.id)
    let store = BrowserStore(
      session: try BrowserSession(
        profiles: [profile], spaces: [space], selectedSpaceID: space.id))
    let runtime = InterstitialRecoveryRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "main-window", store: store,
      presentsNativePanels: false)
    defer { engine.suspensionTask?.cancel() }
    store.library.onLoad = nil
    engine.reconcile()
    try await waitUntilReady(engine, tabID: untrusted.id)

    let tabID = untrusted.id.uuidString
    runtime.onTabChanged?(
      tabID, "https://untrusted.example/", "Privacy error", false, false, false)
    runtime.onTabChanged?(tabID, "chrome://newtab/", "New Tab", false, false, false)

    for _ in 0..<40 where store.session.page(forTabID: untrusted.id) != nil {
      try await Task.sleep(for: .milliseconds(10))
    }

    #expect(runtime.closedTabs == [tabID])
    #expect(store.session.selectedPage?.tab.id == earlier.id)
    #expect(store.session.selectedPage?.tab.url == earlier.url)
    #expect(store.session.selectedPage?.tab.title == "Safe page")
  }

  @Test func backToSafetyInFavoriteClosesLivePageWithoutRemovingFavorite() async throws {
    var session = BrowserSession.fresh()
    let profileID = session.selectedSpace.profileID
    let addedFavorite = session.addFavorite(
      profileID: profileID, originalURL: URL(string: "https://untrusted.example/")!,
      title: "Saved Favorite")
    let favoriteID = try #require(addedFavorite)
    let pageID = try #require(session.favoritePages.first { $0.favoriteID == favoriteID }?.tab.id)
    let selectedFavorite = session.selectFavorite(favoriteID, in: session.selectedSpaceID)
    #expect(selectedFavorite)
    let store = BrowserStore(session: session)
    let runtime = InterstitialRecoveryRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "main-window", store: store,
      presentsNativePanels: false)
    defer { engine.suspensionTask?.cancel() }
    store.library.onLoad = nil
    engine.reconcile()
    try await waitUntilReady(engine, tabID: pageID)

    runtime.onTabChanged?(
      pageID.uuidString, "https://untrusted.example/", "Privacy error", false, false, false)
    runtime.onTabChanged?(pageID.uuidString, "chrome://newtab/", "New Tab", false, false, false)

    for _ in 0..<40 where store.session.favoritePage(for: favoriteID) != nil {
      try await Task.sleep(for: .milliseconds(10))
    }

    #expect(runtime.closedTabs == [pageID.uuidString])
    #expect(store.session.favoritePage(for: favoriteID) == nil)
    #expect(store.session.favorites.contains { $0.id == favoriteID })
  }

  @Test func otherChromeInternalURLsDoNotCloseTheTab() async throws {
    let profile = BrowserProfile(name: "Work")
    let tab = BrowserTab(url: URL(string: "https://safe.example/")!, title: "Safe")
    let space = BrowserSpace(
      profileID: profile.id, name: "Work", symbol: "globe", tint: .ocean,
      tabs: [tab], selectedTabID: tab.id)
    let store = BrowserStore(
      session: try BrowserSession(
        profiles: [profile], spaces: [space], selectedSpaceID: space.id))
    let runtime = InterstitialRecoveryRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "main-window", store: store,
      presentsNativePanels: false)
    defer { engine.suspensionTask?.cancel() }
    store.library.onLoad = nil
    engine.reconcile()
    try await waitUntilReady(engine, tabID: tab.id)

    runtime.onTabChanged?(
      tab.id.uuidString, "chrome://version/", "About Version", false, false, false)
    try await Task.sleep(for: .milliseconds(50))

    #expect(runtime.closedTabs.isEmpty)
    #expect(store.session.page(forTabID: tab.id) != nil)
  }

  @Test func privateTabRedirectsChromiumNewTabToNativeStartPage() async throws {
    let tabID = UUID()
    let store = BrowserStore(
      privateSession: try BrowserSession.privateWindow(
        sourceProfileID: UUID(), firstTabID: tabID))
    let runtime = PrivateInterstitialRecoveryRuntime()
    let page = PrivatePageSession(
      runtime: runtime, contextID: UUID().uuidString,
      windowID: UUID().uuidString, firstTabID: tabID, store: store)
    defer { page.stopSleepingTabWatch() }
    var windowClosed = false
    page.onEmpty = { windowClosed = true }

    page.tabChanged(
      tabID, url: "https://untrusted.example/", title: "Privacy error",
      loading: false, back: false, forward: false)
    #expect(store.session.selectedPage?.tab.title == "Privacy error")
    #expect(!store.showsStartPage)

    page.tabChanged(
      tabID, url: "chrome://newtab/", title: "New Tab", loading: true, back: false, forward: false)
    page.tabChanged(
      tabID, url: "chrome://new-tab-page/", title: "New Tab", loading: false, back: false,
      forward: false)

    for _ in 0..<40 where runtime.navigatedURLs.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
    }

    #expect(runtime.navigatedURLs == ["about:blank"])
    #expect(!windowClosed)

    // Simulate Chromium committing the about:blank navigation.
    page.tabChanged(
      tabID, url: "about:blank", title: "", loading: false, back: false, forward: false)
    #expect(store.showsStartPage)
    #expect(store.session.selectedPage?.tab.url.absoluteString == "about:blank")
    #expect(store.session.selectedPage?.tab.title != "Privacy error")
  }

  @Test func reloadCancelsQueuedChromiumNewTabClose() async throws {
    let profile = BrowserProfile(name: "Work")
    let untrusted = BrowserTab(url: URL(string: "https://untrusted.example/")!)
    let space = BrowserSpace(
      profileID: profile.id, name: "Work", symbol: "globe", tint: .ocean,
      tabs: [untrusted], selectedTabID: untrusted.id)
    let store = BrowserStore(
      session: try BrowserSession(
        profiles: [profile], spaces: [space], selectedSpaceID: space.id))
    let runtime = InterstitialRecoveryRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "main-window", store: store,
      presentsNativePanels: false)
    defer { engine.suspensionTask?.cancel() }
    store.library.onLoad = nil
    engine.reconcile()
    try await waitUntilReady(engine, tabID: untrusted.id)

    let tabID = untrusted.id.uuidString
    runtime.onTabChanged?(tabID, "chrome://newtab/", "New Tab", false, false, false)
    #expect(store.onReloadPage?(untrusted.id, profile.id, .normal) == true)
    try await Task.sleep(for: .milliseconds(50))

    #expect(runtime.reloadedTabs == [tabID])
    #expect(runtime.closedTabs.isEmpty)
    #expect(store.session.page(forTabID: untrusted.id) != nil)
  }

  @Test func navigationCancelsQueuedChromiumNewTabClose() async throws {
    let profile = BrowserProfile(name: "Work")
    let untrusted = BrowserTab(url: URL(string: "https://untrusted.example/")!)
    let space = BrowserSpace(
      profileID: profile.id, name: "Work", symbol: "globe", tint: .ocean,
      tabs: [untrusted], selectedTabID: untrusted.id)
    let store = BrowserStore(
      session: try BrowserSession(
        profiles: [profile], spaces: [space], selectedSpaceID: space.id))
    let runtime = InterstitialRecoveryRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "main-window", store: store,
      presentsNativePanels: false)
    defer { engine.suspensionTask?.cancel() }
    store.library.onLoad = nil
    engine.reconcile()
    try await waitUntilReady(engine, tabID: untrusted.id)

    let destination = URL(string: "https://safe.example/")!
    runtime.onTabChanged?(
      untrusted.id.uuidString, "chrome://newtab/", "New Tab", false, false, false)
    #expect(engine.navigateCurrentPage(to: destination))
    try await Task.sleep(for: .milliseconds(50))

    #expect(runtime.navigatedURLs == [destination.absoluteString])
    #expect(runtime.closedTabs.isEmpty)
    #expect(store.session.page(forTabID: untrusted.id) != nil)
  }

  @Test func favoriteNavigationCancelsQueuedChromiumNewTabClose() async throws {
    var session = BrowserSession.fresh()
    let profileID = session.selectedSpace.profileID
    let addedFavorite = session.addFavorite(
      profileID: profileID, originalURL: URL(string: "https://untrusted.example/")!,
      title: "Saved Favorite")
    let favoriteID = try #require(addedFavorite)
    let pageID = try #require(session.favoritePages.first { $0.favoriteID == favoriteID }?.tab.id)
    let selectedFavorite = session.selectFavorite(favoriteID, in: session.selectedSpaceID)
    #expect(selectedFavorite)
    let store = BrowserStore(session: session)
    let runtime = InterstitialRecoveryRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(
      events: events, windowID: "main-window", store: store,
      presentsNativePanels: false)
    defer { engine.suspensionTask?.cancel() }
    store.library.onLoad = nil
    engine.reconcile()
    try await waitUntilReady(engine, tabID: pageID)
    _ = events.router.bindTab(pageID.uuidString, windowID: engine.windowID)

    let destination = URL(string: "https://safe.example/")!
    runtime.onTabChanged?(pageID.uuidString, "chrome://newtab/", "New Tab", false, false, false)
    #expect(store.onNavigatePage?(pageID, profileID, destination) == true)
    try await Task.sleep(for: .milliseconds(50))

    #expect(runtime.navigatedURLs == [destination.absoluteString])
    #expect(runtime.closedTabs.isEmpty)
    #expect(store.session.favoritePage(for: favoriteID) != nil)
  }

  @Test func nonNewTabChangedCancelsQueuedChromiumNewTabClose() async throws {
    let profile = BrowserProfile(name: "Work")
    let untrusted = BrowserTab(url: URL(string: "https://untrusted.example/")!)
    let space = BrowserSpace(
      profileID: profile.id, name: "Work", symbol: "globe", tint: .ocean,
      tabs: [untrusted], selectedTabID: untrusted.id)
    let store = BrowserStore(
      session: try BrowserSession(
        profiles: [profile], spaces: [space], selectedSpaceID: space.id))
    let runtime = InterstitialRecoveryRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "main-window", store: store,
      presentsNativePanels: false)
    defer { engine.suspensionTask?.cancel() }
    store.library.onLoad = nil
    engine.reconcile()
    try await waitUntilReady(engine, tabID: untrusted.id)

    let tabID = untrusted.id.uuidString
    runtime.onTabChanged?(tabID, "chrome://newtab/", "New Tab", false, false, false)
    runtime.onTabChanged?(tabID, "https://safe.example/", "Safe", false, false, false)
    try await Task.sleep(for: .milliseconds(50))

    #expect(runtime.closedTabs.isEmpty)
    #expect(store.session.page(forTabID: untrusted.id)?.tab.title == "Safe")
  }

  @Test func permissionRequestIsDeniedWhileTabIsClosingFromChromiumNewTab() async throws {
    let profile = BrowserProfile(name: "Work")
    let tab = BrowserTab(url: URL(string: "https://meet.example/")!)
    let space = BrowserSpace(
      profileID: profile.id, name: "Work", symbol: "globe", tint: .ocean,
      tabs: [tab], selectedTabID: tab.id)
    let store = BrowserStore(
      session: try BrowserSession(
        profiles: [profile], spaces: [space], selectedSpaceID: space.id))
    let runtime = InterstitialRecoveryRuntime()
    let events = BrowserRuntimeEvents(runtime: runtime)
    let engine = try BrowserEngine(
      events: events, windowID: "main-window", store: store,
      presentsNativePanels: false)
    defer { engine.suspensionTask?.cancel() }
    store.library.onLoad = nil
    engine.reconcile()
    try await waitUntilReady(engine, tabID: tab.id)
    #expect(events.router.bindTab(tab.id.uuidString, windowID: engine.windowID))

    func mediaPayload(_ id: String) -> [String: Any] {
      [
        "schemaVersion": 1,
        "kind": "websiteMediaRequested",
        "id": id,
        "windowID": engine.windowID,
        "profileID": profile.id.uuidString,
        "tabID": tab.id.uuidString,
        "pageURL": tab.url.absoluteString,
        "origin": "https://meet.example",
        "permissions": ["microphone"],
      ]
    }

    // Approve once first so this also verifies the closing-tab check runs before session auto-approval.
    runtime.onWebsiteMediaRequest?(mediaPayload("call-approved"))
    #expect(store.sheet?.id == "permission-call-approved")
    store.resolveWebsitePermission("call-approved", accepted: true)
    #expect(runtime.resolvedMedia.contains { $0.id == "call-approved" && $0.accepted })

    runtime.onTabChanged?(tab.id.uuidString, "chrome://newtab/", "New Tab", false, false, false)
    runtime.onWebsiteMediaRequest?(mediaPayload("call-closing"))

    #expect(runtime.resolvedMedia.contains { $0.id == "call-closing" && !$0.accepted })
    #expect(store.sheet == nil)
    #expect(store.websitePermissionRequests.isEmpty)
    #expect(engine.notice == nil)

    for _ in 0..<40 where store.session.page(forTabID: tab.id) != nil {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(runtime.closedTabs == [tab.id.uuidString])
  }

  @Test func privateNavigationCancelsQueuedChromiumNewTabReplacement() async throws {
    let tabID = UUID()
    let store = BrowserStore(
      privateSession: try BrowserSession.privateWindow(
        sourceProfileID: UUID(), firstTabID: tabID))
    let runtime = PrivateInterstitialRecoveryRuntime()
    let page = PrivatePageSession(
      runtime: runtime, contextID: UUID().uuidString,
      windowID: UUID().uuidString, firstTabID: tabID, store: store)
    defer { page.stopSleepingTabWatch() }

    let destination = URL(string: "https://safe.example/")!
    page.tabChanged(
      tabID, url: "chrome://newtab/", title: "New Tab", loading: false, back: false, forward: false)
    #expect(page.navigate(tabID, to: destination))
    try await Task.sleep(for: .milliseconds(50))

    #expect(runtime.navigatedURLs == [destination.absoluteString])
  }

  @Test func privateFailedBlankNavigateCleansPendingReplacementSoRetryRuns() async throws {
    let tabID = UUID()
    let store = BrowserStore(
      privateSession: try BrowserSession.privateWindow(
        sourceProfileID: UUID(), firstTabID: tabID))
    let runtime = PrivateInterstitialRecoveryRuntime()
    runtime.rejectNavigate = true
    let page = PrivatePageSession(
      runtime: runtime, contextID: UUID().uuidString,
      windowID: UUID().uuidString, firstTabID: tabID, store: store)
    defer { page.stopSleepingTabWatch() }

    page.tabChanged(
      tabID, url: "chrome://newtab/", title: "New Tab", loading: false, back: false, forward: false)
    for _ in 0..<40 where runtime.navigatedURLs.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(runtime.navigatedURLs == ["about:blank"])

    runtime.rejectNavigate = false
    page.tabChanged(
      tabID, url: "chrome://newtab/", title: "New Tab", loading: false, back: false, forward: false)
    for _ in 0..<40 where runtime.navigatedURLs.count < 2 {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(runtime.navigatedURLs == ["about:blank", "about:blank"])
  }

  @Test func privateNonLiveTabCleansPendingReplacementSoLaterLiveTabRecovers() async throws {
    let tabID = UUID()
    let store = BrowserStore(
      privateSession: try BrowserSession.privateWindow(
        sourceProfileID: UUID(), firstTabID: tabID))
    let runtime = PrivateInterstitialRecoveryRuntime()
    let page = PrivatePageSession(
      runtime: runtime, contextID: UUID().uuidString,
      windowID: UUID().uuidString, firstTabID: UUID(), store: store)
    defer { page.stopSleepingTabWatch() }

    page.tabChanged(
      tabID, url: "chrome://newtab/", title: "New Tab", loading: false, back: false, forward: false)
    try await Task.sleep(for: .milliseconds(50))
    #expect(runtime.navigatedURLs.isEmpty)

    page.reconcile()
    #expect(page.liveTabs.contains(tabID))

    page.tabChanged(
      tabID, url: "chrome://newtab/", title: "New Tab", loading: false, back: false, forward: false)
    for _ in 0..<40 where runtime.navigatedURLs.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(runtime.navigatedURLs == ["about:blank"])
  }

  private func waitUntilReady(_ engine: BrowserEngine, tabID: UUID) async throws {
    for _ in 0..<40 where !engine.liveTabs.contains(tabID) {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(engine.liveTabs.contains(tabID))
  }
}

private final class InterstitialRecoveryRuntime: ARCChromiumRuntime, @unchecked Sendable {
  nonisolated(unsafe) var tabWindows: [String: String] = [:]
  nonisolated(unsafe) var tabProfiles: [String: String] = [:]
  nonisolated(unsafe) var closedTabs: [String] = []
  nonisolated(unsafe) var reloadedTabs: [String] = []
  nonisolated(unsafe) var navigatedURLs: [String] = []
  nonisolated(unsafe) var resolvedMedia: [(id: String, accepted: Bool)] = []
  nonisolated(unsafe) var insideEngineEvent = false
  nonisolated(unsafe) var reentrantCloses = 0

  override func isWindowOpenID(_ windowID: String) -> Bool { true }

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    completion(nil)
  }

  override func openTabID(_ tabID: String, profileID: String, windowID: String, url: String) throws
  {
    tabWindows[tabID] = windowID
    tabProfiles[tabID] = profileID
  }

  override func windowID(forTabID tabID: String) -> String? { tabWindows[tabID] }

  override func profileID(forTabID tabID: String) -> String? { tabProfiles[tabID] }

  override func placeTabIDs(
    _ tabIDs: [String], pinnedIDs: [String], profileID: String, windowID: String
  ) -> Bool { true }

  override func extensions(forProfileID profileID: String) -> [[String: Any]] { [] }

  override func refreshDownloads(forProfileID profileID: String) {}

  override func endDeveloperSession(forTabID tabID: String, profileID: String, windowID: String) {}

  override func bookmarks(
    forProfileID profileID: String,
    completion: @escaping @MainActor @Sendable ([AnyHashable: Any]?, Error?) -> Void
  ) {
    completion([:], nil)
  }

  override func history(
    forProfileID profileID: String, limit: Int,
    completion: @escaping @MainActor @Sendable ([[AnyHashable: Any]]?, Error?) -> Void
  ) {
    completion([], nil)
  }

  override func reloadTabID(_ tabID: String, profileID: String, mode: ARCPageReloadMode) -> Bool {
    reloadedTabs.append(tabID)
    return true
  }

  override func navigateTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) -> Bool {
    navigatedURLs.append(url)
    return true
  }

  override func resolveWebsiteMediaRequestID(
    _ requestID: String, accepted: Bool, audioDeviceID: String?, videoDeviceID: String?
  ) {
    resolvedMedia.append((requestID, accepted))
  }

  override func siteSettings(
    forOrigin origin: String, profileID: String,
    completion: @escaping @MainActor ([String: [AnyHashable: Any]]?, Error?) -> Void
  ) {
    completion(nil, nil)
  }

  override func setSiteSetting(
    _ type: String, value: String, origin: String, profileID: String,
    completion: @escaping @MainActor (Error?) -> Void
  ) {
    completion(nil)
  }

  override func closeTabID(_ tabID: String) {
    if insideEngineEvent { reentrantCloses += 1 }
    closedTabs.append(tabID)
    let windowID = tabWindows.removeValue(forKey: tabID) ?? ""
    tabProfiles.removeValue(forKey: tabID)
    onTabClosed?(tabID, windowID)
  }
}

private final class PrivateInterstitialRecoveryRuntime: ARCChromiumRuntime, @unchecked Sendable {
  nonisolated(unsafe) var navigatedURLs: [String] = []
  nonisolated(unsafe) var rejectNavigate = false

  override func openPrivateTabID(
    _ tabID: String, windowID: String, contextID: String, url: String
  ) throws {}

  override func selectPrivateTabID(_ tabID: String, windowID: String, contextID: String) -> Bool {
    true
  }

  override func closePrivateTabID(
    _ tabID: String, windowID: String, contextID: String,
    completion: @escaping @MainActor @Sendable (Bool) -> Void
  ) {
    MainActor.assumeIsolated { completion(true) }
  }

  override func navigatePrivateTabID(
    _ tabID: String, windowID: String, contextID: String, url: String
  ) -> Bool {
    navigatedURLs.append(url)
    return !rejectNavigate
  }
}
