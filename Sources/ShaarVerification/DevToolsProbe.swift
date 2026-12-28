// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import ChromiumBridgeVerification
import Foundation

@testable import ArcusisBrowser

/// Exercises Chromium's own inspector in a hidden page card, including its native Inspect menu.
@MainActor
final class DevToolsProbe: ReportingProbe {
  let engine: BrowserEngine
  let store: BrowserStore
  let root: URL
  let fixture: URL
  let phase: String
  private(set) var checks: [String] = []
  private var dockGeometry: [String: [String: String]] = [:]

  init(engine: BrowserEngine, store: BrowserStore, root: URL, fixture: URL, phase: String) {
    self.engine = engine
    self.store = store
    self.root = root
    self.fixture = fixture
    self.phase = phase
  }

  func exercise() async throws {
    let returningTo = store.session.selectedSpaceID
    try expect(
      store.createSpace(
        name: "Developer Tools", sharingProfile: store.session.selectedSpace.profileID,
        tint: .ocean), "create an isolated DevTools Space")
    let space = store.session.selectedSpaceID
    store.perform(.open(fixture.appending(path: "developer-tools")))
    guard let tab = store.session.selectedPage?.tab.id else { throw Failure("No fixture tab") }
    let identity = tab.uuidString
    let runtime = engine.runtime
    try await wait("fixture page loads") {
      self.engine.liveTabs.contains(tab) && self.engine.pages[tab]?.loading == false
        && runtime.view(forTabID: identity)?.superview != nil
    }
    guard let target = engine.siteControlTarget,
      let inspected = runtime.view(forTabID: identity),
      let card = inspected.superview
    else { throw Failure("No selected page card") }
    try expect(
      engine.openChromiumDeveloperTools(for: target), "site-control action opens built-in DevTools")
    do {
      try await waitForDock(
        "DevTools docks inside the selected page card", identity, page: inspected, card: card)
    } catch {
      throw Failure(
        "\(error.localizedDescription): \(Self.dockDescription(runtime, identity, inspected, card))"
      )
    }
    guard let tools = runtime.devToolsView(forTabID: identity) else {
      throw Failure("No DevTools view")
    }
    try expect(
      tools.superview === card && inspected.superview === card && card.subviews.last === inspected,
      "page and inspector share one stable native container")
    try expect(
      engine.runtime.window(forID: engine.windowID)?.isVisible == false,
      "opening DevTools never orders the probe window onscreen")
    let page = inspected
    try expect(!page.isHidden && !tools.isHidden, "selected native page and inspector are unhidden")
    let unparked = (card: card.bounds, page: page.frame)
    let initial = try await verifyDockResize(identity, page: page, card: card, unparked: unparked)
    try expect(
      NSApp.windows.allSatisfy { !$0.isVisible }, "dock resize leaves all probe windows hidden")

    store.perform(.open(fixture.appending(path: "developer-tools-other")))
    guard let other = store.session.selectedPage?.tab.id else { throw Failure("No second tab") }
    do {
      try await wait("switching tabs hides the native page and inspector") {
        Self.notShown(page) && Self.notShown(tools)
      }
    } catch {
      throw Failure(
        "\(error.localizedDescription): pageHidden=\(page.isHiddenOrHasHiddenAncestor) pageWindow=\(page.window != nil) toolsHidden=\(tools.isHiddenOrHasHiddenAncestor) toolsWindow=\(tools.window != nil) toolsParent=\(tools.superview != nil)"
      )
    }
    try expect(
      runtime.devToolsView(forTabID: other.uuidString) == nil, "inspector remains scoped to its tab"
    )
    try expect(
      !engine.openChromiumDeveloperTools(for: target),
      "stale site-panel target cannot open another tab")
    store.perform(.tab(space: space, tab: tab))
    try await wait("returning restores the original inspector") {
      !tools.isHiddenOrHasHiddenAncestor && tools.superview === card
    }
    engine.toggleChromiumDeveloperTools()
    try await wait("shortcut action closes DevTools and restores the full page") {
      runtime.devToolsView(forTabID: identity) == nil && card.subviews.count == 1
        && page.frame == card.bounds && !page.isHidden
    }
    engine.toggleChromiumDeveloperTools()
    do {
      try await waitForSettled("reopening restores the engine's remembered dock layout") {
        self.recordDock("reopened", card: card, page: page)
        return self.isDocked(identity, page: page, container: card)
          && Self.rememberedDockFrameMatches(unparked.card, card.bounds)
          && Self.restoredDockFrameMatches(
            initial: initial.page, original: initial.card, restored: card.bounds, page: page.frame)
      }
    } catch {
      let reopened = runtime.devToolsView(forTabID: identity)
      throw Failure(
        "\(error.localizedDescription): reopened=\(reopened != nil), docked=\(isDocked(identity, page: page, container: card)), initial=\(initial), page=\(page.frame), tools=\(reopened?.frame ?? .zero), \(Self.dockDescription(runtime, identity, page, card))"
      )
    }
    try expect(
      runtime.view(forTabID: identity) === page, "opening and closing preserve page-card identity")
    engine.toggleChromiumDeveloperTools()
    try await wait("DevTools closes before testing Inspect") {
      runtime.devToolsView(forTabID: identity) == nil && card.subviews.count == 1
        && page.frame == card.bounds && !page.isHidden
    }
    try expect(
      runtime.inspectProbeElement(inTabID: identity), "right click reaches the authored page")
    try await waitForSettled("engine Inspect command opens its docked frontend") {
      runtime.probeInspectFound
        && runtime.devToolsView(forTabID: identity)?.window == page.window
        && self.isDocked(identity, page: page, container: card)
    }
    guard let inspector = runtime.devToolsView(forTabID: identity) else {
      throw Failure("Inspect lost its docked frontend")
    }
    checks.append("the enabled native Inspect context-menu command opens the built-in inspector")
    try expect(
      !runtime.showDevTools(forTabID: UUID().uuidString), "unknown tabs cannot open DevTools")
    for (path, framework) in [
      ("devmode-next", DevelopmentFramework.nextJS),
      ("devmode-vite", DevelopmentFramework.vite),
    ] {
      store.perform(.open(DevelopmentModeProbe.fixtureURL(fixture, path: path)))
      try await wait("Dev Mode detects \(framework.rawValue) on a hidden local fixture") {
        self.engine.detectedFramework == framework
          && self.engine.isDevelopmentPage
          && self.engine.siteControlTarget?.url.path == "/\(path)"
      }
    }
    store.perform(.space(returningTo))
    try expect(store.removeSpace(space), "closing the inspected tab removes its Space")
    try await wait("closing the inspected tab releases its page and inspector") {
      // The returning Space can reuse this card. Only its selected page may remain in it.
      let selected = self.store.session.selectedPage.flatMap {
        self.engine.pageView(for: $0.tab.id)
      }
      return !self.engine.liveTabs.contains(tab) && runtime.view(forTabID: identity) == nil
        && runtime.devToolsView(forTabID: identity) == nil
        && Self.releasedDock(page: page, inspector: inspector, card: card, selected: selected)
    }
  }

