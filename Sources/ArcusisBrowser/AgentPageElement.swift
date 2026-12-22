// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// An element an agent can name, with everything the rules and the answer of the user rest on.
  /// Two are equal only if nothing of it has changed, nor of the row it is in.
  struct AgentPageElement: Equatable, Sendable {
    /// The number that the engine knows it by, and the number of the page around it. The engine
    /// can give the same number again on another page.
    let backendNodeId: Int
    let rootDocumentId: Int?
    let origin: String?
    let role: String
    let isSecret: Bool
    let facts: AgentElementDescriptor
    /// What the user sees on it, if the name does not say that.
    let shownText: String?
    var entry: AgentPageEntry?
  }

  extension AgentPage {
    /// What one can click or fill in, in the order of the page.
    func elements(withOtherSites: Bool = false, atMost limit: Int = .max) -> [AgentPageElement] {
      let nodes = tree.nodes.lazy.filter {
        $0.place == .page || $0.place == .otherSite && withOtherSites
      }
      return Array(nodes.compactMap(element(for:)).prefix(limit))
    }

    /// The element as it is now. `nil` if it is gone, hidden or no longer offered.
    func element(_ backendNodeId: Int) -> AgentPageElement? {
      tree.indexByBackendNodeId[backendNodeId].flatMap { element(for: tree.nodes[$0]) }
    }

    private func element(for node: Node) -> AgentPageElement? {
      guard node.isElement, !node.isInUserAgentShadow, let id = node.backendNodeId else {
        return nil
      }
      let row = row(openedBy: node)
      guard row != nil || isOffered(node) else { return nil }
      let facts = row.map { self.facts(ofRow: $0, openedBy: node) } ?? self.facts(of: node.index)
      let isNamedByIt = facts.nameMatchesVisibleText == true
      return AgentPageElement(
        backendNodeId: id, rootDocumentId: tree.rootDocumentId, origin: node.origin,
        role: row != nil ? "row" : role(of: node), isSecret: isSecret[node.index],
        facts: facts, shownText: isNamedByIt ? nil : beginningOfShownText(of: row ?? node).text,
        entry: row == nil ? entry(of: node) : nil)
    }

    private func isOffered(_ node: Node) -> Bool {
      isShown[node.index] && (isControl(node) || takesClicks(node))
        && textsForRows[node.index] == nil
    }

    /// The word of the engine, because the page could write anything as a role.
    private func role(of node: Node) -> String {
      engineNodes(node).lazy.map(\.role).first { !$0.isEmpty && $0 != "generic" } ?? node.tag
    }

    // MARK: - Rows with a box or a star

    private static let rolesOfRows: Set<String> = ["link", "listitem", "option", "row"]

    /// Rows as mail pages have them. The whole row opens a mail, but a click into its middle can
    /// meet the box or the star in it. So the agent gets the longest text of the row in its place.
    func takesClicks(_ node: Node) -> Bool {
      guard node.tag != "a" else { return false }
      let isRow = node.role.map(Self.rolesOfRows.contains) ?? ["li", "tr"].contains(node.tag)
      return isRow && (node.attributes["tabindex"] != nil || isControl(node))
    }

    /// Only for rows that cannot be clicked themselves.
    func findTextsForRows() -> [Int: Int] {
      let rows = tree.nodes.filter { takesClicks($0) && containsAControl($0) }
      let pairs = rows.compactMap { row in
        texts(in: row).filter { $0.element != nil }.max { $0.text.count < $1.text.count }?
          .element.map { (row.index, $0) }
      }
      return Dictionary(uniqueKeysWithValues: pairs)
    }

    private func row(openedBy node: Node) -> Node? {
      guard !isControl(node), let around = surroundings(of: node).first(where: stopsAClick),
        textsForRows[around.index] == node.index
      else { return nil }
      return around
    }

    private func stopsAClick(_ node: Node) -> Bool { takesClicks(node) || isControl(node) }

    /// The facts of the row, but the name says nothing of the box and the star.
    private func facts(ofRow row: Node, openedBy text: Node) -> AgentElementDescriptor {
      let shown = texts(in: row).map(\.text).joined(separator: " ")
      let label = Self.clean(row.attributes["aria-label"] ?? "")
      var facts = facts(of: row.index)
      facts.tagName = text.tag
      facts.role = row.role ?? "row"
      facts.accessibleName = label.isEmpty ? shown : label
      facts.label = facts.accessibleName
      facts.nameMatchesVisibleText = label.isEmpty || Self.does(label, say: shown)
      facts.nameAddsNothing = Self.does(shown, say: facts.accessibleName ?? "")
      facts.containsOtherControl = isInsideAnotherControl(row) || containsAControl(text)
      return facts
    }

    /// The texts of a row besides those of its controls. `element` is `nil` for a text that has no
    /// element of its own to click on.
    private func texts(in row: Node) -> [(element: Int?, text: String)] {
      var texts: [(element: Int?, text: String)] = []
      var waiting = Array(shownChildren(of: row).reversed())
      while let index = waiting.popLast() {
        let node = tree.nodes[index]
        guard isShown[index] || !node.isText, !isControl(node) else { continue }
        let inside = shownChildren(of: node)
        let holdsText = inside.contains { writtenText(tree.nodes[$0]) != nil && isShown[$0] }
        if let written = writtenText(node) {
          let text = Self.clean(written)
          if !text.isEmpty { texts.append((nil, text)) }
        } else if holdsText, !isSecret[index], !containsAControl(node) {
          let text = shownText(of: node) ?? ""
          if !text.isEmpty { texts.append((index, text)) }
        } else {
          waiting += inside.reversed()
        }
      }
      return texts
    }
  }
#endif
