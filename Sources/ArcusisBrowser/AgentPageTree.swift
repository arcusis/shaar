// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation

  /// A page as the engine describes it, with what is inside its frames and shadow roots.
  ///
  /// It is the whole page, also what the user cannot see and what an agent must not read. Nothing
  /// of it may be sent as it is.
  struct AgentPageTree: Sendable {
    /// Whose content a part of the page is.
    enum Place: Equatable, Sendable {
      case page
      /// A frame of another site, or one whose site is not certain.
      case otherSite
      /// A frame that shows no web page, for example one of an extension.
      case notAWebPage
    }

    struct Node: Sendable {
      enum Kind: Equatable, Sendable {
        case element, text, document, shadowRoot, other
        /// What a style sheet adds before or after the content of an element. Its text is only in
        /// what the engine tells a screen reader.
        case styleSheetPart
      }

      let index: Int
      let parentIndex: Int?
      /// The number that the engine knows this node by.
      let backendNodeId: Int?
      let kind: Kind
      /// In small letters. A part of a style sheet has a name such as `::before`, and everything
      /// else none.
      let tag: String
      let text: String
      /// Whether the engine sent only the beginning of the text.
      let isCut: Bool
      let attributes: [String: String]
      /// The document that this node belongs to.
      let documentIndex: Int
      /// The document or shadow root in which its `id` counts.
      let scopeIndex: Int
      /// Made by the engine, like the parts of a video player.
      let isInUserAgentShadow: Bool
      let place: Place
      let origin: String?
      fileprivate(set) var childIndices: [Int] = []
      fileprivate(set) var shadowRootIndices: [Int] = []
      /// What a style sheet adds to it.
      fileprivate(set) var styleSheetPartIndices: [Int] = []
      /// The page inside a frame.
      fileprivate(set) var contentIndex: Int?

      var isElement: Bool { kind == .element }
      var isText: Bool { kind == .text }
    }

    /// The page itself, or the page inside a frame.
    struct Document: Sendable {
      let address: String
      /// What relative addresses start from. The engine knows it, also if the page changed it.
      /// Without it a relative address leads nowhere.
      let base: URL?
      /// What the engine calls the frame that shows it.
      fileprivate(set) var frameId: String?
    }

    struct Frame: Equatable, Sendable {
      let elementIndex: Int
      let place: Place
    }

    let address: String
    /// `nil` if the page has no site of its own.
    let origin: String?
    let rootDocumentId: Int?
    /// In the order of the page. The first one is the document.
    fileprivate(set) var nodes: [Node] = []
    fileprivate(set) var title: String?
    /// By the index of the document.
    fileprivate(set) var documents: [Int: Document] = [:]
    fileprivate(set) var indexByBackendNodeId: [Int: Int] = [:]
    /// Elements by their `id`, for every document and shadow root.
    fileprivate(set) var elementsById: [Int: [String: Int]] = [:]
    /// Labels by the `id` they are for, for every document and shadow root.
    fileprivate(set) var labelsByTarget: [Int: [String: [Int]]] = [:]
    /// What a slot of a shadow root shows of the element around it, by the index of the slot.
    fileprivate(set) var slotted: [Int: [Int]] = [:]
    /// The slot that shows this node.
    fileprivate(set) var slots: [Int: Int] = [:]
    /// All frames that do not belong to the page itself.
    fileprivate(set) var foreignFrames: [Frame] = []
    /// Whether nothing is missing. A picture of a page is only safe if it is complete.
    ///
    /// Scripts and style sheets are often too long for the engine, and hardly any page shows them.
    /// So a cut in one of them is only said at its text.
    fileprivate(set) var isComplete = true

    /// Reads the answer to `DOM.getDocument`. `nil` if there is no document in it.
    init?(reply: [String: Any], maxNodes: Int = 50_000) {
      guard let root = reply["root"] as? [String: Any], root["nodeType"] as? Int == 9 else {
        return nil
      }
      var builder = AgentPageTreeBuilder(tree: Self(empty: root), maxNodes: maxNodes)
      builder.read(root)
      self = builder.tree
    }

    /// Whether it is the text of a script or a style sheet.
    func isCode(_ node: Node) -> Bool {
      guard node.isText, let parent = node.parentIndex else { return false }
      return ["script", "style"].contains(nodes[parent].tag)
    }

    private init(empty root: [String: Any]) {
      address = root["documentURL"] as? String ?? ""
      origin = AgentPageOrigin.of(address)
      rootDocumentId = root["backendNodeId"] as? Int
    }
  }

  private struct AgentPageTreeBuilder {
    /// What a node takes over from the one above it.
    struct Surroundings {
      var parentIndex: Int?
      var documentIndex = 0
      var scopeIndex = 0
      var isInUserAgentShadow = false
      var place = AgentPageTree.Place.page
      var origin: String?
    }

    private static let otherSiteTags: Set<String> = ["fencedframe", "portal", "object", "embed"]
    /// The engine sends no more of a text, and then three dots.
    private static let longestText = 10_000

    var tree: AgentPageTree
    let maxNodes: Int
    /// What still has to be read, the next one last. A page can be so deep that functions calling
    /// themselves would run out of memory.
    private var waiting: [(raw: [String: Any], above: Surroundings)] = []
    /// The numbers of the nodes in a slot. The nodes themselves may come later.
    private var numbersInSlots: [Int: [Int]] = [:]

    init(tree: AgentPageTree, maxNodes: Int) {
      self.tree = tree
      self.maxNodes = maxNodes
    }

    mutating func read(_ root: [String: Any]) {
      waiting = [(root, Surroundings(origin: tree.origin))]
      while let (raw, above) = waiting.popLast() {
        guard tree.nodes.count < maxNodes else {
          tree.isComplete = false
          break
        }
        let node = add(raw, under: above)
        var below = above
        below.parentIndex = node.index
        below.documentIndex = node.documentIndex
        below.scopeIndex = node.scopeIndex
        let parts = styleSheetParts(of: raw, under: below)
        let inside =
          parts.before + children(of: raw, under: below) + shadowRoots(of: raw, under: below)
          + content(of: node, raw, under: below) + parts.after
        waiting.append(contentsOf: inside.reversed())
      }
      fillSlots()
    }

    private mutating func fillSlots() {
      for (slot, numbers) in numbersInSlots {
        let shown = numbers.compactMap { tree.indexByBackendNodeId[$0] }
        tree.slotted[slot] = shown
        for index in shown { tree.slots[index] = slot }
      }
    }

    private mutating func add(
      _ raw: [String: Any], under above: Surroundings
    ) -> AgentPageTree.Node {
      let index = tree.nodes.count
      let kind = Self.kind(of: raw)
      let text = raw["nodeValue"] as? String ?? ""
      let node = AgentPageTree.Node(
        index: index, parentIndex: above.parentIndex, backendNodeId: raw["backendNodeId"] as? Int,
        kind: kind, tag: [.element, .styleSheetPart].contains(kind) ? Self.tag(of: raw) : "",
        text: text, isCut: kind == .text && text.utf16.count >= Self.longestText,
        attributes: Self.attributes(of: raw),
        documentIndex: kind == .document ? index : above.documentIndex,
        scopeIndex: kind == .document || kind == .shadowRoot ? index : above.scopeIndex,
        isInUserAgentShadow: above.isInUserAgentShadow, place: above.place, origin: above.origin)
      tree.nodes.append(node)
      if let parent = node.parentIndex {
        switch kind {
        case .shadowRoot: tree.nodes[parent].shadowRootIndices.append(index)
        case .document: tree.nodes[parent].contentIndex = index
        case .styleSheetPart: tree.nodes[parent].styleSheetPartIndices.append(index)
        default: tree.nodes[parent].childIndices.append(index)
        }
      }
      register(node, raw)
      return node
    }

    private mutating func register(_ node: AgentPageTree.Node, _ raw: [String: Any]) {
      if let id = node.backendNodeId { tree.indexByBackendNodeId[id] = node.index }
      if node.isCut && !tree.isCode(node) { tree.isComplete = false }
      if let attributes = raw["attributes"], !(attributes is [String]) { tree.isComplete = false }
      // The engine says it at the first element of a document, not at the document.
      if node.isElement, let parent = node.parentIndex, tree.nodes[parent].kind == .document {
        tree.documents[parent]?.frameId = raw["frameId"] as? String
      }
      if node.kind == .document {
        tree.documents[node.index] = AgentPageTree.Document(
          address: raw["documentURL"] as? String ?? "", base: Self.base(of: raw))
      }
      if node.tag == "slot", let shown = raw["distributedNodes"] as? [[String: Any]] {
        numbersInSlots[node.index] = shown.compactMap { $0["backendNodeId"] as? Int }
      }
      guard node.isElement, !node.isInUserAgentShadow else { return }
      // To the engine a space is a part of the name.
      if let id = node.attributes["id"], !id.isEmpty {
        if tree.elementsById[node.scopeIndex]?[id] == nil {
          tree.elementsById[node.scopeIndex, default: [:]][id] = node.index
        }
      }
      if node.tag == "label", let target = node.attributes["for"], !target.isEmpty {
        tree.labelsByTarget[node.scopeIndex, default: [:]][target, default: []].append(node.index)
      }
      if node.tag == "title", node.scopeIndex == 0, tree.title == nil, !isInPicture(node) {
        tree.title = Self.nodes(raw["children"]).nodes
          .filter { Self.kind(of: $0) == .text }
          .compactMap { $0["nodeValue"] as? String }.joined()
      }
    }

    /// The elements around a node, the nearest first.
    private func surroundings(of node: AgentPageTree.Node) -> some Sequence<AgentPageTree.Node> {
      sequence(first: node) { $0.parentIndex.map { tree.nodes[$0] } }.dropFirst()
    }

    private func isInPicture(_ node: AgentPageTree.Node) -> Bool {
      surroundings(of: node).contains { $0.tag == "svg" }
    }

    private mutating func children(
      of raw: [String: Any], under surroundings: Surroundings
    ) -> [([String: Any], Surroundings)] {
      let (children, areReadable) = Self.nodes(raw["children"])
      // The engine says how many there are, also if it does not send them.
      if !areReadable || children.count < raw["childNodeCount"] as? Int ?? 0 {
        tree.isComplete = false
      }
      return children.map { ($0, surroundings) }
    }

    private mutating func styleSheetParts(
      of raw: [String: Any], under surroundings: Surroundings
    ) -> (before: [([String: Any], Surroundings)], after: [([String: Any], Surroundings)]) {
      let (parts, areReadable) = Self.nodes(raw["pseudoElements"])
      if !areReadable || parts.contains(where: { $0["pseudoType"] == nil }) {
        tree.isComplete = false
      }
      let all = parts.map { ($0, surroundings) }
      let isAfter = { (part: ([String: Any], Surroundings)) in Self.tag(of: part.0) == "::after" }
      return (all.filter { !isAfter($0) }, all.filter(isAfter))
    }

    private mutating func shadowRoots(
      of raw: [String: Any], under surroundings: Surroundings
    ) -> [([String: Any], Surroundings)] {
      let (roots, areReadable) = Self.nodes(raw["shadowRoots"])
      if !areReadable { tree.isComplete = false }
      return roots.map { root in
        var below = surroundings
        if root["shadowRootType"] as? String == "user-agent" { below.isInUserAgentShadow = true }
        return (root, below)
      }
    }

    // MARK: - Frames

    /// The page inside a frame.
    private mutating func content(
      of element: AgentPageTree.Node, _ raw: [String: Any], under surroundings: Surroundings
    ) -> [([String: Any], Surroundings)] {
      let content = raw["contentDocument"] as? [String: Any]
      guard let (place, origin) = owner(of: element, content: content, under: surroundings) else {
        return []
      }
      guard !element.isInUserAgentShadow else {
        if !isPartOfAForeignFrame(element) { tree.isComplete = false }
        return []
      }
      if place != .page {
        tree.foreignFrames.append(.init(elementIndex: element.index, place: place))
      }
      guard let content else { return [] }
      var below = surroundings
      below.place = place
      below.origin = origin
      return [(content, below)]
    }

    /// The engine builds some kinds of frames out of an element and a frame inside of it.
    private func isPartOfAForeignFrame(_ element: AgentPageTree.Node) -> Bool {
      surroundings(of: element).contains { outer in
        tree.foreignFrames.contains { $0.elementIndex == outer.index }
      }
    }

    /// `nil` if the element is no frame.
    private func owner(
      of element: AgentPageTree.Node, content: [String: Any]?, under surroundings: Surroundings
    ) -> (AgentPageTree.Place, String?)? {
      let isFrame = ["iframe", "frame"].contains(element.tag)
      guard isFrame || Self.otherSiteTags.contains(element.tag) else { return nil }
      let source = Self.trimmed(element.attributes["src"] ?? element.attributes["data"]) ?? ""
      guard isFrame || content != nil || !source.isEmpty || element.attributes["type"] != nil else {
        return nil
      }
      let shown = content?["documentURL"] as? String ?? ""
      if surroundings.place == .notAWebPage || [source, shown].contains(where: Self.isNoWebPage) {
        return (.notAWebPage, nil)
      }
      guard isFrame, let content else { return (.otherSite, nil) }
      let origin = originOfFrame(
        element, source: source, shown: shown, content: content, under: surroundings)
      let isPage = surroundings.place == .page && origin != nil && origin == tree.origin
      return (isPage ? .page : .otherSite, origin)
    }

    private func originOfFrame(
      _ element: AgentPageTree.Node, source: String, shown: String, content: [String: Any],
      under surroundings: Surroundings
    ) -> String? {
      if let sandbox = element.attributes["sandbox"] {
        let rights = sandbox.lowercased().split(whereSeparator: \.isWhitespace)
        guard rights.contains("allow-same-origin") else { return nil }
      }
      let isBlank = shown.isEmpty || Self.isBlank(shown)
      guard isBlank || shown.lowercased() == "about:srcdoc" else {
        return AgentPageOrigin.of(shown)
      }
      // It is about to show another page.
      if isBlank && !source.isEmpty && !Self.isBlank(source) { return nil }
      // It belongs to whoever filled it, and relative addresses in it start where they do there,
      // unless it says itself where they start.
      guard !Self.namesABase(content), let base = Self.base(of: content),
        base == tree.documents[element.documentIndex]?.base
          || AgentPageOrigin.of(base.absoluteString) == surroundings.origin
      else { return nil }
      return surroundings.origin
    }

    /// `nil` if it is no address of a site.
    private static func base(of document: [String: Any]) -> URL? {
      let base = document["baseURL"] as? String ?? ""
      return AgentPageOrigin.of(base) == nil ? nil : URL(string: base)
    }

    /// Whether a `<base href>` in a document says where its relative addresses start.
    private static func namesABase(_ document: [String: Any]) -> Bool {
      var waiting = nodes(document["children"]).nodes
      while let node = waiting.popLast() {
        if tag(of: node) == "base", attributes(of: node)["href"] != nil { return true }
        waiting += nodes(node["children"]).nodes
      }
      return false
    }

    private static func isBlank(_ address: String) -> Bool {
      address.lowercased().hasPrefix("about:blank")
    }

    private static func isNoWebPage(_ address: String) -> Bool {
      guard let scheme = URL(string: address)?.scheme?.lowercased() else { return false }
      return !["http", "https", "about", "data", "blob", "javascript"].contains(scheme)
    }

    // MARK: - What the engine sends

    private static func kind(of raw: [String: Any]) -> AgentPageTree.Node.Kind {
      if raw["shadowRootType"] != nil { return .shadowRoot }
      if raw["pseudoType"] != nil { return .styleSheetPart }
      return switch raw["nodeType"] as? Int {
      case 1: .element
      // The second one is a CDATA section, which an XHTML page shows like any other text.
      case 3, 4: .text
      case 9: .document
      default: .other
      }
    }

    private static func tag(of raw: [String: Any]) -> String {
      if let type = raw["pseudoType"] as? String { return "::" + type }
      return (raw["localName"] as? String ?? "").lowercased()
    }

    /// A list of names and values, one after the other. The first of two equal names counts.
    private static func attributes(of raw: [String: Any]) -> [String: String] {
      let list = raw["attributes"] as? [String] ?? []
      let pairs = stride(from: 0, to: list.count - 1, by: 2).map {
        (list[$0].lowercased(), list[$0 + 1])
      }
      return Dictionary(pairs) { first, _ in first }
    }

    private static func nodes(_ list: Any?) -> (nodes: [[String: Any]], areReadable: Bool) {
      guard let list else { return ([], true) }
      guard let nodes = list as? [[String: Any]] else { return ([], false) }
      return (nodes, true)
    }

    private static func trimmed(_ text: String?) -> String? {
      let text = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return text.isEmpty ? nil : text
    }
  }

  enum AgentPageOrigin {
    /// Scheme, host and port of a web address. `nil` for all others, and for an address that two
    /// programs could understand differently: an odd character in the host arrives here as `%`.
    /// A dot at the end of the host makes it another site, as in the engine.
    static func of(_ address: String) -> String? {
      guard let parts = URLComponents(string: address),
        let scheme = parts.scheme?.lowercased(),
        let defaultPort = ["http": 80, "https": 443][scheme],
        parts.user == nil, parts.password == nil,
        let host = parts.encodedHost?.lowercased(), !host.contains("%"),
        host.contains(where: { $0 != "." })
      else { return nil }
      guard let port = parts.port, port != defaultPort else { return "\(scheme)://\(host)" }
      return "\(scheme)://\(host):\(port)"
    }
  }
#endif
