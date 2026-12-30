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
    var names: [String: AgentElementNames] = [:]
    var snapshots: [String: AgentSnapshotDiff] = [:]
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
      if request.method == .batch { return try await batch(request, in: target) }
      return try await step(request, in: target, includeNews: true)
    }

    func step(
      _ request: AgentRequest, in target: AgentEngineTarget, includeNews: Bool
    ) async throws -> JSONValue {
      if request.isPageInput, let tabID = UUID(uuidString: target.tabID) {
        return try await AgentTabUse.shared.withAgentInput(in: tabID) {
          try await runStep(request, in: target, includeNews: includeNews)
        }
      }
      return try await runStep(request, in: target, includeNews: includeNews)
    }

    private func runStep(
      _ request: AgentRequest, in target: AgentEngineTarget, includeNews: Bool
    ) async throws -> JSONValue {
      let page = AgentPageInput(
        engine: engine, target: target, document: names[target.tabID]?.document,
        pointer: pointer(request, target), names: names[target.tabID])
      switch request.method {
      case .snapshot: return try await snapshot(request, of: page)
      case .text where request.text("webmcp") != nil: return try await webMCP(request, on: page)
      case .text: return texts.shorten(try await page.run(AgentPageScript.text).stringValue ?? "")
      case .screenshot: return try await screenshot(request, on: page)
      case .wait:
        try await page.wait(for: AgentPageWait(request))
        return ["done": true]
      default:
        let knownElement = try knownElement("ref", of: request, in: target)
        let prefetched = try await prefetch(request.method, element: knownElement, on: page)
        let before = prefetched.before
        page.pointer?.measure(before)
        if knownElement != nil { try page.check(before) }
        let reportsElement = try await act(
          request, on: knownElement, of: page, facts: before, box: prefetched.box,
          node: prefetched.node)
        guard includeNews else { return ["done": true] }
        return try await news(
          on: knownElement, of: page, since: before, reportsElement: reportsElement)
      }
    }

    private func knownElement(
      _ option: String, of request: AgentRequest, in target: AgentEngineTarget
    ) throws -> Int? {
      guard let name = request.text(option) else { return nil }
      guard let element = names[target.tabID]?[name] else {
        throw AgentError(.elementNotFound, "There is no \(name) on this page. Take a new snapshot.")
      }
      return element
    }

    private func prefetch(
      _ method: AgentMethod, element: Int?, on page: AgentPageInput
    ) async throws -> (before: JSONValue, box: CGRect?, node: AgentPageNode?) {
      guard let element else {
        return (try await page.run(AgentPageScript.facts), nil, nil)
      }
      switch method {
      case .click:
        async let factsTask = page.run(AgentPageScript.facts)
        async let boxTask: CGRect? = try? await page.box(of: element)
        async let nodeTask: AgentPageNode? = try? await page.describe(element, deep: false)
        let before = try await factsTask
        return (before, await boxTask, await nodeTask)
      case .fill, .type, .choose, .press:
        async let factsTask = page.run(AgentPageScript.facts)
        async let nodeTask: AgentPageNode? = try? await page.describe(element, deep: false)
        let before = try await factsTask
        return (before, nil, await nodeTask)
      default:
        return (try await page.run(AgentPageScript.facts), nil, nil)
      }
    }

    /// Returns whether the response should include the state of the affected element.
    private func act(
      _ request: AgentRequest, on element: Int?, of page: AgentPageInput, facts: JSONValue,
      box: CGRect? = nil, node: AgentPageNode? = nil
    ) async throws -> Bool {
      switch (request.method, element) {
      case (.click, let element?):
        let hit = try await page.hitTest(
          element, prefetchedViewport: facts, prefetchedBox: box, prefetchedNode: node)
        try await page.click(hit.point, count: request.number("count") ?? 1)
        return hit.hasState
      case (.click, nil):
        try await page.click(Self.point(request.text("point")), count: request.number("count") ?? 1)
      case (.hover, let element?): try await page.hover(page.place(of: element))
      case (.fill, let element?):
        try await page.fill(
          element, with: request.text("value") ?? "", isAdded: request.isSet("append"),
          prefetchedNode: node)
      case (.type, _):
        try await page.type(request.text("text") ?? "", into: element, prefetchedNode: node)
      case (.press, _):
        try await page.press(AgentKey(request.text("key") ?? ""), in: element, prefetchedNode: node)
      case (.choose, let element?):
        try await page.choose(
          request.text("option") ?? "", in: element, prefetchedNode: node)
      case (.scroll, let element?):
        try await page.show(element)
        page.pointer?.move(onto: element, of: page)
      case (.scroll, nil):
        try await page.scroll(request.text("direction") ?? "", by: request.number("amount") ?? 600)
      case (.drag, _): try await drag(request, from: element, on: page, facts: facts)
      case (.upload, let element?):
        try await page.upload(request.texts("files"), to: element)
      default: throw AgentError(.internalError, "Shaar cannot do this on a page.")
      }
      return [.fill, .type, .choose, .upload].contains(request.method)
    }

    static func point(_ value: String?) throws -> CGPoint {
      let numbers = (value ?? "").split(separator: ",", omittingEmptySubsequences: false)
        .map { Double($0.trimmingCharacters(in: .whitespaces)) }
      guard numbers.count == 2, let x = numbers[0], let y = numbers[1], x.isFinite, y.isFinite,
        x >= 0, y >= 0
      else {
        throw AgentError(.invalidArgument, "A point is written like 120,300.")
      }
      return CGPoint(x: x, y: y)
    }

    // MARK: - After a step

    /// What can be seen of the step at once, so that an agent does not need a snapshot after each.
    /// Nothing is waited for: what the page does later is not in here.
    private func news(
      on element: Int?, of page: AgentPageInput, since before: JSONValue, reportsElement: Bool
    ) async throws -> JSONValue {
      var news: [String: JSONValue] = ["done": true]
      let facts: JSONValue?
      let prefetchedTree: AgentScreenReaderTree?
      if reportsElement {
        async let factsTask = try? await page.run(AgentPageScript.facts)
        async let treeTask = try? await page.node(of: element)
        facts = await factsTask
        prefetchedTree = await treeTask
      } else {
        facts = try? await page.run(AgentPageScript.facts)
        prefetchedTree = nil
      }
      // A dialog or the user may have ended this.
      try Task.checkCancellation()
      guard let facts else { return .object(news) }
      let isSamePage = facts["document"] == before["document"]
      for name in ["url", "title"] where !isSamePage || facts[name] != before[name] {
        news[name] = facts[name]
      }
      if isSamePage, reportsElement {
        news["element"] = formatLine(
          of: element, tree: prefetchedTree, on: page, facts["document"]?.stringValue ?? "")
      } else if isSamePage, Self.isInAnotherField(facts, before) {
        news["focused"] = try await line(of: nil, on: page, facts["document"]?.stringValue ?? "")
      }
      return .object(news)
    }

    /// Such as the field that a button for the search opens.
    private static func isInAnotherField(_ now: JSONValue, _ before: JSONValue) -> Bool {
      now["field"] != before["field"] && now["field"]?.stringValue?.isEmpty == false
    }

    /// The element, or the one with the focus, as a snapshot would write it now.
    private func line(
      of element: Int?, on page: AgentPageInput, _ document: String
    ) async throws -> JSONValue? {
      let tree = try? await page.node(of: element)
      try Task.checkCancellation()
      return formatLine(of: element, tree: tree, on: page, document)
    }

    private func formatLine(
      of element: Int?, tree: AgentScreenReaderTree?, on page: AgentPageInput, _ document: String
    ) -> JSONValue? {
      guard let tree else { return nil }
      var outline = AgentOutline(trees: [0: tree], isShort: true, names: names(document, of: page))
      guard let line = outline.line(of: element) else { return nil }
      self.names[page.target.tabID] = outline.names
      return texts.shorten(line)
    }

    // MARK: - Names of elements

    private func snapshot(_ request: AgentRequest, of page: AgentPageInput) async throws
      -> JSONValue
    {
      let viewportOnly = request.isSet("viewportOnly")
      let hasSelector = request.text("selector") != nil
      var prefetchedLayout: AgentSnapshotLayout?
      let facts: JSONValue
      // Combine layout inspection and page facts into one evaluation when no selector needs a
      // separate query first.
      if !hasSelector, let session = AgentPageSession.current {
        guard session.target == page.target else { throw AgentError.tabIsGone }
        do {
          let layout = try await session.snapshotLayout(viewportOnly: viewportOnly)
          prefetchedLayout = layout
          if let doc = layout.document {
            facts = [
              "document": .string(doc),
              "url": .string(layout.url ?? ""),
              "title": .string(layout.title ?? ""),
            ]
          } else {
            facts = try await page.run(AgentPageScript.facts)
          }
        } catch
          where !viewportOnly
          && [.unsupported, .pageError, .internalError].contains(AgentError(error).code)
        {
          try Task.checkCancellation()
          prefetchedLayout = AgentSnapshotLayout()
          facts = try await page.run(AgentPageScript.facts)
        }
      } else {
        facts = try await page.run(AgentPageScript.facts)
      }
      let document = facts["document"]?.stringValue ?? ""
      let tab = page.target.tabID
      let ref = try element("ref", of: request, on: page, facts: facts)
      let scope = try await AgentSnapshotDiff.Scope(request, ref: ref, page: page, facts: facts)
      let result = try await AgentSnapshotDiff.render(
        trees: page.trees(in: document), names: names(document, of: page), scope: scope,
        previous: request.isSet("diff") ? snapshots[tab] : nil,
        prefetchedLayout: prefetchedLayout)
      try Task.checkCancellation()
      self.names[tab] = result.names
      snapshots[tab] = result.snapshot
      var answer = [
        "url": facts["url"] ?? "", "title": facts["title"] ?? "",
        "snapshot": texts.shorten(result.text),
      ]
      if request.isSet("diff") { answer["diff"] = .bool(result.isDiff) }
      return .object(answer)
    }

    /// The names in this document. In another one, all begin anew.
    func names(_ document: String, of page: AgentPageInput) -> AgentElementNames {
      var names = self.names[page.target.tabID] ?? AgentElementNames()
      if names.document != document { names.start(document) }
      return names
    }

    func element(
      _ option: String, of request: AgentRequest, on page: AgentPageInput, facts: JSONValue
    ) throws -> Int? {
      guard let name = request.text(option) else { return nil }
      guard let element = names[page.target.tabID]?[name] else {
        throw AgentError(.elementNotFound, "There is no \(name) on this page. Take a new snapshot.")
      }
      try page.check(facts)
      return element
    }
  }
#endif
