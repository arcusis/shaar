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
    /// Whether a long article around the element has no title that could be shown.
    let isInUntitledArticle: Bool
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

  /// Many pages put everything they show into one `article`, so all of it would change with every
  /// clock on the page. Its headings and its label say which one it is.
  struct AgentArticleTitle: Sendable {
    /// Of all headings, also those that nobody sees now.
    fileprivate(set) var values: [Int] = []
    /// What the question shows.
    fileprivate(set) var shown = ""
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
    private static let tagsOfHeadings: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]
    private static let tagsOfLists: Set<String> = ["menu", "ol", "table", "ul"]
    private static let rolesOfLists: Set<String> = [
      "grid", "list", "listbox", "menu", "table", "tree", "treegrid",
    ]

    /// `nil` if the element says by itself what it is, or if nothing small enough is around it.
    func entry(of node: Node) -> AgentPageEntry? { entry(for: rows(around: node)) }

    /// The nearest one first. A list can stand in a row of a table, and then only both rows
    /// together say what the element belongs to.
    private func rows(around node: Node) -> [Node] {
      guard !takesClicks(node) else { return [] }
      let around = surroundings(of: node)
      let named = around.filter {
        Self.is($0, Self.tagsOfEntries, Self.rolesOfEntries) && saysMore($0, than: node)
      }
      if let nearest = named.first {
        return [nearest] + named.dropFirst()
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

    /// `nil` if the element is not in it any more.
    func entry(_ number: Int, of element: Int) -> AgentPageEntry? {
      guard let node = tree.node(element) else { return nil }
      let rows = rows(around: node)
      if let last = rows.firstIndex(where: { $0.backendNodeId == number }) {
        return entry(for: Array(rows[...last]))
      }
      return surroundings(of: node).first { $0.backendNodeId == number }.flatMap {
        entry(for: [$0])
      }
    }

    /// All of the nearest one counts, and all of the others besides long articles.
    private func entry(for rows: [Node]) -> AgentPageEntry? {
      guard let number = rows.last?.backendNodeId else { return nil }
      var hasher = Hasher()
      for (position, row) in rows.enumerated() {
        if position > 0, let title = titlesOfLongArticles[row.index] {
          hasher.combine(title.values)
        } else {
          hasher.combine(contents[row.index].value)
        }
      }
      return .init(backendNodeId: number, content: hasher.finalize())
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
        [self.text(ofNearest: nearest, besides: node)]
        + zip(rows.dropFirst(), rows).map { self.text(in: $0, around: $1, for: node) }
      let text = shown.filter { !$0.isEmpty }.joined(separator: ", ")
      guard !text.isEmpty else { return nil }
      return AgentTextBeside(
        text: isSecretText(text) ? AgentPageText.withheld : text,
        isInUntitledArticle: rows.dropFirst().contains {
          titlesOfLongArticles[$0.index]?.shown.isEmpty == true
        },
        isInDialog: Self.is(nearest, ["dialog"], ["alertdialog", "dialog"]))
    }

    /// The title of a long article can be a picture.
    private func text(ofNearest row: Node, besides node: Node) -> String {
      let text = shownText(in: row, besides: node, for: node)
      let title = titlesOfLongArticles[row.index]?.shown ?? ""
      return text.contains(title) || title.isEmpty ? text : "\(title), \(text)"
    }

    /// What tells a row from others like it. The other rows of the list in it would only confuse.
    private func text(in row: Node, around inner: Node, for node: Node) -> String {
      if let title = titlesOfLongArticles[row.index] { return title.shown }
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

    func findTitlesOfLongArticles() -> [Int: AgentArticleTitle] {
      var titles: [Int: AgentArticleTitle] = [:]
      for node in tree.nodes where Self.is(node, ["article"], ["article"]) {
        guard contents[node.index].size >= Self.largestUnnamedEntry else { continue }
        let label = name(of: node) ?? ""
        titles[node.index] = AgentArticleTitle(values: label.isEmpty ? [] : [label.hashValue])
      }
      guard !titles.isEmpty else { return [:] }
      for heading in tree.nodes where isHeading(heading) {
        let shown = shownTitle(heading)
        for article in surroundings(of: heading) where titles[article.index] != nil {
          titles[article.index]?.values.append(contents[heading.index].value)
          if titles[article.index]?.shown.isEmpty == true { titles[article.index]?.shown = shown }
        }
      }
      for (index, title) in titles where title.shown.isEmpty {
        titles[index]?.shown = name(of: tree.nodes[index]) ?? ""
      }
      return titles
    }

    func isHeading(_ node: Node) -> Bool { Self.is(node, Self.tagsOfHeadings, ["heading"]) }

    private func shownTitle(_ heading: Node) -> String {
      let shown = text(in: heading, where: isVisible).text
      return shown.isEmpty ? names(in: heading, besides: heading) : shown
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
