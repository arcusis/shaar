// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import Testing

  @testable import ArcusisBrowser

  /// A small well-formed page, as the engine describes it.
  ///
  /// What is inside an `iframe` is the page that the frame shows, at the address in `shows` or else
  /// in `src`. A frame with `shows="nothing"` is one that the engine keeps in another process. An
  /// empty frame was filled by the page around it, or else by the one at the address in `filler`.
  /// An element `shadow` is a shadow root of the element around it, of the kind in `kind`, and a
  /// `slot` in it shows what the element around it has for it. The attributes `marker`, `before`
  /// and `after` hold what a style sheet writes there.
  struct AgentPageSample {
    /// The answer to `DOM.getDocument`.
    let document: [String: Any]
    private var nodes: [Int: [String: Any]] = [:]

    init(
      _ body: String, at address: String, title: String = "", rootNumber: Int = 1
    ) throws {
      let site = AgentPageOrigin.of(address) ?? ""
      let head = title.isEmpty ? "" : "<head><title>\(title)</title></head>"
      let page = try XMLDocument(xmlString: "<html>\(head)<body>\(body)</body></html>")
      var found: [Int: [String: Any]] = [:]
      var lastID = 1
      // What the slots of the shadow root that is being read can show.
      var shownInSlots: [[[String: Any]]] = []
      func nextID() -> Int {
        lastID += 1
        return lastID
      }
      func pageInFrame(_ frame: XMLElement, _ children: [[String: Any]]) -> [String: Any]? {
        let source = frame.attribute(forName: "src")?.stringValue
        let shown = frame.attribute(forName: "shows")?.stringValue ?? source ?? "about:blank"
        guard shown != "nothing" else { return nil }
        let html = Self.element("html", id: nextID(), children, frame: "frame of \(shown)")
        let filler = frame.attribute(forName: "filler")?.stringValue
        return Self.document(
          at: shown.hasPrefix("/") ? site + shown : shown,
          base: filler ?? Self.base(of: frame, on: site) ?? address, id: nextID(), [html])
      }
      func node(_ item: XMLNode) -> [String: Any]? {
        let id = nextID()
        if item.kind == .text {
          return [
            "nodeType": 3, "nodeName": "#text", "nodeValue": item.stringValue ?? "",
            "backendNodeId": id,
          ]
        }
        guard let element = item as? XMLElement, let tag = element.name else { return nil }
        let isShadow = { (item: XMLNode) in item.name == "shadow" }
        let children = (element.children ?? []).filter { !isShadow($0) }.compactMap(node)
        shownInSlots.append(children)
        let shadows = (element.children ?? []).filter(isShadow).compactMap(node)
        shownInSlots.removeLast()
        var result: [String: Any] = [
          "nodeType": 1, "nodeName": tag.uppercased(), "localName": tag, "backendNodeId": id,
          "attributes": (element.attributes ?? []).flatMap {
            [$0.name ?? "", $0.stringValue ?? ""]
          },
        ]
        let parts = ["marker", "before", "after"].filter {
          element.attribute(forName: $0) != nil
        }
        if !parts.isEmpty {
          result["pseudoElements"] = parts.map {
            ["nodeType": 1, "localName": "::" + $0, "pseudoType": $0, "backendNodeId": nextID()]
          }
        }
        if tag == "shadow" {
          result["nodeType"] = 11
          result["shadowRootType"] = element.attribute(forName: "kind")?.stringValue ?? "open"
        }
        if !shadows.isEmpty { result["shadowRoots"] = shadows }
        if tag == "html" { result["frameId"] = "root" }
        if tag == "slot" {
          let name = element.attribute(forName: "name")?.stringValue ?? ""
          result["distributedNodes"] = (shownInSlots.last(where: { !$0.isEmpty }) ?? [])
            .filter { Self.value(of: "slot", $0) ?? "" == name }
            .map { ["backendNodeId": $0["backendNodeId"] ?? 0] }
        }
        if tag == "iframe" {
          result["contentDocument"] = pageInFrame(element, children)
        } else {
          result["childNodeCount"] = children.count
          result["children"] = children
        }
        found[id] = result
        return result
      }
      let html = try #require(page.rootElement())
      let root = try #require(node(html))
      document = ["root": Self.document(at: address, base: address, id: rootNumber, [root])]
      nodes = found
    }

    private static func document(
      at address: String, base: String, id: Int, _ children: [[String: Any]]
    ) -> [String: Any] {
      [
        "nodeType": 9, "nodeName": "#document", "backendNodeId": id, "documentURL": address,
        "baseURL": base, "childNodeCount": children.count, "children": children,
      ]
    }

    /// The address of the frame, or else of the next one around it that has one. `nil` if only the
    /// page has one.
    private static func base(of frame: XMLNode, on site: String) -> String? {
      guard let element = frame as? XMLElement else { return nil }
      let shown = ["shows", "src"].lazy.compactMap { element.attribute(forName: $0)?.stringValue }
      if element.name == "iframe", let shown = shown.first, !shown.hasPrefix("about:") {
        return shown.hasPrefix("/") ? site + shown : shown
      }
      return element.parent.flatMap { base(of: $0, on: site) }
    }

    private static func element(
      _ tag: String, id: Int, _ children: [[String: Any]], frame: String
    ) -> [String: Any] {
      [
        "nodeType": 1, "localName": tag, "backendNodeId": id, "frameId": frame,
        "childNodeCount": children.count, "children": children,
      ]
    }

    private static func value(of attribute: String, _ node: [String: Any]) -> String? {
      let list = node["attributes"] as? [String] ?? []
      return list.firstIndex(of: attribute).map { list[$0 + 1] }
    }

    /// The answer to `DOM.describeNode`.
    func description(of backendNodeID: Int) -> [String: Any]? {
      nodes[backendNodeID].map { ["node": $0] }
    }

    /// The number of the element with this label.
    func number(of label: String) throws -> Int {
      let match = nodes.first { ($0.value["attributes"] as? [String])?.contains(label) == true }
      return try #require(match?.key, "no element labelled \(label)")
    }
  }
#endif
