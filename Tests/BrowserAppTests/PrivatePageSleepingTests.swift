// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct PrivatePageSleepingTests {
  @Test func lifecycleEventsSleepBackgroundTabsAndWakeActiveTabs() throws {
    let firstTabID = UUID()
    let store = BrowserStore(
      privateSession: try BrowserSession.privateWindow(
        sourceProfileID: UUID(), firstTabID: firstTabID))
    let page = PrivatePageSession(
      runtime: ARCChromiumRuntime(), contextID: UUID().uuidString,
      windowID: UUID().uuidString, firstTabID: firstTabID, store: store)
    defer { page.stopSleepingTabWatch() }
    store.perform(.open(URL(string: "https://background.example")!))

    page.applyLifecycle(firstTabID, state: "discarded", audible: false, capturing: false)
    #expect(store.sleepingTabIDs == [firstTabID])

    page.applyLifecycle(firstTabID, state: "active", audible: false, capturing: false)
    #expect(store.sleepingTabIDs.isEmpty)

    let selected = try #require(store.session.selectedPage?.tab.id)
    page.applyLifecycle(selected, state: "frozen", audible: false, capturing: false)
    #expect(store.sleepingTabIDs.isEmpty)
  }

  /// The 30-second watch otherwise runs only when another test keeps a session alive that long.
  @Test func watchAsksTheEngineAboutIdleTabsUntilTheSessionCloses() async throws {
    let firstTabID = UUID()
    let store = BrowserStore(
      privateSession: try BrowserSession.privateWindow(
        sourceProfileID: UUID(), firstTabID: firstTabID))
    let runtime = LifecycleProbeTestRuntime()
    let page = PrivatePageSession(
      runtime: runtime, contextID: UUID().uuidString,
      windowID: UUID().uuidString, firstTabID: firstTabID, store: store)
    page.stopSleepingTabWatch()
    page.sleepingTabs.policy = {
      SleepingTabsPolicy(enabled: true, timeout: 300, neverSleepHosts: [])
    }

    let probedTabID = await withCheckedContinuation { continuation in
      runtime.onProbe = { continuation.resume(returning: $0) }
      page.startSleepingTabWatch(every: .zero)
    }
    #expect(probedTabID == firstTabID.uuidString)
    #expect(page.sleepingTabs.capability == .capable)

    let watch = try #require(page.suspensionTask)
    page.retireInspectors()
    await watch.value
    #expect(page.suspensionTask == nil)
    #expect(page.memoryPressureSource == nil)
  }
}

private final class LifecycleProbeTestRuntime: ARCChromiumRuntime {
  nonisolated(unsafe) var onProbe: (@MainActor (String) -> Void)?

  override func probePrivateTabLifecycle(
    forTabID tabID: String, windowID: String, contextID: String,
    completion: @escaping @MainActor @Sendable (Bool) -> Void
  ) {
    MainActor.assumeIsolated {
      completion(true)
      let notify = onProbe
      onProbe = nil
      notify?(tabID)
    }
  }
}
