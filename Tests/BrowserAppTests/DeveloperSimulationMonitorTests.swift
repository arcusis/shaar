// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct DeveloperSimulationMonitorTests {
  @Test func idleTabsNeverPollOrReplayOverrides() async throws {
    let fixture = try SimulationFixture()
    defer { fixture.close() }
    try await fixture.tick(3)
    try await fixture.apply(DeveloperSimulation(darkMode: true))
    try await fixture.tick(8)
    #expect(fixture.runtime.checks.isEmpty)
    #expect(fixture.runtime.media.count == 1)
  }

  @Test func dockRepairRetainsCloseAndCatchesDelayedResetAfterSuccess() async throws {
    let fixture = try SimulationFixture()
    defer { fixture.close() }
    let runtime = fixture.runtime
    try await fixture.apply(DeveloperSimulation(language: .french, reducedMotion: true))
    runtime.dock.open = true
    runtime.matches = false
    try await fixture.tick()
    #expect(runtime.media.count == 2)
    #expect(runtime.checks.last?.contains("prefers-reduced-motion") == true)

    // The repair above reschedules the drain. Closing before another docked tick
    // must still replay every override.
    runtime.dock.open = false
    runtime.matches = true
    try await fixture.tick()
    #expect(runtime.media.count == 3)
    let before = runtime.checks.count
    try await fixture.tick()
    #expect(runtime.media.count == 3)
    runtime.matches = false
    try await fixture.tick()
    #expect(runtime.media.count == 4)
    #expect(runtime.media.last?["prefers-reduced-motion"] == "reduce")
    #expect(runtime.languages == Array(repeating: "fr-FR", count: 4))
    runtime.matches = true
    try await fixture.tick(10)
    #expect(runtime.checks.count - before == 4)
    #expect(runtime.media.count == 4)
  }

  @Test func localeAloneDetectsResetAndPersistentMismatchHasBoundedRepairs() async throws {
    let fixture = try SimulationFixture()
    defer { fixture.close() }
    let runtime = fixture.runtime
    try await fixture.apply(DeveloperSimulation(language: .hebrew))
    runtime.dock.open = true
    try await fixture.tick()
    let expression = try #require(runtime.checks.last)
    #expect(expression.contains("navigator.language"))
    #expect(expression.contains("he-IL"))
    // A model update may observe the close before the next timer tick.
    runtime.dock.open = false
    fixture.model.update(target: fixture.model.target)
    try await fixture.settle()
    #expect(runtime.media.count == 2)
    let before = runtime.checks.count
    runtime.matches = false
    try await fixture.tick(12)
    #expect((2...4).contains(runtime.checks.count - before))
    #expect(runtime.languages == Array(repeating: "he-IL", count: 4))
    let after = runtime.checks.count
    try await fixture.tick(4)
    #expect(runtime.checks.count == after)
    #expect(runtime.media.count == 4)
  }

  @Test func clearingOverridesDiscardsRemainingCloseChecks() async throws {
    let fixture = try SimulationFixture()
    defer { fixture.close() }
    let runtime = fixture.runtime
    try await fixture.apply(DeveloperSimulation(darkMode: true))
    runtime.dock.open = true
    try await fixture.tick()
    runtime.dock.open = false
    try await fixture.tick()
    let before = runtime.checks.count
    try await fixture.apply(DeveloperSimulation())
    try await fixture.tick()
    try await fixture.apply(DeveloperSimulation(reducedMotion: true))
    runtime.matches = false
    try await fixture.tick(6)
    #expect(runtime.checks.count == before)
    #expect(runtime.media.last?["prefers-color-scheme"] == "")
  }

  @Test func lateMismatchCannotReplayAfterReschedulingNavigationOrClose() async throws {
    enum Change: CaseIterable { case reschedule, commit, close }
    for change in Change.allCases {
      let fixture = try SimulationFixture()
      defer { fixture.close() }
      let model = fixture.model
      let runtime = fixture.runtime
      try await fixture.apply(DeveloperSimulation(darkMode: true))
      runtime.dock.open = true
      runtime.holdNextCheck = true
      let check = Task { await model.checkInspectorMedia() }
      defer { check.cancel() }
      for _ in 0..<100 where runtime.pending == nil { await Task.yield() }
      try #require(runtime.pending != nil)
      switch change {
      case .reschedule: model.schedule()
      case .commit: model.update(target: model.target, committed: true)
      case .close: model.close()
      }
      try await fixture.settle()
      let before = runtime.media.count
      runtime.finishCheck(matches: false)
      await check.value
      try await fixture.settle()
      #expect(runtime.media.count == before, "Stale reply after \(change)")
    }
  }
}

