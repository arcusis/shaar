// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation

  /// Writes a page as a list, one line for everything that a screen reader would name:
  /// `- button "Send" [e14] disabled`.
  struct AgentOutline {
    private(set) var names: AgentElementNames
    private(set) var lines: [String] = []
    /// The page is under 0, each frame under the number of its element.
    private let trees: [Int: AgentScreenReaderTree]
    /// Only what one can act on.
    private let isShort: Bool
    private let maxDepth: Int?

    /// One can act on these. All others are there to be read.
    private static let controls: Set = [
      "button", "checkbox", "colorwell", "combobox", "date", "datetime", "disclosuretriangle",
      "inputtime", "link", "listbox", "menuitem", "menuitemcheckbox", "menuitemradio",
      "menulistoption", "option", "popupbutton", "radio", "searchbox", "slider", "spinbutton",
      "switch", "tab", "textbox", "treeitem",
    ]
    /// These hold others together and say nothing themselves.
    private static let silent: Set = [
      "", "div", "generic", "group", "labeltext", "layouttable", "layouttablecell",
      "layouttablerow", "none", "paragraph", "presentation", "rootwebarea", "rowgroup", "section",
      "strong", "emphasis",
    ]
    /// Their text comes a second time, from the node around them.
    private static let doubled: Set = ["inlinetextbox", "listmarker", "linebreak"]

    init(
      trees: [Int: AgentScreenReaderTree], isShort: Bool, names: AgentElementNames,
      maxDepth: Int? = nil
    ) {
      self.maxDepth = maxDepth
      self.trees = trees
      self.isShort = isShort
      self.names = names
    }

    /// Depth counts printed ancestors. Ignored wrappers never consume a level.
    @discardableResult
    mutating func write(root element: Int? = nil) -> Bool {
      if let element {
        for tree in trees.values {
          if let node = tree.nodes.values.first(where: { $0.element == element }) {
            write(node.id, of: tree, depth: 0, around: nil)
            return true
          }
        }
        return false
      }
      if let page = trees[0], let root = page.root {
        write(root, of: page, depth: 0, around: nil)
      }
      return true
    }

    /// Only the line of this element, or of the one with the focus.
    mutating func line(of element: Int?) -> String? {
      let node = trees.values.lazy.flatMap(\.nodes.values).first {
        guard let element else {
          return $0.states.contains("focused") && Self.controls.contains($0.role)
        }
        return $0.element == element && !$0.isIgnored
      }
      guard let node, line(for: node, depth: 0, around: nil) else { return nil }
      return lines.popLast().map { String($0.dropFirst(2)) }
    }

    /// - Parameter around: The nearest node that was written or could be clicked.
    private mutating func write(
      _ id: String, of tree: AgentScreenReaderTree, depth: Int,
      around: AgentScreenReaderTree.Node?
    ) {
      guard let node = tree.nodes[id], !Self.doubled.contains(node.role) else { return }
      let isWritten = line(for: node, depth: depth, around: around)
      if isWritten && depth == maxDepth { return }
      let next = isWritten || !node.isIgnored ? node : around
      for child in node.children {
        write(child, of: tree, depth: isWritten ? depth + 1 : depth, around: next)
      }
      guard let element = node.element, let frame = trees[element], let root = frame.root else {
        return
      }
      write(root, of: frame, depth: isWritten ? depth + 1 : depth, around: nil)
    }

    private mutating func line(
      for node: AgentScreenReaderTree.Node, depth: Int, around: AgentScreenReaderTree.Node?
    ) -> Bool {
      if node.isIgnored { return false }
      if node.role == "statictext" { return text(node, depth: depth, around: around) }
      let isControl =
        Self.controls.contains(node.role) || node.isFocusable && node.role != "rootwebarea"
      let isFrame = node.role.hasPrefix("iframe")
      guard isControl || isFrame || !isShort && !Self.silent.contains(node.role) else {
        return false
      }
      var parts = [node.role]
      if !node.name.isEmpty { parts.append(Self.quoted(node.name)) }
      if let element = node.element { parts.append("[\(names.name(for: element))]") }
      parts += node.states
      if !node.value.isEmpty, node.value != node.name {
        parts.append("value=" + Self.quoted(node.value))
      }
      if !isShort, let url = node.url, node.role == "link" { parts.append("url=" + url) }
      if isFrame, node.element.flatMap({ trees[$0] }) == nil {
        parts.append("(of another site, its content is not listed)")
      }
      add(parts, depth)
      return true
    }

    /// A text that is the name of what is around it was written there. All others get a name,
    /// because many pages let one click or drag what only looks like a text to a screen reader.
    private mutating func text(
      _ node: AgentScreenReaderTree.Node, depth: Int, around: AgentScreenReaderTree.Node?
    ) -> Bool {
      if isShort || node.name.isEmpty || around?.name.contains(node.name) == true { return false }
      var parts = ["text", Self.quoted(node.name)]
      // A text that a style draws has no number of its own.
      let box = around?.role == "generic" ? around?.element : nil
      if let element = node.element ?? box { parts.append("[\(names.name(for: element))]") }
      add(parts, depth)
      return true
    }

    private mutating func add(_ parts: [String], _ depth: Int) {
      lines.append(String(repeating: "  ", count: depth) + "- " + parts.joined(separator: " "))
    }

    private static func quoted(_ text: String) -> String {
      "\"" + text.replacing("\"", with: "\\\"") + "\""
    }
  }
#endif
