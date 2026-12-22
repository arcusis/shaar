// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Testing

@testable import ShaarVerification

/// A page that draws a requested frame when its rule for the current hold says so.
@MainActor
private final class PageDouble: RendererVisibility {
  private(set) var holds = 0
  private(set) var highestHoldCount = 0
  private var requested = false
  let reportsVisible: (_ held: Bool) -> Bool
  let draws: (_ held: Bool) -> Bool

  init(
    reportsVisible: @escaping (_ held: Bool) -> Bool = { $0 },
    draws: @escaping (_ held: Bool) -> Bool = { $0 }
  ) {
    self.reportsVisible = reportsVisible
    self.draws = draws
  }

  func probeSetRendererMetricsVisible(_ visible: Bool, forTabID tabID: String) {
    holds += visible ? 1 : -1
    highestHoldCount = max(highestHoldCount, holds)
  }

  func probeShowRendererMetricsAgain(forTabID tabID: String) {}

  func evaluate(_ tabID: String, _ script: String) -> Any {
    if script.contains("requestAnimationFrame") {
      requested = true
      return true
    }
    let held = holds > 0
    return [
      "visibility": reportsVisible(held) ? "visible" : "hidden", "drew": requested && draws(held),
    ]
  }

  var probe: PageFrameProbe {
    PageFrameProbe(
      renderer: self, evaluate: { self.evaluate($0, $1) }, limit: .milliseconds(50),
      quietTime: .milliseconds(5))
  }
}

@MainActor
struct PageFrameProbeTests {
  @Test func acceptsAPageThatDrawsOnlyWhileItIsShown() async throws {
    let page = PageDouble()
    try await page.probe.expectNoFrameWhileHidden("tab")
    #expect(page.highestHoldCount == 0)
    #expect(try await page.probe.waitForFrameWhileShown("tab") >= 0)
    #expect(page.highestHoldCount == 1)
    #expect(page.holds == 0)
  }

  @Test func refusesAVisiblePageThatDoesNotDraw() async {
    let page = PageDouble(draws: { _ in false })
    await #expect(throws: PageFrameProbe.Failure.self) {
      _ = try await page.probe.waitForFrameWhileShown("tab")
    }
    #expect(page.holds == 0)
  }

  @Test func refusesAShownPageThatReportsItIsHidden() async {
    let page = PageDouble(reportsVisible: { _ in false }, draws: { _ in true })
    await #expect(throws: PageFrameProbe.Failure.self) {
      _ = try await page.probe.waitForFrameWhileShown("tab")
    }
  }

  @Test func refusesAPageThatStaysVisibleInAHiddenWindow() async {
    let page = PageDouble(reportsVisible: { _ in true }, draws: { _ in false })
    await #expect(throws: PageFrameProbe.Failure.self) {
      try await page.probe.expectNoFrameWhileHidden("tab")
    }
  }

  @Test func refusesAHiddenPageThatDraws() async {
    let page = PageDouble(draws: { _ in true })
    await #expect(throws: PageFrameProbe.Failure.self) {
      try await page.probe.expectNoFrameWhileHidden("tab")
    }
  }
}
