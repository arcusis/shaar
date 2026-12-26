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
    private let pointer: (AgentRequest, AgentEngineTarget) -> AgentPointer?

    init(
      engine: any AgentEngine, texts: AgentLongTexts,
      pointer: @escaping (AgentRequest, AgentEngineTarget) -> AgentPointer? = { _, _ in nil }
    ) {
      self.engine = engine
      self.texts = texts
      self.pointer = pointer
    }

    func answer(_ request: AgentRequest, in target: AgentEngineTarget) async throws -> JSONValue {
      let page = AgentPageInput(
        engine: engine, target: target, document: names[target.tabID]?.document,
        pointer: pointer(request, target))
      switch request.method {
      case .snapshot: return try await snapshot(isShort: request.isSet("interactive"), of: page)
      case .text: return texts.shorten(try await page.run(AgentPageScript.text).stringValue ?? "")
      case .screenshot:
        guard let element = try await element("ref", of: request, on: page) else {
          return try await page.picture(isWhole: request.isSet("fullPage"))
        }
        return try await page.picture(of: element)
      case .wait:
        try await page.wait(for: AgentPageWait(request))
        return ["done": true]
      default:
        let before = try await page.run(AgentPageScript.facts)
        page.pointer?.measure(before)
        let element = try await element("ref", of: request, on: page)
        try await act(request, on: element, of: page)
        return try await news(after: request, on: element, of: page, since: before)
      }
    }

    private func act(
      _ request: AgentRequest, on element: Int?, of page: AgentPageInput
    ) async throws {
      switch (request.method, element) {
      case (.click, _): try await click(request, on: element, of: page)
      case (.hover, let element?): try await page.hover(page.place(of: element))
      case (.fill, let element?):
        try await page.fill(
          element, with: request.text("value") ?? "", isAdded: request.isSet("append"))
      case (.type, _): try await page.type(request.text("text") ?? "", into: element)
      case (.press, _): try await page.press(AgentKey(request.text("key") ?? ""), in: element)
      case (.choose, let element?):
        try await page.choose(request.text("option") ?? "", in: element)
      case (.scroll, let element?):
        try await page.show(element)
        page.pointer?.move(onto: element, of: page)
      case (.scroll, nil):
        try await page.scroll(request.text("direction") ?? "", by: request.number("amount") ?? 600)
      case (.drag, let element?):
        guard let goal = try await self.element("to", of: request, on: page) else { return }
        try await page.drag(element, to: goal)
      case (.upload, let element?):
        try await page.upload(request.texts("files"), to: element)
      default: throw AgentError(.internalError, "Shaar cannot do this on a page.")
      }
    }

    /// A click on a point goes to whatever is there. One on an element goes to nothing else.
    private func click(
      _ request: AgentRequest, on element: Int?, of page: AgentPageInput
    ) async throws {
      let count = request.number("count") ?? 1
      if let element {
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

    // MARK: - After a step

    /// What can be seen of the step at once, so that an agent does not need a snapshot after each.
    /// Nothing is waited for: what the page does later is not in here.
    private func news(
      after request: AgentRequest, on element: Int?, of page: AgentPageInput,
      since before: JSONValue
    ) async throws -> JSONValue {
      var news: [String: JSONValue] = ["done": true]
      let facts = try? await page.run(AgentPageScript.facts)
      // A dialog or the user may have ended this.
      try Task.checkCancellation()
      guard let facts else { return .object(news) }
      let isSamePage = facts["document"] == before["document"]
      for name in ["url", "title"] where !isSamePage || facts[name] != before[name] {
        news[name] = facts[name]
      }
      if isSamePage, try await changes(request.method, element, of: page) {
        news["element"] = try await line(
          of: element, on: page, facts["document"]?.stringValue ?? "")
      } else if isSamePage, Self.isInAnotherField(facts, before) {
        news["focused"] = try await line(of: nil, on: page, facts["document"]?.stringValue ?? "")
      }
      return .object(news)
    }

    /// Such as the field that a button for the search opens. Only then the whole page is read for it.
    private static func isInAnotherField(_ now: JSONValue, _ before: JSONValue) -> Bool {
      now["field"] != before["field"] && now["field"]?.stringValue?.isEmpty == false
    }

    /// Whether the step can change what is in an element or whether it is ticked or open.
    private func changes(
      _ method: AgentMethod, _ element: Int?, of page: AgentPageInput
    ) async throws -> Bool {
      switch method {
      case .fill, .type, .choose, .upload: true
      case .click:
        if let element { (try? await page.hasState(element)) == true } else { false }
      default: false
      }
    }

    /// The element, or the one with the focus, as a snapshot would write it now.
    private func line(
      of element: Int?, on page: AgentPageInput, _ document: String
    ) async throws -> JSONValue? {
      if let element, let tree = try? await page.accessibilityNode(element) {
        try Task.checkCancellation()
        var outline = AgentOutline(
          trees: [0: tree], isShort: true, names: names(document, of: page))
        if let line = outline.line(of: element) {
          self.names[page.target.tabID] = outline.names
          return texts.shorten(line)
        }
      }
      let trees = try? await page.trees()
      try Task.checkCancellation()
      guard let trees else { return nil }
      var outline = AgentOutline(trees: trees, isShort: true, names: names(document, of: page))
      guard let line = outline.line(of: element) else { return nil }
      self.names[page.target.tabID] = outline.names
      return texts.shorten(line)
    }

    // MARK: - Names of elements

    private func snapshot(isShort: Bool, of page: AgentPageInput) async throws -> JSONValue {
      let facts = try await page.run(AgentPageScript.facts)
      let document = facts["document"]?.stringValue ?? ""
      let trees = try await page.trees()
      var outline = AgentOutline(
        trees: trees, isShort: isShort, names: names(document, of: page))
      outline.write()
      self.names[page.target.tabID] = outline.names
      return [
        "url": facts["url"] ?? "", "title": facts["title"] ?? "",
        "snapshot": texts.shorten(outline.lines.joined(separator: "\n")),
      ]
    }

    /// The names in this document. In another one, all begin anew.
    private func names(_ document: String, of page: AgentPageInput) -> AgentElementNames {
      var names = self.names[page.target.tabID] ?? AgentElementNames()
      if names.document != document { names.start(document) }
      return names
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
