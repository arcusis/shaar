// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import ChromiumBridgeVerification
import Foundation
import QuartzCore

@testable import ArcusisBrowser

/// One page the payment probe opens, arms with its script, clicks and reads back.
struct PaymentProbeCase: Decodable {
  let name: String
  let url: String
  /// Installs `window.__payRead()` and a `#parity-action` button whose click starts the flow.
  let script: String
  let click: Bool
  /// Remote pages refuse the trusted probe click, so they use a script click without activation.
  let synthetic: Bool?
  /// Shows the window as an invisible rendering surface, as a user would see the page.
  let renderSurface: Bool?
  /// On a rendering surface: lets the sheet attach invisibly, waits this long after it attaches,
  /// and captures the page with the sheet over it off screen.
  let captureAfterSeconds: Double?
  let settleSeconds: Double
  let waitSeconds: Double
}

/// Hidden check of web payment entry points: `PaymentRequest`, Google Pay and the Apple Pay
/// JS SDK. Each case runs in a new tab of one window; the page script reports what the page
/// saw, and the probe adds the windows the engine asked for or tried to bring on screen.
@MainActor
final class PaymentProbe {
  private let runtime: ARCShaarRuntime
  private let host: NativeBrowserHost
  private let store: BrowserStore
  private let cases: [PaymentProbeCase]
  private let output: URL
  private let dataRoot: URL
  private var windowRequests: [[String: Any]] = []
  private var results: [[String: Any]] = []
  private var reported = false
  private var succeeded = false

