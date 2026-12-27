// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ImageIO
import Observation

@MainActor @Observable
final class EventScrubberModel {
  enum Lane: String, CaseIterable {
    case interactions = "Interactions"
    case network = "Network"
    case console = "Console and exceptions"
    case rendering = "Long tasks and layout shifts"
  }

  enum Kind: String, Decodable, CaseIterable {
    case click, keydown, submit, networkStart, networkEnd, networkError
    case console, exception, longTask, cls, slowInteraction

    var lane: Lane {
      switch self {
      case .click, .keydown, .submit: .interactions
      case .networkStart, .networkEnd, .networkError: .network
      case .console, .exception: .console
      case .longTask, .cls, .slowInteraction: .rendering
      }
    }
  }

  /// An allowlist at the decoding boundary. No strings from key events, console payloads,
  /// request URLs or page content can flow through the timeline to the clipboard.
  struct Event: Decodable, Equatable {
    let kind: Kind
    let time: Double
    let value: Double
    let request: Int

    init(_ kind: Kind, at time: Double, value: Double = 0, request: Int = 0) {
      self.kind = kind
      self.time = time
      self.value = value
      self.request = request
    }

    var detail: String {
      switch kind {
      case .networkStart, .networkEnd, .networkError:
        let status = (100...599).contains(value) ? " HTTP \(Int(value))" : ""
        return (request > 0 ? " #\(request)" : "") + status
      case .longTask, .slowInteraction: return String(format: " %.0f ms", value)
      case .cls: return String(format: " %.3f", value)
      default: return ""
      }
    }
  }

  struct Frame {
    let time: Double
    let image: CGImage
    var bytes: Int { image.bytesPerRow * image.height }
  }

  struct Sample: Decodable {
    let early: Bool
    let now: Double
    let events: [Event]
    let warnings: [String]
    let width, height, dpr, x, y: Double

    var clip: [String: Double]? {
      guard (1...32768).contains(width), (1...32768).contains(height),
        (0.1...10).contains(dpr), x.isFinite, y.isFinite
      else { return nil }
      return [
        "x": x, "y": y, "width": width, "height": height,
        "scale": min(1, 64 / width, 48 / height) / dpr,
      ]
    }
  }

  // One bucket per second plus the partially expired oldest second. Resource timing can
  // deliver a start well after its end, so a plain FIFO would leave expired events behind.
  private var buckets = Array(repeating: [Event](), count: 61)
  private(set) var now: Double = 0
  private(set) var frames = [Frame]()
  private(set) var hydration = SSRHydrationDiffModel()
  private(set) var unavailable = false
  private var selection: Double?
  var tenSeconds = false
  var cursor: Double { selection ?? now }
  var window: ClosedRange<Double> {
    let duration = tenSeconds ? 10.0 : 5.0
    let end = min(now, max(now - 60 + duration, cursor + duration / 2))
    return (end - duration)...end
  }

  var events: [Event] {
    buckets.flatMap { $0 }.sorted { $0.time < $1.time }
  }

  func seek(_ time: Double) {
    guard time.isFinite else { return }
    selection = time >= now ? nil : max(now - 60, time)
  }

  func step(forward: Bool) { seek(cursor + (forward ? 1 : -1)) }

  func receive(_ sample: Sample) {
    guard sample.now.isFinite, (0...1e12).contains(sample.now) else { return }
    if sample.now < now { reset() }
    now = sample.now
    if let selection { seek(selection) }
    frames.removeAll { $0.time < now - 60 }
    for index in buckets.indices where !buckets[index].isEmpty {
      buckets[index].removeAll { $0.time < now - 60 }
    }
    for event in sample.events.suffix(512)
    where (max(0, now - 60)...now).contains(event.time)
      && (0...1e8).contains(event.value) && (0...1_000_000).contains(event.request)
    {
      let index = Int(event.time) % buckets.count
      if buckets[index].count >= 128 { buckets[index].removeFirst() }
      buckets[index].append(event)
    }
    hydration.preDocument = sample.early
    for message in sample.warnings.suffix(16) { hydration.observe(message) }
    unavailable = false
  }

  func appendFrame(_ image: CGImage) {
    let frame = Frame(time: now, image: image)
    guard image.width <= 64, image.height <= 48, frame.bytes <= 16 * 1024 else { return }
    if frames.count == 24 { frames.removeFirst() }
    frames.append(frame)
  }

  func reset() {
    now = 0
    selection = nil
    frames.removeAll()
    buckets = Array(repeating: [], count: 61)
    hydration = SSRHydrationDiffModel()
    unavailable = false
  }

