// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import InspectorScripts
import Observation

@MainActor @Observable
final class InspectorAuditModel {
  enum Scope: String, CaseIterable {
    case page
    case selected
  }

  struct Finding: Decodable, Identifiable {
    let id: String
    let ruleID: String
    let impact: String
    let title: String
    let help: String
    let helpURL: String
    let target: String
    let summary: String

    enum CodingKeys: String, CodingKey {
      case id, impact, title, help, target, summary
      case ruleID = "ruleId"
      case helpURL = "helpUrl"
    }

    var valid: Bool {
      !id.isEmpty && id.count <= 256 && ruleID.count <= 128 && impact.count <= 32
        && title.count <= 256 && help.count <= 512 && helpURL.count <= 2048
        && target.count <= 2048 && summary.count <= 2048
    }
  }

  struct Report: Decodable {
    let scope: String
    let violations: Int
    let incomplete: Int
    let findings: [Finding]
    let truncated: Bool

    var valid: Bool {
      ["page", "selected"].contains(scope) && (0...1000).contains(violations)
        && (0...1000).contains(incomplete) && findings.count <= 300
        && findings.allSatisfy(\.valid)
    }
  }

  static let axeVersion = "4.14.0"
  @ObservationIgnored weak var inspector: InspectorModel?
  private(set) var scope = Scope.page
  private(set) var report: Report?
  private(set) var failure: String?
  private(set) var busy = false
  @ObservationIgnored private var operation: Task<Void, Never>?
  @ObservationIgnored private(set) var operationID: UUID?
  @ObservationIgnored private var selectionTask: Task<Void, Never>?
  @ObservationIgnored private var selectionRequestID = UUID()

  init(inspector: InspectorModel?) { self.inspector = inspector }

  /// Only regular web tabs have an automation channel. Private and local
  /// documents use the Inspector's per-element AX lookup instead.
  func fullFocusTree() async throws -> Set<Int>? {
    guard let inspector, inspector.isOpen else { throw CancellationError() }
    let target = inspector.target
    guard !inspector.isPrivate, ["http", "https"].contains(target.url.scheme?.lowercased() ?? "")
    else { return nil }
    guard let engine = inspector.engine else { throw InspectorFailure.targetUnavailable }
    let generation = inspector.documentGeneration
    func automation(_ method: String) async throws -> [String: Any] {
      let reply = try await engine.runtime.automationCall(
        method, params: [:], tabID: target.tabID.uuidString,
        profileID: target.profileID.uuidString, windowID: engine.windowID)
      guard inspector.isOpen, inspector.documentGeneration == generation, !Task.isCancelled
      else { throw CancellationError() }
      return reply
    }
    _ = try await automation("Accessibility.enable")
    let reply = try await automation("Accessibility.getFullAXTree")
    guard let nodes = reply["nodes"] as? [[String: Any]] else {
      throw CocoaError(.coderInvalidValue)
    }
    return Set(
      nodes.compactMap { node in
        InspectorOverlayModel.warning(node) ? node["backendDOMNodeId"] as? Int : nil
      })
  }

  func setScope(_ value: Scope) {
    guard !busy else { return }
    scope = value
    report = nil
    failure = nil
  }

  func run() {
    guard !busy, let inspector, inspector.isOpen else { return }
    guard scope != .selected || inspector.selection?.locked == true else {
      failure = InspectorDetailsL10n.string("Lock an element before auditing this selection.")
      return
    }
    let generation = inspector.documentGeneration
    let selectionID = scope == .selected ? inspector.selection?.id : nil
    let requestedScope = scope
    let requestID = UUID()
    busy = true
    failure = nil
    self.operationID = requestID
    operation = Task { [weak self] in
      await self?.perform(
        requestedScope, generation: generation, selectionID: selectionID, requestID: requestID)
    }
  }

  func cancel() {
    operationID = nil
    operation?.cancel()
    operation = nil
    operationID = nil
    selectionRequestID = UUID()
    selectionTask?.cancel()
    selectionTask = nil
    busy = false
    report = nil
    failure = nil
  }

  func selectionChanged() {
    if report?.scope == Scope.selected.rawValue { report = nil }
  }

  func reset() { cancel() }

