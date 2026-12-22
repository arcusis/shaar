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
      enum Kind: Equatable, Sendable { case element, text, document, shadowRoot, other }

      let index: Int
      let parentIndex: Int?
      /// The number that the engine knows this node by.
      let backendNodeId: Int?
      let kind: Kind
      /// In small letters, and empty if this is no element.
      let tag: String
      let text: String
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
        // What is inside a template is not part of the page.
        guard node.tag != "template" else { continue }
        var below = above
        below.parentIndex = node.index
        below.documentIndex = node.documentIndex
        below.scopeIndex = node.scopeIndex
        let inside =
          children(of: raw, under: below) + shadowRoots(of: raw, under: below)
          + content(of: node, raw, under: below)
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
      let node = AgentPageTree.Node(
        index: index, parentIndex: above.parentIndex, backendNodeId: raw["backendNodeId"] as? Int,
        kind: kind, tag: kind == .element ? Self.tag(of: raw) : "",
        text: raw["nodeValue"] as? String ?? "", attributes: Self.attributes(of: raw),
        documentIndex: kind == .document ? index : above.documentIndex,
        scopeIndex: kind == .document || kind == .shadowRoot ? index : above.scopeIndex,
        isInUserAgentShadow: above.isInUserAgentShadow, place: above.place, origin: above.origin)
      tree.nodes.append(node)
      if let parent = node.parentIndex {
        switch kind {
        case .shadowRoot: tree.nodes[parent].shadowRootIndices.append(index)
        case .document: tree.nodes[parent].contentIndex = index
        default: tree.nodes[parent].childIndices.append(index)
        }
      }
      register(node, raw)
      return node
    }

    private mutating func register(_ node: AgentPageTree.Node, _ raw: [String: Any]) {
      if let id = node.backendNodeId { tree.indexByBackendNodeId[id] = node.index }
      // What a style sheet adds before or after an element is a part of it.
      for part in Self.nodes(raw["pseudoElements"]).nodes {
        if let id = part["backendNodeId"] as? Int { tree.indexByBackendNodeId[id] = node.index }
      }
      // The engine says it at the first element of a document, not at the document.
      if node.isElement, let parent = node.parentIndex, tree.nodes[parent].kind == .document {
        tree.documents[parent]?.frameId = raw["frameId"] as? String
      }
      if node.kind == .document {
        let base = raw["baseURL"] as? String ?? ""
        tree.documents[node.index] = AgentPageTree.Document(
          address: raw["documentURL"] as? String ?? "",
          base: AgentPageOrigin.of(base) == nil ? nil : URL(string: base))
      }
      if node.tag == "slot", let shown = raw["distributedNodes"] as? [[String: Any]] {
        numbersInSlots[node.index] = shown.compactMap { $0["backendNodeId"] as? Int }
      }
      guard node.isElement, !node.isInUserAgentShadow else { return }
      if let id = Self.trimmed(node.attributes["id"]) {
        if tree.elementsById[node.scopeIndex]?[id] == nil {
          tree.elementsById[node.scopeIndex, default: [:]][id] = node.index
        }
      }
      if node.tag == "label", let target = Self.trimmed(node.attributes["for"]) {
        tree.labelsByTarget[node.scopeIndex, default: [:]][target, default: []].append(node.index)
      }
      let isInPicture = node.parentIndex.map { tree.nodes[$0].tag == "svg" } ?? false
      if node.tag == "title", node.documentIndex == 0, !isInPicture, tree.title == nil {
        tree.title = Self.nodes(raw["children"]).nodes
          .filter { Self.kind(of: $0) == .text }
          .compactMap { $0["nodeValue"] as? String }.joined()
      }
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
      guard !element.isInUserAgentShadow,
        let (place, origin) = owner(of: element, content: content, under: surroundings)
      else { return [] }
      if place != .page {
        tree.foreignFrames.append(.init(elementIndex: element.index, place: place))
      }
      guard let content else { return [] }
      var below = surroundings
      below.place = place
      below.origin = origin
      return [(content, below)]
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
      if shown.lowercased() == "about:srcdoc" { return surroundings.origin }
      guard shown.isEmpty || Self.isBlank(shown) else { return AgentPageOrigin.of(shown) }
      // An empty frame belongs to the page around it, unless it is about to show another one.
      guard !source.isEmpty, !Self.isBlank(source) else { return surroundings.origin }
      let base = tree.documents[element.documentIndex]?.base
      return URL(string: source, relativeTo: base).flatMap {
        AgentPageOrigin.of($0.absoluteString)
      }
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
      return switch raw["nodeType"] as? Int {
      case 1: .element
      case 3: .text
      case 9: .document
      default: .other
      }
    }

    private static func tag(of raw: [String: Any]) -> String {
      (raw["localName"] as? String ?? "").lowercased()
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
    static func of(_ address: String) -> String? {
      guard let parts = URLComponents(string: address),
        let scheme = parts.scheme?.lowercased(),
        let defaultPort = ["http": 80, "https": 443][scheme],
        parts.user == nil, parts.password == nil,
        var host = parts.encodedHost?.lowercased(), !host.contains("%")
      else { return nil }
      while host.hasSuffix(".") { host.removeLast() }
      guard !host.isEmpty else { return nil }
      guard let port = parts.port, port != defaultPort else { return "\(scheme)://\(host)" }
      return "\(scheme)://\(host):\(port)"
    }
  }
#endif
