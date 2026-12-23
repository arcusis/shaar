// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import ChromiumBridgeVerification
import Foundation

@testable import ArcusisBrowser

/// The page of a private window in its own fullscreen window (#4094).
///
/// The engine lets no test act as the user in a private page, so the app starts the fullscreen here
/// and the page never asks for it. Shown is what happens to the engine's view of that page.
extension FullscreenTransitionProbe {
  func exercisePrivateWindow() async throws {
    let owner = try await openPrivateWindow()
    let browser = try SimulatedFullscreenWindow(owner.window)
    step = "private-page"
    let tab = try await loadPrivatePage()
    results.append(try await exercisePrivatePage(tab, browser: browser, of: owner))
    step = "closed-private-window"
    closing = try await closeWhileFullscreen(tab, browser: browser, owner)
  }

  private func openPrivateWindow() async throws -> PrivateBrowserHost.Owner {
    host.privateFullscreen = { [weak self] in
      guard let self, let windows = try? self.simulatedWindows($0) else {
        return HTMLFullscreenPresentation()
      }
      return HTMLFullscreenWindowController(host: windows)
    }
    // Without its loaded profile a private window opens an error, and that alert would block.
    step = "profile"
    guard let first = store.session.selectedPage?.tab.id,
      await poll(seconds: 30, { await self.evaluate(first, "true") as? Bool == true })
    else { throw Failure("The profile of the private window did not load.") }
    step = "open-private-window"
    host.perform(.newPrivateWindow)
    guard await wait(seconds: 10, { self.host.privateWindowOwners.count == 1 }),
      let owner = host.privateWindowOwners.first
    else { throw Failure("The host did not open a private window.") }
    // The hidden presentation does not bind fullscreen by itself.
    owner.htmlFullscreen.attach(to: owner.window)
    owner.store.bindHTMLFullscreen(owner.htmlFullscreen)
    store = owner.store
    return owner
  }

  private func exercisePrivatePage(
    _ tab: UUID, browser: SimulatedFullscreenWindow, of owner: PrivateBrowserHost.Owner
  ) async throws -> [String: Any] {
    var report: [String: Any] = [:]
    let frame = owner.window.frame
    report["beforeEntry"] = await privatePage(tab)
    report["transitioned"] = await enterFullscreen(tab, browser: browser)
    try await Task.sleep(for: Self.settle)
    report["afterTransition"] = await privatePage(tab)
    report["pageIsInItsWindow"] = isInItsWindow(tab, owner)

    pageWindow?.report(.covered)
    try await Task.sleep(for: Self.settle)
    report["staysWhileCovered"] = store.isHTMLFullscreen && isInItsWindow(tab, owner)
    pageWindow?.report(nil)

    browser.report(nil)
    pageWindow?.report(.otherSpace)
    try await Task.sleep(for: Self.settle)
    report["staysAfterSwipe"] = store.isHTMLFullscreen && isInItsWindow(tab, owner)
    report["placeholder"] = store.pageWindowTabID == tab
    pageWindow?.report(nil)
    browser.report(.otherSpace)

    try await restoreWindows(browser: browser, owner.htmlFullscreen)
    report["pageIsBack"] = view(tab, owner)?.window === owner.window
    report["afterReturn"] = await privatePage(tab)
    report["browserWindowChanges"] = changes(
      of: owner.window, browser, since: (entries: 0, frame: frame))
    return report
  }

  /// Everything of the private window has to go, also the window that its page is in.
  private func closeWhileFullscreen(
    _ tab: UUID, browser: SimulatedFullscreenWindow, _ owner: PrivateBrowserHost.Owner
  ) async throws -> [String: Any] {
    var report: [String: Any] = ["transitioned": await enterFullscreen(tab, browser: browser)]
    report["pageIsInItsWindow"] = isInItsWindow(tab, owner)
    var ownWindowClosed = false
    let observer = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification, object: owner.htmlFullscreen.pageWindow, queue: nil
    ) { _ in MainActor.assumeIsolated { ownWindowClosed = true } }
    defer { NotificationCenter.default.removeObserver(observer) }
    let accepted = await withCheckedContinuation { continuation in
      runtime.closePrivateWindowID(owner.windowID, contextID: owner.contextID) {
        continuation.resume(returning: $0)
      }
    }
    report["closed"] =
      await wait(seconds: 10) { self.host.privateWindowOwners.isEmpty } && accepted
    report["pageWindowGone"] =
      await wait(seconds: 5) { owner.htmlFullscreen.pageWindow == nil && ownWindowClosed }
    report["contextGone"] = await wait(seconds: 10) {
      self.runtime.privateProbeAudit(forContextID: owner.contextID) == nil
    }
    if pageWindow?.wasOrderedIn == true { orderedInWindows += 1 }
    pageWindow = nil
    return report
  }

  // MARK: - The private page

  private func loadPrivatePage() async throws -> UUID {
    guard let tab = store.session.selectedPage?.tab.id else { throw Failure("Missing tab.") }
    store.navigate(playerURL("div", name: step).absoluteString)
    store.confirmHTTP(useHTTPS: false)
    let ready = await poll(seconds: 30) {
      let state = await self.privatePage(tab)
      return state["case"] as? String == self.step && state["ready"] as? Bool == true
    }
    guard ready else { throw Failure("The private page did not load.") }
    return tab
  }

  private func enterFullscreen(_ tab: UUID, browser: SimulatedFullscreenWindow) async -> Bool {
    browser.setOnScreen(true)
    store.receiveHTMLFullscreen(tab, active: true)
    let entered = await wait(seconds: 5) {
      self.pageWindow.map { $0.entries == 1 && !$0.isAnimating } == true
    }
    browser.report(.otherSpace)
    return entered
  }

  private func view(_ tab: UUID, _ owner: PrivateBrowserHost.Owner) -> NSView? {
    runtime.view(
      forPrivateTabID: tab.uuidString, windowID: owner.windowID, contextID: owner.contextID)
  }

  private func isInItsWindow(_ tab: UUID, _ owner: PrivateBrowserHost.Owner) -> Bool {
    guard let own = owner.htmlFullscreen.pageWindow else { return false }
    return view(tab, owner)?.window === own
  }

  private func privatePage(_ tab: UUID) async -> [String: Any] {
    let json: String? = await withCheckedContinuation { continuation in
      runtime.evaluatePrivateProbeTabID(tab.uuidString, script: "window.playerState()") {
        continuation.resume(returning: $0)
      }
    }
    return Self.decoded(json) as? [String: Any] ?? [:]
  }
}
