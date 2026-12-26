// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import CoreSpotlight
import Testing

@testable import ArcusisBrowser

private actor RecordingSpotlightIndex: SpotlightIndex {
  private(set) var items: [String: SpotlightItem] = [:]
  private(set) var batches: [[SpotlightItem]] = []
  private(set) var removedDomains: [String] = []
  private(set) var removedIDs: [String] = []
  var onInsert: (@Sendable () async throws -> Void)?

  func beforeNextInsert(_ action: @escaping @Sendable () async throws -> Void) {
    onInsert = action
  }

  func delete(domains: [String]) {
    removedDomains += domains
    items = items.filter { _, item in
      let domain = item.destination.domain
      return !domains.contains { domain == $0 || domain.hasPrefix($0 + ".") }
    }
  }

  func delete(identifiers: [String]) {
    removedIDs += identifiers
    for id in identifiers { items[id] = nil }
  }

  func index(_ additions: [SpotlightItem]) async throws {
    let action = onInsert
    onInsert = nil
    try await action?()
    batches.append(additions)
    for item in additions { items[item.destination.identifier] = item }
  }
}

@Suite @MainActor
struct ShaarSpotlightIndexerTests {
  private let index = RecordingSpotlightIndex()
  private let indexer: ShaarSpotlightIndexer

  init() {
    // Hold ordinary updates until flush so a deletion must bypass the timer to pass.
    indexer = ShaarSpotlightIndexer(index: index, delay: .seconds(3600))
  }

