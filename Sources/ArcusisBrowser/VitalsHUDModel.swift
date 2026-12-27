// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Observation

struct VitalsReading {
  let metrics: PagePerformanceSnapshot
  let tasks: Int?
  let shifts: Int?
  let mutations: Int?
  let commits: Int?

  init(_ page: [String: Any] = [:]) {
    metrics = PagePerformanceSnapshot(page: page, engineMetrics: [])
    func counter(_ name: String) -> Int? {
      guard let number = page[name] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
        let count = Int(exactly: number.doubleValue), (0...Int(Int32.max)).contains(count)
      else { return nil }
      return count
    }
    tasks = counter("tasks")
    shifts = counter("shifts")
    mutations = counter("mutations")
    commits = counter("commits")
  }

  enum Metric: String, CaseIterable {
    case fps = "FPS"
    case lcp = "LCP"
    case cls = "CLS"
    case inp = "INP"
  }

  func value(_ metric: Metric) -> Double? {
    switch metric {
    case .fps: metrics.fps
    case .lcp: metrics.lcp
    case .cls: metrics.cls
    case .inp: metrics.inp
    }
  }

  func quality(_ metric: Metric) -> PerformanceQuality {
    switch metric {
    case .fps:
      guard let fps = metrics.fps else { return .unavailable }
      return fps >= 55 ? .good : fps >= 30 ? .needsImprovement : .poor
    case .lcp: return metrics.lcpQuality
    case .cls: return metrics.clsQuality
    case .inp: return metrics.inpQuality
    }
  }

  func display(_ metric: Metric) -> String {
    guard let number = value(metric) else { return "—" }
    switch metric {
    case .fps: return String(format: "%.0f", number)
    case .lcp: return String(format: "%.2fs", number / 1000)
    case .cls: return String(format: "%.3f", number)
    case .inp: return String(format: "%.0fms", number)
    }
  }

  var summary: String {
    InspectorToolsL10n.format(
      "FPS %@, LCP %@, CLS %@, INP %@",
      arguments: Metric.allCases.map { metric in
        .string(value(metric) == nil ? PerformanceQuality.unavailable.title : display(metric))
      })
  }
}

@MainActor @Observable
final class VitalsHUDModel {
  typealias Overlay = DeveloperSimulation.RenderingOverlay
  typealias Call = @MainActor (String, [String: Any]) async throws -> [String: Any]

  private let call: Call
  private(set) var reading = VitalsReading()
  private(set) var paths: [VitalsReading.Metric: VitalsSparkline] = [:]
  private(set) var overlays: Set<Overlay> = []
  private(set) var heatmap = false
  private(set) var failure: String?
  private(set) var active = false
  @ObservationIgnored private var applied: Set<Overlay> = []
  @ObservationIgnored private var identifier: String?
  @ObservationIgnored private var configured: Bool?
  @ObservationIgnored private var revision = 0
  @ObservationIgnored private var needsCleanup = false
  @ObservationIgnored private var poll: Task<Void, Never>?
  @ObservationIgnored private(set) var worker: Task<Void, Never>?

  init(call: @escaping Call) { self.call = call }

  func start() {
    guard !active else { return }
    active = true
    schedule()
  }

  func documentChanged() {
    guard active else { return }
    configured = nil
    reading = VitalsReading()
    paths = [:]
    schedule()
  }

  func set(_ overlay: Overlay, enabled: Bool) {
    guard active else { return }
    if enabled { overlays.insert(overlay) } else { overlays.remove(overlay) }
    schedule()
  }

  func setHeatmap(_ enabled: Bool) {
    guard active else { return }
    heatmap = enabled
    schedule()
  }

  func stop() {
    guard active else { return }
    active = false
    overlays = []
    heatmap = false
    failure = nil
    paths = [:]
    reading = VitalsReading()
    needsCleanup = true
    schedule()
  }