  static func releasedDock(page: NSView, inspector: NSView, card: NSView, selected: NSView?) -> Bool
  {
    page.superview == nil && inspector.superview == nil
      && card.subviews.allSatisfy { $0 === selected }
  }

  /// The pinned engine docks the frontend over the page container and crops the
  /// inspected page beside it. The page stays above the frontend.
  private func isDocked(_ identity: String, page: NSView, container: NSView) -> Bool {
    guard let tools = engine.runtime.devToolsView(forTabID: identity),
      tools.superview === container, page.superview === container,
      tools.frame.width > 0, tools.frame.height > 0, page.frame.width > 0, page.frame.height > 0
    else { return false }
    let bounds = container.bounds
    let tolerance = bounds.insetBy(dx: -1, dy: -1)
    let toolsCoverContainer =
      abs(tools.frame.width - bounds.width) <= 1
      && abs(tools.frame.height - bounds.height) <= 1
    return tolerance.contains(tools.frame) && tolerance.contains(page.frame)
      && toolsCoverContainer && page.frame.width + 1 < bounds.width
      && container.subviews.last === page
  }

  typealias DockFrame = (card: NSRect, page: NSRect)

  private func waitForDock(
    _ message: String, _ identity: String, page: NSView, card: NSView, unparked: DockFrame? = nil
  ) async throws {
    var anchor: DockFrame?
    try await waitForSettled(message) {
      self.recordDock(unparked == nil ? "unparked" : "parked", card: card, page: page)
      let sample = (card: card.bounds, page: page.frame)
      guard self.isDocked(identity, page: page, container: card),
        Self.dockSampleMatches(sample, unparked: unparked)
      else {
        anchor = nil
        return false
      }
      guard let first = anchor else {
        anchor = sample
        return true
      }
      guard Self.rememberedDockFrameMatches(first.card, sample.card),
        Self.rememberedDockFrameMatches(first.page, sample.page)
      else {
        anchor = nil
        return false
      }
      return true
    }
  }