  private func fixture() throws -> BrowserSession {
    var session = BrowserSession.fresh()
    let profile = session.selectedSpace.profileID
    let favorite = session.addFavorite(
      profileID: profile, originalURL: URL(string: "https://docs.example/account?key=original")!,
      title: "Documentation")
    _ = session.updateFavoritePage(
      try #require(favorite), url: URL(string: "https://different.example/account")!,
      title: "Live navigation")
    let pin = session.open(URL(string: "https://pin.example")!)
    session.togglePin(try #require(pin))
    _ = session.open(URL(string: "https://tab.example/path?key=value#section")!)
    return session
  }

  private func activity(_ identifier: String) -> NSUserActivity {
    let activity = NSUserActivity(activityType: CSSearchableItemActionType)
    activity.userInfo = [CSSearchableItemActivityIdentifier: identifier]
    return activity
  }

  @Test func sharedDefinitionsAreUniqueAndOnlySavedWebPagesArePublished() async throws {
    var session = try fixture()
    _ = session.open(URL(filePath: "/tmp/local-document.pdf"))
    let closed = session.open(URL(string: "https://closed.example")!)
    session.closeTab(try #require(closed))
    var workspace = try BrowserWorkspace(session: session)
    _ = try workspace.addWindow()
    indexer.schedule(workspace)
    await indexer.flush()
    let items = await index.items
    #expect(items.count == 5)
    #expect(items.values.filter { $0.destination.kind == .space }.count == 2)
    #expect(items.values.filter { $0.destination.kind == .pin }.count == 1)
    let favorite = try #require(items.values.first { $0.destination.kind == .favorite })
    #expect(favorite.title == "Documentation")
    #expect(favorite.detail == "docs.example")
    let tab = try #require(items.values.first { $0.destination.kind == .tab })
    #expect(tab.detail.contains("tab.example"))
    for (id, item) in items {
      #expect(!id.contains(".example"))
      #expect(!item.detail.contains("key="))
      #expect(SpotlightDestination(activity(id)) == item.destination)
    }
    #expect(await index.removedDomains == [SpotlightDestination.root])
  }

  @Test func tenThousandTabsCoalesceAndKeepEverySpaceAndFavorite() async throws {
    let profile = BrowserProfile(name: "Research")
    let url = URL(string: "https://reference.example")!
    let spaces = (0..<100).map { number in
      let tabs = (0..<100).map { BrowserTab(url: url, title: "Reference \($0)") }
      return BrowserSpace(
        profileID: profile.id, name: "Space \(number)", symbol: "book", tint: .ocean,
        tabs: tabs, selectedTabID: tabs.last?.id)
    }
    let favorite = BrowserFavorite(profileID: profile.id, originalURL: url)
    let session = try BrowserSession(
      profiles: [profile], spaces: spaces, selectedSpaceID: spaces[99].id, favorites: [favorite])
    let workspace = try BrowserWorkspace(session: session)
    for _ in 0..<100 { indexer.schedule(workspace, change: .pages) }
    #expect(await index.batches.isEmpty)
    await indexer.flush()
    let batches = await index.batches
    let items = batches.flatMap { $0 }
    #expect(items.count == 101 + ShaarSpotlightIndexer.tabLimit)
    #expect(batches.count == 4)
    #expect(batches.allSatisfy { $0.count <= ShaarSpotlightIndexer.batchSize })
    let ids = Set(items.map(\.destination.id))
    #expect(ids.contains(favorite.id))
    #expect(ids.isSuperset(of: spaces.map(\.id)))
    #expect(ids.isSuperset(of: spaces.compactMap(\.selectedTabID)))
    indexer.schedule(workspace)
    await indexer.flush()
    #expect(await index.batches == batches)
  }

  @Test func pageChangesPublishOnlyTheLatestTitleAndRemoveClosedTabs() async throws {
    let workspace = try BrowserWorkspaceStore(initialSession: fixture())
    let store = try #require(workspace.stores.values.first)
    let tab = try #require(store.session.selectedPage?.tab)
    workspace.startSpotlight(indexer)
    await indexer.flush()
    for number in 1...40 {
      store.nativeTabChanged(tab.id, url: tab.url, title: "Revision \(number)")
    }
    await indexer.flush()
    let batches = await index.batches
    #expect(batches.count == 2)
    #expect(batches.last?.map(\.title) == ["Revision 40"])
    store.nativeTabClosed(tab.id)
    await indexer.flush()
    let items = await index.items
    #expect(!items.values.contains { $0.destination.id == tab.id })
    #expect(await index.removedIDs.count == 1)
  }

  @Test func favoriteSpaceAndProfileRemovalsBypassTheTimer() async throws {
    let session = try fixture()
    let workspace = try BrowserWorkspaceStore(initialSession: session)
    let store = try #require(workspace.stores.values.first)
    let favorite = SpotlightDestination(session.favorites[0])
    let space = SpotlightDestination(session.selectedSpace)
    workspace.startSpotlight(indexer)
    await indexer.flush()
    #expect(store.removeFavorite(favorite.id))
    await indexer.waitForWrites()
    #expect(await index.removedIDs.contains(favorite.identifier))
    #expect(await index.items[favorite.identifier] == nil)
    workspace.removeSpace(space.id)
    await indexer.waitForWrites()
    #expect(await index.removedDomains.contains(space.domain))
    #expect(await index.items.count == 1)
    let remaining = SpotlightDestination(session.spaces[1])
    try workspace.deleteProfile(remaining.profileID, movingSpacesTo: nil)
    await indexer.waitForWrites()
    #expect(await index.removedDomains.contains(remaining.profileDomain))
    let items = await index.items
    #expect(!items.values.contains { $0.destination.profileID == remaining.profileID })
  }

  @Test func deletingAProfileDuringInsertionCannotResurrectItsPages() async throws {
    let session = try fixture()
    let workspace = try BrowserWorkspaceStore(initialSession: session)
    let profile = session.selectedSpace.profileID
    await index.beforeNextInsert {
      try await workspace.deleteProfile(profile, movingSpacesTo: nil)
    }
    workspace.startSpotlight(indexer)
    await indexer.flush()
    let items = await index.items
    #expect(items.count == 1)
    #expect(items.values.first?.destination.profileID == session.spaces[1].profileID)
    #expect(
      await index.removedDomains.contains(SpotlightDestination(session.selectedSpace).profileDomain)
    )
  }

  @Test func interruptedWriteIsRebuiltFromTheLatestWorkspace() async throws {
    let workspace = try BrowserWorkspaceStore(initialSession: fixture())
    await index.beforeNextInsert { throw CocoaError(.fileWriteUnknown) }
    workspace.startSpotlight(indexer)
    await indexer.flush()
    #expect(await index.items.isEmpty)
    workspace.removeSpace(workspace.workspace.catalog.spaces[0].id)
    await indexer.waitForWrites()
    #expect(await index.items.count == 1)
    #expect(await index.removedDomains == [SpotlightDestination.root, SpotlightDestination.root])
  }

  @Test func movingASpaceRetiresItsPreviousProfileAndTabRoutes() async throws {
    let session = try fixture()
    let workspace = try BrowserWorkspaceStore(initialSession: session)
    workspace.startSpotlight(indexer)
    await indexer.flush()
    let original = await index.items
    let oldSpace = SpotlightDestination(session.selectedSpace)
    let newProfile = session.spaces[1].profileID
    try workspace.deleteProfile(oldSpace.profileID, movingSpacesTo: newProfile)
    await indexer.waitForWrites()
    #expect(await index.removedDomains.contains(oldSpace.profileDomain))
    for item in original.values where item.destination.profileID == oldSpace.profileID {
      #expect(item.destination.route(in: workspace.workspace) == nil)
    }
    let current = await index.items
    #expect(current.count == 4)
    #expect(current.values.allSatisfy { $0.destination.profileID == newProfile })
    #expect(current.values.allSatisfy { $0.destination.route(in: workspace.workspace) != nil })
  }

  @Test func closingTheLastWindowKeepsSharedDefinitionsAndDropsOrdinaryTabs() async throws {
    let workspace = try BrowserWorkspaceStore(initialSession: fixture())
    workspace.startSpotlight(indexer)
    await indexer.flush()
    let original = await index.items
    let tab = try #require(original.values.first { $0.destination.kind == .tab }).destination
    try workspace.removeWindow(workspace.workspace.windows[0].id)
    await indexer.flush()
    #expect(tab.route(in: workspace.workspace) == nil)
    let current = await index.items
    #expect(current.count == 4)
    for item in current.values {
      let route = try #require(item.destination.route(in: workspace.workspace))
      #expect(route.windowID == nil)
    }
  }

  @Test func privateSessionsCannotEnterOrReplaceASavedWindow() async throws {
    let session = try fixture()
    var workspace = try BrowserWorkspace(session: session)
    let profile = session.selectedSpace.profileID
    var hidden = try BrowserSession.privateWindow(sourceProfileID: profile, firstTabID: UUID())
    let opened = hidden.open(URL(string: "https://hidden.example")!)
    let tab = try #require(opened)
    hidden.togglePin(tab)
    #expect(throws: WorkspaceError.invalidState) { try BrowserWorkspace(session: hidden) }
    let window = workspace.windows[0].id
    #expect(throws: WorkspaceError.invalidState) {
      try workspace.updateWindow(window, session: hidden)
    }
    indexer.schedule(workspace)
    await indexer.flush()
    let items = await index.items
    #expect(!items.values.contains { $0.destination.id == tab || $0.title.contains("hidden") })
    let store = BrowserStore(privateSession: hidden)
    #expect(
      !SpotlightDestination(hidden.selectedSpace).select(in: store, spaceID: hidden.selectedSpaceID)
    )
  }

  @Test func staleMalformedAndCrossProfileActivitiesCannotNavigate() throws {
    let session = try fixture()
    let workspace = try BrowserWorkspace(session: session)
    let space = session.selectedSpace
    let target = SpotlightDestination(space)
    let other = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
    other.userInfo = [CSSearchableItemActivityIdentifier: target.identifier]
    #expect(SpotlightDestination(other) == nil)
    #expect(SpotlightDestination(NSUserActivity(activityType: CSSearchableItemActionType)) == nil)
    for id in ["", "https://invalid.example", target.identifier + ".extra", "shaar.unknown.tab"] {
      #expect(SpotlightDestination(activity(id)) == nil)
    }
    let wrong = SpotlightDestination(
      profileID: session.spaces[1].profileID, kind: .space, id: space.id)
    #expect(wrong.route(in: workspace) == nil)
    let stale = SpotlightDestination(profileID: space.profileID, kind: .favorite, id: UUID())
    #expect(stale.route(in: workspace) == nil)
  }

  #if !SHAAR_APPSTORE
    @Test func delegateRestoresAndRoutesOnlyInNormalWindows() async throws {
      let session = try fixture()
      let workspace = try BrowserWorkspaceStore(initialSession: session)
      let first = workspace.workspace.windows[0].id
      let second = try workspace.newWindow(from: first)
      let runtime = AgentTabsRuntime()
      let host = NativeBrowserHost(
        events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
        presentation: .hiddenProbe, usesPrimaryWindow: false, keyWindow: { runtime.keyWindow })
      host.webKitStores = { WebKitStores { _ in .nonPersistent() } }
      defer {
        host.detach()
        for window in runtime.windows.values { window.close() }
      }
      let app = NSApplication.shared
      func open(_ target: SpotlightDestination) -> Bool {
        host.application(app, continue: activity(target.identifier), restorationHandler: { _ in })
      }
      #expect(host.application(app, willContinueUserActivityWithType: CSSearchableItemActionType))
      #expect(open(SpotlightDestination(session.spaces[1])))
      try host.restore()
      let store = try #require(workspace.stores[second])
      #expect(store.session.selectedSpaceID == session.spaces[1].id)
      workspace.startSpotlight(indexer)
      host.perform(.newPrivateWindow)
      let owner = try #require(host.privateWindowOwners.first)
      owner.store.perform(.open(URL(string: "https://hidden.example")!))
      let hidden = try #require(owner.store.session.selectedPage?.tab.id)
      runtime.keyWindow = owner.window
      await indexer.flush()
      let items = await index.items
      #expect(!items.values.contains { $0.destination.id == hidden || $0.title.contains("hidden") })
      #expect(!open(SpotlightDestination(owner.store.session.selectedSpace)))
      let tab = try #require(items.values.first { $0.destination.kind == .tab }).destination
      #expect(open(tab))
      #expect(workspace.workspace.focusedWindowID == first)
      #expect(workspace.stores[first]?.session.selectedPage?.tab.id == tab.id)
      #expect(open(SpotlightDestination(session.favorites[0])))
      #expect(
        workspace.stores[first]?.session.selectedSpace.selectedFavoriteID == session.favorites[0].id
      )
      try workspace.focusWindow(second)
      store.perform(.space(session.selectedSpaceID))
      let pin = try #require(items.values.first { $0.destination.kind == .pin }).destination
      #expect(open(pin))
      #expect(
        store.session.selectedPage?.tab.id == workspace.workspace.window(second)?.pins.first?.tabID)
      #expect(owner.store.session.selectedPage?.tab.id == hidden)
    }
  #endif
}
