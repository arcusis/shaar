// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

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
    let target = SiteControlTarget(
      tabID: tabID, profileID: store.session.selectedSpace.profileID, url: url)
    engine.developerModels[tabID] = DeveloperPageModel(target: target, engine: engine)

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
    engine.developerModels.removeValue(forKey: tabID)?.close()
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
