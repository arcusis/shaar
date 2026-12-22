// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  /// Finds the field for files that belongs to a button. Pages often hide the field itself.
  struct AgentFileField {
    private let root: [String: Any]

    /// - Parameter root: From the answer to `DOM.getDocument`.
    init(root: Any?) { self.root = root as? [String: Any] ?? [:] }

    /// The field itself, or the first one in the smallest part of the page that holds both.
    func nearest(to element: Int) -> Int? {
      var way: [[String: Any]] = []
      guard find(element, in: root, &way) else { return nil }
      return way.lazy.compactMap(Self.field).first
    }

    /// Gives the way from the element to the root.
    private func find(_ element: Int, in node: [String: Any], _ way: inout [[String: Any]]) -> Bool
    {
      guard
        node["backendNodeId"] as? Int == element
          || Self.children(of: node).contains(where: { find(element, in: $0, &way) })
      else { return false }
      way.append(node)
      return true
    }

    private static func field(in node: [String: Any]) -> Int? {
      let attributes = (node["attributes"] as? [String] ?? []).map { $0.lowercased() }
      let isFile = zip(attributes, attributes.dropFirst()).contains { $0 == "type" && $1 == "file" }
      if isFile, (node["nodeName"] as? String)?.lowercased() == "input" {
        return node["backendNodeId"] as? Int
      }
      return children(of: node).lazy.compactMap(field).first
    }

    private static func children(of node: [String: Any]) -> [[String: Any]] {
      let inner = node["contentDocument"] as? [String: Any]
      return ["shadowRoots", "children"].flatMap { node[$0] as? [[String: Any]] ?? [] }
        + (inner.map { [$0] } ?? [])
    }
  }
#endif
