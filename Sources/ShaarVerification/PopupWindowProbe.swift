// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import ChromiumBridgeVerification
import Foundation

@testable import ArcusisBrowser

/// Hidden check of the windows a page opens for itself: `window.open` popups keep the size and
/// position the page named (#3949), and a Document Picture-in-Picture request gets a floating
/// window instead of a tab (#3947). `scripts/test-popup-windows.py` serves the page.
@MainActor
final class PopupWindowProbe {
  private let runtime: ARCShaarRuntime
  private let host: NativeBrowserHost
  private let store: BrowserStore
  private let pageURL: URL
  private let output: URL
  private let dataRoot: URL
  private var checks: [String: Bool] = [
    "popupSize": false, "popupPosition": false, "popupBesideOpener": false,
    "popupWithoutSidebar": false,
    "popupOpenerAndMessage": false, "popupClosesItself": false, "emptyPopupSize": false,
    "tinyPopupSize": false,
    "hugePopupFillsScreen": false, "unsizedPopupIsFullWindow": false, "linkOpensTab": false,
    "pipFloatingWindow": false, "pipSize": false, "pipLeavesTabsAlone": false,
    "pipRefusesAutomaticVideo": false, "pipFocusesOpener": false,
    "pipCloseReturnsDocument": false, "pipClosesWithNavigation": false,
    "pipClosesWithTab": false, "pipOpenAtQuit": false, "windowsHidden": false,
  ]
  private var details: [String: Any] = [:]
  private var activationRequests: [String] = []
  private let closedWindows = NSHashTable<NSWindow>.weakObjects()
  private var step = "launch"
  private var error: String?
  private var finished = false

