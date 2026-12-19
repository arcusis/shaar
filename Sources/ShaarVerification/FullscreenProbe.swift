// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import ChromiumBridgeVerification
import CryptoKit

@testable import ArcusisBrowser

@MainActor
struct FullscreenProbe {
  let runtime: ARCShaarRuntime
  let engine: BrowserEngine
  let store: BrowserStore
  let fixture: URL

  /// Engine 58 is the first that keeps a page's fullscreen inside the hidden window. An older
  /// backing BrowserView can take a real Space even with its window ordered out.
  private static let minimumEngine = 58

  /// Verify the candidate before loading Chromium, including direct executable invocations.
  static func prepare() throws -> HiddenWindowOrderGuard {
    try verifyCandidate(
      bundleIdentifier: Bundle.main.bundleIdentifier,
      environment: ProcessInfo.processInfo.environment,
      resources: Bundle.main.resourceURL, frameworks: Bundle.main.privateFrameworksURL)
    return try HiddenWindowOrderGuard.install()
  }

  static func verifyCandidate(
    bundleIdentifier: String?, environment: [String: String], resources: URL?, frameworks: URL?
  ) throws {
    guard bundleIdentifier == "com.arcusis.browser.verification",
      environment["SHAAR_ENGINE_TESTING"] == "1",
      let expected = environment["SHAAR_FULLSCREEN_FRAMEWORK_SHA256"],
      let resources, let frameworks,
      let pin = try JSONSerialization.jsonObject(
        with: Data(contentsOf: resources.appending(path: "ChromiumEngine/pin.json"))
      ) as? [String: Any],
      let tag = pin["releaseTag"] as? String, let engine = engineNumber(tag),
      engine >= minimumEngine
    else { throw Failure("Expected the verified embedded fullscreen engine candidate.") }
    let binary = frameworks.appending(path: "Chromium Framework.framework/Chromium Framework")
    let digest = SHA256.hash(data: try Data(contentsOf: binary, options: .alwaysMapped))
    guard digest.map({ String(format: "%02x", $0) }).joined() == expected else {
      throw Failure("Fullscreen candidate binary changed.")
    }
  }

  static func engineNumber(_ tag: String) -> Int? {
    let parts = tag.components(separatedBy: "-shaar.")
    guard parts.count == 2, parts[0].hasPrefix("engine-") else { return nil }
    return Int(parts[1])
  }

  static func evaluationValue(_ reply: [String: Any]) throws -> String {
    guard let remote = reply["result"] as? [String: Any], let value = remote["value"] as? String,
      reply["exceptionDetails"] == nil
    else { throw Failure("Fixture evaluation failed.") }
    return value
  }

