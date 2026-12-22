// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import Testing

  @testable import ArcusisBrowser

  /// What the engine would tell a screen reader about a sample page.
  ///
  /// `unseen` stands for an element that a style sheet hides. Everything else follows what the page
  /// says, in the order that the engine uses for names. Like the engine, it passes over a box that
  /// means nothing.
  struct AgentScreenReaderSample {
    private let tree: AgentPageTree

    init(_ tree: AgentPageTree) { self.tree = tree }

    /// The answers to `Accessibility.getFullAXTree`, one for every document.
    var replies: [Int: [String: Any]] {
      tree.documents.keys.reduce(into: [:]) { replies, document in
        let nodes = tree.nodes.filter {
          $0.documentIndex == document && ($0.isElement || $0.isText)
        }
        let parts = tree.nodes.filter {
          $0.documentIndex == document && $0.kind == .styleSheetPart && !isHidden($0)
        }
        replies[document] = ["nodes": nodes.map(described) + parts.flatMap(describedPart)]
      }
    }

    /// The part itself says nothing. Its text and every line of it are nodes without a number.
    private func describedPart(_ part: AgentPageTree.Node) -> [[String: Any]] {
      let id = "\(part.index)"
      let text: [String: Any] = ["value": written(by: part)]
      return [
        [
          "nodeId": id, "backendDOMNodeId": part.backendNodeId ?? 0, "ignored": true,
          "childIds": ["-" + id],
        ],
        [
          "nodeId": "-" + id, "role": ["value": "StaticText"], "name": text,
          "childIds": ["-0" + id],
        ],
        ["nodeId": "-0" + id, "role": ["value": "InlineTextBox"], "name": text],
      ]
    }

    private func written(by part: AgentPageTree.Node) -> String {
      part.parentIndex.flatMap { tree.nodes[$0].attributes[String(part.tag.dropFirst(2))] } ?? ""
    }

    private func described(_ node: AgentPageTree.Node) -> [String: Any] {
      var result: [String: Any] = [
        "nodeId": "\(node.index)", "backendDOMNodeId": node.backendNodeId ?? 0,
        "ignored": isHidden(node) || meansNothing(node),
        "role": ["value": role(of: node)],
      ]
      guard result["ignored"] as? Bool == false else { return result }
      result["name"] = ["value": name(of: node)]
      if let value = node.attributes["value"], node.isField {
        let isPassword = node.inputType == "password"
        result["value"] = ["value": isPassword ? value.map { _ in "•" }.joined() : value]
      }
      if node.attributes["focused"] != nil {
        result["properties"] = [["name": "focused", "value": ["value": true]]]
      }
      return result
    }

    private func meansNothing(_ node: AgentPageTree.Node) -> Bool {
      role(of: node) == "generic"
        && !["aria-label", "tabindex"].contains {
          node.attributes[$0] != nil
        }
    }

    private func isHidden(_ node: AgentPageTree.Node) -> Bool {
      let around = sequence(first: node) { $0.parentIndex.map { tree.nodes[$0] } }
      return around.prefix { $0.kind != .document }.contains(where: hides)
    }

    private func hides(_ node: AgentPageTree.Node) -> Bool {
      ["head", "noscript", "script", "style", "template"].contains(node.tag)
        || !Set(node.attributes.keys).isDisjoint(with: ["hidden", "inert", "unseen"])
        || node.attributes["aria-hidden"] == "true"
    }

    private func role(of node: AgentPageTree.Node) -> String {
      if node.isText { return "StaticText" }
      if let role = node.role { return role }
      if node.hasAddress { return "link" }
      switch node.tag {
      case "button": return "button"
      case "select": return "combobox"
      case "input" where ["checkbox", "radio"].contains(node.inputType): return node.inputType ?? ""
      case "input" where !node.isField: return "button"
      case "input", "textarea": return "textbox"
      case "iframe", "p", "ul", "ol", "li", "table", "dialog", "form": return node.tag
      case "summary": return "DisclosureTriangle"
      case "img": return "image"
      default: return "generic"
      }
    }

    private static let rolesNamedByTheirText: Set<String> = [
      "button", "checkbox", "DisclosureTriangle", "link", "menuitem", "option", "radio", "row",
      "tab",
    ]

    private func name(of node: AgentPageTree.Node) -> String {
      if node.isText { return node.text }
      let labelled = node.words(in: "aria-labelledby").compactMap {
        tree.elementsById[node.scopeIndex]?[$0]
      }
      let labels =
        node.attributes["id"].flatMap { tree.labelsByTarget[node.scopeIndex]?[$0] } ?? []
      let isNamedByItsText = Self.rolesNamedByTheirText.contains(role(of: node))
      let names = [
        labelled.map(text).joined(separator: " "), node.attributes["aria-label"],
        labels.map(text).joined(separator: " "),
        node.isField ? nil : node.attributes["value"], node.attributes["alt"],
        isNamedByItsText ? text(in: node.index) : nil,
        node.attributes["title"], node.attributes["placeholder"],
      ]
      return names.compactMap { $0 }.first { !$0.isEmpty } ?? ""
    }

    private func text(in index: Int) -> String {
      let node = tree.nodes[index]
      if node.isText { return node.text }
      let inside = tree.slotted[index] ?? node.childIndices
      let roots = node.shadowRootIndices.flatMap { tree.nodes[$0].childIndices }
      let parts = node.styleSheetPartIndices.map { written(by: tree.nodes[$0]) }
      return
        (parts + (roots.isEmpty ? inside : roots).filter { !hides(tree.nodes[$0]) }.map(text))
        .filter { !$0.isEmpty }
        .joined(separator: " ")
    }
  }

  extension AgentPageSample {
    /// The page with what the engine says about it.
    func page(formerPasswordFields: Set<Int> = []) throws -> AgentPage {
      let tree = try #require(AgentPageTree(reply: document))
      return AgentPage(
        tree: tree,
        accessibility: AgentScreenReaderSample(tree).replies
          .compactMapValues { AgentAccessibilityTree(reply: $0) },
        formerPasswordFields: formerPasswordFields)
    }
  }

  extension AgentPage {
    init(_ body: String, at address: String = "https://site.example/account") throws {
      self = try AgentPageSample(body, at: address).page()
    }

    /// The first element that the engine calls by this name, or that has this `id`.
    func element(_ name: String) throws -> Node {
      try #require(
        tree.nodes.first {
          $0.isElement && (self.name(of: $0) == name || $0.attributes["id"] == name)
        }, "no element \(name)")
    }
  }
#endif
