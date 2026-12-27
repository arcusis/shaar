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
    private let origin: URL?
    private let pointers: Set<Int>
    private let visible: Set<Int>?

    private static let landmarks: Set = [
      "heading", "banner", "complementary", "contentinfo", "form", "main", "navigation",
      "region", "search", "dialog", "alertdialog",
    ]
    private static let defaults: Set = ["checked=false", "expanded=false", "pressed=false"]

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
      maxDepth: Int? = nil, url: String? = nil, pointers: Set<Int> = [], visible: Set<Int>? = nil
    ) {
      self.origin = url.flatMap { URL(string: $0) }
      self.pointers = pointers
      self.visible = visible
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
      let shown = isVisible(node)
      // CSS-only buttons often have an ignored wrapper and a separate AX text node.
      // Keep the wrapper's backend ID, including in controls-only outlines.
      if shown, let element = node.element, pointers.contains(element),
        node.name.isEmpty, node.children.count == 1, let id = node.children.first,
        let label = tree.nodes[id], label.role == "statictext", !label.isIgnored,
        !label.name.isEmpty, !isTarget(label), Self.silent.contains(node.role)
      {
        add(["text", Self.quoted(label.name), "[\(names.name(for: element))]"], depth)
        return
      }
      let isWritten = shown && line(for: node, depth: depth, around: around)
      if isWritten && depth == maxDepth { return }
      if isWritten && ["combobox", "listbox", "popupbutton"].contains(node.role),
        let options = options(of: node, in: tree), !options.isEmpty
      {
        lines[lines.count - 1] += " options=[" + options.joined(separator: ", ") + "]"
        return
      }
      let nextDepth = isWritten ? depth + 1 : depth
      let parent = isWritten ? node : around
      var words: [String] = []
      for child in node.children {
        if let text = tree.nodes[child], text.role == "statictext", !isTarget(text) {
          if !isShort, !text.isIgnored, isVisible(text), !text.name.isEmpty {
            words.append(text.name)
          }
          continue
        }
        addText(&words, depth: nextDepth, parent: parent)
        write(child, of: tree, depth: nextDepth, around: parent)
      }
      addText(&words, depth: nextDepth, parent: parent)
      guard shown, let element = node.element, let frame = trees[element], let root = frame.root
      else {
        return
      }
      write(root, of: frame, depth: nextDepth, around: nil)
    }

    /// Fold only option-only subtrees. A custom combobox may also contain editable controls.
    private func options(of node: AgentScreenReaderTree.Node, in tree: AgentScreenReaderTree)
      -> [String]?
    {
      var result: [String] = []
      for id in node.children {
        guard let child = tree.nodes[id] else { continue }
        if ["option", "menulistoption"].contains(child.role) {
          if !child.isIgnored {
            let state = child.states.filter { $0 == "selected" || $0 == "disabled" }
            result.append(([Self.quoted(child.name)] + state).joined(separator: " "))
          }
        } else if child.isIgnored || ["group", "generic", "menulistpopup"].contains(child.role) {
          guard let nested = options(of: child, in: tree) else { return nil }
          result += nested
        } else {
          return nil
        }
      }
      return result
    }

    private func isVisible(_ node: AgentScreenReaderTree.Node) -> Bool {
      guard let visible, let element = node.element else { return true }
      return visible.contains(element)
    }

    private func isTarget(_ node: AgentScreenReaderTree.Node) -> Bool {
      Self.controls.contains(node.role) || node.isFocusable && node.role != "rootwebarea"
        || node.element.map(pointers.contains) == true
    }

    private mutating func line(
      for node: AgentScreenReaderTree.Node, depth: Int, around: AgentScreenReaderTree.Node?
    ) -> Bool {
      guard !node.isIgnored else { return false }
      let target = isTarget(node)
      let isFrame = node.role.hasPrefix("iframe")
      if node.role == "statictext" && !target {
        guard !isShort, !node.name.isEmpty, around?.name != node.name else { return false }
        add(["text", Self.quoted(node.name)], depth)
        return true
      }
      guard target || isFrame || !isShort && !Self.silent.contains(node.role) else {
        return false
      }
      var parts = [node.role == "statictext" ? "text" : node.role]
      if !node.name.isEmpty { parts.append(Self.quoted(node.name)) }
      if target || !node.name.isEmpty && Self.landmarks.contains(node.role),
        let element = node.element
      {
        parts.append("[\(names.name(for: element))]")
      }
      parts += node.states.filter { !Self.defaults.contains($0) }
      if !node.value.isEmpty, node.value != node.name {
        parts.append("value=" + Self.quoted(node.value))
      }
      if !isShort, let url = node.url, node.role == "link" {
        parts.append("url=" + relativeLink(url))
      }
      if isFrame, node.element.flatMap({ trees[$0] }) == nil {
        parts.append("(of another site, its content is not listed)")
      }
      add(parts, depth)
      return true
    }

    private func relativeLink(_ link: String) -> String {
      if link.prefix(5).lowercased() == "data:" { return "data:…" }
      guard let origin, let url = URLComponents(string: link),
        let scheme = url.scheme?.lowercased(),
        ["https", "http"].contains(scheme), scheme == origin.scheme?.lowercased(),
        let host = url.host, host.lowercased() == origin.host?.lowercased(),
        url.user == nil, url.password == nil
      else { return link }
      let port = scheme == "https" ? 443 : 80
      guard (url.port ?? port) == (origin.port ?? port), !url.percentEncodedPath.hasPrefix("//")
      else { return link }
      return (url.percentEncodedPath.isEmpty ? "/" : url.percentEncodedPath)
        + (url.percentEncodedQuery.map { "?" + $0 } ?? "")
        + (url.percentEncodedFragment.map { "#" + $0 } ?? "")
    }

    private mutating func addText(
      _ words: inout [String], depth: Int, parent: AgentScreenReaderTree.Node?
    ) {
      guard !words.isEmpty else { return }
      let name = words.joined(separator: " ")
      words.removeAll(keepingCapacity: true)
      if name != parent?.name { add(["text", Self.quoted(name)], depth) }
    }

    private mutating func add(_ parts: [String], _ depth: Int) {
      lines.append(String(repeating: "  ", count: depth) + "- " + parts.joined(separator: " "))
    }

    private static func quoted(_ text: String) -> String {
      "\"" + text.replacing("\"", with: "\\\"") + "\""
    }
  }
#endif
