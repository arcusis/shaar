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
      /// What a field contains, and that can be a password as it is: the engine sends dots only if
      /// the page shows dots.
      let value: String?
      /// Whether a screen reader would pass over it, for example because it is not shown.
      let isIgnored: Bool
      let isFocused: Bool
    }

    let nodes: [Node]
    /// `false` if the engine names nodes that it did not send. It stops at the depth it was given.
    let isComplete: Bool
    private let indicesByBackendNodeId: [Int: [Int]]
    private let textsWithoutNumber: [Int: [String]]

    /// Reads the answer to `Accessibility.getFullAXTree`. `nil` if there is no list in it.
    init?(reply: [String: Any]) {
      guard let list = reply["nodes"] as? [[String: Any]] else { return nil }
      let nodes = list.map(Node.init)
      self.nodes = nodes
      let sent = Set(list.compactMap { $0["nodeId"] as? String })
      isComplete = list.allSatisfy { node in
        guard let children = node["childIds"] else { return true }
        return (children as? [String])?.allSatisfy(sent.contains) ?? false
      }
      indicesByBackendNodeId = nodes.indices.reduce(into: [:]) { result, index in
        guard let id = nodes[index].backendNodeId else { return }
        result[id, default: []].append(index)
      }
      textsWithoutNumber = Self.textsWithoutNumber(nodes, list)
    }

    var focused: [Node] { nodes.filter(\.isFocused) }

    /// One element can have several.
    func nodes(for backendNodeId: Int) -> [Node] {
      (indicesByBackendNodeId[backendNodeId] ?? []).map { nodes[$0] }
    }

    /// What is read out for this node though the page tree does not know it. The text that a style
    /// sheet adds is only here.
    func texts(below backendNodeId: Int) -> [String] { textsWithoutNumber[backendNodeId] ?? [] }

    /// Every such text belongs to the nearest node around it that has a number.
    private static func textsWithoutNumber(
      _ nodes: [Node], _ list: [[String: Any]]
    ) -> [Int: [String]] {
      let ids = list.map { $0["nodeId"] as? String ?? "" }
      let indices = Dictionary(zip(ids, nodes.indices)) { first, _ in first }
      let parents = Dictionary(
        zip(ids, list).flatMap { id, raw in
          (raw["childIds"] as? [String] ?? []).map { ($0, id) }
        }
      ) { first, _ in first }
      func says(_ index: Int) -> Bool { !nodes[index].isIgnored && !nodes[index].name.isEmpty }
      var texts: [Int: [String]] = [:]
      for (index, id) in zip(nodes.indices, ids)
      where nodes[index].backendNodeId == nil && says(index) && indices[id] == index {
        let around = sequence(first: id) { parents[$0] }.dropFirst().prefix(nodes.count)
          .lazy.compactMap { indices[$0] }
          // A text is repeated for each of its lines.
          .first { nodes[$0].backendNodeId != nil || says($0) }
        guard let number = around.flatMap({ nodes[$0].backendNodeId }) else { continue }
        texts[number, default: []].append(nodes[index].name)
      }
      return texts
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
