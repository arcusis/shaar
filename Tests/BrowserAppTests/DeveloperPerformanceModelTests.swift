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
struct DeveloperPerformanceModelTests {
  @Test func runtimeSimulationFailuresUseLocalizedRecoveryCopy() {
    let error = NSError(
      domain: "DevTools", code: 1, userInfo: [NSLocalizedDescriptionKey: "The engine refused."])
    #expect(
      DeveloperPageModel.failureMessage(for: error)
        == InspectorToolsL10n.string("Could not apply developer settings. Try again."))
    let known = DeveloperModeFailure("The page changed. Try again.")
    #expect(DeveloperPageModel.failureMessage(for: known) == known.localizedDescription)
  }

  @Test func disablingPerformanceClearsThePreviousSnapshot() async throws {
    let model = DeveloperPageModel(
      target: SiteControlTarget(
        tabID: UUID(), profileID: UUID(), url: try #require(URL(string: "https://example.test"))),
      engine: nil)
    model.performanceEnabled = true
    model.performanceSnapshot = PagePerformanceSnapshot(page: ["requests": 5], engineMetrics: [])

    model.setPerformanceEnabled(false)
    await Task.yield()

    #expect(!model.performanceEnabled)
    #expect(model.performanceSnapshot == nil)
  }

  @Test func refreshingWhileDisabledDoesNotReplaceTheSnapshot() async throws {
    let model = DeveloperPageModel(
      target: SiteControlTarget(
        tabID: UUID(), profileID: UUID(), url: try #require(URL(string: "https://example.test"))),
      engine: nil)
    let previous = PagePerformanceSnapshot(page: ["requests": 5], engineMetrics: [])
    model.performanceSnapshot = previous

    try await model.refreshPerformance()

    #expect(!model.performanceEnabled)
    #expect(model.performanceSnapshot == previous)
  }

  @Test func enabledRefreshRequiresAnOwnedDeveloperSession() async throws {
    let model = DeveloperPageModel(
      target: SiteControlTarget(
        tabID: UUID(), profileID: UUID(), url: try #require(URL(string: "https://example.test"))),
      engine: nil)
    model.performanceEnabled = true

    await #expect(throws: DeveloperModeFailure.self) {
      try await model.refreshPerformance()
    }
    #expect(model.performanceSnapshot == nil)
  }

  @Test func closingCancelsThePendingDeveloperDrainCall() async throws {
    let store = BrowserStore(session: .fresh())
    store.perform(.open(try #require(URL(string: "https://developer.example"))))
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let runtime = PendingDeveloperCallRuntime()
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "developer-window", store: store)
    runtime.tabWindows[tab.id.uuidString] = "developer-window"
    let target = SiteControlTarget(
      tabID: tab.id, profileID: try #require(store.session.profileID(forTabID: tab.id)),
      url: tab.url)
    let model = DeveloperPageModel(target: target, engine: engine)
    var simulation = DeveloperSimulation()
    simulation.darkMode = true

    model.set(simulation)
    try #require(await eventually { runtime.pending != nil })

    model.close()
    #expect(await eventually { !model.applying })
    runtime.complete(with: ["result": ["value": "fixture-agent"]])
    engine.suspensionTask?.cancel()
  }

  @Test func cancelledRefreshStopsBeforeAcquiringDeveloperSession() async throws {
    let model = DeveloperPageModel(
      target: SiteControlTarget(
        tabID: UUID(), profileID: UUID(), url: try #require(URL(string: "https://example.test"))),
      engine: nil)
    model.performanceEnabled = true

    let refresh = Task { @MainActor in try await model.refreshPerformance() }
    refresh.cancel()

    await #expect(throws: CancellationError.self) { try await refresh.value }
  }

  @Test func disablingWhileEnableIsPendingCannotReinstallObservers() async throws {
    var session = BrowserSession.fresh()
    let url = try #require(URL(string: "https://example.test"))
    let opened = session.open(url)
    let id = try #require(opened)
    let store = BrowserStore(session: session)
    let runtime = PendingDeveloperCallRuntime()
    let engine = try BrowserEngine(events: BrowserRuntimeEvents(runtime: runtime), store: store)
    defer { engine.suspensionTask?.cancel() }
    runtime.tabWindows[id.uuidString] = engine.windowID
    let target = SiteControlTarget(
      tabID: id, profileID: try #require(session.profileID(forTabID: id)), url: url)
    let model = DeveloperPageModel(target: target, engine: engine)
    model.performanceEnabled = true
    let refresh = Task { try await model.refreshPerformance() }
    try #require(await eventually { runtime.pending != nil })
    let enable = try #require(runtime.pending)
    runtime.pending = nil

    model.setPerformanceEnabled(false)
    try #require(await eventually { runtime.pending != nil })
    #expect(runtime.expression?.contains("dispose") == true)
    runtime.complete(with: ["result": ["value": true]])
    runtime.replyImmediately = true
    enable([:], nil)
    try await refresh.value
    #expect(runtime.installs == 0)
    #expect(!model.performanceEnabled)
    #expect(model.performanceSnapshot == nil)
  }

  @Test func developerCallRejectsReplyAfterModelClose() async throws {
    var session = BrowserSession.fresh()
    let openedTabID = session.open(URL(string: "https://example.test")!)
    let tabID = try #require(openedTabID)
    let page = try #require(session.page(forTabID: tabID)?.tab)
    let store = BrowserStore(session: session)
    let runtime = PendingDeveloperCallRuntime()
    let engine = try BrowserEngine(events: BrowserRuntimeEvents(runtime: runtime), store: store)
    defer { engine.suspensionTask?.cancel() }
    runtime.tabWindows[tabID.uuidString] = engine.windowID
    let target = SiteControlTarget(
      tabID: page.id, profileID: try #require(store.session.profileID(forTabID: page.id)),
      url: page.url)
    let model = DeveloperPageModel(target: target, engine: engine)
    let call = Task {
      do {
        _ = try await model.call("Runtime.evaluate")
        return false
      } catch is DeveloperModeFailure {
        return true
      } catch {
        return false
      }
    }
    try #require(await eventually { runtime.pending != nil })

    model.close()
    runtime.complete(with: ["result": [:]])

    #expect(await call.value)
  }
}

@MainActor
private final class PendingDeveloperCallRuntime: ARCChromiumRuntime {
  nonisolated(unsafe) var tabWindows: [String: String] = [:]
  nonisolated(unsafe) var pending: (@MainActor @Sendable ([String: Any]?, Error?) -> Void)?

  override func windowID(forTabID tabID: String) -> String? { tabWindows[tabID] }

  override func beginDeveloperSession(
    forTabID tabID: String, profileID: String, windowID: String
  ) -> Bool { true }

  override func endDeveloperSession(forTabID tabID: String, profileID: String, windowID: String) {}

  nonisolated(unsafe) var expression: String?
  nonisolated(unsafe) var installs = 0
  nonisolated(unsafe) var replyImmediately = false

  override func developerCall(
    _ method: String, params: [AnyHashable: Any], tabID: String, profileID: String,
    windowID: String,
    completion: @escaping @MainActor @Sendable ([String: Any]?, (any Error)?) -> Void
  ) {
    expression = params["expression"] as? String
    if expression == PagePerformanceScript.install { installs += 1 }
    if replyImmediately {
      Task { @MainActor in completion([:], nil) }
    } else {
      pending = completion
    }
  }

  func complete(with result: [String: Any]) {
    pending?(result, nil)
    pending = nil
  }
}
