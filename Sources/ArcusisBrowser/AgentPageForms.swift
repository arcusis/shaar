// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation

  /// Which form every control of a page belongs to.
  struct AgentPageForms: Sendable {
    /// The controls of a form in the order of the page, by the index of the form.
    private(set) var controls: [Int: [Int]] = [:]
    private var formOfControl: [Int: Int] = [:]
    /// Forms that begin inside a table. The engine puts their controls beside them.
    private var formsInTables: Set<Int> = []

    private static let partsOfTables: Set<String> = ["table", "tbody", "tfoot", "thead", "tr"]

    init(_ tree: AgentPageTree) {
      var formAround: [Int?] = []
      var formInTable: [Int: Int] = [:]
      for node in tree.nodes {
        let isNewScope = node.kind == .document || node.kind == .shadowRoot
        let around = isNewScope ? nil : node.parentIndex.flatMap { formAround[$0] }
        formAround.append(node.tag == "form" ? node.index : around)
        if node.tag == "form", let parent = node.parentIndex,
          Self.partsOfTables.contains(tree.nodes[parent].tag)
        {
          formsInTables.insert(node.index)
          formInTable[node.scopeIndex] = node.index
        }
        guard Self.isControl(node), !node.isInUserAgentShadow else { continue }
        let form: Int?
        if let id = node.attributes["form"] {
          let named = tree.elementsById[node.scopeIndex]?[id]
          form = named.flatMap { tree.nodes[$0].tag == "form" ? $0 : nil }
        } else {
          form = around ?? formInTable[node.scopeIndex]
        }
        guard let form else { continue }
        formOfControl[node.index] = form
        controls[form, default: []].append(node.index)
      }
    }

    func form(of control: Int) -> Int? { formOfControl[control] }

    /// `false` if the form was only guessed.
    func isCertain(_ form: Int) -> Bool { !formsInTables.contains(form) }

    private static func isControl(_ node: AgentPageTree.Node) -> Bool {
      node.isField || ["button", "input"].contains(node.tag)
    }
  }
#endif
