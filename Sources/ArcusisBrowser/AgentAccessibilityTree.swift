// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation

  /// What the engine tells a screen reader about one document: which elements and texts it shows,
  /// and their names. The page tree itself says neither. Nothing of it may be sent as it is.
  struct AgentAccessibilityTree: Sendable {
    struct Node: Sendable {
      /// The number that the page tree knows the element by.
      let backendNodeId: Int?
      /// In small letters.
      let role: String
      let name: String
      /// What a field contains. The engine sends dots for a password.
      let value: String?
      /// Whether a screen reader would pass over it, for example because it is not shown.
      let isIgnored: Bool
      let isFocused: Bool
    }

    let nodes: [Node]
    private let indicesByBackendNodeId: [Int: [Int]]

    /// Reads the answer to `Accessibility.getFullAXTree`. `nil` if there is no list in it.
    init?(reply: [String: Any]) {
      guard let list = reply["nodes"] as? [[String: Any]] else { return nil }
      let nodes = list.map(Node.init)
      self.nodes = nodes
      indicesByBackendNodeId = nodes.indices.reduce(into: [:]) { result, index in
        guard let id = nodes[index].backendNodeId else { return }
        result[id, default: []].append(index)
      }
    }

    var focused: [Node] { nodes.filter(\.isFocused) }

    /// One element can have several.
    func nodes(for backendNodeId: Int) -> [Node] {
      (indicesByBackendNodeId[backendNodeId] ?? []).map { nodes[$0] }
    }
  }

  extension AgentAccessibilityTree.Node {
    fileprivate init(_ raw: [String: Any]) {
      let list = raw["properties"] as? [[String: Any]] ?? []
      let properties = Dictionary(
        list.map { ($0["name"] as? String ?? "", $0["value"]) }
      ) { first, _ in first }
      func isSet(_ name: String) -> Bool {
        let text = Self.text(properties[name] ?? nil) ?? ""
        return !["", "0", "false"].contains(text.lowercased())
      }
      backendNodeId = raw["backendDOMNodeId"] as? Int
      role = Self.text(raw["role"])?.lowercased() ?? ""
      name = Self.text(raw["name"]) ?? ""
      value = Self.text(raw["value"])
      isIgnored = raw["ignored"] as? Bool ?? false || isSet("hidden")
      isFocused = isSet("focused")
    }

    /// The engine wraps every value, together with its type.
    private static func text(_ wrapped: Any?) -> String? {
      switch (wrapped as? [String: Any])?["value"] {
      case let text as String: text
      case let number as NSNumber: number.stringValue
      default: nil
      }
    }
  }
#endif
