// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// A page together with what the engine tells a screen reader about it, and what follows from
  /// both: what the page shows, and which parts of it hold a secret.
  ///
  /// It stays on this Mac. What an agent may read of it is in `AgentPageText.swift`.
  struct AgentPage: Sendable {
    typealias Node = AgentPageTree.Node

    let tree: AgentPageTree
    /// By the index of the document. Without it nothing in a document counts as shown.
    let accessibility: [Int: AgentAccessibilityTree]
    let forms: AgentPageForms
    /// The numbers of fields that hid their content earlier. "Show password" makes such a field an
    /// ordinary one.
    let formerPasswordFields: Set<Int>
    /// For every node, whether the engine would read it out. A plain box around a text is `false`,
    /// because only the text itself is read out.
    private(set) var isShown: [Bool] = []
    /// For every node, whether the page keeps screen readers away from it. The user may still see
    /// it.
    private(set) var isKeptFromScreenReaders: [Bool] = []
    /// For every node, whether it is a field for a secret or inside of one.
    private(set) var isSecret: [Bool]
    /// What such fields contain now. The engine repeats it in the names of what is around them.
    private(set) var secretValues: Set<String> = []
    /// What a style sheet writes, by the index of the part.
    private var styleSheetTexts: [Int: String] = [:]
    /// What is written in each `label`, by its index. One can stand around thousands of fields.
    private(set) var labelTexts: [Int: String] = [:]
    /// Elements beside another one of the same kind.
    private(set) var twins: Set<Int> = []
    /// Elements in which something is shown that can be a name of what is beside it.
    private(set) var namesSomething: Set<Int> = []
    /// For every node, everything that names something in it.
    private(set) var contents: [AgentPageContent] = []
    private(set) var titlesOfLongArticles: [Int: AgentArticleTitle] = [:]
    /// What stands for a row that cannot be clicked itself, by the index of the row.
    private(set) var textsForRows: [Int: Int] = [:]
    /// What the rules need to know about each form.
    private(set) var formSummaries: [Int: AgentFormSummary] = [:]

    init(
      tree: AgentPageTree, accessibility: [Int: AgentAccessibilityTree],
      formerPasswordFields: Set<Int> = []
    ) {
      self.tree = tree
      self.accessibility = accessibility
      self.formerPasswordFields = formerPasswordFields
      forms = AgentPageForms(tree)
      isSecret = Array(repeating: false, count: tree.nodes.count)
      // A node always comes after the one it is in.
      for node in tree.nodes {
        if node.kind == .styleSheetPart { styleSheetTexts[node.index] = styleSheetText(node) }
        isShown.append(engineShows(node))
        isKeptFromScreenReaders.append(
          node.parentIndex.map { isKeptFromScreenReaders[$0] } ?? false
            || node.says("true", in: "aria-hidden") || node.attributes["inert"] != nil)
      }
      for node in tree.nodes where node.tag == "label" {
        labelTexts[node.index] = text(in: node).text
      }
      twins = Self.twins(in: tree)
      for node in tree.nodes {
        let isInside = node.parentIndex.map { isSecret[$0] } ?? false
        isSecret[node.index] = isInside || holdsASecret(node)
        if isSecret[node.index] { noteValue(of: node) }
      }
      namesSomething = findNames()
      contents = findContents()
      titlesOfLongArticles = findTitlesOfLongArticles()
      textsForRows = findTextsForRows()
      formSummaries = forms.controls.mapValues { summary(of: $0.map { tree.nodes[$0] }) }
    }

    private static func twins(in tree: AgentPageTree) -> Set<Int> {
      struct Kind: Hashable {
        let parent: Int?
        let tag: String
        let role: String?
      }
      let elements = tree.nodes.filter(\.isElement)
      let groups = Dictionary(grouping: elements) {
        Kind(parent: $0.parentIndex, tag: $0.tag, role: $0.role)
      }
      return Set(groups.values.filter { $0.count > 1 }.joined().map(\.index))
    }

    // MARK: - What is written

    /// What a text or a part of a style sheet says. `nil` for everything else.
    func writtenText(_ node: Node) -> String? {
      node.isText ? node.text : styleSheetTexts[node.index]
    }

    /// `nil` for a mere sign, such as the one of a font with icons.
    private func styleSheetText(_ part: Node) -> String? {
      guard let id = part.backendNodeId, let engine = accessibility[part.documentIndex] else {
        return nil
      }
      let below = engine.texts(below: id)
      let texts = below.isEmpty ? engineNodes(part).map(\.name) : below
      let text = texts.joined(separator: " ")
      return text.contains { $0.isLetter || $0.isNumber } ? text : nil
    }

    /// Whether all of it is known, as a picture needs it. Frames of other sites are not looked at,
    /// unless they are asked for.
    func isComplete(withOtherSites: Bool = false) -> Bool {
      tree.isComplete && !tree.nodes.contains { $0.isCut && isShown[$0.index] }
        && tree.documents.keys.allSatisfy { index in
          let place = tree.nodes[index].place
          guard place == .page || place == .otherSite && withOtherSites else { return true }
          return accessibility[index]?.isComplete ?? false
        }
    }

    // MARK: - What the engine says

    func engineNodes(_ node: Node) -> [AgentAccessibilityTree.Node] {
      guard let id = node.backendNodeId else { return [] }
      return accessibility[node.documentIndex]?.nodes(for: id).filter { !$0.isIgnored } ?? []
    }

    /// Also `false` for what a style sheet hides.
    private func engineShows(_ node: Node) -> Bool {
      guard !node.isInUserAgentShadow else { return false }
      switch node.kind {
      case .document: return node.parentIndex.map { isShown[$0] } ?? true
      case .shadowRoot: return node.parentIndex.map { isShown[$0] } ?? false
      case .element, .text: return isShown[node.documentIndex] && !engineNodes(node).isEmpty
      case .styleSheetPart:
        return isShown[node.documentIndex] && styleSheetTexts[node.index] != nil
      case .other: return false
      }
    }

    // MARK: - Secrets

    private func holdsASecret(_ node: Node) -> Bool {
      guard node.isElement, !node.isInUserAgentShadow else { return false }
      // The page draws dots in place of the text.
      if (node.attributes["style"] ?? "").lowercased().contains("text-security") { return true }
      guard node.isField else { return false }
      return AgentSensitiveActionClassifier.assessFieldForRedaction(factsWithoutForm(of: node))
        .isSensitive
    }

    /// The choices of a list are part of the page, so they say nothing.
    private mutating func noteValue(of node: Node) {
      guard node.tag != "select", node.tag != "option" else { return }
      let values =
        [node.attributes["value"], node.isText ? node.text : nil]
        + engineNodes(node).map(\.value)
      for value in values.compactMap({ $0 }) {
        let value = Self.clean(value)
        if value.count >= 4 { secretValues.insert(value) }
      }
    }

    // MARK: - Ways through the page

    /// What the page shows inside a node. A shadow root replaces what is in its element, and a slot
    /// brings it back.
    func shownChildren(of node: Node) -> [Int] {
      let parts = node.styleSheetPartIndices
      guard !parts.isEmpty else { return shownContent(of: node) }
      let isAfter = { (part: Int) in tree.nodes[part].tag == "::after" }
      return parts.filter { !isAfter($0) } + shownContent(of: node) + parts.filter(isAfter)
    }

    private func shownContent(of node: Node) -> [Int] {
      let roots = node.shadowRootIndices.filter { !tree.nodes[$0].isInUserAgentShadow }
      if !roots.isEmpty { return roots.flatMap { tree.nodes[$0].childIndices } }
      if let slotted = tree.slotted[node.index], !slotted.isEmpty { return slotted }
      return node.childIndices
    }

    /// Everything around a node, the nearest first, also outside its shadow root or frame.
    func surroundings(of node: Node) -> some Sequence<Node> {
      func next(_ node: Node) -> Node? {
        (tree.slots[node.index] ?? node.parentIndex).map { tree.nodes[$0] }
      }
      return sequence(first: node, next: next).dropFirst()
    }

    static func clean(_ text: String, maxBytes: Int = .max) -> String {
      AgentStringSanitizer.sanitizeLabel(text, maxUTF8Bytes: maxBytes)
    }
  }

  extension AgentPageTree.Node {
    private static let typesWithoutText: Set<String> = [
      "button", "checkbox", "color", "file", "hidden", "image", "radio", "range", "reset", "submit",
    ]
    private static let rolesOfFields: Set<String> = [
      "combobox", "searchbox", "spinbutton", "textbox",
    ]

    /// The words in an attribute, in small letters.
    func words(in attribute: String) -> [String] {
      (attributes[attribute] ?? "").lowercased().split(whereSeparator: \.isWhitespace)
        .map(String.init)
    }

    func says(_ word: String, in attribute: String) -> Bool { words(in: attribute) == [word] }

    /// The role that the page gives it.
    var role: String? { words(in: "role").first }

    /// `nil` if it is no `input`.
    var inputType: String? { tag == "input" ? words(in: "type").first ?? "text" : nil }

    var isEditable: Bool {
      guard let value = attributes["contenteditable"] else { return false }
      return value.isEmpty || ["true", "plaintext-only"].contains(value.lowercased())
    }

    /// Whether one can type into it or choose a value.
    var isField: Bool {
      if let inputType { return !Self.typesWithoutText.contains(inputType) }
      return ["select", "textarea"].contains(tag) || isEditable
        || role.map(Self.rolesOfFields.contains) ?? false
    }

    /// Whether one can type a text into it.
    var takesText: Bool { inputType != nil ? isField : tag == "textarea" || isEditable }

    /// Whether a click on it sends a form.
    var isSubmitButton: Bool {
      switch tag {
      case "button": !["button", "reset"].contains(words(in: "type").first ?? "")
      case "input": ["image", "submit"].contains(inputType)
      default: false
      }
    }

    var hasAddress: Bool {
      ["a", "area"].contains(tag) && (attributes["href"] ?? attributes["xlink:href"]) != nil
    }
  }
#endif