  private init(arguments: [String]) throws {
    func value(after flag: String) throws -> String {
      guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1)
      else { throw PaymentProbeFailure("Missing \(flag).") }
      return arguments[index + 1]
    }
    let framework = URL(filePath: try value(after: "--probe-framework"))
    guard let executable = Bundle.main.executableURL,
      ShaarFirstTabProbe.isBundledFramework(framework, for: executable)
    else {
      throw PaymentProbeFailure(
        "The payment probe requires Shaar Verification.app and its bundled Chromium framework.")
    }
    let data = try Data(contentsOf: URL(filePath: try value(after: "--probe-cases")))
    cases = try JSONDecoder().decode([PaymentProbeCase].self, from: data)
    let allowRemote = arguments.contains("--probe-allow-remote")
    guard !cases.isEmpty,
      cases.allSatisfy({ Self.acceptsURL($0.url, allowRemote: allowRemote) })
    else { throw PaymentProbeFailure("The payment probe accepts loopback pages only.") }
    output = URL(filePath: try value(after: "--probe-output"))
    dataRoot = URL(filePath: try value(after: "--probe-data-dir"), directoryHint: .isDirectory)
    runtime = try ARCShaarRuntime(frameworkURL: framework)
    let workspace = try BrowserWorkspaceStore()
    guard let window = workspace.workspace.windows.first,
      let store = workspace.stores[window.id]
    else { throw PaymentProbeFailure("The fresh workspace has no browser window.") }
    self.store = store
    host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
      presentation: .hiddenProbe)
  }

  static func run(arguments: [String]) -> Int32 {
    do {
      return try PaymentProbe(arguments: arguments).run()
    } catch {
      FileHandle.standardError.write(Data("Payment probe: \(error.localizedDescription)\n".utf8))
      return 1
    }
  }

  /// Loopback pages always; https pages only for a local exploration run that asks for them.
  static func acceptsURL(_ text: String, allowRemote: Bool) -> Bool {
    guard let url = URL(string: text), url.user == nil, url.password == nil else { return false }
    if url.scheme == "http" && url.host == "127.0.0.1" { return true }
    return allowRemote && url.scheme == "https"
  }

  private func run() -> Int32 {
    runtime.onReady = { [weak self] in
      guard let self else { return }
      NSApp.setActivationPolicy(.prohibited)
      SurfaceGuard.install()
      SurfaceGuard.startWatchdog()
      do {
        try self.host.restore()
        self.observeWindowRequests()
        Task { await self.exercise() }
      } catch {
        self.finish(error: "Browser host restore failed: \(error)")
      }
    }
    let budget = cases.reduce(30) { $0 + $1.settleSeconds + $1.waitSeconds + 45 }
    DispatchQueue.main.asyncAfter(deadline: .now() + budget) { [weak self] in
      self?.finish(error: "Timed out.")
    }
    let code = runtime.run(withDataDirectory: dataRoot.appending(path: "Chromium"), testing: true)
    host.detach()
    return succeeded && code == 0 ? 0 : 1
  }

  private func observeWindowRequests() {
    let request = host.events.onWindowRequest
    host.events.onWindowRequest = { [weak self] profile, type, userGesture, bounds in
      let result = request?(profile, type, userGesture, bounds)
      self?.windowRequests.append([
        "type": type, "userGesture": userGesture, "accepted": result != nil,
      ])
      return result
    }
  }

  private func exercise() async {
    for item in cases {
      guard !reported else { return }
      results.append(await exercise(item))
    }
    finish(error: nil)
  }

  private func exercise(_ item: PaymentProbeCase) async -> [String: Any] {
    var report: [String: Any] = ["name": item.name, "url": item.url]
    guard let url = URL(string: item.url),
      let context = host.contexts.values.first(where: { $0.store === store })
    else { return report }
    let before = Set(host.contexts.keys)
    let requestsBefore = windowRequests.count
    store.perform(.open(url))
    guard let tab = await loadedTab(in: context, host: url.host) else {
      report["error"] = "Page did not load"
      return report
    }
    let surface = item.renderSurface == true ? context.window : nil
    if let surface { showInvisibly(surface, tab: tab) }
    defer { if let surface { hide(surface) } }
    try? await Task.sleep(for: .seconds(item.settleSeconds))
    report["windowVisible"] = context.window.isVisible
    report["armed"] = await evaluate(tab, item.script) ?? NSNull()
    report["ready"] = await waitUntilReady(tab)
    let surfacesBefore = SurfaceGuard.count
    if item.click {
      let capture = item.captureAfterSeconds.flatMap { delay in surface.map { ($0, delay) } }
      if capture != nil { SurfaceGuard.setAcceptsInvisibleChildren(true) }
      defer { SurfaceGuard.setAcceptsInvisibleChildren(false) }
      report["clicked"] = await click(tab, synthetic: item.synthetic == true)
      if let (window, delay) = capture {
        report["capture"] = await captureSheet(over: window, after: delay, name: item.name)
      }
      try? await Task.sleep(for: .seconds(item.waitSeconds))
    }
    report["page"] = await evaluate(tab, "window.__payRead ? window.__payRead() : null") ?? NSNull()
    report["surfaces"] = SurfaceGuard.names(after: surfacesBefore)
    report["windowRequests"] = Array(windowRequests[requestsBefore...])
    report["newWindows"] = await newWindows(excluding: before)
    report["rendererFailures"] = store.rendererFailures.count
    report["nativeWindows"] = NSApp.windows.map {
      ["class": String(describing: type(of: $0)), "visible": $0.isVisible, "key": $0.isKeyWindow]
    }
    return report
  }

  private func showInvisibly(_ window: NSWindow, tab: UUID) {
    runtime.focusTabID(tab.uuidString)
    SurfaceGuard.allowInvisibleRendering(in: window)
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.orderFront(nil)
  }

  /// Waits for the sheet to attach to the surface, lets it paint, and writes
  /// `<case>-sheet.png` next to the report.
  private func captureSheet(over surface: NSWindow, after delay: Double, name: String) async
    -> [String: Any]
  {
    for _ in 0..<50 where (surface.childWindows ?? []).isEmpty {
      try? await Task.sleep(for: .milliseconds(100))
    }
    guard let sheet = surface.childWindows?.first else { return ["error": "No sheet attached"] }
    try? await Task.sleep(for: .seconds(delay))
    let frame = sheet.frame.offsetBy(dx: -surface.frame.minX, dy: -surface.frame.minY)
    let image: CGImage
    do {
      image = try OffscreenWindowCapture.image(of: surface)
    } catch {
      return ["error": "Capture failed: \(error.localizedDescription)"]
    }
    guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else { return ["error": "PNG encode failed"] }
    let safeName = String(name.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
    let file = output.deletingLastPathComponent().appending(path: "\(safeName)-sheet.png")
    do {
      try png.write(to: file, options: .atomic)
    } catch {
      return ["error": "PNG write failed"]
    }
    return [
      "file": file.path, "width": image.width, "height": image.height,
      "sheetClass": String(describing: type(of: sheet)),
      "sheetFrame": [frame.minX, frame.minY, frame.width, frame.height],
      "surfaceSize": [surface.frame.width, surface.frame.height],
    ]
  }

  private func hide(_ window: NSWindow) {
    window.orderOut(nil)
    SurfaceGuard.disallowInvisibleRendering(in: window)
  }

  private func loadedTab(in context: NativeBrowserContext, host expected: String?) async -> UUID? {
    for _ in 0..<300 {
      if let tab = store.session.selectedSpace.selectedTab, tab.url.host == expected,
        context.engine.pages[tab.id]?.loading == false
      {
        return tab.id
      }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return nil
  }

  private func waitUntilReady(_ tab: UUID) async -> Bool {
    for _ in 0..<150 {
      let state = await evaluate(
        tab, "window.__payRead ? window.__payRead().ready === true : false")
      if state as? Bool == true { return true }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return false
  }

  private func newWindows(excluding prior: Set<UUID>) async -> [[String: Any]] {
    var windows: [[String: Any]] = []
    for context in host.contexts.values where !prior.contains(context.id) {
      var entry: [String: Any] = [
        "tabs": context.store.session.selectedSpace.tabs.map(\.url.absoluteString)
      ]
      if let tab = context.store.session.selectedSpace.selectedTabID {
        entry["document"] =
          await evaluate(
            tab,
            "({href:location.href,title:document.title,hasOpener:!!window.opener,"
              + "text:(document.body&&document.body.innerText||'').slice(0,400)})") ?? NSNull()
      }
      windows.append(entry)
    }
    return windows
  }

  private func click(_ tab: UUID, synthetic: Bool) async -> Any {
    if synthetic {
      return await evaluate(
        tab, "(document.getElementById('parity-action').click(), 'synthetic')") ?? NSNull()
    }
    return await withCheckedContinuation { continuation in
      runtime.submitTrustedProbeClick(inTabID: tab.uuidString, elementID: "parity-action") {
        continuation.resume(returning: $0)
      }
    }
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

  private func finish(error: String?) {
    guard !reported else { return }
    reported = true
    succeeded = error == nil
    SurfaceGuard.stopWatchdog()
    var report: [String: Any] = [
      "cases": results, "allWindowsHidden": NSApp.windows.allSatisfy { !$0.isVisible },
    ]
    if let error { report["error"] = error }
    if let data = try? JSONSerialization.data(
      withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
    {
      try? data.write(to: output, options: .atomic)
    }
    host.events.quit()
  }
}

/// One image of a window with its child windows drawn over it. They are moved off every display
/// first, made opaque only while off screen, and restored before this returns, so nothing is
/// drawn on a screen. The window server only images an off-screen window one at a time, so each
/// window is taken alone and the children are composited at their offsets.
@MainActor enum OffscreenWindowCapture {
  private typealias CreateImage =
    @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
  /// kCGWindowListOptionIncludingWindow.
  private static let includingWindow: UInt32 = 8

  static func image(of window: NSWindow) throws -> CGImage {
    // Not in the macOS 15 SDK, still in CoreGraphics, and allowed for the caller's own windows.
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage")
    else { throw PaymentProbeFailure("CGWindowListCreateImage is unavailable") }
    let create = unsafeBitCast(symbol, to: CreateImage.self)
    let windows = [window] + (window.childWindows ?? [])
    let origin = window.frame.origin
    let alphas = windows.map(\.alphaValue)
    SurfaceGuard.withUnconstrainedSurface { window.setFrameOrigin(farOrigin(for: window.frame)) }
    defer {
      for (item, alpha) in zip(windows, alphas) { item.alphaValue = alpha }
      CATransaction.flush()
      window.setFrameOrigin(origin)
    }
    let screens = NSScreen.screens.map(\.frame)
    guard windows.allSatisfy({ item in !screens.contains { $0.intersects(item.frame) } }) else {
      throw PaymentProbeFailure("A window stayed on a display: \(windows.map(\.frame))")
    }
    for item in windows { item.alphaValue = 1 }
    CATransaction.flush()
    let images = windows.map {
      // kCGWindowImageBoundsIgnoreFraming: no shadow, so the image matches the frame.
      create(.null, includingWindow, CGWindowID($0.windowNumber), 1)?.takeRetainedValue()
    }
    guard let base = images.first ?? nil else {
      throw PaymentProbeFailure("The window server returned no image of the page window")
    }
    let layers = zip(windows.dropFirst(), images.dropFirst()).compactMap { item, image in
      image.map { (item.frame.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY), $0) }
    }
    guard let image = composite(base, size: window.frame.size, layers: layers) else {
      throw PaymentProbeFailure("Compositing failed")
    }
    return image
  }

  /// Draws each layer over `base` at its frame, given in points from the base's lower left.
  static func composite(_ base: CGImage, size: NSSize, layers: [(NSRect, CGImage)]) -> CGImage? {
    guard size.width > 0,
      let context = CGContext(
        data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    let scale = CGFloat(base.width) / size.width
    context.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
    for (frame, image) in layers {
      context.draw(
        image,
        in: CGRect(
          x: frame.minX * scale, y: frame.minY * scale, width: frame.width * scale,
          height: frame.height * scale))
    }
    return context.makeImage()
  }

  /// Below and left of every display, with room for child windows that extend past `frame`.
  static func farOrigin(for frame: NSRect) -> NSPoint {
    let displays = NSScreen.screens.map(\.frame).reduce(NSRect.zero) { $0.union($1) }
    return NSPoint(
      x: displays.minX - frame.width - 4000, y: displays.minY - frame.height - 4000)
  }
}

private struct PaymentProbeFailure: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}