  // Never cancel an in-flight registration. Its identifier belongs to the tab session and
  // must be removed even if the document or view changed while the reply was in transit.
  private func schedule() {
    revision += 1
    poll?.cancel()
    poll = nil
    guard worker == nil else { return }
    worker = Task { [self] in
      repeat {
        if needsCleanup {
          needsCleanup = false
          await cleanup()
        }
        guard active else { break }
        let current = revision
        do {
          try await refresh(current)
          if revision == current { failure = nil }
        } catch {
          if revision == current {
            failure = InspectorToolsL10n.string("Rendering diagnostics unavailable. Retrying…")
          }
        }
        if revision == current { break }
      } while true
      worker = nil
      if active {
        poll = Task { [weak self] in
          do { try await Task.sleep(for: .seconds(1)) } catch { return }
          self?.schedule()
        }
      }
    }
  }

  private func evaluate(_ expression: String) async throws -> Any? {
    let result = try await call(
      "Runtime.evaluate",
      [
        "expression": expression, "returnByValue": true,
      ])
    guard result["exceptionDetails"] == nil else { throw InspectorFailure.targetUnavailable }
    return (result["result"] as? [String: Any])?["value"]
  }

  private func applyOverlays(_ current: Int) async throws {
    let replay = configured == nil
    if applied != overlays || (replay && !overlays.isEmpty) {
      _ = try await call("Overlay.enable", [:])
      for overlay in Overlay.allCases {
        guard revision == current else { return }
        let enabled = overlays.contains(overlay)
        guard enabled != applied.contains(overlay) || (enabled && replay) else { continue }
        _ = try await call(overlay.rawValue, overlay.parameters(enabled: enabled))
        if enabled { applied.insert(overlay) } else { applied.remove(overlay) }
      }
    }
  }

  private func refresh(_ current: Int) async throws {
    // A failed overlay command must not prevent script removal or freeze the readings.
    let overlaysReady = (try? await applyOverlays(current)) != nil
    guard revision == current else { return }
    let desired = heatmap
    if desired && identifier == nil {
      let reply = try await call(
        "Page.addScriptToEvaluateOnNewDocument",
        [
          "source": DeveloperRenderThrashScript.install(heatmap: true)
        ])
      guard let id = reply["identifier"] as? String, !id.isEmpty else {
        throw InspectorFailure.targetUnavailable
      }
      identifier = id
    } else if !desired {
      try await removeScript()
    }
    guard revision == current else { return }
    if configured != desired {
      guard
        try await evaluate(DeveloperRenderThrashScript.install(heatmap: desired)) as? Bool == true
      else { throw InspectorFailure.targetUnavailable }
      guard revision == current else {
        configured = nil
        return
      }
      configured = desired
    }
    let result = try await evaluate(DeveloperRenderThrashScript.sample)
    guard current == revision else { return }
    guard let page = result as? [String: Any] else {
      configured = nil
      throw InspectorFailure.targetUnavailable
    }
    let next = VitalsReading(page)
    if next.metrics.timeOrigin != reading.metrics.timeOrigin { paths = [:] }
    reading = next
    for metric in VitalsReading.Metric.allCases {
      paths[metric, default: VitalsSparkline()].append(next.value(metric))
    }
    if !overlaysReady { throw InspectorFailure.targetUnavailable }
  }

  private func removeScript() async throws {
    guard let identifier else { return }
    _ = try await call("Page.removeScriptToEvaluateOnNewDocument", ["identifier": identifier])
    self.identifier = nil
  }

  private func cleanup() async {
    // Overlay is shared with the grid and flex inspectors. Clear only our switches.
    // Allow one retry for a transient failure during navigation. Keep failed removals
    // tracked so a subsequent start reconciles them before enabling anything new.
    for _ in 0..<2 {
      for overlay in Overlay.allCases where applied.contains(overlay) {
        if (try? await call(overlay.rawValue, overlay.parameters(enabled: false))) != nil {
          applied.remove(overlay)
        }
      }
      try? await removeScript()
      let disposed = try? await evaluate(DeveloperRenderThrashScript.dispose) as? Bool
      if applied.isEmpty && identifier == nil && disposed == true { break }
    }
    configured = nil
  }
}
