// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import ChromiumBridgeVerification
import CoreServices
import SwiftUI

@testable import ArcusisBrowser

/// Quits a hidden host whose page asks before it unloads (#3930). The page gets user activation
/// from a trusted click, so Chromium runs its beforeunload prompt. Each launch quits twice by one
/// route: Cmd-Q, the Dock's Quit (`NSApp.terminate`), or a quit Apple event. The first prompt is
/// answered Stay, which must cancel the quit and keep the page. The second is answered Leave,
/// which must end the engine loop.
@MainActor
final class BeforeUnloadQuitProbe {
  enum Route: String, CaseIterable {
    case cmdQ = "cmd-q"
    case dock
    case appleEvent = "apple-event"
  }

  enum Placement: String, CaseIterable {
    case selected
    case background
  }

  private let runtime: ARCShaarRuntime
  private let host: NativeBrowserHost
  private let workspace: BrowserWorkspaceStore
  private let store: BrowserStore
  private let output: URL
  private let dataRoot: URL
  private let pageURL: URL
  private let otherURL: URL
  private let route: Route
  private let placement: Placement
  private var guardedTab: UUID?
  private var otherTab: UUID?
  private var checks: [String: Bool] = [
    "pageReady": false,
    "userActivation": false,
    "placement": false,
    "stayQuitStarted": false,
    "stayPromptShown": false,
    "quitWaitsForAnswer": false,
    "promptLocalized": false,
    "screenshot": false,
    "stayCancelsQuit": false,
    "stayKeepsPage": false,
    "leaveQuitStarted": false,
    "leavePromptShown": false,
    "leaveEndsEngine": false,
    "sessionKeepsPage": false,
    "windowsHidden": false,
  ]
  private var strings: [String: String] = [:]
  private var delivery = ""
  private var step = "launch"
  private var error: String?
  private var finished = false
  private var leaveAnswered = false

