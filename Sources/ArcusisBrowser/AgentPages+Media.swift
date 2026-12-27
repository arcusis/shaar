// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  extension AgentPageScript {
    static let picture = """
      ({...\(viewport), devicePixelRatio, fullWidth: document.documentElement.scrollWidth,
        fullHeight: document.documentElement.scrollHeight})
      """
  }

  extension AgentPages {
    func webMCP(_ request: AgentRequest, on page: AgentPageInput) async throws -> JSONValue {
      let script = try AgentWebMCP.script(for: request)
      return try await page.run(script)
    }

    func drag(
      _ request: AgentRequest, from source: Int?, on page: AgentPageInput, facts: JSONValue
    ) async throws {
      let target = request.text("to")
      let goal =
        target?.contains(",") == true
        ? nil : try element("to", of: request, on: page, facts: facts)
      if let goal { try await page.show(goal) }
      let start =
        if let source { try await page.hitTest(source).point } else {
          try Self.point(request.text("point"))
        }
      let end = if let goal { try await page.middle(of: goal) } else { try Self.point(target) }
      let viewport = CGRect(
        x: 0, y: 0, width: facts["width"]?.doubleValue ?? 0,
        height: facts["height"]?.doubleValue ?? 0)
      guard viewport.contains(start), viewport.contains(end) else {
        throw AgentError(.notVisible, "Both drag points must be inside the viewport.")
      }
      try await page.drag(from: start, to: end, steps: request.number("steps") ?? 10)
    }

    func screenshot(_ request: AgentRequest, on page: AgentPageInput) async throws -> JSONValue {
      var crop: CGRect?
      if request.text("ref") != nil,
        let id = try element(
          "ref", of: request, on: page, facts: await page.run(AgentPageScript.viewport))
      {
        try await page.show(id)
        crop = try await page.box(of: id)
      }
      guard request.isSet("marks") else {
        return try await AgentPicture.capture(request, on: page, elementBox: crop)
      }
      var marked = page
      let facts = try await page.run(AgentPageScript.document)
      if crop != nil { try page.check(facts) }
      let document = facts["document"]?.stringValue ?? ""
      marked.document = document
      let trees = try await marked.trees(in: document)
      // Use an empty name table to enumerate only controls in this interactive outline.
      // Translate those backend IDs through the tab's persistent table, including prior snapshots.
      var outline = AgentOutline(trees: trees, isShort: true, names: AgentElementNames())
      outline.write()
      var table = names(document, of: marked)
      var controls: [(String, Int)] = []
      while let id = outline.names["e\(controls.count + 1)"] {
        controls.append((table.name(for: id), id))
      }
      let marks = try await AgentSetOfMark.measure(controls, on: marked)
      let result = try await AgentPicture.capture(
        request, on: marked, elementBox: crop, marks: marks)
      names[page.target.tabID] = table
      return result
    }
  }
#endif