  var markdown: String {
    let range = window
    let rows = events.filter { range.contains($0.time) }
    var lines = [
      "## Event slice (\(tenSeconds ? 10 : 5)s)",
      "Relative to selection. Text, keys, URLs, headers and images omitted.",
    ]
    for event in rows.prefix(100) {
      lines.append(
        String(format: "- %+.3fs ", event.time - cursor) + event.kind.rawValue + event.detail)
    }
    if rows.count > 100 { lines.append("- \(rows.count - 100) additional events omitted") }
    return lines.joined(separator: "\n")
  }

  /// Keep registration and removal bound to the original tab even if the view disappears
  /// while command 39 is in flight. DeveloperPageModel.call discards cancelled replies.
  func record(_ developer: DeveloperPageModel) async {
    guard let engine = developer.engine, developer.target.origin != nil, !developer.closed else {
      unavailable = true
      return
    }
    let target = developer.target
    let runtime = engine.runtime
    let windowID = engine.windowID
    await withHook { method, params in
      try await runtime.developerCall(
        method, params: params, tabID: target.tabID.uuidString,
        profileID: target.profileID.uuidString, windowID: windowID)
    } run: { owner in
      while !Task.isCancelled && !developer.closed && developer.target.tabID == target.tabID
        && developer.target.profileID == target.profileID
      {
        let generation = developer.documentGeneration
        do {
          guard developer.target.origin != nil else { throw InspectorFailure.targetUnavailable }
          try await poll(owner: owner, evaluate: developer.evaluate) { clip in
            let response = try await developer.call(
              "Page.captureScreenshot",
              params: [
                "format": "png", "captureBeyondViewport": false, "clip": clip,
              ])
            return response["data"] as? String
          }
        } catch {
          if generation == developer.documentGeneration && !Task.isCancelled { unavailable = true }
        }
        try? await Task.sleep(for: .milliseconds(500))
      }
    }
  }

  typealias Command = @MainActor (String, [String: Any]) async throws -> [String: Any]

  func withHook(call: Command, run: (UUID) async -> Void) async {
    let owner = UUID()
    do {
      let reply = try await call(
        "Page.addScriptToEvaluateOnNewDocument",
        ["source": HydrationCaptureScript.install(owner, preDocument: true)])
      guard let id = reply["identifier"] as? String, !id.isEmpty else {
        throw InspectorFailure.targetUnavailable
      }
      if !Task.isCancelled { await run(owner) }
      _ = try? await call("Page.removeScriptToEvaluateOnNewDocument", ["identifier": id])
      _ = try? await call("Runtime.evaluate", ["expression": HydrationCaptureScript.dispose(owner)])
    } catch {
      if !Task.isCancelled { unavailable = true }
    }
  }

  func poll(
    owner: UUID, evaluate: @MainActor (String) async throws -> Any?,
    screenshot: @MainActor ([String: Double]) async throws -> String?
  ) async throws {
    let key = HydrationCaptureScript.key(owner)
    var value = try await evaluate("\(key)?.drain()")
    if value == nil || value is NSNull {
      let install = HydrationCaptureScript.install(owner, preDocument: false)
      value = try await evaluate("(\(install)) && \(key).drain()")
    }
    try Task.checkCancellation()
    let sample = try decode(Sample.self, value)
    guard (0...1e12).contains(sample.now) else { throw InspectorFailure.targetUnavailable }
    receive(sample)
    if sample.early && !hydration.signals.isEmpty && !hydration.compared {
      let comparison = try await evaluate("\(key)?.compare()")
      try Task.checkCancellation()
      hydration.compare(try decode([SSRHydrationDiffModel.Mismatch].self, comparison))
    }
    guard now - (frames.last?.time ?? -3) >= 2.5, let clip = sample.clip,
      let encoded = try? await screenshot(clip), !Task.isCancelled,
      encoded.utf8.count <= 32768, let data = Data(base64Encoded: encoded),
      let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceThumbnailMaxPixelSize: 64,
          kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    else { return }
    appendFrame(image)
  }

  private func decode<T: Decodable>(_ type: T.Type, _ value: Any?) throws -> T {
    guard let value, JSONSerialization.isValidJSONObject(value) else {
      throw InspectorFailure.targetUnavailable
    }
    let data = try JSONSerialization.data(withJSONObject: value)
    guard data.count <= 512 * 1024 else { throw InspectorFailure.targetUnavailable }
    return try JSONDecoder().decode(type, from: data)
  }
}
