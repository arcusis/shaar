// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct BrowserEngineDevelopmentPageTests {
  @Test func ordinaryNavigationOnlyCreatesDeveloperModelForSavedOverrides() throws {
    let store = BrowserStore()
    let url = try #require(URL(string: "https://simulation.example/"))
    store.perform(.open(url))
    let tab = try #require(store.session.selectedPage?.tab)
    let profile = store.session.selectedSpace.profileID
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: DevelopmentProbeRuntime()), store: store)
    defer { engine.developerModels[tab.id]?.close() }
    engine.developerDocumentChanged(tab.id, url: url)
    #expect(engine.developerModels.isEmpty)
    let target = SiteControlTarget(tabID: tab.id, profileID: profile, url: url)
    let origin = try #require(target.origin)
    store.preferences.setDeveloperSimulation(
      DeveloperSimulation(darkMode: true), on: origin, for: profile)
    engine.developerDocumentChanged(tab.id, url: url)
    let model = try #require(engine.developerModels[tab.id])
    #expect(model.simulation.darkMode)
    engine.developerDocumentChanged(tab.id, url: url, committed: true)
    #expect(model.documentGeneration == 1)
  }

  @Test func ordinaryDocumentsDoNotAllocateDeveloperModels() throws {
    let url = try #require(URL(string: "https://ordinary.example/"))
    let profile = UUID()
    let tabs = (0..<10_000).map { _ in BrowserTab(url: url) }
    let spaces = (0..<100).map { index in
      BrowserSpace(
        profileID: profile, name: "Space \(index)", symbol: "globe", tint: .ocean,
        tabs: Array(tabs[(index * 100)..<((index + 1) * 100)]))
    }
    let store = BrowserStore(
      session: try BrowserSession(
        profiles: [BrowserProfile(id: profile, name: "Test")], spaces: spaces,
        selectedSpaceID: spaces[0].id))
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: DevelopmentProbeRuntime()), store: store)
    for tab in tabs {
      engine.developerDocumentChanged(tab.id, url: url, profileID: profile)
    }
    #expect(engine.developerModels.isEmpty)
  }

  @Test func aSavedSimulationCreatesOneModelAndLaterCommitsUpdateIt() throws {
    let store = BrowserStore()
    let url = try #require(URL(string: "https://simulation.example/"))
    store.perform(.open(url))
    let id = try #require(store.session.selectedPage?.tab.id)
    let profile = store.session.selectedSpace.profileID
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: DevelopmentProbeRuntime()), store: store)
    store.preferences.setDeveloperSimulation(
      DeveloperSimulation(darkMode: true), on: "https://simulation.example", for: profile)
    engine.developerDocumentChanged(id, url: url, committed: true)
    let model = try #require(engine.developerModels[id])
    #expect(model.simulation.darkMode && model.documentGeneration == 1)
    let next = try #require(URL(string: "https://ordinary.example/"))
    engine.developerDocumentChanged(id, url: next, committed: true)
    #expect(engine.developerModels[id] === model)
    #expect(model.target.url == next && !model.simulation.isActive && model.documentGeneration == 2)
    engine.forgetTabState(id)
    #expect(model.closed)
  }

  @Test func dockedToolsAllocateOnlyForTheirOwnTab() throws {
    let store = BrowserStore()
    let url = try #require(URL(string: "https://tools.example/"))
    store.perform(.open(url))
    let id = try #require(store.session.selectedPage?.tab.id)
    let runtime = DevelopmentProbeRuntime()
    let engine = try BrowserEngine(events: BrowserRuntimeEvents(runtime: runtime), store: store)
    engine.developerDocumentChanged(id, url: url)
    #expect(engine.developerModels.isEmpty)
    runtime.dock.tabID = id
    engine.developerDocumentChanged(id, url: url)
    #expect(engine.developerModels[id]?.target.url == url)
    engine.forgetTabState(id)
  }

  @Test func tabAndWindowClosureReleaseIndependentCachesAndCancelProbes() throws {
    let store = BrowserStore()
    let url = try #require(URL(string: "http://localhost:5173/"))
    store.perform(.open(url))
    let first = try #require(store.session.selectedPage?.tab.id)
    store.perform(.open(url.appending(path: "next")))
    let second = try #require(store.session.selectedPage?.tab.id)
    let events = BrowserRuntimeEvents(runtime: DevelopmentProbeRuntime())
    let engine = try BrowserEngine(events: events, windowID: "owner", store: store)
    let profile = store.session.selectedSpace.profileID
    for id in [first, second] {
      #expect(events.router.bindTab(id.uuidString, windowID: engine.windowID))
      engine.liveTabs.insert(id)
      engine.tabEngines[id] = TabEngineState()
      engine.engineNotices[id] = PageEngineNotice(
        profileID: profile, address: url, kind: .offersSafari)
      engine.tabsMutedByUser.insert(id)
      engine.seedFavicon(NSImage(size: NSSize(width: 1, height: 1)), for: id)
      engine.updateDevelopmentPage(tabID: id, url: url, loading: false)
      let target = SiteControlTarget(tabID: id, profileID: profile, url: url)
      engine.developerModels[id] = DeveloperPageModel(target: target, engine: engine)
    }
    let firstProbe = try #require(engine.developmentProbeTasks[first])
    let secondProbe = try #require(engine.developmentProbeTasks[second])
    weak var model: DeveloperPageModel?
    model = engine.developerModels[first]
    events.router.tabClosed(first.uuidString, windowID: engine.windowID)
    #expect(model == nil && firstProbe.isCancelled && !secondProbe.isCancelled)
    #expect(engine.liveTabs == [second] && engine.tabsMutedByUser == [second])
    #expect(Array(engine.tabEngines.keys) == [second])
    #expect(Array(engine.engineNotices.keys) == [second])
    #expect(Array(engine.favicons.keys) == [second])
    #expect(Array(engine.developmentPages.keys) == [second])

    events.windowClosed(engine.windowID, quitting: false)
    #expect(secondProbe.isCancelled && engine.developmentProbeTasks.isEmpty)
    #expect(engine.developerModels.isEmpty && engine.developmentPages.isEmpty)
    #expect(engine.developmentPageURLs.isEmpty && engine.developmentProbedURLs.isEmpty)
    #expect(engine.developmentProbeRequests.isEmpty && engine.tabsMutedByUser.isEmpty)
    #expect(engine.favicons.isEmpty && engine.liveTabs.isEmpty)
    #expect(engine.tabEngines.isEmpty && engine.engineNotices.isEmpty)
  }

  private func waitForReplies(_ count: Int, from runtime: DevelopmentProbeRuntime) async throws {
    try #require(await eventually { runtime.replies.count >= count })
  }

  @Test func reloadAtSameURLIgnoresThePreviousFrameworkProbe() async throws {
    let store = BrowserStore()
    let url = try #require(URL(string: "http://localhost:5173/app"))
    store.perform(.open(url))
    let tabID = try #require(store.session.selectedSpace.selectedTab?.id)
    let runtime = DevelopmentProbeRuntime()
    runtime.tabWindows[tabID.uuidString] = "development-window"
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "development-window", store: store)
    engine.developerDocumentChanged(tabID, url: url)
    #expect(engine.developerModels.isEmpty)

    engine.updateDevelopmentPage(tabID: tabID, url: url, loading: true)
    engine.updateDevelopmentPage(tabID: tabID, url: url, loading: false)
    try await waitForReplies(1, from: runtime)

    engine.updateDevelopmentPage(tabID: tabID, url: url, loading: true)
    engine.updateDevelopmentPage(tabID: tabID, url: url, loading: false)
    try await waitForReplies(2, from: runtime)

    runtime.replies[0](
      ["result": ["value": "{\"resourcePaths\":[\"/@vite/client\"],\"documentMarkers\":[]}"]], nil)
    try await Task.sleep(for: .milliseconds(10))
    #expect(engine.developmentPages[tabID]?.detectedFramework == nil)

    runtime.replies[1](
      [
        "result": ["value": "{\"resourcePaths\":[\"/_next/static/app.js\"],\"documentMarkers\":[]}"]
      ], nil)
    #expect(await eventually { engine.developmentPages[tabID]?.detectedFramework == .nextJS })
    #expect(engine.developerModels.isEmpty)
    engine.cancelDevelopmentProbeTasks()
    engine.suspensionTask?.cancel()
  }

  @Test func startingANavigationCancelsThePendingFrameworkProbe() throws {
    let store = BrowserStore()
    let url = try #require(URL(string: "http://localhost:5173/app"))
    store.perform(.open(url))
    let tabID = try #require(store.session.selectedSpace.selectedTab?.id)
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: ARCChromiumRuntime()), store: store)

    engine.updateDevelopmentPage(tabID: tabID, url: url, loading: false)
    let pending = try #require(engine.developmentProbeTasks[tabID])
    engine.updateDevelopmentPage(tabID: tabID, url: url, loading: true)

    #expect(pending.isCancelled)
    #expect(engine.developmentProbeTasks[tabID] == nil)
    engine.cancelDevelopmentProbeTasks()
  }

  @Test func completedLocalPageIsProbedOnceWithoutDiscardingEnrichment() throws {
    let store = BrowserStore()
    let url = try #require(URL(string: "http://localhost:5173/app"))
    store.perform(.open(url))
    let tabID = try #require(store.session.selectedSpace.selectedTab?.id)
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: ARCChromiumRuntime()), store: store)

    engine.updateDevelopmentPage(tabID: tabID, url: url, loading: true)
    #expect(engine.developmentPages[tabID]?.isDevelopmentPage == true)
    #expect(engine.developmentProbedURLs[tabID] == nil)

    engine.updateDevelopmentPage(tabID: tabID, url: url, loading: false)
    #expect(engine.developmentProbedURLs[tabID] == url)
    engine.developmentPages[tabID] = DevelopmentPage.detect(
      url: url, markers: DevelopmentPageMarkers(resourcePaths: ["/@vite/client"]))

    engine.updateDevelopmentPage(tabID: tabID, url: url, loading: false)
    #expect(engine.developmentPages[tabID]?.detectedFramework == .vite)
    #expect(engine.developmentProbedURLs[tabID] == url)
  }

  @Test func nonLocalPageDoesNotScheduleAFrameworkProbe() throws {
    let store = BrowserStore()
    let url = try #require(URL(string: "https://www.example.com"))
    store.perform(.open(url))
    let tabID = try #require(store.session.selectedSpace.selectedTab?.id)
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: ARCChromiumRuntime()), store: store)

    engine.updateDevelopmentPage(tabID: tabID, url: url, loading: false)

    #expect(engine.developmentPages[tabID]?.isDevelopmentPage == false)
    #expect(engine.developmentProbedURLs[tabID] == nil)
  }
}

@MainActor
private final class DevelopmentProbeRuntime: ARCChromiumRuntime {
  @MainActor final class Dock { var tabID: UUID? }
  let dock = Dock()

  override func devToolsView(forTabID tabID: String) -> NSView? {
    MainActor.assumeIsolated { [dock] in dock.tabID?.uuidString == tabID ? NSView() : nil }
  }

  nonisolated(unsafe) var tabWindows: [String: String] = [:]
  nonisolated(unsafe) var replies: [@MainActor @Sendable ([String: Any]?, Error?) -> Void] = []

  override func windowID(forTabID tabID: String) -> String? { tabWindows[tabID] }

  override func endDeveloperSession(forTabID tabID: String, profileID: String, windowID: String) {}

  override func developerCall(
    _ method: String, params: [AnyHashable: Any], tabID: String, profileID: String,
    windowID: String, completion: @escaping @MainActor @Sendable ([String: Any]?, Error?) -> Void
  ) {
    replies.append(completion)
  }
}