  static func dockSampleMatches(_ sample: DockFrame, unparked: DockFrame?) -> Bool {
    guard let unparked else {
      // A hidden frontend can stay suspended at the fallback crop until parked.
      return rightDockWidth(card: sample.card, page: sample.page) != nil
        || isEmptyBoundsPlaceholder(sample.page, in: sample.card)
    }
    if isEmptyBoundsPlaceholder(unparked.page, in: unparked.card) {
      // No measured splitter yet. Reject both the parked fallback and the
      // original crop with only its height clipped by AppKit.
      return rightDockWidth(card: sample.card, page: sample.page) != nil
        && abs(sample.page.width - unparked.page.width) > 1
    }
    return restoredDockFrameMatches(
      initial: unparked.page, original: unparked.card, restored: sample.card, page: sample.page)
  }

  private func verifyDockResize(
    _ identity: String, page: NSView, card: NSView, unparked: DockFrame
  ) async throws -> DockFrame {
    // SwiftUI owns the card's frame. Resize its window so the native host,
    // page and dock receive the same resize notifications as during real use.
    guard let window = card.window, !window.isVisible else {
      throw Failure("No hidden dock window")
    }
    // Chromium suspends the DevTools frontend in a hidden host. Keep it drawing
    // offscreen until both splitter updates arrive. The hold parks the window,
    // so capture and restore its parked frame before releasing the hold.
    engine.runtime.probeSetRendererMetricsVisible(true, forTabID: identity)
    defer { engine.runtime.probeSetRendererMetricsVisible(false, forTabID: identity) }
    guard window.alphaValue == 0, !window.isKeyWindow else {
      throw Failure("DevTools resize requires a transparent, non-key probe window")
    }
    try await waitForDock(
      "DevTools applies the engine's dock bounds", identity, page: page, card: card,
      unparked: unparked)
    let initial = page.frame
    let frame = window.frame
    let bounds = card.bounds
    defer { if window.frame != frame { window.setFrame(frame, display: false) } }
    do {
      var smaller = frame
      smaller.size.width -= 60
      smaller.size.height -= 40
      window.setFrame(smaller, display: false)
      window.contentView?.layoutSubtreeIfNeeded()
      try await waitForSettled("engine layout keeps page and inspector bounded during resize") {
        self.isDocked(identity, page: page, container: card)
          && Self.resizedDockFrameMatches(
            initial: initial, original: bounds, resized: card.bounds, page: page.frame)
      }
      window.setFrame(frame, display: false)
      window.contentView?.layoutSubtreeIfNeeded()
      try await waitForSettled("resizing back restores the original dock layout") {
        self.isDocked(identity, page: page, container: card)
          && Self.rememberedDockFrameMatches(bounds, card.bounds)
          && Self.rememberedDockFrameMatches(initial, page.frame)
      }
      return (bounds, initial)
    } catch {
      let dock = Self.dockDescription(engine.runtime, identity, page, card)
      throw Failure("\(error.localizedDescription): original=\(bounds) initial=\(initial) \(dock)")
    }
  }

  /// AppKit can clamp the old page height to fit before Chromium updates the
  /// splitter. A right-hand dock keeps its width when the window gets smaller.
  static func resizedDockFrameMatches(
    initial: NSRect, original: NSRect, resized: NSRect, page: NSRect
  ) -> Bool {
    guard resized.width < original.width - 10, resized.height < original.height - 10 else {
      return false
    }
    return restoredDockFrameMatches(
      initial: initial, original: original, restored: resized, page: page)
  }

  /// Parking can constrain the window to the runner's display. The right-hand
  /// dock keeps its width when the original hidden window frame is restored.
  static func restoredDockFrameMatches(
    initial: NSRect, original: NSRect, restored: NSRect, page: NSRect
  ) -> Bool {
    guard let before = rightDockWidth(card: original, page: initial),
      let after = rightDockWidth(card: restored, page: page)
    else { return false }
    // An origin offset must not conceal a width change beyond the rounding allowance.
    let expectedPageWidth = restored.width - (original.width - initial.width)
    return abs(before - after) <= 1 && abs(page.width - expectedPageWidth) <= 1
  }

