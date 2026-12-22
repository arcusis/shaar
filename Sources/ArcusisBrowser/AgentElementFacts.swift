// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// What the rules for sensitive actions need to know about an element. It is for the rules only:
  /// names and addresses are complete here, and an agent may not see all of them.
  extension AgentPage {
    func facts(of index: Int) -> AgentElementDescriptor {
      let node = tree.nodes[index]
      var facts = factsWithoutForm(of: node)
      addForm(of: node, name: facts.accessibleName ?? "", to: &facts)
      return facts
    }

    /// Enough to tell a field for a secret.
    func factsWithoutForm(of node: Node) -> AgentElementDescriptor {
      let shownText = shownText(of: node)
      let name = name(of: node) ?? shownText.flatMap { node.isField ? nil : $0 } ?? ""
      var facts = AgentElementDescriptor(tagName: node.tag, role: node.role)
      facts.inputType = node.inputType ?? buttonType(of: node)
      facts.autocomplete = node.attributes["autocomplete"]
      facts.hasBeenPasswordField = node.backendNodeId.map(formerPasswordFields.contains) ?? false
      facts.accessibleName = name
      facts.label = node.isField ? labels(of: node) : name
      facts.name = node.attributes["name"]
      facts.id = node.attributes["id"]
      facts.placeholder = node.attributes["placeholder"]
      facts.href = address(of: node)
      facts.tabIndex = node.attributes["tabindex"].flatMap { Int($0) }
      facts.isContentEditable = node.isEditable
      facts.adjacentSingleCharNumericCount = digitBoxes(around: node)
      facts.isCrossOriginSensitiveFrame = node.place != .page
      facts.isDestructiveStyled = isStyledAsADanger(node)
      facts.nameMatchesVisibleText = shownText.map { Self.does(name, say: $0) }
      facts.nameAddsNothing = shownText.map { Self.does($0, say: name) }
      facts.containsOtherControl = isInsideAnotherControl(node) || containsAControl(node)
      facts.isInAlertDialog = isInAlertDialog(node)
      facts.isInDialog = isInAlertDialog(node) || isInOpenDialog(node)
      facts.isInList = isInList(node)
      facts.listName = list(around: node).flatMap { self.name(of: $0) }
      return facts
    }

    // MARK: - Names

    /// What the engine calls it. `nil` if it has no name.
    func name(of node: Node) -> String? {
      engineNodes(node).lazy.map { Self.clean($0.name) }.first { !$0.isEmpty }
    }

    private static let maxLabels = 8

    /// The first ones only. A page can give one `id` to thousands of fields and labels.
    func labelElements(of field: Node) -> [Node] {
      let named = tree.labelsByTarget[field.scopeIndex]?[field.attributes["id"] ?? ""] ?? []
      let around = surroundings(of: field).lazy.filter { $0.tag == "label" }
      return named.prefix(Self.maxLabels).map { tree.nodes[$0] } + around.prefix(Self.maxLabels)
    }

    /// Everything the page writes beside a field, because the engine uses only one of them.
    private func labels(of field: Node) -> String {
      let texts =
        [field.attributes["aria-label"], field.attributes["title"]]
        + labelElements(of: field).map { labelTexts[$0.index] }
      return texts.compactMap { $0 }.map { Self.clean($0) }.filter { !$0.isEmpty }
        .joined(separator: " ")
    }

    private static let maxCharacters = 4_096
    private static let maxVisitedNodes = 5_000
    private static let tagsWithoutText: Set<String> = ["noscript", "script", "style", "template"]

    /// The words a user sees on the element. Empty for a field, whose text is a value and no name,
    /// and `nil` if the text is too long to be compared.
    func shownText(of node: Node) -> String? {
      let shown = beginningOfShownText(of: node)
      return shown.isCut ? nil : shown.text
    }

    func beginningOfShownText(of node: Node) -> (text: String, isCut: Bool) {
      if ["button", "reset", "submit"].contains(node.inputType) {
        return (Self.clean(node.attributes["value"] ?? ""), false)
      }
      if node.isField || node.inputType != nil { return ("", false) }
      return text(in: node, where: isVisible)
    }

    /// Whether the user may see it. The page can keep a screen reader away from what it shows.
    func isVisible(_ node: Node) -> Bool {
      isShown[node.index] || isKeptFromScreenReaders[node.index]
    }

    /// What is written inside a node, cut if it is too long to be compared.
    func text(
      in node: Node, atMost maxCharacters: Int = maxCharacters,
      ofNodes maxVisitedNodes: Int = maxVisitedNodes,
      besides isLeftOut: (Node) -> Bool = { _ in false },
      where isWanted: (Node) -> Bool = { _ in true }
    ) -> (text: String, isCut: Bool) {
      var text = ""
      var visited = 0
      var waiting = [node.index]
      while let index = waiting.popLast() {
        let next = tree.nodes[index]
        guard !isLeftOut(next) else { continue }
        if let written = writtenText(next), isWanted(next) { text += " " + written }
        visited += 1
        guard text.utf8.count < maxCharacters, visited < maxVisitedNodes else {
          return (Self.clean(String(text.prefix(maxCharacters))), true)
        }
        guard !next.isInUserAgentShadow, !Self.tagsWithoutText.contains(next.tag) else { continue }
        waiting += shownChildren(of: next).reversed()
      }
      return (Self.clean(text), false)
    }

    /// Whether the name hides nothing that the user reads on the page. A single letter stands for
    /// an icon.
    static func does(_ name: String, say text: String) -> Bool {
      let named = Set(words(in: name))
      return words(in: text).allSatisfy { $0.count == 1 || named.contains($0) }
    }

    private static func words(in text: String) -> [String] {
      text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    // MARK: - Addresses

    /// The whole address of a link, because its end can say what it does.
    private func address(of node: Node) -> String? {
      guard node.hasAddress else { return nil }
      return resolve(node.attributes["href"] ?? node.attributes["xlink:href"] ?? "", from: node)
    }

    /// Reads an address as the engine does. One that cannot be read is given on as it is, and the
    /// rules refuse it.
    func resolve(_ address: String, from node: Node) -> String {
      let written = address.filter { !"\t\n\r".contains($0) }
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let end = written.firstIndex { "?#".contains($0) } ?? written.endIndex
      let readable = written[..<end].replacing("\\", with: "/") + written[end...]
      let base = tree.documents[node.documentIndex]?.base
      return URL(string: String(readable), relativeTo: base)?.absoluteString ?? written
    }

    // MARK: - Around the element

    private func isInAlertDialog(_ node: Node) -> Bool {
      surroundings(of: node).contains { $0.role == "alertdialog" }
    }

    /// A panel beside the page is no dialog.
    private func isInOpenDialog(_ node: Node) -> Bool {
      surroundings(of: node).contains {
        $0.tag == "dialog" && $0.attributes["open"] != nil
          || $0.role == "dialog" && $0.says("true", in: "aria-modal")
      }
    }

    private static let tagsOfLists: Set<String> = ["ol", "table", "ul"]
    private static let rolesOfLists: Set<String> = [
      "feed", "grid", "list", "listbox", "table", "tree", "treegrid",
    ]

    private func list(around node: Node) -> Node? {
      surroundings(of: node).first {
        $0.role.map(Self.rolesOfLists.contains) ?? Self.tagsOfLists.contains($0.tag)
      }
    }

    /// In a list or a table, or beside another element of the same kind.
    private func isInList(_ node: Node) -> Bool {
      twins.contains(node.index) || list(around: node) != nil
    }

    private static let wordsForDanger: Set<Substring> = ["danger", "destructive"]

    private func isStyledAsADanger(_ node: Node) -> Bool {
      ["class", "data-color", "data-intent", "data-tone", "data-variant"].contains {
        let words = (node.attributes[$0] ?? "").lowercased().split { !$0.isLetter }
        return !Self.wordsForDanger.isDisjoint(with: words)
      }
    }

    // MARK: - Other controls

    private static let tagsOfFrames: Set<String> = [
      "embed", "fencedframe", "frame", "iframe", "object", "portal",
    ]
    private static let rolesOfControls: Set<String> = [
      "button", "checkbox", "combobox", "link", "menuitem", "menuitemcheckbox", "menuitemradio",
      "option", "radio", "searchbox", "slider", "spinbutton", "switch", "tab", "textbox",
    ]

    /// Whether a user can do something with it.
    func isControl(_ node: Node) -> Bool {
      guard node.isElement, node.inputType != "hidden" else { return false }
      if node.inputType != nil || node.isField || node.hasAddress { return true }
      if ["button", "summary"].contains(node.tag) { return true }
      if let place = node.attributes["tabindex"].flatMap({ Int($0) }), place >= 0 { return true }
      return ([node.role].compactMap { $0 } + engineNodes(node).map(\.role))
        .contains(where: Self.rolesOfControls.contains)
    }

    /// A click also reaches the button or link around it.
    func isInsideAnotherControl(_ node: Node) -> Bool {
      surroundings(of: node).contains {
        $0.tag == "button" || $0.hasAddress || ["button", "link"].contains($0.role)
      }
    }

    /// A click into the middle of an element meets what is inside it. The parts of a text one can
    /// write in are no controls of their own.
    func containsAControl(_ node: Node) -> Bool {
      var waiting = shownChildren(of: node)
      while let index = waiting.popLast() {
        let inner = tree.nodes[index]
        guard !inner.isInUserAgentShadow else { continue }
        let isOther = isControl(inner) && !(node.isEditable && inner.isEditable)
        if (isOther || Self.tagsOfFrames.contains(inner.tag))
          && (isShown[index] || isKeptFromScreenReaders[index])
        {
          return true
        }
        waiting += shownChildren(of: inner)
      }
      return false
    }

    // MARK: - Boxes for a code

    /// How many boxes for one or two characters stand together with this one, as for a code.
    private func digitBoxes(around node: Node) -> Int {
      guard isDigitBox(node) else { return 0 }
      return surroundings(of: node).prefix(3).map { digitBoxes(in: $0) }.max() ?? 0
    }

    private func digitBoxes(in container: Node) -> Int {
      var count = 0
      var waiting = shownChildren(of: container)
      var looked = 0
      while let index = waiting.popLast(), looked < 256 {
        looked += 1
        if isDigitBox(tree.nodes[index]) { count += 1 }
        waiting += shownChildren(of: tree.nodes[index])
      }
      return count
    }

    private func isDigitBox(_ node: Node) -> Bool {
      node.inputType != nil && node.isField
        && ["1", "2"].contains(Self.clean(node.attributes["maxlength"] ?? ""))
    }
  }
#endif
