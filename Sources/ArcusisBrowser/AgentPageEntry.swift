// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation

  /// The row, the entry of a list or the dialog that an element belongs to. "Delete" alone does not
  /// say what would be deleted, and a page can use a row again for something else.
  struct AgentPageEntry: Equatable, Sendable {
    /// Of the outermost one, because a row can stand in another row.
    let backendNodeId: Int
    /// Stands for everything that names something in it.
    let content: Int
  }

  /// What the user sees beside an element.
  struct AgentTextBeside: Equatable, Sendable {
    let text: String
    let isInDialog: Bool
  }

  /// What names something in an element, worked out once for every element of a page.
  struct AgentPageContent: Sendable {
    /// Two places say the same if this is the same. It counts only while Shaar runs.
    fileprivate(set) var value = 0
    /// How many texts and names there are.
    fileprivate(set) var count = 0
    fileprivate(set) var size = 0
  }

  extension AgentPage {
    private static let tagsOfEntries: Set<String> = ["article", "dialog", "li", "tr"]
    private static let rolesOfEntries: Set<String> = [
      "alertdialog", "article", "dialog", "listitem", "option", "row", "treeitem",
    ]
    /// Whatever is larger and does not say that it is a row is a part of the page, not one of
    /// its rows.
    private static let largestUnnamedEntry = 4_096
    /// Far more than a question shows, so that the window knows when a row goes on.
    private static let longestTextOfRow = 20_000
    private static let tagsOfLists: Set<String> = ["menu", "ol", "table", "ul"]
    private static let rolesOfLists: Set<String> = [
      "grid", "list", "listbox", "menu", "table", "tree", "treegrid",
    ]

    /// `nil` if the element says by itself what it is, or if nothing small enough is around it.
    func entry(of node: Node) -> AgentPageEntry? { rows(around: node).last.flatMap(entry(at:)) }

    /// The nearest one first. A list can stand in a row of a table, and then only both rows
    /// together say what the element belongs to.
    private func rows(around node: Node) -> [Node] {
      guard !takesClicks(node) else { return [] }
      let around = surroundings(of: node)
      let named = around.filter {
        Self.is($0, Self.tagsOfEntries, Self.rolesOfEntries) && saysMore($0, than: node)
      }
      if let nearest = named.first {
        return [nearest] + named.dropFirst().filter { !isWholePage($0) }
      }
      guard !isLink(node) else { return [] }
      let withText = around.first { namesSomething.contains($0.index) }
      let withAnything = around.first { saysMore($0, than: node) }
      return [withText, withAnything].lazy.compactMap { $0 }
        .first { saysMore($0, than: node) && contents[$0.index].size < Self.largestUnnamedEntry }
        .map { [$0] } ?? []
    }

    private static func `is`(_ node: Node, _ tags: Set<String>, _ roles: Set<String>) -> Bool {
      tags.contains(node.tag) || node.role.map(roles.contains) ?? false
    }

    /// Many pages put everything they show into one `article`.
    private func isWholePage(_ row: Node) -> Bool {
      Self.is(row, ["article"], ["article"])
        && contents[row.index].size >= Self.largestUnnamedEntry
    }

    /// `nil` if the element is not in it any more.
    func entry(_ number: Int, of element: Int) -> AgentPageEntry? {
      guard let node = tree.node(element) else { return nil }
      return surroundings(of: node).first { $0.backendNodeId == number }.flatMap(entry(at:))
    }

    private func entry(at place: Node) -> AgentPageEntry? {
      place.backendNodeId.map { .init(backendNodeId: $0, content: contents[place.index].value) }
    }

    private func saysMore(_ place: Node, than node: Node) -> Bool {
      contents[place.index].count > contents[node.index].count
    }

    // MARK: - For the question

    /// What the user sees beside the element, and then in the rows around its own row.
    func textBeside(_ element: AgentPageElement) -> AgentTextBeside? {
      guard element.entry != nil, let node = tree.node(element.backendNodeId) else { return nil }
      let rows = rows(around: node)
      guard let nearest = rows.first else { return nil }
      let shown =
        [shownText(in: nearest, besides: node, for: node)]
        + zip(rows.dropFirst(), rows).map { text(in: $0, around: $1, for: node) }
      let text = shown.filter { !$0.isEmpty }.joined(separator: ", ")
      guard !text.isEmpty else { return nil }
      return AgentTextBeside(
        text: isSecretText(text) ? AgentPageText.withheld : text,
        isInDialog: Self.is(nearest, ["dialog"], ["alertdialog", "dialog"]))
    }

    /// What tells a row from others like it. The other rows of the list in it would only confuse.
    private func text(in row: Node, around inner: Node, for node: Node) -> String {
      let list = surroundings(of: inner).prefix { $0.index != row.index }
        .first { Self.is($0, Self.tagsOfLists, Self.rolesOfLists) }
      return shownText(in: row, besides: list ?? inner, for: node)
    }

    /// If there is nothing but buttons and pictures, it is their names.
    private func shownText(in row: Node, besides part: Node, for node: Node) -> String {
      let isLeftOut = { (other: Node) in other.index == part.index || isNoName(other, for: node) }
      let shown = text(
        in: row, atMost: Self.longestTextOfRow, ofNodes: .max, besides: isLeftOut, where: isVisible
      ).text
      return shown.isEmpty ? names(in: row, besides: part) : shown
    }

    private func names(in entry: Node, besides node: Node) -> String {
      var names = [entry.attributes["aria-label"] ?? ""]
      var waiting = Array(shownChildren(of: entry).reversed())
      while let index = waiting.popLast() {
        let next = tree.nodes[index]
        guard index != node.index else { continue }
        if isControl(next) || ["img", "svg"].contains(next.tag) {
          names.append(name(of: next) ?? "")
        } else {
          waiting += shownChildren(of: next).reversed()
        }
      }
      return names.map { Self.clean($0) }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// The element itself, and what one can do or fill in beside it. A link is often the name.
    private func isNoName(_ other: Node, for node: Node) -> Bool {
      other.index == node.index || isControl(other) && !isLink(other) && !takesClicks(other)
    }

    // MARK: - For comparing

    private static let attributesWithNames = ["alt", "aria-label", "href", "title", "xlink:href"]

    /// Also what is hidden now, because pointing at a row often shows and hides parts of it. What
    /// somebody has typed into a field is no name. Everything comes after the one it is in, so the
    /// last ones are looked at first.
    func findContents() -> [AgentPageContent] {
      var contents = Array(repeating: AgentPageContent(), count: tree.nodes.count)
      for node in tree.nodes.reversed() where !tree.isCode(node) && !node.isInUserAgentShadow {
        let own = ownNames(of: node)
        let inside =
          node.isField
          ? []
          : (node.styleSheetPartIndices + node.childIndices + node.shadowRootIndices)
            .map { contents[$0] }.filter { $0.count > 0 }
        contents[node.index] = Self.content(own, inside)
      }
      return contents
    }

    private func ownNames(of node: Node) -> [String] {
      if let written = writtenText(node) {
        return written.contains { !$0.isWhitespace } ? [written] : []
      }
      let isButton = ["button", "reset", "submit"].contains(node.inputType)
      return (Self.attributesWithNames + (isButton ? ["value"] : []))
        .compactMap { name in node.attributes[name].map { "\(name)=\($0)" } }
    }

    private static func content(
      _ own: [String], _ inside: [AgentPageContent]
    ) -> AgentPageContent {
      // A box around a text says nothing of its own.
      if own.isEmpty && inside.count < 2 { return inside.first ?? AgentPageContent() }
      var hasher = Hasher()
      hasher.combine(own)
      hasher.combine(inside.map(\.value))
      return AgentPageContent(
        value: hasher.finalize(), count: own.count + inside.reduce(0) { $0 + $1.count },
        size: (own.map(\.utf8.count) + inside.map(\.size)).reduce(0, +))
    }

    // MARK: - Links and words

    private func isLink(_ node: Node) -> Bool { node.hasAddress || node.role == "link" }

    /// Elements in which something is shown that can be a name. Everything comes after the one it
    /// is in, so the last ones are looked at first.
    func findNames() -> Set<Int> {
      var found: Set<Int> = []
      for node in tree.nodes.reversed() {
        let isName = found.contains(node.index) || isShown[node.index] && isWord(node)
        guard isName, let parent = node.parentIndex, !isControl(node) || isLink(node) else {
          continue
        }
        found.insert(parent)
      }
      return found
    }

    private func isWord(_ node: Node) -> Bool {
      writtenText(node)?.contains { $0.isLetter || $0.isNumber } ?? false
    }
  }

  extension AgentPageTree {
    func node(_ backendNodeId: Int) -> Node? {
      indexByBackendNodeId[backendNodeId].map { nodes[$0] }
    }
  }
#endif
