// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Observation

struct InspectorCoverageRow: Identifiable {
  struct Span: Decodable {
    let startOffset: Int
    let endOffset: Int
    let used: Bool
    enum CodingKeys: CodingKey { case startOffset, endOffset, used, count }

    init(from decoder: Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      startOffset = try values.decode(Int.self, forKey: .startOffset)
      endOffset = try values.decode(Int.self, forKey: .endOffset)
      used =
        try values.decodeIfPresent(Bool.self, forKey: .used)
        ?? (values.decode(Int.self, forKey: .count) > 0)
      guard startOffset >= 0, endOffset > startOffset, endOffset <= Int(Int32.max) else {
        throw CocoaError(.coderInvalidValue)
      }
    }
  }

  let id: String
  let name: String
  let total: Int
  let unused: Int
  let estimated: Bool
  var percent: Int { total == 0 ? 0 : Int((100 * Double(unused) / Double(total)).rounded()) }

  // CDP offsets are UTF-16 positions. CSS reports matching rules, while a more
  // specific V8 block overrides the execution count of its enclosing function.
  init?(id: String, name: String, spans: [Span], text: String?, css: Bool) {
    let sorted = spans.sorted {
      $0.startOffset == $1.startOffset
        ? $0.endOffset > $1.endOffset : $0.startOffset < $1.startOffset
    }
    guard let end = spans.map(\.endOffset).max() else { return nil }
    let source = text?.utf16
    guard !css || source != nil, end <= (source?.count ?? end) else { return nil }
    var used = 0
    var cursor = 0
    var index = source?.startIndex
    var stack: [Span] = []
    func advance(_ offset: Int) {
      guard offset > cursor else { return }
      let length = offset - cursor
      let active = stack.last?.used == true
      if let source, let start = index {
        let next = source.index(start, offsetBy: length)
        if active { used += String(decoding: source[start..<next], as: UTF16.self).utf8.count }
        index = next
      } else if active {
        used += length
      }
      cursor = offset
    }
    for span in sorted where !css || span.used {
      while let outer = stack.last, outer.endOffset <= span.startOffset {
        advance(outer.endOffset)
        stack.removeLast()
      }
      advance(span.startOffset)
      if let outer = stack.last, span.endOffset > outer.endOffset {
        guard css else { return nil }
        while let top = stack.last, top.endOffset < span.endOffset { stack.removeLast() }
      }
      stack.append(span)
    }
    while let last = stack.last {
      advance(last.endOffset)
      stack.removeLast()
    }
    self.id = id
    self.name = name
    estimated = text == nil
    total = text?.utf8.count ?? end
    guard used <= total else { return nil }
    unused = total - used
  }
}

@MainActor @Observable
final class InspectorCoverageModel {
  typealias Call = @MainActor (String, [String: Any]) async throws -> [String: Any]
  private weak var inspector: InspectorModel?
  private(set) var recording = false
  private(set) var busy = false
  private(set) var rows: [InspectorCoverageRow]?
  private(set) var failure: String?
  private(set) var scriptURLs: [String: String] = [:]
  @ObservationIgnored private var epoch = 0
  @ObservationIgnored private var css = false
  @ObservationIgnored private var js = false
  @ObservationIgnored private let inspect: Call
  @ObservationIgnored private let develop: Call

  init(inspector: InspectorModel?, inspect: Call? = nil, develop: Call? = nil) {
    self.inspector = inspector
    self.inspect =
      inspect ?? { [weak inspector] method, params in
        guard let inspector else { throw CancellationError() }
        return try await inspector.call(method, params: params)
      }
    self.develop =
      develop ?? { [weak inspector] method, params in
        guard let inspector, !inspector.isPrivate, let engine = inspector.engine else {
          throw InspectorFailure.targetUnavailable
        }
        return try await engine.developerModel(for: inspector.target).call(method, params: params)
      }
  }

  func reset() {
    epoch += 1
    rows = nil
    scriptURLs = [:]
    failure = nil
    recording = false
    guard !busy, css || js else { return }
    busy = true
    Task {
      await stopTracking()
      busy = false
    }
  }

  private func stopTracking() async {
    if js { _ = try? await develop("Profiler.stopPreciseCoverage", [:]) }
    if css { _ = try? await inspect("CSS.stopRuleUsageTracking", [:]) }
    js = false
    css = false
  }

