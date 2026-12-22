// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import ChromiumBridgeVerification
import Foundation

@testable import ArcusisBrowser

/// Downloads one safe file and one that Chromium holds from a loopback page through trusted clicks,
/// and records every Chromium Views window that appears meanwhile (#3948). Shaar shows downloads in
/// its own UI, so Chromium must not create its download bubble or the download-started animation.
/// The surface guard refuses every request to come on screen, so the probe shows nothing; it
/// proves what Chromium asks for, not what a user sees.
@MainActor
final class DownloadBubbleProbe {
  private static let linkID = "arcusis-download-probe"
  private static let safeName = "bubble-probe.txt"
  private static let heldName = "bubble-probe.bin"
  /// Testing mode resolves this name to the loopback address. A file of an unknown type that
  /// arrives over plain HTTP from it is held as insecure.
  private static let insecureHost = "trackertest.org"

  private let runtime: ARCShaarRuntime
  private let host: NativeBrowserHost
  private let store: BrowserStore
  private let output: URL
  private let dataRoot: URL
  private let pageURL: URL
  /// Orders the page window in at alpha 0, so Chromium sees the page as a user would.
  private let showsPage: Bool
  private var checks: [String: Bool] = [
    "pageReady": false,
    "downloadFinished": false,
    "downloadedBytesMatch": false,
    "insecureDownloadHeld": false,
    "insecureDownloadCancelled": false,
    "noChromiumWindowCreated": false,
    "noChromiumWindowOrderedIn": false,
    "windowsHidden": false,
  ]
  /// Every window seen so far. Nil until the page has settled, so launch windows do not count.
  private var knownWindows: NSHashTable<NSWindow>?
  private var createdWindows: [[String: Any]] = []
  private var orderRequests: [[String: Any]] = []
  private var step = "launch"
  private var error: String?
  private var finished = false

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
      PlatformPromptProbeConfiguration.acceptsPageURL(page)
    else { throw Failure("The probe requires an authored loopback page.") }
    pageURL = page
    showsPage = arguments.contains("--probe-shown")
    output = URL(filePath: try value(after: "--probe-output"))
    dataRoot = URL(filePath: try value(after: "--probe-data-dir"), directoryHint: .isDirectory)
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
      return try DownloadBubbleProbe(arguments: arguments).run()
    } catch {
      FileHandle.standardError.write(
        Data("Download bubble probe: \(error.localizedDescription)\n".utf8))
      return 1
    }
  }

  private func run() -> Int32 {
    runtime.onReady = { [weak self] in
      guard let self else { return }
      NSApp.setActivationPolicy(.prohibited)
      SurfaceGuard.install()
      SurfaceGuard.onOrderIn = { [weak self] window, selector in
        self?.recordOrderRequest(window, selector: selector)
      }
      SurfaceGuard.startWatchdog()
      do {
        try self.host.restore()
        Task { await self.scenario() }
      } catch {
        self.finish("Browser host restore failed: \(error)")
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in
      guard let self else { return }
      self.finish("Timed out at \(self.step).")
    }
    let result = runtime.run(withDataDirectory: dataRoot.appending(path: "Chromium"), testing: true)
    let passed = error == nil && result == 0 && checks.values.allSatisfy { $0 }
    writeReport(passed: passed)
    host.detach()
    return passed ? 0 : 1
  }

  private func scenario() async {
    guard let context = host.contexts.values.first(where: { $0.store === store }),
      let tab = store.session.selectedSpace.selectedTabID
    else { return finish("The hidden host has no window or tab.") }
    let profileID = store.session.selectedSpace.profileID
    step = "page"
    guard await wait(seconds: 25, { context.engine.pages[tab]?.loading == false }),
      await evaluate(tab, "document.title") == "\"Downloads\""
    else { return finish("The page did not load.") }
    checks["pageReady"] = true
    do {
      try await useProbeDownloadFolder(profileID)
    } catch {
      return finish("The download folder was not set: \(error.localizedDescription)")
    }
    if showsPage { showInvisibly(context.window, tab: tab) }
    // Let windows that belong to launch and page load appear before the baseline.
    try? await Task.sleep(for: .seconds(2))
    let settled = NSHashTable<NSWindow>.weakObjects()
    NSApp.windows.forEach(settled.add)
    knownWindows = settled

    await checkSafeDownload(tab: tab, engine: context.engine, profileID: profileID)
    await checkHeldDownload(tab: tab, engine: context.engine, profileID: profileID)

    checks["noChromiumWindowCreated"] = createdWindows.isEmpty
    checks["noChromiumWindowOrderedIn"] = orderRequests.isEmpty
    if showsPage { hide(context.window) }
    checks["windowsHidden"] = NSApp.windows.allSatisfy { !$0.isVisible }
    finish(nil)
  }

  // MARK: - Downloads

  private func checkSafeDownload(tab: UUID, engine: BrowserEngine, profileID: UUID) async {
    step = "safe download"
    guard await click(tab, downloading: Self.safeName, from: "127.0.0.1") else { return }
    checks["downloadFinished"] = await wait(seconds: 15) {
      self.item(Self.safeName, engine, profileID)?.state == .finished
    }
    let file = item(Self.safeName, engine, profileID)?.fileURL
    checks["downloadedBytesMatch"] =
      file.flatMap { try? Data(contentsOf: $0) } == Data("bubble probe\n".utf8)
    // The bubble opens when the download completes; the animation runs for half a second.
    await watchWindows(seconds: 3)
  }

  private func checkHeldDownload(tab: UUID, engine: BrowserEngine, profileID: UUID) async {
    step = "held download"
    // With HTTPS-only mode on, its warning page stands in front of the download.
    guard runtime.setHttpsOnlyModeEnabled(false, forProfileID: profileID.uuidString) else { return }
    guard await click(tab, downloading: Self.heldName, from: Self.insecureHost) else { return }
    let held = await wait(seconds: 15) {
      self.item(Self.heldName, engine, profileID)?.dangerous == true
    }
    await watchWindows(seconds: 3)
    let published = folder.appending(path: Self.heldName).path(percentEncoded: false)
    checks["insecureDownloadHeld"] = held && !FileManager.default.fileExists(atPath: published)
    guard let item = item(Self.heldName, engine, profileID), item.actions == [.cancel],
      engine.downloads.perform(
        .cancel, id: item.id, profileID: profileID, selectedProfileID: profileID)
    else { return }
    checks["insecureDownloadCancelled"] = await wait(seconds: 10) {
      self.item(Self.heldName, engine, profileID)?.state == .cancelled
    }
  }

  private var folder: URL { dataRoot.appending(path: "Downloads", directoryHint: .isDirectory) }

  private func useProbeDownloadFolder(_ profileID: UUID) async throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Void, any Error>) in
      runtime.configureDownloadDirectory(folder, profileID: profileID.uuidString) { _, error in
        if let error {
          continuation.resume(throwing: error)
        } else {
          continuation.resume()
        }
      }
    }
  }

  private func item(_ name: String, _ engine: BrowserEngine, _ profileID: UUID)
    -> BrowserDownload?
  {
    engine.downloads.items(in: profileID).first { $0.filename == name }
  }

  private func click(_ tab: UUID, downloading name: String, from host: String) async -> Bool {
    let url = "http://\(host):\(pageURL.port ?? 80)/file/\(name)"
    let armed = await evaluate(
      tab, "(document.getElementById('\(Self.linkID)').href='\(url)', true)")
    guard armed == "true" else { return false }
    return await withCheckedContinuation { continuation in
      runtime.submitTrustedProbeClick(inTabID: tab.uuidString, elementID: Self.linkID) {
        continuation.resume(returning: $0)
      }
    }
  }

  // MARK: - Windows

  /// Chromium's Views widgets. Its hidden browser frames have their own class.
  private static func isChromiumWidget(_ window: NSWindow) -> Bool {
    String(describing: type(of: window)) == "NativeWidgetMacNSWindow"
  }

  private static func describe(_ window: NSWindow) -> [String: Any] {
    [
      "class": String(describing: type(of: window)), "title": window.title,
      "frame": NSStringFromRect(window.frame),
      "parent": window.parent.map { String(describing: type(of: $0)) } ?? "none",
    ]
  }

  private func recordOrderRequest(_ window: NSWindow, selector: String) {
    guard Self.isChromiumWidget(window) else { return }
    noteNewWindows()
    var request = Self.describe(window)
    request["step"] = step
    request["selector"] = selector
    orderRequests.append(request)
  }

  private func noteNewWindows() {
    guard let knownWindows else { return }
    for window in NSApp.windows where !knownWindows.contains(window) {
      knownWindows.add(window)
      guard Self.isChromiumWidget(window) else { continue }
      var entry = Self.describe(window)
      entry["step"] = step
      createdWindows.append(entry)
    }
  }

  private func watchWindows(seconds: Double) async {
    _ = await wait(seconds: seconds) { false }
  }

  private func showInvisibly(_ window: NSWindow, tab: UUID) {
    runtime.focusTabID(tab.uuidString)
    SurfaceGuard.allowInvisibleRendering(in: window)
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.orderFront(nil)
  }

  private func hide(_ window: NSWindow) {
    window.orderOut(nil)
    SurfaceGuard.disallowInvisibleRendering(in: window)
  }

  // MARK: - Helpers

  private func evaluate(_ tab: UUID, _ script: String) async -> String? {
    await withCheckedContinuation { continuation in
      runtime.evaluate(inTabID: tab.uuidString, script: script) {
        continuation.resume(returning: $0)
      }
    }
  }

  private func wait(seconds: Double, _ condition: () -> Bool) async -> Bool {
    for _ in 0..<Int(seconds * 20) {
      noteNewWindows()
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(50))
    }
    return condition()
  }

  private func finish(_ message: String?) {
    guard !finished else { return }
    finished = true
    error = message
    SurfaceGuard.onOrderIn = nil
    SurfaceGuard.stopWatchdog()
    host.events.quit()
  }

  private func writeReport(passed: Bool) {
    let report: [String: Any] = [
      "schemaVersion": 1,
      "probeMode": "download-bubble",
      "shownPage": showsPage,
      "passed": passed,
      "checks": checks,
      "createdWindows": createdWindows,
      "orderRequests": orderRequests,
      "step": step,
      "error": error ?? "",
    ]
    do {
      let data = try JSONSerialization.data(
        withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
      try data.write(to: output, options: .atomic)
    } catch {
      FileHandle.standardError.write(Data("Download bubble report failed: \(error)\n".utf8))
    }
  }

  private struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
  }
}
