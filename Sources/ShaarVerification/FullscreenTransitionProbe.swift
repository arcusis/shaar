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
///
/// With `--probe-separate-window` the page gets a window of its own (#4094). That window then gives
/// the reports, and the browser window is on another Space until the page is back.
@MainActor
final class FullscreenTransitionProbe {
  private static let players = ["div", "video", "iframe"]
  private static let cases: [(departure: SimulatedDeparture, arrival: SimulatedArrival)] = [
    (.covered, .measured), (.otherSpace, .slow),
  ]
  /// Longer than the 150 ms the app lets window reports settle, plus the time a page needs to
  /// open picture-in-picture.
  static let settle = Duration.seconds(2)

  let runtime: ARCShaarRuntime
  let host: NativeBrowserHost
  var store: BrowserStore
  private let output: URL
  private let dataRoot: URL
  private let pageURL: URL
  private let separatesWindow: Bool
  private let usesMiniWindow: Bool
  private let usesPrivateWindow: Bool
  /// The page's own window, from its first fullscreen until it is closed.
  var pageWindow: SimulatedFullscreenWindow?
  var results: [[String: Any]] = []
  private var returns: [[String: Any]] = []
  /// What was left after a private window closed while its page was fullscreen.
  var closing: [String: Any] = [:]
  private var onScreenWindows = 0
  var orderedInWindows = 0
  /// Written at every step, so a run that hangs still tells how far it came.
  var step = "launch" { didSet { writeReport() } }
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
    usesMiniWindow = arguments.contains("--probe-mini-window")
    usesPrivateWindow = arguments.contains("--probe-private-window")
    separatesWindow =
      usesMiniWindow || usesPrivateWindow || arguments.contains("--probe-separate-window")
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
    if usesPrivateWindow { return try await exercisePrivateWindow() }
    guard let context = host.contexts.values.first(where: { $0.store === store }) else {
      throw Failure("The hidden host has no window.")
    }
    let place = usesMiniWindow ? try openMiniWindow() : Place(context)
    store = place.store
    // The hidden presentation does not bind fullscreen, because a hidden window cannot enter it.
    place.present(
      separatesWindow
        ? HTMLFullscreenWindowController(host: try simulatedWindows(place.pageWindows))
        : HTMLFullscreenPresentation())
    let window = try SimulatedFullscreenWindow(place.window)
    for player in Self.players {
      for (departure, arrival) in Self.cases {
        step = "\(player)-\(departure.rawValue)"
        window.arrival = arrival
        results.append(try await exercise(player, departure, browser: window, in: place))
      }
      if separatesWindow {
        step = "\(player)-browserWindow"
        returns.append(try await turnToBrowserWindow(player, browser: window, in: place))
      }
    }
  }

  /// The user swipes from the page's own window to the browser window. The page has to come back
  /// there without a floating video, although macOS draws the browser window a little later.
  private func turnToBrowserWindow(
    _ player: String, browser: SimulatedFullscreenWindow, in place: Place
  ) async throws -> [String: Any] {
    let tab = try await open(player, name: step)
    try await click(tab, "start playback")
    var report: [String: Any] = ["player": player]
    report["eligible"] = await wait(seconds: 15) { self.isEligible(tab) }
    try await click(tab, "enter fullscreen")
    _ = await wait(seconds: 10) { self.store.isHTMLFullscreen }
    browser.setOnScreen(true)
    report["transitioned"] = await wait(seconds: 5) {
      self.pageWindow.map { $0.entries == 1 && !$0.isAnimating } == true
    }
    browser.report(.otherSpace)
    try await Task.sleep(for: Self.settle)
    report["beforeSwipe"] = await page(tab)

    browser.report(.covered)
    pageWindow?.report(.otherSpace)
    try await Task.sleep(for: .milliseconds(400))
    browser.report(nil)
    report["returned"] = await wait(seconds: 5) { place.fullscreen().pageWindow == nil }
    try await Task.sleep(for: Self.settle)
    report["afterSwipe"] = await page(tab)
    report["appFullscreen"] = store.isHTMLFullscreen
    report["pageIsBack"] = runtime.view(forTabID: tab.uuidString)?.window === place.window
    try await restore(tab, browser: browser, place.fullscreen())
    return report
  }

  private func exercise(
    _ player: String, _ departure: SimulatedDeparture, browser: SimulatedFullscreenWindow,
    in place: Place
  ) async throws -> [String: Any] {
    var report: [String: Any] = [
      "player": player, "departure": departure.rawValue,
      "arrivalMilliseconds": browser.arrival.rawValue,
    ]
    let tab = try await open(player, name: step)
    try await click(tab, "start playback")
    report["eligible"] = await wait(seconds: 15) { self.isEligible(tab) }

    let entries = browser.entries
    let frame = place.window.frame
    report["beforeEntry"] = await page(tab)
    try await click(tab, "enter fullscreen")
    report["granted"] = await wait(seconds: 10) { self.store.isHTMLFullscreen }
    browser.setOnScreen(true)
    report["transitioned"] = await wait(seconds: 5) {
      guard self.separatesWindow else {
        return browser.entries == entries + 1 && !browser.isAnimating
      }
      return self.pageWindow.map { $0.entries == 1 && !$0.isAnimating } == true
    }
    let window = pageWindow ?? browser
    if separatesWindow { browser.report(.otherSpace) }
    try await Task.sleep(for: Self.settle)
    let held = await page(tab)
    report["afterTransition"] = held
    report["appFullscreen"] = store.isHTMLFullscreen
    report["windowFullscreen"] = window.isFullscreen
    report["browserWindowChanges"] = changes(
      of: place.window, browser, since: (entries: entries, frame: frame))

    if held["fullscreen"] as? Bool == true {
      window.report(departure)
      report["departureOpensPictureInPicture"] = await poll(seconds: 8) {
        (await self.page(tab)["events"] as? [String])?.contains("pip-open") == true
      }
      try await Task.sleep(for: Self.settle)
      report["afterDeparture"] = await page(tab)
      window.report(nil)
    }
    try await restore(tab, browser: browser, place.fullscreen())
    report["afterReturn"] = await page(tab)
    report["pageIsBack"] =
      place.fullscreen().pageWindow == nil
      && runtime.view(forTabID: tab.uuidString)?.window === place.window
    return report
  }

  /// The regular or Mini window whose pages go fullscreen.
  @MainActor
  private struct Place {
    let window: NSWindow
    let store: BrowserStore
    let pageWindows: FullscreenPageWindows
    let fullscreen: () -> any HTMLFullscreenPresenting
    let present: (any HTMLFullscreenPresenting) -> Void

    init(_ context: NativeBrowserContext) {
      window = context.window
      store = context.store
      pageWindows = context.pageWindows
      fullscreen = { context.htmlFullscreen }
      present = {
        context.htmlFullscreen = $0
        $0.attach(to: context.window)
        context.store.bindHTMLFullscreen($0)
      }
    }

    init(_ mini: MiniBrowserController) {
      window = mini.window
      store = mini.store
      pageWindows = mini.pageWindows
      fullscreen = { mini.htmlFullscreen }
      present = { mini.presentFullscreen(with: $0) }
    }
  }

  private func openMiniWindow() throws -> Place {
    host.perform(.newMiniWindow)
    guard let mini = host.miniWindows.values.first else {
      throw Failure("The host did not open a Mini window.")
    }
    // As the browser does for a window that it shows. A hidden one opens with its title bar above a
    // small screen, and macOS moves it down in the middle of the first case.
    mini.window.center()
    return Place(mini)
  }

  /// The page's own windows, each simulated as soon as the browser makes it.
  func simulatedWindows(
    _ pageWindows: FullscreenPageWindows
  ) throws -> HTMLFullscreenWindowController.Host {
    guard runtime.supportsSeparatePageWindow() else {
      throw Failure("This engine cannot show a page in another window.")
    }
    var windows = pageWindows.host
    let open = windows.openWindow
    windows.openWindow = { [weak self] in
      guard let self, let opened = open(),
        let simulated = try? SimulatedFullscreenWindow(opened.window)
      else { return nil }
      simulated.arrival = self.results.count.isMultiple(of: 2) ? .measured : .slow
      simulated.setOnScreen(true)
      self.pageWindow = simulated
      return opened
    }
    return windows
  }

  /// Each case gets a new tab, so no case inherits another page's picture-in-picture state.
  private func open(_ player: String, name: String) async throws -> UUID {
    store.perform(.open(playerURL(player, name: name)))
    guard let tab = store.session.selectedPage?.tab.id else { throw Failure("Missing tab.") }
    let ready = await poll(seconds: 30) {
      let state = await self.page(tab)
      return state["case"] as? String == name && state["ready"] as? Bool == true
    }
    guard ready else { throw Failure("The \(name) page did not load.") }
    return tab
  }

  func playerURL(_ player: String, name: String) -> URL {
    pageURL.appending(queryItems: [
      URLQueryItem(name: "player", value: player), URLQueryItem(name: "case", value: name),
    ])
  }

  /// What a page's own window did to the browser window, which has to stay as it was.
  func changes(
    of window: NSWindow, _ browser: SimulatedFullscreenWindow,
    since before: (entries: Int, frame: NSRect)
  ) -> [String] {
    [
      browser.entries == before.entries
        ? nil : "entries \(before.entries) to \(browser.entries)",
      browser.isFullscreen ? "fullscreen" : nil,
      window.frame == before.frame ? nil : "frame \(before.frame) to \(window.frame)",
    ].compactMap(\.self)
  }

  /// Returns the window to the state the next case starts from, and stops this page's video.
  private func restore(
    _ tab: UUID, browser: SimulatedFullscreenWindow, _ fullscreen: any HTMLFullscreenPresenting
  ) async throws {
    try await restoreWindows(browser: browser, fullscreen)
    _ = await evaluate(tab, "(()=>{window.stopPlayback();return true})()")
  }

  func restoreWindows(
    browser: SimulatedFullscreenWindow, _ fullscreen: any HTMLFullscreenPresenting
  ) async throws {
    store.exitHTMLFullscreen()
    if let pageWindow {
      _ = await wait(seconds: 5) { !pageWindow.isAnimating }
      browser.report(nil)
    }
    let left = await wait(seconds: 10) {
      !browser.isAnimating && !browser.isFullscreen && fullscreen.pageWindow == nil
    }
    guard left else { throw Failure("The window did not leave fullscreen.") }
    for window in [browser, pageWindow].compactMap({ $0 }) {
      window.setOnScreen(false)
      if window.wasOrderedIn { orderedInWindows += 1 }
    }
    pageWindow = nil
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
    guard submitted else {
      let visible = NSApp.windows.filter(\.isVisible).map { "\(type(of: $0))" }
      let mounted = runtime.view(forTabID: tab.uuidString)?.window != nil
      throw Failure(
        "The trusted click to \(purpose) was rejected at \(step). Visible windows: \(visible)."
          + " Page in a window: \(mounted).")
    }
  }

  private func page(_ tab: UUID) async -> [String: Any] {
    await evaluate(tab, "window.playerState ? window.playerState() : null") as? [String: Any] ?? [:]
  }

  func evaluate(_ tab: UUID, _ script: String) async -> Any? {
    let json: String? = await withCheckedContinuation { continuation in
      runtime.evaluate(inTabID: tab.uuidString, script: script) {
        continuation.resume(returning: $0)
      }
    }
    return Self.decoded(json)
  }

  static func decoded(_ json: String?) -> Any? {
    guard let data = json?.data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
  }

  func wait(seconds: Double, _ condition: () -> Bool) async -> Bool {
    await poll(seconds: seconds) { condition() }
  }

  func poll(seconds: Double, _ condition: () async -> Bool) async -> Bool {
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
      "separateWindow": separatesWindow,
      "miniWindow": usesMiniWindow,
      "privateWindow": usesPrivateWindow,
      "closing": closing,
      "cases": results,
      "returns": returns,
      "onScreenWindows": onScreenWindows,
      "orderedInWindows": orderedInWindows,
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

  struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
  }
}