  func receive(_ report: Report, generation: Int, selectionID: Int?) throws {
    guard let inspector, inspector.isOpen, inspector.documentGeneration == generation,
      selectionID == nil || inspector.selection?.id == selectionID, report.valid
    else { throw CancellationError() }
    self.report = report
    failure = nil
  }

  func select(_ finding: Finding) {
    guard !finding.target.isEmpty, let inspector, inspector.isOpen else { return }
    let generation = inspector.documentGeneration
    let selector = JavaScriptLiteral.string(finding.target)
    let expression = """
      (()=>{try{const node=document.querySelector(\(selector));return node?globalThis.__shaarInspectorV2?.select(node)===true:false;}catch{return false;}})()
      """
    let selectedReport = report?.scope == Scope.selected.rawValue
    operation?.cancel()
    operation = nil
    operationID = nil
    busy = false
    selectionTask?.cancel()
    let requestID = UUID()
    selectionRequestID = requestID
    selectionTask = Task { [weak self, weak inspector] in
      await self?.selectTarget(
        expression, generation: generation, selectedReport: selectedReport, inspector: inspector,
        requestID: requestID)
    }
  }

  private func perform(
    _ scope: Scope, generation: Int, selectionID: Int?, requestID: UUID
  ) async {
    guard operationID == requestID else { return }
    defer { finishOperation(requestID) }
    guard let inspector else { return }
    do {
      let source = try Self.resourceText("axe.min", extension: "js")
      let runner = try Self.resourceText("runner", extension: "js")
      let result = try await inspector.evaluate(
        Self.expression(source: source, runner: runner, scope: scope))
      guard !Task.isCancelled else { throw CancellationError() }
      let data = try JSONSerialization.data(withJSONObject: result ?? NSNull())
      let next = try JSONDecoder().decode(Report.self, from: data)
      guard next.valid, next.scope == scope.rawValue else {
        throw InspectorFailure(
          InspectorDetailsL10n.string("Audit results exceeded supported limits."))
      }
      try receive(next, generation: generation, selectionID: selectionID)
    } catch is CancellationError {
      return
    } catch {
      guard operationID == requestID, !Task.isCancelled,
        inspector.documentGeneration == generation
      else { return }
      failure = Self.failureMessage(for: error)
    }
  }

  func finishOperation(_ operationID: UUID) {
    guard self.operationID == operationID else { return }
    busy = false
    operation = nil
    self.operationID = nil
  }

  static func failureMessage(for error: Error) -> String {
    if error is InspectorFailure || error is DeveloperModeFailure {
      return InspectorL10n.display(error.localizedDescription)
    }
    return InspectorL10n.string("Could not complete the page audit. Try again.")
  }

  private func selectTarget(
    _ expression: String, generation: Int, selectedReport: Bool, inspector: InspectorModel?,
    requestID: UUID
  ) async {
    defer {
      if selectionRequestID == requestID { selectionTask = nil }
    }
    guard let inspector else { return }
    do {
      let selected = try await inspector.evaluate(expression) as? Bool ?? false
      guard !Task.isCancelled, selectionRequestID == requestID, selected, inspector.isOpen,
        inspector.documentGeneration == generation
      else { return }
      if selectedReport { report = nil }
      failure = nil
      await inspector.refresh()
    } catch { return }
  }

  static func resourceText(
    _ name: String,
    extension fileExtension: String,
    host: Bundle = .main,
    fallback: (() -> Bundle)? = nil
  ) throws -> String {
    let bundle = PackagedResourceBundle.resolve(
      named: "ArcusisBrowser_ArcusisBrowser", in: host, fallback: fallback ?? { .module })
    guard
      let bundle,
      let url = bundle.url(
        forResource: name, withExtension: fileExtension, subdirectory: "InspectorAudit"),
      let value = try? String(contentsOf: url, encoding: .utf8), !value.isEmpty
    else {
      throw InspectorFailure(
        InspectorDetailsL10n.string("The accessibility audit is unavailable."))
    }
    return value
  }

  private static func expression(source: String, runner: String, scope: Scope) -> String {
    "\(runner)(\(JavaScriptLiteral.string(source)), \(JavaScriptLiteral.string(scope.rawValue)))"
  }

}
