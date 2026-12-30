// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  /// A part of the page as the engine describes it, in the answers to `DOM.getDocument` and
  /// `DOM.describeNode`.
  struct AgentPageNode: @unchecked Sendable {
    private let raw: [String: Any]

    init(_ raw: Any?) { self.raw = raw as? [String: Any] ?? [:] }

    private var number: Int? { raw["backendNodeId"] as? Int }

    /// Also what is in a shadow tree or a frame, and what a style draws before or after a text.
    private var children: [AgentPageNode] {
      let inner = (raw["contentDocument"] as? [String: Any]).map { [$0] } ?? []
      return
        (["shadowRoots", "pseudoElements", "children"].flatMap { raw[$0] as? [[String: Any]] ?? [] }
        + inner)
        .map(AgentPageNode.init)
    }

    /// From the element with this number out to this one. Empty if it is not in here.
    private func way(to number: Int) -> [AgentPageNode] {
      if self.number == number { return [self] }
      for child in children {
        let way = child.way(to: number)
        if !way.isEmpty { return way + [self] }
      }
      return []
    }

    func holds(_ number: Int) -> Bool { !way(to: number).isEmpty }

    /// The number of a text. `nil` for an element.
    var text: Int? { tag == "#text" ? number : nil }

    private var attributes: [String: String] {
      let all = raw["attributes"] as? [String] ?? []
      let pairs = stride(from: 0, to: all.count - 1, by: 2).map { (all[$0], all[$0 + 1]) }
      return Dictionary(pairs, uniquingKeysWith: { first, _ in first })
    }

    private var tag: String { (raw["nodeName"] as? String ?? "").lowercased() }

    var hasState: Bool {
      let type = attributes["type"]?.lowercased() ?? ""
      return tag == "summary" || tag == "input" && ["checkbox", "radio"].contains(type)
        || ["aria-checked", "aria-expanded", "aria-pressed", "aria-selected"].contains {
          attributes[$0] != nil
        }
    }

    /// The same as `AgentPageScript.signature` says, because scripts do not know the numbers.
    var signature: String {
      ([tag] + ["id", "name", "type", "value"].map { attributes[$0] ?? "" }).joined(separator: "|")
    }

    /// The fields for files that can belong to a button, because pages often hide the field itself:
    /// the element itself, or all in the smallest part of the page that holds it and such a field.
    func fileFields(nearestTo number: Int) -> [Int] {
      way(to: number).lazy.map(\.fileFields).first { !$0.isEmpty } ?? []
    }

    private var fileFields: [Int] {
      if tag == "input", attributes["type"]?.lowercased() == "file" {
        return number.map { [$0] } ?? []
      }
      return children.flatMap(\.fileFields)
    }
  }
#endif
