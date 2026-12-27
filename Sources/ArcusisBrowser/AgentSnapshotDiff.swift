// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// One baseline per tab. Keep only the lines, never the accessibility trees or DOM handles.
  struct AgentSnapshotDiff: Sendable {
    struct Scope: Equatable, Sendable {
      let document: String
      let url: String?
      let root: Int?
      let isShort: Bool
      let maxDepth: Int?

      @MainActor
      init(_ request: AgentRequest, ref: Int?, page: AgentPageInput, facts: JSONValue) async throws
      {
        document = facts["document"]?.stringValue ?? ""
        url = facts["url"]?.stringValue
        isShort = request.isSet("interactive")
        maxDepth = request.number("maxDepth")
        if let selector = request.text("selector") {
          guard let session = AgentPageSession.current, session.target == page.target else {
            throw AgentError.tabIsGone
          }
          root = try await session.firstMatch(selector)
        } else {
          root = ref
        }
      }
    }

    private let scope: Scope
    private let lines: [String]

    /// Swift 6.2 always runs this on the concurrent executor, even when called by AgentPages.
    @concurrent
    static func render(
      trees: [Int: AgentScreenReaderTree], names: AgentElementNames, scope: Scope,
      previous: Self?
    ) async throws -> (snapshot: Self, names: AgentElementNames, text: String, isDiff: Bool) {
      dispatchPrecondition(condition: .notOnQueue(.main))
      try Task.checkCancellation()
      var outline = AgentOutline(
        trees: trees, isShort: scope.isShort, names: names, maxDepth: scope.maxDepth)
      guard outline.write(root: scope.root) else {
        throw AgentError(.elementNotFound, "The element is absent from the accessibility tree.")
      }
      try Task.checkCancellation()
      let current = Self(scope: scope, lines: outline.lines)
      if let previous, !scope.document.isEmpty, previous.scope == scope,
        let delta = current.delta(from: previous.lines)
      {
        return (current, outline.names, delta, true)
      }
      return (current, outline.names, outline.lines.joined(separator: "\n"), false)
    }

    /// One-based line numbers apply in order. A replacement only needs the new line.
    /// Anchor on unchanged lines in order, bounding work even if the entire page changed.
    private func delta(from old: [String]) -> String? {
      if old == lines { return "unchanged" }
      var positions: [String: Int] = [:]
      for index in old.indices.reversed() { positions[old[index]] = index }
      var edits: [String] = []
      var before = 0
      var after = 0
      for index in 0...lines.count {
        let anchor: Int
        if index == lines.count {
          anchor = old.count
        } else if before < old.count, old[before] == lines[index] {
          anchor = before
        } else if let match = positions[lines[index]], match >= before {
          anchor = match
        } else {
          continue
        }
        while before < anchor || after < index {
          guard edits.count < max(lines.count, old.count) / 2 else { return nil }
          if after == index {
            edits.append("- \(after + 1) \(old[before])")
          } else {
            let marker = before < anchor ? "~" : "+"
            edits.append("\(marker) \(after + 1) \(lines[after])")
            after += 1
          }
          if before < anchor { before += 1 }
        }
        before = anchor + 1
        after = index + 1
      }
      let text = edits.joined(separator: "\n")
      let fullSize = lines.reduce(0) { $0 + $1.utf8.count + 1 }
      return text.utf8.count + 1 < fullSize ? text : nil
    }
  }

  extension AgentPageSession {
    /// Resolve the selector and release its handle on the same Inspector connection.
    fileprivate func firstMatch(_ selector: String) async throws -> Int {
      let group = UUID().uuidString
      defer {
        runtime.inspectorCall(
          "Runtime.releaseObjectGroup", params: ["objectGroup": group], tabID: target.tabID,
          profileID: target.profileID, windowID: target.windowID
        ) { _, _ in }
      }
      let expression = "document.querySelector(\(AgentPageScript.quoted(selector)))"
      let (invalid, object) = try await inspect(
        "Runtime.evaluate", ["expression": expression, "objectGroup": group]
      ) { reply in
        (
          reply["exceptionDetails"] != nil,
          (reply["result"] as? [String: Any])?["objectId"] as? String
        )
      }
      if invalid { throw AgentError(.invalidArgument, "Invalid CSS selector.") }
      guard let object else {
        throw AgentError(.elementNotFound, "No element matches the selector.")
      }
      let element = try await inspect("DOM.describeNode", ["objectId": object]) {
        ($0["node"] as? [String: Any])?["backendNodeId"] as? Int
      }
      guard let element else { throw AgentError(.elementNotFound, "The element is gone.") }
      return element
    }
  }
#endif
