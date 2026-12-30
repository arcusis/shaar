// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import InspectorScripts
import Observation

enum InspectorOverlayTool: String, CaseIterable, Decodable {
  case overflow, distance, focus, stack, listeners, coverage

  var title: String {
    switch self {
    case .overflow: InspectorDetailsL10n.string("Horizontal overflow")
    case .distance: InspectorDetailsL10n.string("Option-hover distances")
    case .focus: InspectorDetailsL10n.string("Focus order")
    case .stack: InspectorDetailsL10n.string("Stacking contexts")
    case .listeners: InspectorDetailsL10n.string("Event listeners")
    case .coverage: InspectorDetailsL10n.string("CSS and JavaScript coverage")
    }
  }

  var symbol: String {
    switch self {
    case .overflow: "arrow.left.and.right"
    case .distance: "ruler"
    case .focus: "point.3.connected.trianglepath.dotted"
    case .stack: "square.3.layers.3d"
    case .listeners: "cursorarrow.click"
    case .coverage: "chart.bar"
    }
  }

  var requiresLock: Bool { self == .distance || self == .stack || self == .listeners }
}

@MainActor @Observable
final class InspectorOverlayModel {
  typealias Tool = InspectorOverlayTool
  struct Layer: Decodable, Equatable, Identifiable {
    let kind: Tool
    let rows: [Row]
    let limited: Bool
    var id: Tool { kind }
    struct Row: Decodable, Equatable {
      let selector: String
      let detail: String
      let trap: Bool?
    }
  }
  private weak var inspector: InspectorModel?
  private(set) var layers: [Layer] = []
  private(set) var busy = false
  private(set) var failure: String?
  private(set) var panel: Tool?
  @ObservationIgnored private var revision = 0

  init(inspector: InspectorModel?) { self.inspector = inspector }

  func reset() {
    revision += 1
    layers = []
    busy = false
    failure = nil
    panel = nil
  }

  func enabled(_ tool: Tool) -> Bool {
    tool == panel || layers.contains { $0.kind == tool }
  }

  func toggle(_ tool: Tool) async {
    guard let inspector, inspector.isOpen, !busy else { return }
    let on = !enabled(tool)
    guard !on || !tool.requiresLock || inspector.selection?.locked == true else { return }
    if tool == .listeners || tool == .coverage {
      panel = on ? tool : nil
      return
    }
    let token = revision
    busy = true
    failure = nil
    defer { if token == revision { busy = false } }
    do {
      guard try await inspector.evaluate(InspectorOverlayScript.install) as? Bool == true,
        revision == token
      else { throw CancellationError() }
      let raw = try await inspector.evaluate(
        "globalThis.__shaarVisuals.set('\(tool.rawValue)',\(on))")
      guard revision == token else { return }
      layers = try Self.decode(raw)
      if tool == .focus, on {
        let ignored = try await Self.axWarnings(inspector)
        guard token == revision else { return }
        let report = try await inspector.evaluate("globalThis.__shaarVisuals.mark(\(ignored))")
        guard token == revision else { return }
        layers = try Self.decode(report)
      }
    } catch {
      if token == revision {
        failure =
          enabled(.focus) && tool == .focus && on
          ? InspectorDetailsL10n.string("Accessibility tree unavailable. Showing DOM order only.")
          : InspectorDetailsL10n.string("Could not update overlays.")
      }
    }
  }

  func refresh() async {
    guard !busy, !layers.isEmpty, let inspector, inspector.isOpen else { return }
    let previous = layers
    let token = revision
    if let raw = try? await inspector.evaluate("globalThis.__shaarVisuals?.report()"),
      let next = try? Self.decode(raw), token == revision, !busy, previous == layers, next != layers
    {
      layers = next
    }
  }

  static func decode(_ value: Any?) throws -> [Layer] {
    guard let array = value as? [[String: Any]], array.count <= 4 else {
      throw CocoaError(.coderInvalidValue)
    }
    let data = try JSONSerialization.data(withJSONObject: array)
    let layers = try JSONDecoder().decode([Layer].self, from: data)
    guard data.count <= 524_288, Set(layers.map(\.kind)).count == layers.count,
      layers.allSatisfy({ layer in
        layer.kind != .listeners && layer.kind != .coverage && layer.rows.count <= 100
          && layer.rows.allSatisfy { $0.selector.count <= 256 && $0.detail.count <= 128 }
      })
    else { throw CocoaError(.coderInvalidValue) }
    return layers
  }

  // AX order is not sequential keyboard order. Join the sorted DOM candidates
  // with AX nodes by backend ID, without focusing or mutating any page element.
  static func axWarnings(_ inspector: InspectorModel) async throws -> [Int] {
    let generation = inspector.documentGeneration
    let full = try await inspector.details.audit.fullFocusTree()
    guard generation == inspector.documentGeneration else { throw CancellationError() }
    let group = "shaar-focus-\(UUID().uuidString)"
    let target = inspector.target
    defer { inspector.releaseGroup(group, target: target) }
    let nodes = try await inspector.call(
      "Runtime.evaluate",
      params: [
        "expression": "globalThis.__shaarVisuals.focusNodes()", "objectGroup": group,
      ])
    guard let array = (nodes["result"] as? [String: Any])?["objectId"] as? String,
      let properties = try await inspector.call(
        "Runtime.getProperties",
        params: ["objectId": array, "ownProperties": true])["result"] as? [[String: Any]]
    else { throw CocoaError(.coderInvalidValue) }
    var warnings: [Int] = []
    for property in properties.prefix(101) {
      guard let name = property["name"] as? String, let i = Int(name), (0..<100).contains(i),
        let object = (property["value"] as? [String: Any])?["objectId"] as? String
      else { continue }
      guard generation == inspector.documentGeneration, !Task.isCancelled else {
        throw CancellationError()
      }
      if let full {
        let result = try await inspector.call("DOM.describeNode", params: ["objectId": object])
        if let backend = (result["node"] as? [String: Any])?["backendNodeId"] as? Int,
          full.contains(backend)
        {
          warnings.append(i)
        }
      } else {
        let result = try await inspector.call(
          "Accessibility.getPartialAXTree",
          params: ["objectId": object, "fetchRelatives": false])
        if let node = (result["nodes"] as? [[String: Any]])?.first, Self.warning(node) {
          warnings.append(i)
        }
      }
    }
    return warnings
  }

  static func warning(_ node: [String: Any]) -> Bool {
    if node["ignored"] as? Bool == true { return true }
    return (node["properties"] as? [[String: Any]] ?? []).contains {
      $0["name"] as? String == "hidden"
        && ($0["value"] as? [String: Any])?["value"] as? Bool == true
    }
  }
}