  private init(arguments: [String]) throws {
    let framework = URL(filePath: try arguments.requiredValue(after: "--probe-framework"))
    guard let executable = Bundle.main.executableURL,
      ShaarFirstTabProbe.isBundledFramework(framework, for: executable)
    else { throw Failure("The probe requires Shaar Verification.app and its bundled engine.") }
    guard let page = URL(string: try arguments.requiredValue(after: "--probe-url")),
      PlatformPromptProbeConfiguration.acceptsPageURL(page)
    else { throw Failure("The probe requires an authored loopback page.") }
    pageURL = page
    output = URL(filePath: try arguments.requiredValue(after: "--probe-output"))
    dataRoot = URL(
      filePath: try arguments.requiredValue(after: "--probe-data-dir"), directoryHint: .isDirectory)
    runtime = try ARCShaarRuntime(frameworkURL: framework)
    let workspace = try BrowserWorkspaceStore()
    guard let window = workspace.workspace.windows.first,
      let store = workspace.stores[window.id]
    else { throw Failure("The fresh workspace has no browser window.") }
    self.store = store
    store.perform(.open(pageURL))
    host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
      presentation: .hiddenProbe)
  }

  static func run(arguments: [String]) -> Int32 {
    do {
      return try PopupWindowProbe(arguments: arguments).run()
    } catch {
      FileHandle.standardError.write(Data("Popup probe: \(error.localizedDescription)\n".utf8))
      return 1
    }
  }

  private func run() -> Int32 {
    runtime.onReady = { [weak self] in
      guard let self else { return }
      NSApp.setActivationPolicy(.prohibited)
      SurfaceGuard.install()
      SurfaceGuard.startWatchdog()
      do {
        try self.host.restore()
        self.observeActivationRequests()
        self.observeClosedWindows()
        Task { await self.scenario() }
      } catch {
        self.finish("Browser host restore failed: \(error)")
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 150) { [weak self] in
      guard let self else { return }
      self.finish("Timed out at \(self.step).")
    }
    let code = runtime.run(withDataDirectory: dataRoot.appending(path: "Chromium"), testing: true)
    let passed = error == nil && code == 0 && checks.values.allSatisfy { $0 }
    writeReport(passed: passed)
    host.detach()
    return passed ? 0 : 1
  }

  private func observeActivationRequests() {
    let request = runtime.onTabActivationRequest
    runtime.onTabActivationRequest = { [weak self] tab, reason in
      self?.activationRequests.append(reason)
      request?(tab, reason)
    }
  }

  private func scenario() async {
    step = "page"
    guard let opener = host.contexts.values.first(where: { $0.store === store }),
      let tab = store.session.selectedSpace.selectedTabID,
      await wait({ await self.evaluate(tab, "window.__ready === true") as? Bool == true })
    else { return finish("The fixture page did not load.") }
    await lateQuestion(from: tab)
    await checkPopups(from: tab, in: opener)
    await checkLink(from: tab, in: opener)
    await checkDocumentPictureInPicture(from: tab)
    checks["pipOpenAtQuit"] = await opensDocumentInNewTab()
    checks["windowsHidden"] = NSApp.windows.allSatisfy { !$0.isVisible }
    finish(nil)
  }

  // MARK: Popups

  /// Developer tools keep Chromium from ending a slow renderer on its own. The page takes
  /// four seconds to ask, beyond the point where Shaar used to discard the entire window.
  private func lateQuestion(from tab: UUID) async {
    checks["lateQuestion"] = false
    checks["draftRetained"] = false
    guard let popup = await openWindow("draft", from: tab),
      let page = popup.store.session.selectedSpace.selectedTabID,
      await wait({ await self.evaluate(page, "document.title") as? String == "Draft" }),
      await click("draft", in: page),
      await evaluate(page, "navigator.userActivation.hasBeenActive") as? Bool == true,
      runtime.showDevTools(forTabID: page.uuidString),
      await wait({ self.runtime.devToolsView(forTabID: page.uuidString) != nil })
    else { return }
    let started = ContinuousClock.now
    host.requestCloseWindow(popup)
    _ = await wait { !popup.store.leaveQuestions.isEmpty || self.host.contexts[popup.id] == nil }
    let elapsed = started.duration(to: .now)
    details["draftWait"] = elapsed.description
    details["draftWindowClosed"] = host.contexts[popup.id] == nil
    if let question = popup.store.leaveQuestions.first, question.tabID == page {
      checks["lateQuestion"] = elapsed >= .seconds(4)
      popup.store.resolveJavaScriptDialog(question.id, accepted: false, input: nil)
      checks["draftRetained"] = await wait {
        guard self.host.contexts[popup.id] != nil, popup.engine.windowClose.close == nil
        else { return false }
        return await self.evaluate(page, "document.querySelector('textarea').value") as? String
          == "draft"
      }
      _ = await evaluate(page, "window.onbeforeunload = null; true")
    }
    if host.contexts[popup.id] != nil { await close(popup) }
  }

  private func checkPopups(from tab: UUID, in opener: NativeBrowserContext) async {
    if let popup = await openWindow("sized", from: tab) {
      let size = await pageSize(popup, expecting: NSSize(width: 360, height: 600))
      checks["popupSize"] = size == NSSize(width: 360, height: 600)
      checks["popupPosition"] = isAtRequestedCorner(popup.window.frame)
      checks["popupWithoutSidebar"] = !popup.store.sidebarIsVisible
      record("sized", popup, size: size)
      checks["popupOpenerAndMessage"] = await wait {
        await self.evaluate(tab, "window.__message") as? String == "from popup"
      }
      if let page = popup.store.session.selectedSpace.selectedTabID {
        _ = await evaluate(page, "(window.close(), true)")
      }
      checks["popupClosesItself"] = await wait { self.host.contexts[popup.id] == nil }
    }
    if let popup = await openWindow("empty", from: tab) {
      let size = await pageSize(popup, expecting: NSSize(width: 480, height: 400))
      checks["emptyPopupSize"] = size == NSSize(width: 480, height: 400)
      let (popupFrame, openerFrame) = (popup.window.frame, opener.window.frame)
      checks["popupBesideOpener"] =
        popupFrame.minX == openerFrame.minX + 22 && popupFrame.maxY == openerFrame.maxY - 22
      record("empty", popup, size: size)
      await close(popup)
    }
    if let popup = await openWindow("tiny", from: tab) {
      let size = await pageSize(popup, expecting: NSSize(width: 160, height: 120))
      checks["tinyPopupSize"] = size == NSSize(width: 160, height: 120)
      record("tiny", popup, size: size)
      await close(popup)
    }
    if let popup = await openWindow("huge", from: tab) {
      checks["hugePopupFillsScreen"] = NSScreen.screens.contains {
        $0.visibleFrame == popup.window.frame
      }
      record("huge", popup, size: nil)
      await close(popup)
    }
    if let popup = await openWindow("unsized", from: tab) {
      let frame = popup.window.frame
      checks["unsizedPopupIsFullWindow"] = frame.width >= 760 && frame.height >= 520
      record("unsized", popup, size: nil)
      await close(popup)
    }
  }

  /// The page asks for (200, 150) from the top left. A screen too short for that moves it up.
  private func isAtRequestedCorner(_ frame: NSRect) -> Bool {
    guard let screen = NSScreen.screens.first else { return false }
    let top = max(screen.frame.maxY - 150, screen.visibleFrame.minY + frame.height)
    return frame.minX == 200 && frame.maxY == top
  }

  private func openWindow(_ action: String, from tab: UUID) async -> NativeBrowserContext? {
    step = action
    let before = Set(host.contexts.keys)
    guard await click(action, in: tab) else { return nil }
    var opened: NativeBrowserContext?
    _ = await wait {
      opened = self.host.contexts.values.first {
        !before.contains($0.id) && $0.store.session.selectedSpace.selectedTabID != nil
      }
      return opened != nil
    }
    return opened
  }

  private func close(_ popup: NativeBrowserContext) async {
    popup.window.close()
    _ = await wait { self.host.contexts[popup.id] == nil }
  }

  /// The page's own viewport once it settles on `expected`, or its last size.
  private func pageSize(_ popup: NativeBrowserContext, expecting expected: NSSize) async
    -> NSSize?
  {
    var size: NSSize?
    _ = await wait {
      popup.window.contentView?.layoutSubtreeIfNeeded()
      guard let page = popup.store.session.selectedSpace.selectedTabID else { return false }
      size = Self.size(await self.evaluate(page, "[innerWidth, innerHeight]"))
      return size == expected
    }
    return size
  }

  private static func size(_ value: Any?) -> NSSize? {
    guard let pair = value as? [Double], pair.count == 2 else { return nil }
    return NSSize(width: pair[0], height: pair[1])
  }

  private func record(_ name: String, _ popup: NativeBrowserContext, size: NSSize?) {
    let frame = popup.window.frame
    details[name] = [
      "frame": [frame.minX, frame.minY, frame.width, frame.height],
      "page": size.map { [$0.width, $0.height] } ?? [],
    ]
  }

  private func checkLink(from tab: UUID, in opener: NativeBrowserContext) async {
    step = "link"
    let windows = Set(host.contexts.keys)
    let tabs = tabIDs
    guard await click("link", in: tab) else { return }
    _ = await wait { self.tabIDs.count == tabs.count + 1 }
    checks["linkOpensTab"] =
      tabIDs.count == tabs.count + 1 && Set(host.contexts.keys) == windows
    for id in tabIDs where !tabs.contains(id) { store.closeTab(id) }
    _ = await wait { self.tabIDs == tabs }
    store.selectPage(tab)
  }

  // MARK: Document Picture-in-Picture

  private func checkDocumentPictureInPicture(from tab: UUID) async {
    let tabs = tabIDs
    guard await openDocument(from: tab) else { return }
    checks["pipFloatingWindow"] = await wait { self.floatingWindows.count == 1 }
    let expected = NSSize(width: 320, height: 200)
    var size: NSSize?
    _ = await wait {
      size = Self.size(
        await self.evaluate(tab, "[window.__pip.innerWidth, window.__pip.innerHeight]"))
      return size == expected
    }
    checks["pipSize"] = size == expected
    details["pip"] = [
      "page": size.map { [$0.width, $0.height] } ?? [],
      "windows": floatingWindows.map { NSStringFromRect($0.frame) },
    ]
    checks["pipLeavesTabsAlone"] =
      tabIDs == tabs && store.session.selectedSpace.selectedTabID == tab
    checks["pipRefusesAutomaticVideo"] = await refusesAutomaticVideo(in: tab)
    _ = await click("focus", in: tab)
    checks["pipFocusesOpener"] = await wait { self.activationRequests == ["pictureInPicture"] }
    _ = await evaluate(tab, "(window.__pip.close(), true)")
    let returned = await wait {
      await self.evaluate(
        tab, "document.body.contains(window.__player) && !documentPictureInPicture.window")
        as? Bool == true
    }
    let closed = await wait { self.floatingWindows.isEmpty }
    checks["pipCloseReturnsDocument"] = returned && closed
    details["pipClose"] = [
      "documentReturned": returned, "windowClosed": closed,
      "closedWindowsStillListed": NSApp.windows.filter(closedWindows.contains).count,
    ]
    await checkOpenerLeaving(tab)
  }

  /// An automatic video request must not close the window the page opened.
  private func refusesAutomaticVideo(in tab: UUID) async -> Bool {
    let playing = await wait {
      await self.evaluate(
        tab, "(v => !v.paused && v.readyState > 1)(document.querySelector('video'))")
        as? Bool == true
    }
    let entered = await withCheckedContinuation { continuation in
      runtime.enterPictureInPicture(inTabID: tab.uuidString) { continuation.resume(returning: $0) }
    }
    let documentOpen = await evaluate(tab, "!window.__pip.closed") as? Bool == true
    return playing && !entered && documentOpen && floatingWindows.count == 1
  }

  private func checkOpenerLeaving(_ tab: UUID) async {
    guard await openDocument(from: tab), await wait({ self.floatingWindows.count == 1 }) else {
      return
    }
    _ = await evaluate(tab, "(location.href = '/page?again', true)")
    checks["pipClosesWithNavigation"] = await wait { self.floatingWindows.isEmpty }
    guard
      await wait({
        await self.evaluate(tab, "window.__ready === true && location.search === '?again'")
          as? Bool == true
      }), await openDocument(from: tab), await wait({ self.floatingWindows.count == 1 })
    else { return }
    store.closeTab(tab)
    checks["pipClosesWithTab"] = await wait { self.floatingWindows.isEmpty }
  }

  /// Leaves a document window open, so the quit that follows has to take it down with its tab.
  private func opensDocumentInNewTab() async -> Bool {
    guard floatingWindows.isEmpty else { return false }
    store.perform(.open(pageURL))
    guard let tab = store.session.selectedSpace.selectedTabID,
      await wait({ await self.evaluate(tab, "window.__ready === true") as? Bool == true }),
      await openDocument(from: tab)
    else { return false }
    return await wait { self.floatingWindows.count == 1 }
  }

  private func openDocument(from tab: UUID) async -> Bool {
    step = "pip"
    guard await click("pip", in: tab) else { return false }
    return await wait {
      await self.evaluate(tab, "!!window.__pip && !window.__pip.closed") as? Bool == true
    }
  }

  /// Chromium's open picture-in-picture windows: borderless widgets that float on every Space.
  private var floatingWindows: [NSWindow] {
    NSApp.windows.filter {
      NSStringFromClass(type(of: $0)).hasPrefix("NativeWidgetMac") && $0.level == .floating
        && $0.collectionBehavior.contains(.canJoinAllSpaces) && !closedWindows.contains($0)
    }
  }

  /// AppKit lists a closed window for as long as anything retains it, so note each real close.
  private func observeClosedWindows() {
    NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification, object: nil, queue: nil
    ) { [weak self] note in
      nonisolated(unsafe) let window = note.object as? NSWindow
      MainActor.assumeIsolated { self?.closedWindows.add(window) }
    }
  }

  private var tabIDs: Set<UUID> { Set(store.session.spaces.flatMap(\.tabs).map(\.id)) }

  // MARK: Page access

  /// Runs one of the page's named actions from a trusted click.
  private func click(_ action: String, in tab: UUID) async -> Bool {
    _ = await evaluate(tab, "(window.__next = '\(action)')")
    return await withCheckedContinuation { continuation in
      runtime.submitTrustedProbeClick(inTabID: tab.uuidString, elementID: "parity-action") {
        continuation.resume(returning: $0)
      }
    }
  }

  private func evaluate(_ tab: UUID, _ script: String) async -> Any? {
    await runtime.scriptValue(in: tab, script)
  }

  private func wait(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<60 {
      if await condition() { return true }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return false
  }

  // MARK: Report

  private func finish(_ message: String?) {
    guard !finished else { return }
    finished = true
    error = message
    SurfaceGuard.stopWatchdog()
    host.events.quit()
  }

  private func writeReport(passed: Bool) {
    var report: [String: Any] = [
      "passed": passed, "checks": checks, "details": details,
      "activationRequests": activationRequests,
    ]
    if let error { report["error"] = error }
    guard
      let data = try? JSONSerialization.data(
        withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
    else { return }
    try? data.write(to: output, options: .atomic)
  }

  private struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
  }
}