  private init(arguments: [String]) throws {
    func value(after flag: String) throws -> String {
      guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1)
      else { throw Failure("Missing \(flag).") }
      return arguments[index + 1]
    }
    let framework = URL(filePath: try value(after: "--probe-framework"))
    guard let executable = Bundle.main.executableURL,
      ShaarFirstTabProbe.isBundledFramework(framework, for: executable)
    else { throw Failure("The probe requires Shaar Verification.app and its bundled engine.") }
    guard let page = URL(string: try value(after: "--probe-url")),
      let other = URL(string: try value(after: "--probe-other-url")),
      PlatformPromptProbeConfiguration.acceptsPageURL(page),
      PlatformPromptProbeConfiguration.acceptsPageURL(other)
    else { throw Failure("The probe requires authored loopback pages.") }
    guard let route = Route(rawValue: try value(after: "--probe-route")),
      let placement = Placement(rawValue: try value(after: "--probe-placement"))
    else { throw Failure("Unknown quit route or page placement.") }
    self.route = route
    self.placement = placement
    output = URL(filePath: try value(after: "--probe-output"))
    dataRoot = URL(filePath: try value(after: "--probe-data-dir"), directoryHint: .isDirectory)
    pageURL = page
    otherURL = other
    guard
      let selected = try NativeBrowserHost.makeRuntime(frameworkURL: framework)
        as? ARCShaarRuntime
    else { throw Failure("The backend selector did not construct the Shaar runtime.") }
    runtime = selected
    workspace = try BrowserWorkspaceStore()
    guard let window = workspace.workspace.windows.first,
      let store = workspace.stores[window.id]
    else { throw Failure("The fresh workspace has no browser window.") }
    self.store = store
    store.perform(.open(pageURL))
    guardedTab = store.session.selectedSpace.selectedTabID
    host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
      presentation: .hiddenProbe)
  }

  static func run(arguments: [String]) -> Int32 {
    do {
      return try BeforeUnloadQuitProbe(arguments: arguments).run()
    } catch {
      FileHandle.standardError.write(
        Data("Before-unload quit probe: \(error.localizedDescription)\n".utf8))
      return 1
    }
  }

  private func run() -> Int32 {
    runtime.onReady = { [weak self] in
      guard let self else { return }
      do {
        try self.host.restore()
        Task { await self.scenario() }
      } catch {
        self.fail("Browser host restore failed: \(error)")
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 75) { [weak self] in
      guard let self, !self.finished else { return }
      self.fail("Timed out at \(self.step).")
    }
    // A failed run removes the page's handler and quits; if even that stalls, leave with the
    // report already written.
    DispatchQueue.main.asyncAfter(deadline: .now() + 95) { [weak self] in
      self?.writeReport(passed: false)
      exit(1)
    }
    let result = runtime.run(withDataDirectory: dataRoot.appending(path: "Chromium"), testing: true)
    if !finished {
      checks["leaveEndsEngine"] = leaveAnswered && result == 0
      checks["sessionKeepsPage"] = sessionKeepsGuardedPage()
      finished = true
    }
    let passed = error == nil && result == 0 && checks.values.allSatisfy { $0 }
    writeReport(passed: passed)
    host.detach()
    return passed ? 0 : 1
  }

  private func scenario() async {
    guard let tab = guardedTab else { return fail("The fresh workspace has no first tab.") }
    step = "page"
    guard await wait(seconds: 25, { self.loaded(tab, self.pageURL) }) else {
      return fail("The guarded page did not load.")
    }
    checks["pageReady"] = true
    step = "activation"
    if let problem = await activate(tab) {
      return fail("The page did not get user activation: \(problem).")
    }
    checks["userActivation"] = true
    step = "placement"
    guard await place(tab) else { return fail("The guarded tab is not \(placement.rawValue).") }
    checks["placement"] = true
    checks["windowsHidden"] = windowsHidden()

    step = "stay"
    guard await quit() else { return fail("The \(route.rawValue) route did not start quitting.") }
    checks["stayQuitStarted"] = true
    guard let stay = await prompt(for: tab) else {
      return fail("No beforeunload prompt; quitting=\(runtime.isQuitting).")
    }
    checks["stayPromptShown"] = true
    try? await Task.sleep(for: .seconds(1))
    checks["quitWaitsForAnswer"] = runtime.isQuitting && store.sheet?.id == stay.sheetID
    recordStrings()
    checks["screenshot"] = await render(stay)
    store.resolveJavaScriptDialog(stay.id, accepted: false, input: nil)
    checks["stayCancelsQuit"] = await wait(seconds: 5) { !self.runtime.isQuitting }
    try? await Task.sleep(for: .seconds(1))
    let alive = await evaluate(tab, "document.title === 'Guarded'")
    checks["stayKeepsPage"] =
      !host.contexts.isEmpty && store.session.page(forTabID: tab) != nil && alive == "true"
    writeReport(passed: false)

    step = "leave"
    guard await quit() else { return fail("The second \(route.rawValue) quit did not start.") }
    checks["leaveQuitStarted"] = true
    guard let leave = await prompt(for: tab) else {
      return fail("No second beforeunload prompt; quitting=\(runtime.isQuitting).")
    }
    checks["leavePromptShown"] = true
    leaveAnswered = true
    writeReport(passed: false)
    store.resolveJavaScriptDialog(leave.id, accepted: true, input: nil)
  }

  // MARK: - Page

  /// Nil once a trusted click gave the page sticky user activation, else what went wrong.
  private func activate(_ tab: UUID) async -> String? {
    let clicked: Bool = await withCheckedContinuation { continuation in
      runtime.clickProbeElement(inTabID: tab.uuidString, elementID: "parity-action") {
        continuation.resume(returning: $0)
      }
    }
    guard clicked else { return "the trusted click was refused" }
    var last: String?
    for _ in 0..<50 {
      last = await evaluate(
        tab, "navigator.userActivation.hasBeenActive && window.clicked === true")
      if last == "true" { return nil }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return "activation check returned \(last ?? "nothing")"
  }

  private func place(_ tab: UUID) async -> Bool {
    guard placement == .background else { return selectedTab() == tab }
    store.perform(.open(otherURL))
    guard let other = selectedTab(), other != tab else { return false }
    otherTab = other
    return await wait(seconds: 20) { self.loaded(other, self.otherURL) }
      && store.session.page(forTabID: tab) != nil
  }

  private func loaded(_ tab: UUID, _ url: URL) -> Bool {
    ShaarFirstTabProbe.matchesRequestedURL(
      store.session.page(forTabID: tab)?.tab.url, requested: url)
      && store.session.page(forTabID: tab)?.tab.title == (url == pageURL ? "Guarded" : "Other")
  }

  private func selectedTab() -> UUID? { store.session.selectedPage?.tab.id }

  private func evaluate(_ tab: UUID, _ script: String) async -> String? {
    await withCheckedContinuation { continuation in
      runtime.evaluate(inTabID: tab.uuidString, script: script) {
        continuation.resume(returning: $0)
      }
    }
  }

  private func sessionKeepsGuardedPage() -> Bool {
    guard let tab = guardedTab else { return false }
    return workspace.workspace.windows.contains { $0.session.page(forTabID: tab) != nil }
  }

  // MARK: - Quit routes

  /// Starts a quit by this launch's route; true once the runtime is quitting.
  private func quit() async -> Bool {
    switch route {
    case .cmdQ: sendCommandQ()
    case .dock:
      // The Dock's Quit reaches the app as `terminate:`; patch 0013 routes it to the engine.
      delivery = "NSApp.terminate"
      NSApp.terminate(nil)
    case .appleEvent: sendQuitAppleEvent()
    }
    return await wait(seconds: 3) { self.runtime.isQuitting }
  }

  private func sendCommandQ() {
    guard let item = host.menuItem(for: .quit), item.keyEquivalent == "q",
      item.keyEquivalentModifierMask == .command, let action = item.action
    else { return }
    if let event = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
      context: nil, characters: "q", charactersIgnoringModifiers: "q", isARepeat: false,
      keyCode: 12), NSApp.mainMenu?.performKeyEquivalent(with: event) == true, runtime.isQuitting
    {
      delivery = "main menu key equivalent"
      return
    }
    // Chromium's application object can drop an action sent through NSApp; deliver the
    // Quit item's own action, as a click does.
    delivery = "Quit item action"
    _ = (item.target as AnyObject?)?.perform(action, with: item)
  }

  private func sendQuitAppleEvent() {
    // Sent to the current process, the Apple Event Manager calls the app's installed quit
    // handler directly, the handler a quit event from another app reaches.
    delivery = "kAEQuitApplication to the current process"
    let target = NSAppleEventDescriptor.currentProcess()
    let event = NSAppleEventDescriptor(
      eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEQuitApplication),
      targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID),
      transactionID: AETransactionID(kAnyTransactionID))
    do {
      _ = try event.sendEvent(options: [.noReply], timeout: 5)
    } catch {
      delivery += " failed: \(error.localizedDescription)"
    }
  }

  // MARK: - Prompt

  private func prompt(for tab: UUID) async -> JavaScriptDialogRequest? {
    var found: JavaScriptDialogRequest?
    _ = await wait(seconds: 8) {
      if case .javascriptDialog(let request) = self.store.sheet, request.kind == .beforeUnload,
        request.tabID == tab
      {
        found = request
        return true
      }
      return !self.runtime.isQuitting
    }
    return found
  }

  private func recordStrings() {
    let language = BrowserLanguage.currentLaunchLanguage
    strings = [
      "language": language.localeIdentifier,
      "title": ShellL10n.string("Leave this page?"),
      "leave": ShellL10n.string("Leave"),
      "stay": ShellL10n.string("Cancel"),
    ]
    let english = ["Leave this page?", "Leave", "Cancel"]
    let shown = [strings["title"], strings["leave"], strings["stay"]].compactMap { $0 }
    let hebrew = shown.allSatisfy {
      $0.unicodeScalars.contains { (0x0590...0x05FF).contains($0.value) }
    }
    checks["promptLocalized"] =
      language.localeIdentifier.hasPrefix("he") ? hebrew : shown == english
  }

  private func render(_ request: JavaScriptDialogRequest) async -> Bool {
    let size = NSSize(width: 400, height: 170)
    let view = JavaScriptDialogSheet(request: request, store: store)
      .shellLocalization()
      .frame(width: size.width, height: size.height)
      .background(Color(nsColor: .windowBackgroundColor))
    let hosting = NSHostingView(rootView: view)
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = hosting
    defer { window.close() }
    try? await Task.sleep(for: .milliseconds(100))
    hosting.layoutSubtreeIfNeeded()
    guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
      return false
    }
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    guard let png = bitmap.representation(using: .png, properties: [:]) else { return false }
    let url = output.deletingLastPathComponent().appending(path: "prompt.png")
    return (try? png.write(to: url, options: .atomic)) != nil
  }

  // MARK: - Ending

  private func wait(seconds: Double, _ condition: () -> Bool) async -> Bool {
    for _ in 0..<Int(seconds * 10) {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return condition()
  }

  /// Records the failure, then removes the page's handler so the closing quit cannot stall.
  private func fail(_ message: String) {
    guard !finished else { return }
    finished = true
    error = message
    checks["windowsHidden"] = checks["windowsHidden"] == true && windowsHidden()
    writeReport(passed: false)
    Task {
      for tab in [guardedTab].compactMap({ $0 }) {
        _ = await evaluate(tab, "removeEventListener('beforeunload', window.guard); true")
      }
      for context in host.contexts.values { _ = runtime.closeWindowID(context.nativeID) }
      try? await Task.sleep(for: .milliseconds(500))
      runtime.quit()
      try? await Task.sleep(for: .seconds(15))
      exit(1)
    }
  }

  private func windowsHidden() -> Bool { NSApp.windows.allSatisfy { !$0.isVisible } }

  private func writeReport(passed: Bool) {
    let report: [String: Any] = [
      "schemaVersion": 1,
      "probeMode": "beforeunload-quit",
      "route": route.rawValue,
      "placement": placement.rawValue,
      "delivery": delivery,
      "passed": passed,
      "checks": checks,
      "strings": strings,
      "step": step,
      "error": error ?? "",
    ]
    do {
      try FileManager.default.createDirectory(
        at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
      let data = try JSONSerialization.data(
        withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
      try data.write(to: output, options: .atomic)
    } catch {
      FileHandle.standardError.write(Data("Before-unload quit report failed: \(error)\n".utf8))
    }
  }

  private struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
  }
}