  func run() async throws -> [String] {
    guard let window = runtime.window else { throw Failure("Missing hidden window.") }
    let frame = window.frame
    let audit = NativeAudit()
    defer { NotificationCenter.default.removeObserver(audit) }
    try audit.check(window, frame)
    let url = fixture.appending(path: "fullscreen")
    store.perform(.open(url))
    guard let tab = store.session.selectedPage?.tab.id else { throw Failure("Missing tab.") }
    let connection = InspectorConnection(engine: engine)
    for _ in 0..<300 {
      if let target = engine.siteControlTarget, target.tabID == tab, target.url == url,
        connection.isReady(for: target)
      {
        break
      }
      try await Task.sleep(for: .milliseconds(50))
    }
    guard let target = engine.siteControlTarget, target.tabID == tab, target.url == url,
      connection.isReady(for: target)
    else { throw Failure("Fullscreen fixture did not load.") }

    @MainActor func evaluate(_ expression: String) async throws -> String {
      guard engine.siteControlTarget == target else { throw Failure("Fixture selection changed.") }
      let reply = try await connection.call(
        "Runtime.evaluate", params: ["expression": expression, "returnByValue": true],
        target: target)
      return try Self.evaluationValue(reply)
    }

    @MainActor func waitForState(_ element: String, count: Int) async throws {
      for attempt in 0..<100 {
        try audit.check(window, frame)
        let status = try await evaluate("window.fullscreenState()")
        if status.hasPrefix("error") { throw Failure(status) }
        if status == "\(element)/\(count)", store.isHTMLFullscreen == !element.isEmpty {
          return
        }
        // Blink dispatches fullscreen events on animation frames. A hidden renderer
        // may need a single frame after the trusted click's visibility lease ends.
        if attempt == 5 {
          let _: Data? = await withCheckedContinuation { continuation in
            runtime.captureProbeTabID(tab.uuidString) { continuation.resume(returning: $0) }
          }
        }
        try await Task.sleep(for: .milliseconds(50))
      }
      throw Failure("Renderer and browser fullscreen diverged at transition \(count).")
    }

    @MainActor func submitClick() async -> Bool {
      // Runtime.evaluate intentionally rejects userGesture. The owned, hidden
      // renderer receives the same trusted input as other loopback probes.
      await withCheckedContinuation { continuation in
        runtime.submitTrustedProbeClick(inTabID: tab.uuidString, elementID: "parity-action") {
          continuation.resume(returning: $0)
        }
      }
    }

    var transitions: [Bool] = []
    engine.onHTMLFullscreenChanged = { transitions.append($0) }
    defer { engine.onHTMLFullscreenChanged = nil }
    try await Self.exerciseTransitions(
      submitClick: submitClick, evaluate: evaluate, waitForState: waitForState,
      exitFullscreen: store.exitHTMLFullscreen)
    try await Task.sleep(for: .milliseconds(300))
    try audit.check(window, frame)
    guard transitions == [true, false, true, false, true, false] else {
      throw Failure("Unexpected browser fullscreen transitions.")
    }
    return [
      "Nested player and video each entered DOM fullscreen and exited via the site",
      "Host exit cleared stacked fullscreen elements with the page exit method overridden",
      "Selected browser tab reported one entry and exit per fullscreen session",
      "No native fullscreen transition, visible window or host frame change",
    ]
  }

  static func exerciseTransitions(
    submitClick: @MainActor () async -> Bool, evaluate: @MainActor (String) async throws -> String,
    waitForState: @MainActor (String, Int) async throws -> Void,
    exitFullscreen: @MainActor () -> Void
  ) async throws {
    try await waitForState("", 0)
    @MainActor func enter(_ element: String, count: Int) async throws {
      guard await submitClick() else { throw Failure("Trusted fullscreen click was rejected.") }
      try await waitForState(element, count)
    }
    for (index, element) in ["player", "video"].enumerated() {
      try await enter(element, count: index * 2 + 1)
      guard try await evaluate("window.leaveFullscreen()") == "exiting" else {
        throw Failure("Fixture could not request site exit.")
      }
      try await waitForState("", index * 2 + 2)
    }
    // A site can fullscreen the player, then fullscreen a nested video.
    // Escape must unwind both even when the page shadows the DOM exit method.
    try await enter("player", count: 5)
    try await enter("video", count: 6)
    guard try await evaluate("window.blockPageExit()") == "stacked" else {
      throw Failure("Expected two stacked fullscreen elements.")
    }
    exitFullscreen()
    try await waitForState("", 7)
  }

  @MainActor
  private final class NativeAudit: NSObject {
    private var transitioned = false

    override init() {
      super.init()
      for name in [
        NSWindow.willEnterFullScreenNotification, NSWindow.didEnterFullScreenNotification,
      ] {
        NotificationCenter.default.addObserver(
          self, selector: #selector(record(_:)), name: name, object: nil)
      }
    }

    @objc private func record(_ event: Notification) { transitioned = true }

    func check(_ window: NSWindow, _ frame: NSRect) throws {
      guard !transitioned, window.frame == frame, !window.isVisible,
        NSApp.windows.allSatisfy({ !$0.isVisible && !$0.styleMask.contains(.fullScreen) })
      else {
        throw Failure("Hidden window changed frame, became visible or entered a native Space.")
      }
    }
  }

  private struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
  }
}
