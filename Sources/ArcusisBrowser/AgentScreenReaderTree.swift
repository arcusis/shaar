// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation

  /// What the engine tells a screen reader about one document: the page or a frame in it.
  struct AgentScreenReaderTree {
    struct Node {
      let id: String
      /// In small letters.
      let role: String
      let name: String
      let value: String
      /// A screen reader passes over it, but not over what is in it.
      let isIgnored: Bool
      let isFocusable: Bool
      let url: String?
      /// Such as `checked` or `level=2`.
      let states: [String]
      /// The number by which the engine knows the element.
      let element: Int?
      let children: [String]
    }

    let nodes: [String: Node]
    let root: String?

    /// Reads the answer to `Accessibility.getFullAXTree`.
    init(reply: [String: Any]) {
      let list = (reply["nodes"] as? [[String: Any]] ?? []).map(Node.init)
      nodes = Dictionary(list.map { ($0.id, $0) }) { first, _ in first }
      root = list.first?.id
    }

    /// The elements that hold another document.
    var frames: [Int] {
      nodes.values.filter { ["iframe", "iframepresentational"].contains($0.role) }
        .compactMap(\.element)
    }

    /// The element with the focus.
    var focused: [Int] {
      nodes.values.filter { $0.states.contains("focused") }.compactMap(\.element)
    }
  }

  extension AgentScreenReaderTree.Node {
    /// Those that are only there if they are true.
    private static let flags = [
      "busy", "disabled", "focused", "modal", "multiselectable", "readonly", "required", "selected",
    ]
    /// Those that say something also if they are false.
    private static let values = ["checked", "expanded", "invalid", "level", "pressed"]

    fileprivate init(_ raw: [String: Any]) {
      let properties = Dictionary(
        (raw["properties"] as? [[String: Any]] ?? []).map {
          ($0["name"] as? String ?? "", Self.text($0["value"]))
        }
      ) { first, _ in first }
      id = raw["nodeId"] as? String ?? ""
      role = Self.text(raw["role"]).lowercased()
      name = Self.text(raw["name"])
      value = Self.text(raw["value"])
      isIgnored = raw["ignored"] as? Bool ?? false
      isFocusable = properties["focusable"] == "true"
      url = properties["url"]
      element = raw["backendDOMNodeId"] as? Int
      children = raw["childIds"] as? [String] ?? []
      let values = Self.values.compactMap { name in properties[name].map { (name, $0) } }
      states =
        Self.flags.filter { properties[$0] == "true" }
        + values.filter { !($0.0 == "invalid" && $0.1 == "false") }
        .map { $0.1 == "true" ? $0.0 : "\($0.0)=\($0.1)" }
    }

    /// The engine wraps every value, together with its type.
    private static func text(_ wrapped: Any?) -> String {
      switch (wrapped as? [String: Any])?["value"] {
      case let text as String: text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      case let number as NSNumber:
        CFGetTypeID(number) == CFBooleanGetTypeID()
          ? (number.boolValue ? "true" : "false") : number.stringValue
      default: ""
      }
    }
  }
#endif
