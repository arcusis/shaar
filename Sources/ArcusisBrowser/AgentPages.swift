// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import CoreGraphics
  import Foundation
  import ShaarAgentProtocol

  /// Reads pages and acts on them.
  @MainActor
  final class AgentPages: AgentPagePart {
    let engine: any AgentEngine
    private let texts: AgentLongTexts
    /// What the snapshots of each tab have named.
    private var names: [String: AgentElementNames] = [:]

    init(engine: any AgentEngine, texts: AgentLongTexts) {
      self.engine = engine
      self.texts = texts
    }

    func answer(_ request: AgentRequest, in target: AgentEngineTarget) async throws -> JSONValue {
      let page = AgentPageInput(
        engine: engine, target: target, document: names[target.tabID]?.document)
      switch request.method {
      case .click: try await click(request, on: page)
      case .snapshot: return try await snapshot(isShort: request.isSet("interactive"), of: page)
      case .text: return texts.shorten(try await page.run(AgentPageScript.text).stringValue ?? "")
      case .screenshot: return try await page.picture(isWhole: request.isSet("fullPage"))
      case .wait: try await page.wait(for: AgentPageWait(request))
      default: try await act(request, on: page)
      }
      return ["done": true]
    }

    private func act(_ request: AgentRequest, on page: AgentPageInput) async throws {
      let element = try await self.element("ref", of: request, on: page)
      switch (request.method, element) {
      case (.hover, let element?): try await page.hover(page.place(of: element))
      case (.fill, let element?): try await page.fill(element, with: request.text("value") ?? "")
      case (.type, _): try await page.type(request.text("text") ?? "", into: element)
      case (.press, _): try await page.press(AgentKey(request.text("key") ?? ""), in: element)
      case (.choose, let element?):
        try await page.choose(request.text("option") ?? "", in: element)
      case (.scroll, let element?): try await page.show(element)
      case (.scroll, nil):
        try await page.scroll(request.text("direction") ?? "", by: request.number("amount") ?? 600)
      case (.drag, let element?):
        guard let goal = try await self.element("to", of: request, on: page) else { return }
        try await page.drag(element, to: goal)
      case (.upload, let element?):
        try await page.upload(
          request.params["files"]?.arrayValue?.compactMap(\.stringValue) ?? [], to: element)
      default: throw AgentError(.internalError, "Shaar cannot do this on a page.")
      }
    }

    /// A click on a point goes to whatever is there. One on an element goes to nothing else.
    private func click(_ request: AgentRequest, on page: AgentPageInput) async throws {
      let count = request.number("count") ?? 1
      if let element = try await element("ref", of: request, on: page) {
        return try await page.click(page.moveOnto(element), count: count)
      }
      let point = try Self.point(request)
      try await page.hover(point)
      try await page.click(point, count: count)
    }

    private static func point(_ request: AgentRequest) throws -> CGPoint {
      let numbers = (request.text("point") ?? "").split(separator: ",")
        .map { Double($0.trimmingCharacters(in: .whitespaces)) }
      guard numbers.count == 2, let x = numbers[0], let y = numbers[1], x >= 0, y >= 0 else {
        throw AgentError(.invalidArgument, "A point is written like 120,300.")
      }
      return CGPoint(x: x, y: y)
    }

    // MARK: - Names of elements

    private func snapshot(isShort: Bool, of page: AgentPageInput) async throws -> JSONValue {
      let facts = try await page.run(AgentPageScript.facts)
      let document = facts["document"]?.stringValue ?? ""
      let trees = try await page.trees()
      var names = self.names[page.target.tabID] ?? AgentElementNames()
      if names.document != document { names.start(document) }
      var outline = AgentOutline(trees: trees, isShort: isShort, names: names)
      outline.write()
      self.names[page.target.tabID] = outline.names
      return [
        "url": facts["url"] ?? "", "title": facts["title"] ?? "",
        "snapshot": texts.shorten(outline.lines.joined(separator: "\n")),
      ]
    }

    private func element(
      _ option: String, of request: AgentRequest, on page: AgentPageInput
    ) async throws -> Int? {
      guard let name = request.text(option) else { return nil }
      guard let element = names[page.target.tabID]?[name] else {
        throw AgentError(.elementNotFound, "There is no \(name) on this page. Take a new snapshot.")
      }
      try page.check(try await page.run(AgentPageScript.facts))
      return element
    }
  }
#endif