  func toggle() async {
    guard let inspector, inspector.isOpen, !busy else { return }
    busy = true
    defer { busy = false }
    let token = epoch
    failure = nil
    do {
      if !recording {
        rows = nil
        scriptURLs = [:]
        _ = try await inspect("CSS.enable", [:])
        guard epoch == token else { return }
        css = true
        _ = try await inspect("CSS.startRuleUsageTracking", [:])
        if !inspector.isPrivate, epoch == token {
          _ = try await develop("Profiler.enable", [:])
          guard epoch == token else { throw CancellationError() }
          js = true
          _ = try await develop(
            "Profiler.startPreciseCoverage", ["callCount": true, "detailed": true])
        }
        guard epoch == token else { throw CancellationError() }
        recording = true
      } else {
        recording = false
        var scripts: [Script] = []
        if js {
          let reply = try await develop("Profiler.takePreciseCoverage", [:])
          _ = try await develop("Profiler.stopPreciseCoverage", [:])
          js = false
          scripts = try decode(reply["result"])
        }
        let reply = try await inspect("CSS.stopRuleUsageTracking", [:])
        css = false
        let rules: [Rule] = try decode(reply["ruleUsage"])
        guard epoch == token else { return }
        await report(rules, scripts, token: token)
      }
    } catch {
      await stopTracking()
      if token == epoch {
        failure = InspectorDetailsL10n.string("Could not record coverage. Try again.")
      }
    }
  }

  private struct Script: Decodable {
    let scriptId: String
    let url: String
    let functions: [Function]
    struct Function: Decodable { let ranges: [InspectorCoverageRow.Span] }
  }

  private struct Rule: Decodable {
    let styleSheetId: String
    let span: InspectorCoverageRow.Span
    enum CodingKeys: CodingKey { case styleSheetId }
    init(from decoder: Decoder) throws {
      styleSheetId = try decoder.container(keyedBy: CodingKeys.self).decode(
        String.self, forKey: .styleSheetId)
      span = try .init(from: decoder)
    }
  }

  private func decode<T: Decodable>(_ value: Any?) throws -> [T] {
    guard let list = value as? [[String: Any]], list.count <= 100_000 else {
      throw CocoaError(.coderInvalidValue)
    }
    let data = try JSONSerialization.data(withJSONObject: list)
    guard data.count <= 16_777_216 else { throw CocoaError(.coderInvalidValue) }
    return try JSONDecoder().decode([T].self, from: data)
  }

  private func report(_ rules: [Rule], _ scripts: [Script], token: Int) async {
    let sheets = Dictionary(grouping: rules, by: \.styleSheetId)
    var result: [InspectorCoverageRow] = []
    for key in sheets.keys.sorted().prefix(64) where key.utf8.count <= 512 {
      guard epoch == token else { return }
      let reply = try? await inspect("CSS.getStyleSheetText", ["styleSheetId": key])
      if let text = reply?["text"] as? String, text.utf8.count <= 8_388_608,
        let row = InspectorCoverageRow(
          id: "css-\(key)", name: "CSS \(key)",
          spans: sheets[key, default: []].map(\.span), text: text, css: true)
      {
        result.append(row)
      }
    }
    var urls: [String: String] = [:]
    var resources: [String: String] = [:]
    if !scripts.isEmpty, epoch == token,
      let tree = try? await inspect("Page.getResourceTree", [:])["frameTree"] as? [String: Any],
      let frame = (tree["frame"] as? [String: Any])?["id"] as? String
    {
      for resource in tree["resources"] as? [[String: Any]] ?? []
      where resource["type"] as? String == "Script" {
        if let url = resource["url"] as? String { resources[url] = frame }
      }
    }
    for script in scripts.prefix(128)
    where script.url.utf8.count <= 16384 && script.scriptId.count <= 128 {
      guard epoch == token else { return }
      let key = script.scriptId
      guard urls[key] == nil else { continue }
      urls[key] = script.url
      let spans = script.functions.flatMap(\.ranges)
      var text: String?
      if let frame = resources[script.url],
        let reply = try? await inspect(
          "Page.getResourceContent", ["frameId": frame, "url": script.url]),
        reply["base64Encoded"] as? Bool == false, let body = reply["content"] as? String,
        body.utf8.count <= 8_388_608, body.utf16.count == spans.map(\.endOffset).max()
      {
        text = body
      }
      let name = script.url.isEmpty ? "JS #\(key)" : InspectorAIFormatter.url(script.url)
      if let row = InspectorCoverageRow(
        id: "js-\(key)", name: name, spans: spans, text: text, css: false)
      {
        result.append(row)
      }
    }
    guard epoch == token else { return }
    scriptURLs = urls
    rows = result.sorted { $0.unused > $1.unused }
    if result.count < sheets.count + scripts.count {
      failure = InspectorDetailsL10n.string("Some resources could not be measured.")
    }
  }
}