  private static func rightDockWidth(card: NSRect, page: NSRect) -> CGFloat? {
    for rect in [card, page] {
      guard rect.size.width > 0, rect.size.height > 0, !rect.isInfinite,
        rect.minX.isFinite, rect.minY.isFinite, rect.maxX.isFinite, rect.maxY.isFinite
      else { return nil }
    }
    guard abs(page.minX - card.minX) <= 1, abs(page.minY - card.minY) <= 1,
      abs(page.maxY - card.maxY) <= 1, abs(page.height - card.height) <= 1,
      card.maxX - page.maxX > 1, !isEmptyBoundsPlaceholder(page, in: card)
    else { return nil }
    return card.maxX - page.maxX
  }

  private func recordDock(_ stage: String, card: NSView, page: NSView) {
    dockGeometry[stage] = [
      "card": NSStringFromRect(card.bounds), "page": NSStringFromRect(page.frame),
    ]
  }

  /// A background tab is not showing when its view is hidden or detached.
  private static func notShown(_ view: NSView) -> Bool {
    view.window == nil || view.isHiddenOrHasHiddenAncestor
  }

  private static func dockDescription(
    _ runtime: ARCChromiumRuntime, _ identity: String, _ page: NSView, _ container: NSView
  ) -> String {
    let tools = runtime.devToolsView(forTabID: identity)
    return
      "container=\(container.bounds) page=\(page.frame) pageParent=\(page.superview === container) tools=\(tools?.frame ?? .zero) toolsParent=\(tools?.superview === container) lastIsPage=\(container.subviews.last === page) subviews=\(container.subviews.count)"
  }

  static func rememberedDockFrameMatches(_ initial: NSRect, _ reopened: NSRect?) -> Bool {
    guard let reopened else { return false }
    return abs(reopened.minX - initial.minX) <= 1
      && abs(reopened.minY - initial.minY) <= 1
      && abs(reopened.width - initial.width) <= 1
      && abs(reopened.height - initial.height) <= 1
  }

  /// The pinned engine crops to 60% of the container while DevTools bounds are
  /// still empty. A later splitter update is the layout reopen has to restore.
  static func isEmptyBoundsPlaceholder(_ page: NSRect, in container: NSRect) -> Bool {
    guard container.width > 1, container.height > 1 else { return false }
    return abs(page.minX - container.minX) <= 1
      && abs(page.minY - container.minY) <= 1
      && abs(page.height - container.height) <= 1
      && abs(page.width - container.width * 0.6) <= 1
  }

  private func wait(_ message: String, _ condition: () -> Bool) async throws {
    for _ in 0..<Int(150 * ProbeTimeout.scale) {
      if condition() {
        checks.append(message)
        return
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw Failure("Timed out: \(message)")
  }

  /// Native layout callbacks can briefly expose the previous dock frame after a
  /// frontend has been reopened. Require repeated matching samples before
  /// treating the asynchronous splitter/layout update as complete.
  private func waitForSettled(
    _ message: String, consecutiveSamples requiredSamples: Int = 3,
    _ condition: () -> Bool
  ) async throws {
    var settledSamples = 0
    for _ in 0..<Int(150 * ProbeTimeout.scale) {
      if condition() {
        settledSamples = ProbeStability.nextSampleCount(settledSamples, matches: true)
        if settledSamples >= requiredSamples {
          checks.append(message)
          return
        }
      } else {
        settledSamples = ProbeStability.nextSampleCount(settledSamples, matches: false)
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw Failure("Timed out: \(message)")
  }

  private func expect(_ condition: Bool, _ message: String) throws {
    guard condition else { throw Failure(message) }
    checks.append(message)
  }

  func report(error: Error?) throws {
    let value: [String: Any] = [
      "phase": phase, "passed": error == nil, "checks": checks,
      "dockGeometry": dockGeometry,
      "inspect": engine.runtime.probeInspectAudit ?? [:],
      "error": error?.localizedDescription as Any? ?? NSNull(),
      "scope": "Offscreen built-in DevTools layout and engine Inspect command; no physical input.",
    ]
    try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
      .write(to: root.appending(path: "\(phase)-developer-tools.json"), options: .atomic)
  }

  private struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
  }
}
