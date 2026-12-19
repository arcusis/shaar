// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import ChromiumBridgeVerification
import Foundation

@testable import ArcusisBrowser

/// Website fullscreen while macOS animates the window (#3955). An unmuted playing video asks for
/// fullscreen, and the window reports what a real one did: it is covered and on another Space during
/// the native transition, and still covered for a moment after it. The page must stay fullscreen. A
/// later, real departure must still open picture-in-picture, which proves the video was eligible.
///
/// The page, Chromium, the browser host, its window observers and its fullscreen presentation are
/// real. The window's AppKit state and its transition are simulated, because a hidden window
/// never animates.
@MainActor
final class FullscreenTransitionProbe {
  private static let players = ["div", "video", "iframe"]
  private static let cases: [(departure: SimulatedDeparture, arrival: SimulatedArrival)] = [
    (.covered, .measured), (.otherSpace, .slow),
  ]
  /// Longer than the 150 ms the app lets window reports settle, plus the time a page needs to
  /// open picture-in-picture.
  private static let settle = Duration.seconds(2)

  private let runtime: ARCShaarRuntime
  private let host: NativeBrowserHost
  private let store: BrowserStore
  private let output: URL
  private let dataRoot: URL
  private let pageURL: URL
  private var results: [[String: Any]] = []
  private var onScreenWindows = 0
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
      let orderGuard = try FullscreenProbe.prepare()
      defer { orderGuard.restore() }
      return try FullscreenTransitionProbe(arguments: arguments).run()
    } catch {
      FileHandle.standardError.write(
        Data("Fullscreen transition probe: \(error.localizedDescription)\n".utf8))
      return 1
    }
  }

  private func run() -> Int32 {
    runtime.onReady = { [weak self] in
      guard let self else { return }
      do {
        try self.host.restore()
        Task {
          do {
            try await self.exercise()
            self.finish(nil)
          } catch {
            self.finish(error.localizedDescription)
          }
        }
      } catch {
        self.finish("Browser host restore failed: \(error)")
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 200 * ProbeTimeout.scale) { [weak self] in
      guard let self else { return }
      self.finish("Timed out at \(self.step).")
    }
    let result = runtime.run(withDataDirectory: dataRoot.appending(path: "Chromium"), testing: true)
    writeReport()
    host.detach()
    return error == nil ? result : 1
  }

  // MARK: - Cases

  private func exercise() async throws {
    guard let context = host.contexts.values.first(where: { $0.store === store }) else {
      throw Failure("The hidden host has no window.")
    }
    // The hidden presentation does not bind fullscreen, because a hidden window cannot enter it.
    context.htmlFullscreen.attach(to: context.window)
    store.bindHTMLFullscreen(context.htmlFullscreen)
    let window = try SimulatedFullscreenWindow(context.window)
    for player in Self.players {
      for (departure, arrival) in Self.cases {
        step = "\(player)-\(departure.rawValue)"
        window.arrival = arrival
        results.append(try await exercise(player, departure, window: window))
      }
    }
  }

  private func exercise(
    _ player: String, _ departure: SimulatedDeparture, window: SimulatedFullscreenWindow
  ) async throws -> [String: Any] {
    var report: [String: Any] = [
      "player": player, "departure": departure.rawValue,
      "arrivalMilliseconds": window.arrival.rawValue,
    ]
    let tab = try await open(player, name: step)
    try await click(tab, "start playback")
    report["eligible"] = await wait(seconds: 15) { self.isEligible(tab) }

    let entries = window.entries
    try await click(tab, "enter fullscreen")
    report["granted"] = await wait(seconds: 10) { self.store.isHTMLFullscreen }
    window.setOnScreen(true)
    report["transitioned"] = await wait(seconds: 5) {
      window.entries == entries + 1 && !window.isAnimating
    }
    try await Task.sleep(for: Self.settle)
    let held = await page(tab)
    report["afterTransition"] = held
    report["appFullscreen"] = store.isHTMLFullscreen
    report["windowFullscreen"] = window.isFullscreen

    if held["fullscreen"] as? Bool == true {
      window.report(departure)
      report["departureOpensPictureInPicture"] = await poll(seconds: 8) {
        (await self.page(tab)["events"] as? [String])?.contains("pip-open") == true
      }
      try await Task.sleep(for: Self.settle)
      report["afterDeparture"] = await page(tab)
      window.report(nil)
    }
    try await restore(tab, window: window)
    return report
  }

  /// Each case gets a new tab, so no case inherits another page's picture-in-picture state.
  private func open(_ player: String, name: String) async throws -> UUID {
    let url = pageURL.appending(queryItems: [
      URLQueryItem(name: "player", value: player), URLQueryItem(name: "case", value: name),
    ])
    store.perform(.open(url))
    guard let tab = store.session.selectedPage?.tab.id else { throw Failure("Missing tab.") }
    let ready = await poll(seconds: 30) {
      let state = await self.page(tab)
      return state["case"] as? String == name && state["ready"] as? Bool == true
    }
    guard ready else { throw Failure("The \(name) page did not load.") }
    return tab
  }

  /// Returns the window to the state the next case starts from, and stops this page's video.
  private func restore(_ tab: UUID, window: SimulatedFullscreenWindow) async throws {
    store.exitHTMLFullscreen()
    let left = await wait(seconds: 10) { !window.isAnimating && !window.isFullscreen }
    guard left else { throw Failure("The window did not leave fullscreen.") }
    _ = await evaluate(tab, "(()=>{window.stopPlayback();return true})()")
    window.setOnScreen(false)
  }

  private func isEligible(_ tab: UUID) -> Bool {
    guard let media = store.media.sessions[tab] else { return false }
    return media.prefersPlaybackControls && media.hasVideo
  }

  private func click(_ tab: UUID, _ purpose: String) async throws {
    let submitted = await withCheckedContinuation { continuation in
      runtime.submitTrustedProbeClick(inTabID: tab.uuidString, elementID: "parity-action") {
        continuation.resume(returning: $0)
      }
    }
    guard submitted else { throw Failure("The trusted click to \(purpose) was rejected.") }
  }

  private func page(_ tab: UUID) async -> [String: Any] {
    await evaluate(tab, "window.playerState ? window.playerState() : null") as? [String: Any] ?? [:]
  }

  private func evaluate(_ tab: UUID, _ script: String) async -> Any? {
    let json: String? = await withCheckedContinuation { continuation in
      runtime.evaluate(inTabID: tab.uuidString, script: script) {
        continuation.resume(returning: $0)
      }
    }
    guard let data = json?.data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
  }

  private func wait(seconds: Double, _ condition: () -> Bool) async -> Bool {
    await poll(seconds: seconds) { condition() }
  }

  private func poll(seconds: Double, _ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(seconds * ProbeTimeout.scale))
    while ContinuousClock.now < deadline, !finished {
      recordOnScreenWindows()
      if await condition() { return true }
      try? await Task.sleep(for: .milliseconds(50))
    }
    return await condition()
  }

  /// Asks the window server, because the simulated window's own answer is not the truth.
  private func recordOnScreenWindows() {
    let windows =
      CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    let owned = windows.filter { $0[kCGWindowOwnerPID as String] as? Int32 == getpid() }
    onScreenWindows = max(onScreenWindows, owned.count)
  }

  // MARK: - Ending

  private func finish(_ message: String?) {
    guard !finished else { return }
    finished = true
    error = message
    writeReport()
    host.events.quit()
  }

  private func writeReport() {
    var report: [String: Any] = [
      "probeMode": "fullscreen-transition",
      "cases": results,
      "onScreenWindows": onScreenWindows,
      "step": step,
    ]
    if let error { report["error"] = error }
    do {
      let data = try JSONSerialization.data(
        withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
      try data.write(to: output, options: .atomic)
    } catch {
      FileHandle.standardError.write(Data("Fullscreen transition report failed: \(error)\n".utf8))
    }
  }

  private struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
  }
}
