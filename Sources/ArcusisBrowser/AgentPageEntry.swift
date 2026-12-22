// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation

  /// The row, the entry of a list or the dialog that an element belongs to. "Delete" alone does not
  /// say what would be deleted, and a page can use a row again for something else.
  struct AgentPageEntry: Equatable, Sendable {
    let backendNodeId: Int
    /// Everything written in it besides the element and other buttons. Also what is hidden now,
    /// because pointing at a row often shows and hides parts of it.
    let text: String
  }

  extension AgentPage {
    private static let tagsOfEntries: Set<String> = ["article", "dialog", "li", "tr"]
    private static let rolesOfEntries: Set<String> = [
      "alertdialog", "article", "dialog", "listitem", "option", "row", "treeitem",
    ]

    /// `nil` if the element says by itself what it is, or if nothing short enough is around it.
    func entry(of node: Node) -> AgentPageEntry? {
      guard !takesClicks(node) else { return nil }
      let around = surroundings(of: node)
      let named = around.first {
        Self.tagsOfEntries.contains($0.tag) || $0.role.map(Self.rolesOfEntries.contains) ?? false
      }
      let unnamed = isLink(node) ? nil : around.first { namesSomething.contains($0.index) }
      return [named, unnamed].lazy.compactMap { $0.flatMap { entry(at: $0, around: node) } }
        .first { !$0.text.isEmpty }
    }

    /// `nil` if the element is not in it any more.
    func entry(_ number: Int, of element: Int) -> AgentPageEntry? {
      guard let node = tree.node(element) else { return nil }
      return surroundings(of: node).first { $0.backendNodeId == number }
        .flatMap { entry(at: $0, around: node) }
    }

    /// What the user sees beside the element, for the question about it.
    func textBeside(_ element: AgentPageElement) -> String? {
      guard let number = element.entry?.backendNodeId, let entry = tree.node(number),
        let node = tree.node(element.backendNodeId)
      else { return nil }
      let shown = text(in: entry, besides: { isNoName($0, for: node) }, where: isVisible).text
      guard !shown.isEmpty else { return nil }
      return isSecretText(shown) ? AgentPageText.withheld : shown
    }

    private func entry(at place: Node, around node: Node) -> AgentPageEntry? {
      guard let number = place.backendNodeId else { return nil }
      let all = text(in: place, besides: { isNoName($0, for: node) })
      return all.isCut ? nil : AgentPageEntry(backendNodeId: number, text: all.text)
    }

    /// The element itself, and what one can do or fill in beside it. A link is often the name.
    private func isNoName(_ other: Node, for node: Node) -> Bool {
      other.index == node.index || isControl(other) && !isLink(other) && !takesClicks(other)
    }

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
