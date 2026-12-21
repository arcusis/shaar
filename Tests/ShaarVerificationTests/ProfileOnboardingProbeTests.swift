// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ChromiumBridgeVerification
import Testing

@testable import ShaarVerification

/// Drives the real native hold count on a window that is never shown.
@MainActor
private final class HeldWindow: RendererVisibility {
  let window: NSWindow
  private(set) var visibilityPosts = 0
  private var observer: (any NSObjectProtocol)?

  init() {
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 80, height: 80), styleMask: .borderless,
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    observer = NotificationCenter.default.addObserver(
      forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: nil
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.visibilityPosts += 1 }
    }
  }

  func stopObserving() {
    observer.map(NotificationCenter.default.removeObserver)
    observer = nil
  }

  func probeSetRendererMetricsVisible(_ visible: Bool, forTabID tabID: String) {
    ARCProbeSetVisibilityHoldForTesting(window, visible)
  }

  func probeShowRendererMetricsAgain(forTabID tabID: String) {
    ARCProbeShowHeldWindowAgainForTesting(window)
  }
}

private struct StoppedWaiting: Error {}

@Suite(.serialized) @MainActor
struct ProfileOnboardingProbeTests {
  @Test func awaitFirstPaintReassertsVisibilityAfterLateNavigationHidesWindow() async throws {
    var rendererVisible = false
    var visibleCalls = 0
    var injectCalls = 0
    var focusCalls = 0
    var reads = 0
    var inputInjected = true

    try await ProfileOnboardingProbe.awaitFirstPaint(
      attempts: 10,
      showAgain: {
        visibleCalls += 1
        rendererVisible = true
      },
      injectInput: {
        injectCalls += 1
        inputInjected = true
      },
      focusPage: {
        focusCalls += 1
      },
      readState: {
        reads += 1
        // Simulate DidFinishNavigation firing RefreshVisibility() right after the first call,
        // hiding the window and replacing the document before the first paint lands.
        if reads == 1 {
          rendererVisible = false
          inputInjected = false
        }
        return [
          "active": inputInjected ? "shaar-typing-test" : "",
          "painted": rendererVisible && inputInjected,
          "visibility": rendererVisible ? "visible" : "hidden",
          "ready": "complete",
        ]
      },
      sleep: {}
    )

    #expect(visibleCalls >= 2)
    #expect(injectCalls == 1)
    #expect(focusCalls == 1)
    #expect(rendererVisible)
  }

  @Test func awaitFirstPaintTimeoutReportsLastState() async throws {
    do {
      try await ProfileOnboardingProbe.awaitFirstPaint(
        attempts: 2,
        showAgain: {},
        injectInput: {},
        focusPage: {},
        readState: {
          [
            "active": "shaar-typing-test",
            "painted": false,
            "visibility": "hidden",
            "ready": "loading",
          ]
        },
        sleep: {}
      )
      Issue.record("Expected timeout error")
    } catch {
      let message = error.localizedDescription
      #expect(message.contains("sign-in page first paint"))
      #expect(message.contains("\"painted\":false"))
      #expect(message.contains("\"visibility\":\"hidden\""))
      #expect(message.contains("\"ready\":\"loading\""))
    }
  }

  /// Waits for a first paint that lands on read `paintsOnRead`, inside one visibility hold.
  private func waitForPaint(
    on held: HeldWindow, paintsOnRead: Int,
    sleep: @MainActor () async throws -> Void = {}
  ) async throws {
    var reads = 0
    try await ProfileOnboardingProbe.withRendererVisible(held, tabID: "tab") { showAgain in
      try await ProfileOnboardingProbe.awaitFirstPaint(
        attempts: 4,
        showAgain: showAgain,
        injectInput: {},
        focusPage: {},
        readState: {
          reads += 1
          #expect(ARCProbeVisibilityHoldsForTesting() == 1)
          return ["active": "shaar-typing-test", "painted": reads >= paintsOnRead]
        },
        sleep: sleep
      )
    }
  }

  @Test func visibilityHoldIsReleasedAfterFirstPaint() async throws {
    let held = HeldWindow()
    defer { held.stopObserving() }
    try await waitForPaint(on: held, paintsOnRead: 3)
    #expect(ARCProbeVisibilityHoldsForTesting() == 0)
    #expect(held.visibilityPosts >= 3)
    #expect(!held.window.isVisible)
  }

  @Test func visibilityHoldIsReleasedAfterTimeout() async {
    let held = HeldWindow()
    defer { held.stopObserving() }
    await #expect(throws: (any Error).self) {
      try await waitForPaint(on: held, paintsOnRead: .max)
    }
    #expect(ARCProbeVisibilityHoldsForTesting() == 0)
    #expect(held.visibilityPosts >= 4)
  }

  @Test func visibilityHoldIsReleasedAfterThrownError() async {
    let held = HeldWindow()
    defer { held.stopObserving() }
    await #expect(throws: StoppedWaiting.self) {
      try await waitForPaint(on: held, paintsOnRead: .max, sleep: { throw StoppedWaiting() })
    }
    #expect(ARCProbeVisibilityHoldsForTesting() == 0)
  }

  @Test func showingAgainNeedsAHoldOnTheSameWindow() {
    let held = HeldWindow()
    let other = HeldWindow()
    defer {
      held.stopObserving()
      other.stopObserving()
    }
    held.probeShowRendererMetricsAgain(forTabID: "tab")
    #expect(held.visibilityPosts == 0)

    held.probeSetRendererMetricsVisible(true, forTabID: "tab")
    let postsBefore = held.visibilityPosts
    held.probeShowRendererMetricsAgain(forTabID: "tab")
    other.probeShowRendererMetricsAgain(forTabID: "tab")
    #expect(held.visibilityPosts == postsBefore + 1)
    #expect(other.visibilityPosts == 0)
    #expect(ARCProbeVisibilityHoldsForTesting() == 1)

    held.probeSetRendererMetricsVisible(false, forTabID: "tab")
    #expect(ARCProbeVisibilityHoldsForTesting() == 0)
  }
}