@MainActor
private final class SimulationFixture {
  let runtime = SimulationRuntime()
  let store: BrowserStore
  let engine: BrowserEngine
  let model: DeveloperPageModel

  init() throws {
    let store = BrowserStore()
    self.store = store
    store.perform(.open(try #require(URL(string: "https://simulation.example"))))
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let profile = try #require(store.session.profileID(forTabID: tab.id))
    engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: "simulation-window", store: store)
    model = DeveloperPageModel(
      target: SiteControlTarget(tabID: tab.id, profileID: profile, url: tab.url),
      engine: engine, mediaCheckInterval: .seconds(3600))
  }

  func apply(_ simulation: DeveloperSimulation) async throws {
    model.set(simulation)
    try await settle()
  }

  func tick(_ count: Int = 1) async throws {
    for _ in 0..<count {
      await model.checkInspectorMedia()
      try await settle()
    }
  }

  func settle() async throws {
    for _ in 0..<200 where model.applying { await Task.yield() }
    try #require(!model.applying)
    try #require(model.failure == nil)
  }

  func close() {
    model.close()
    runtime.finishCheck(matches: true)
    engine.suspensionTask?.cancel()
  }
}

@MainActor
private final class SimulationRuntime: ARCChromiumRuntime {
  @MainActor final class Dock { var open = false }
  let dock = Dock()
  var matches = true
  var holdNextCheck = false
  var pending: (@MainActor @Sendable ([String: Any]?, Error?) -> Void)?
  var checks: [String] = []
  var media: [[String: String]] = []
  var languages: [String] = []

  override func windowID(forTabID tabID: String) -> String? { "simulation-window" }

  override func devToolsView(forTabID tabID: String) -> NSView? {
    MainActor.assumeIsolated { [dock] in dock.open ? NSView() : nil }
  }

  override func beginDeveloperSession(
    forTabID tabID: String, profileID: String, windowID: String
  ) -> Bool { true }

  override func endDeveloperSession(forTabID tabID: String, profileID: String, windowID: String) {}

  override func developerCall(
    _ method: String, params: [AnyHashable: Any], tabID: String, profileID: String,
    windowID: String,
    completion: @escaping @MainActor @Sendable ([String: Any]?, (any Error)?) -> Void
  ) {
    switch method {
    case "Runtime.evaluate":
      let expression = params["expression"] as? String ?? ""
      if expression == "navigator.userAgent" {
        completion(["result": ["value": "fixture-agent"]], nil)
        return
      }
      checks.append(expression)
      if holdNextCheck {
        holdNextCheck = false
        pending = completion
      } else {
        completion(["result": ["value": matches]], nil)
      }
      return
    case "Emulation.setUserAgentOverride":
      languages.append(params["acceptLanguage"] as? String ?? "")
    case "Emulation.setEmulatedMedia":
      let features = params["features"] as? [[String: String]] ?? []
      var values: [String: String] = [:]
      for feature in features {
        if let key = feature["name"] { values[key] = feature["value"] }
      }
      media.append(values)
    default: break
    }
    completion([:], nil)
  }

  func finishCheck(matches: Bool) {
    pending?(["result": ["value": matches]], nil)
    pending = nil
  }
}
