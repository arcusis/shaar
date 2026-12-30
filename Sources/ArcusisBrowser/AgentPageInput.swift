// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import ChromiumBridge
  import CoreGraphics
  import Foundation
  import ShaarAgentProtocol

  /// What can be seen of an element.
  private struct VisiblePart {
    let box: CGRect
    /// The visible part of the page.
    let page: CGRect
    let scrolled: CGPoint

    var middle: CGPoint { CGPoint(x: box.midX, y: box.midY) }
  }

  // Partial AX reads belong to the Inspector capability. Keep object handles on that same
  // connection, and only inspect the tab of the current turn.
  extension AgentPageSession {
    fileprivate func readNode(_ element: Int?) async throws -> AgentScreenReaderTree {
      if let element {
        return try await partialTree(["backendNodeId": element])
      }
      let group = UUID().uuidString
      defer {
        runtime.inspectorCall(
          "Runtime.releaseObjectGroup", params: ["objectGroup": group], tabID: target.tabID,
          profileID: target.profileID, windowID: target.windowID
        ) { _, _ in }
      }
      let object = try await inspect(
        "Runtime.evaluate", ["expression": AgentPageScript.activeElement, "objectGroup": group]
      ) { ($0["result"] as? [String: Any])?["objectId"] as? String }
      guard let object else { throw AgentError(.pageError, "No element has the focus.") }
      return try await partialTree(["objectId": object])
    }

    private func partialTree(_ node: [String: Any]) async throws -> AgentScreenReaderTree {
      var params = node
      params["fetchRelatives"] = false
      return try await inspect(AgentEngineCommand.accessibilityNode.rawValue, params) {
        AgentScreenReaderTree(reply: $0)
      }
    }

    /// A dialog or a user stop must interrupt this read even if Chromium is still busy.
    func inspect<Value: Sendable>(
      _ method: String, _ params: [String: Any],
      read: @escaping @MainActor ([String: Any]) -> Value
    ) async throws -> Value {
      let answer = CancellableContinuation<Value, any Error>()
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          answer.install(continuation)
          guard !Task.isCancelled else { return }
          runtime.inspectorCall(
            method, params: params, tabID: target.tabID, profileID: target.profileID,
            windowID: target.windowID
          ) { reply, error in
            if let reply, error == nil {
              answer.resume(returning: read(reply))
            } else {
              answer.resume(throwing: AgentError(error ?? AgentError.tabIsGone))
            }
          }
        }
      } onCancel: {
        answer.resume(throwing: CancellationError())
      }
    }
  }

  /// Does the steps of a command in one page.
  @MainActor
  struct AgentPageInput {
    /// The engine takes 64 KB at a time, and a character can have 25 bytes and more.
    private static let longestText = 2_000
    /// The engine gives no more levels of a page.
    private static let deepest = 64

    let engine: any AgentEngine
    let target: AgentEngineTarget
    /// The one that the names of the agent are from. The engine gives the same numbers to other
    /// elements in another one.
    var document: String?
    /// Shows the user where the agent works. None for a page that is not on the screen.
    var pointer: AgentPointer?
    var names: AgentElementNames?

    @discardableResult
    func call(
      _ command: AgentEngineCommand, _ params: [String: Any] = [:]
    ) async throws -> [String: Any] {
      try await engine.call(command, params, in: target)
    }

    // MARK: - Reading

    /// Runs a script and gives its result.
    func run(_ script: String) async throws -> JSONValue {
      let reply = try await call(
        .script, ["expression": script, "returnByValue": true, "awaitPromise": true])
      if let problem = reply["exceptionDetails"] as? [String: Any] {
        let details = (problem["exception"] as? [String: Any])?["description"] as? String
        throw AgentError(
          .invalidArgument, details ?? problem["text"] as? String ?? "The script failed.")
      }
      guard let value = (reply["result"] as? [String: Any])?["value"] else { return .null }
      return try Self.json(value)
    }

    /// CDP already returned Foundation JSON. Preserve the decoder's distinction between
    /// booleans, whole numbers and fractions, including NSNumber(0) and NSNumber(1).
    private static func json(_ value: Any) throws -> JSONValue {
      switch value {
      case is NSNull: return .null
      case let text as String: return .string(text)
      case let number as NSNumber:
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool(number.boolValue) }
        guard number.doubleValue.isFinite else {
          throw AgentError(.pageError, "The script returned a non-finite number.")
        }
        if number is NSDecimalNumber { break }
        if let integer = number as? Int64 { return .int(integer) }
        return .double(number.doubleValue)
      case let values as [Any]: return .array(try values.map(json))
      case let values as [String: Any]: return .object(try values.mapValues(json))
      default: throw AgentError(.pageError, "The script returned a non-JSON value.")
      }
      let data = try JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
      return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// Fails if this answer of a script comes from another page than the names of the agent.
    func check(_ answer: JSONValue) throws {
      guard answer["document"]?.stringValue == document else {
        throw AgentError(.elementNotFound, "This is another page now. Take a new snapshot.")
      }
    }

    func describe(_ element: Int, deep: Bool = true) async throws -> AgentPageNode {
      let params: [String: Any] = [
        "backendNodeId": element, "depth": deep ? Self.deepest : 0, "pierce": deep,
      ]
      return AgentPageNode(try await call(.describeElement, params)["node"])
    }

    func node(of element: Int?) async throws -> AgentScreenReaderTree {
      let session = AgentPageSession.current
      if let session, session.target != target { throw AgentError.tabIsGone }
      func matches(_ tree: AgentScreenReaderTree) -> Bool {
        guard let element else { return !tree.focused.isEmpty }
        return tree.nodes.values.contains { $0.element == element }
      }
      do {
        if let session {
          let tree = try await session.readNode(element)
          if matches(tree) { return tree }
        } else if let element {
          // A known backend ID needs no session-scoped object handle.
          let reply = try await call(
            .accessibilityNode, ["backendNodeId": element, "fetchRelatives": false])
          let tree = AgentScreenReaderTree(reply: reply)
          if matches(tree) { return tree }
        }
      } catch  where [.unsupported, .pageError, .internalError].contains(AgentError(error).code) {
        // A backend node can be unavailable to Inspector even when automation can read it.
      }
      try Task.checkCancellation()
      let trees = try await trees(in: document ?? "")
      if let tree = trees.values.first(where: matches) { return tree }
      throw AgentError(.pageError, "The page did not report this element.")
    }

    /// The page under 0, and every frame that the engine can read under the number of its element.
    func trees(in document: String) async throws -> [Int: AgentScreenReaderTree] {
      let session = AgentPageSession.current
      if session?.accessibilityDocument != document || document.isEmpty {
        try await call(.enableAccessibilityTree)
        session?.accessibilityDocument = document
      }
      let page = AgentScreenReaderTree(reply: try await call(.accessibilityTree))
      var trees = [0: page]
      var seen: Set<Int> = [0]
      var frames = page.frames
      // Keep the automation queue bounded even for a page with hundreds of frames.
      await withTaskGroup(of: (Int, AgentScreenReaderTree?).self) { group in
        var pending = 0
        while !Task.isCancelled {
          while pending < 8, let frame = frames.popLast() {
            guard seen.insert(frame).inserted else { continue }
            group.addTask { (frame, try? await tree(ofFrame: frame)) }
            pending += 1
          }
          guard let (frame, tree) = await group.next() else { break }
          pending -= 1
          if let tree {
            trees[frame] = tree
            frames += tree.frames
          }
        }
      }
      try Task.checkCancellation()
      return trees
    }

    /// Fails for a frame of another site, which the engine keeps elsewhere.
    private func tree(ofFrame element: Int) async throws -> AgentScreenReaderTree? {
      let reply = try await call(.describeElement, ["backendNodeId": element])
      guard let frame = (reply["node"] as? [String: Any])?["frameId"] as? String else { return nil }
      return AgentScreenReaderTree(reply: try await call(.accessibilityTree, ["frameId": frame]))
    }

    // MARK: - The mouse

    func show(_ element: Int) async throws {
      do {
        try await call(.scrollToElement, ["backendNodeId": element])
      } catch  where AgentError(error).code == .pageError {
        throw AgentError(.notVisible, "This element is gone or not visible. Take a new snapshot.")
      }
    }

    /// The middle of what can be seen of an element, after scrolling to it.
    func place(of element: Int) async throws -> CGPoint {
      try await show(element)
      return try await middle(of: element)
    }

    func middle(of element: Int) async throws -> CGPoint {
      try await visiblePart(of: element).middle
    }

    /// Probe without moving the mouse. Only hover the winning point, since every move
    /// can stall a background tab and can change what the next probe would find.
    func hitTest(
      _ element: Int, prefetchedViewport: JSONValue? = nil, prefetchedBox: CGRect? = nil,
      prefetchedNode: AgentPageNode? = nil
    ) async throws -> (point: CGPoint, hasState: Bool) {
      var part: VisiblePart
      var skippedScroll = false
      if let prefetchedViewport, let prefetchedBox,
        let initial = Self.containedPart(box: prefetchedBox, facts: prefetchedViewport)
      {
        part = initial
        skippedScroll = true
      } else {
        try await show(element)
        part = try await visiblePart(of: element)
      }
      var cached: AgentPageNode?
      var textParents: [Int: Bool] = [:]
      var cover: (name: String, element: Int?)?
      var didScrollBy = false
      while true {
        for point in Self.points(in: part.box) {
          let location = CGPoint(x: point.x + part.scrolled.x, y: point.y + part.scrolled.y)
          let top = try await self.element(at: location)
          // A direct hit only needs the target's attributes. Reuse the same description for
          // descendants, labels, corner probes and the retry after scrolling.
          let node: AgentPageNode
          if let cached {
            node = cached
          } else if top == element, let prefetchedNode {
            node = prefetchedNode
            cached = prefetchedNode
          } else {
            node = try await describe(element, deep: top != element)
            cached = node
          }
          var inside = top.map(node.holds) ?? false
          if let text = node.text, let top {
            // Chromium reports the element around a text node.
            if textParents[top] == nil { textParents[top] = try await describe(top).holds(text) }
            inside = textParents[top] == true
          }
          if !inside {
            let seen = try await run(AgentPageScript.seen(at: point))
            try check(seen)
            guard seen["control"]?.stringValue == node.signature else {
              if cover == nil { cover = (seen["name"]?.stringValue ?? "nothing", top) }
              continue
            }
          }
          // A menu can open under the pointer. Never search for a way around a
          // newly opened menu or press a different element through it.
          try await hover(point)
          async let afterTask = self.element(at: location)
          async let viewportTask = run(AgentPageScript.viewport)
          let after = try await afterTask
          let viewport = try await viewportTask
          try check(viewport)
          guard viewport["scrollX"]?.doubleValue ?? 0 == part.scrolled.x,
            viewport["scrollY"]?.doubleValue ?? 0 == part.scrolled.y
          else {
            throw AgentError(
              .notVisible, "The page scrolled under the pointer. Nothing was pressed.")
          }
          if inside, after == top { return (point, node.hasState) }
          let seen = try await run(AgentPageScript.seen(at: point))
          try check(seen)
          if seen["control"]?.stringValue == node.signature { return (point, node.hasState) }
          throw covered(by: seen["name"]?.stringValue, element: after)
        }
        // A skipped initial scroll does not consume the follow-up window scroll retry, so an
        // element clipped by an inner scroll container can still be moved out from under a sticky
        // header after show() reveals it.
        if skippedScroll {
          skippedScroll = false
          try await show(element)
          let revealed = try await visiblePart(of: element)
          let moved = revealed.box != part.box || revealed.scrolled != part.scrolled
          part = revealed
          if moved { continue }
        }
        guard !didScrollBy else { break }
        didScrollBy = true
        let way = Int(part.middle.y - part.page.midY)
        guard try await run(AgentPageScript.scroll(x: 0, y: way)).boolValue == true
        else { break }
        part = try await visiblePart(of: element)
      }
      throw covered(by: cover?.name, element: cover?.element)
    }

    private static func containedPart(box: CGRect, facts: JSONValue) -> VisiblePart? {
      let width = facts["width"]?.doubleValue ?? 0
      let height = facts["height"]?.doubleValue ?? 0
      let page = CGRect(x: 0, y: 0, width: width, height: height)
      guard !box.isEmpty, page.contains(box) else { return nil }
      return VisiblePart(
        box: box, page: page,
        scrolled: CGPoint(
          x: facts["scrollX"]?.doubleValue ?? 0, y: facts["scrollY"]?.doubleValue ?? 0))
    }

    private func covered(by name: String?, element: Int?) -> AgentError {
      var description = name ?? "nothing"
      if let id = element, var lookup = names {
        // Only report a name already issued in this document.
        let name = lookup.name(for: id)
        if names?[name] == id { description += " [\(name)]" }
      }
      return AgentError(
        .notVisible, "Nothing was pressed, because this lies over the element: \(description)")
    }

    /// The middle, and near the corners: the middle of a link over two lines is not on the link.
    private static func points(in box: CGRect) -> [CGPoint] {
      let inner = box.insetBy(dx: min(4, box.width / 4), dy: min(4, box.height / 4))
      return [CGPoint(x: box.midX, y: box.midY)]
        + [inner.minY, inner.maxY].flatMap { y in
          [inner.minX, inner.maxX].map { CGPoint(x: $0, y: y) }
        }
    }

    /// The point counts from the top of the whole page. `nil` if nothing is there.
    private func element(at point: CGPoint) async throws -> Int? {
      do {
        let params = ["x": Int(point.x.rounded()), "y": Int(point.y.rounded())]
        return try await call(.elementAtPoint, params)["backendNodeId"] as? Int
      } catch  where AgentError(error).code == .pageError {
        return nil
      }
    }

    func box(of element: Int) async throws -> CGRect {
      let reply = try await call(.boxOfElement, ["backendNodeId": element])
      let corners = ((reply["model"] as? [String: Any])?["border"] as? [NSNumber] ?? [])
        .map(\.doubleValue)
      guard corners.count == 8 else {
        throw AgentError(.notVisible, "This element has no place on the page.")
      }
      let across = stride(from: 0, to: 8, by: 2).map { corners[$0] }
      let down = stride(from: 1, to: 8, by: 2).map { corners[$0] }
      return CGRect(
        x: across.min()!, y: down.min()!, width: across.max()! - across.min()!,
        height: down.max()! - down.min()!)
    }

    private func visiblePart(of element: Int) async throws -> VisiblePart {
      async let boxTask = box(of: element)
      async let factsTask = run(AgentPageScript.viewport)
      let box = try await boxTask
      let facts = try await factsTask
      try check(facts)
      func number(_ name: String) -> Double { facts[name]?.doubleValue ?? 0 }
      let page = CGRect(x: 0, y: 0, width: number("width"), height: number("height"))
      let seen = box.intersection(page)
      guard !seen.isEmpty else {
        throw AgentError(.notVisible, "This element is not in the visible part of the page.")
      }
      return VisiblePart(
        box: seen, page: page, scrolled: CGPoint(x: number("scrollX"), y: number("scrollY")))
    }

    func hover(_ point: CGPoint) async throws { try await mouse("mouseMoved", point) }

    func click(_ point: CGPoint, count: Int) async throws {
      for number in 1...min(max(count, 1), 3) { try await press(from: point, to: point, number) }
    }

    func drag(from start: CGPoint, to end: CGPoint, steps: Int) async throws {
      guard (1...100).contains(steps) else {
        throw AgentError(.invalidArgument, "Drag needs between 1 and 100 steps.")
      }
      try await press(from: start, to: end, 1) {
        for step in 1...steps {
          let part = CGFloat(step) / CGFloat(steps)
          let point = CGPoint(
            x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part)
          try await mouse("mouseMoved", step == steps ? end : point, isPressed: true)
        }
      }
    }

    /// The button never stays down, also if the agent hangs up in between.
    private func press(
      from start: CGPoint, to end: CGPoint, _ count: Int, move: () async throws -> Void = {}
    ) async throws {
      do {
        try await mouse("mousePressed", start, count: count)
        try await move()
        try await mouse("mouseReleased", end, count: count)
      } catch {
        // This task may be cancelled, and then the engine gets nothing from it any more.
        Task { try? await mouse("mouseReleased", start, count: count) }
        throw error
      }
    }

    private func mouse(
      _ type: String, _ point: CGPoint, count: Int? = nil, isPressed: Bool = false
    ) async throws {
      var params: [String: Any] = ["type": type, "x": point.x, "y": point.y]
      if let count { params["clickCount"] = count }
      if count != nil || isPressed { params["button"] = "left" }
      if isPressed || type == "mousePressed" { params["buttons"] = 1 }
      if type == "mouseReleased" { params["buttons"] = 0 }
      pointer?.move(to: point, isClick: type == "mousePressed")
      try await call(.mouse, params)
    }

    func scroll(_ direction: String, by amount: Int) async throws {
      let isAcross = ["left", "right"].contains(direction)
      let length = min(max(amount, 0), 100_000)
      let way = ["left", "up"].contains(direction) ? -length : length
      let script = AgentPageScript.scroll(x: isAcross ? way : 0, y: isAcross ? 0 : way)
      guard try await run(script).boolValue == true else {
        throw AgentError(.notVisible, "Nothing scrolls further \(direction).")
      }
      pointer?.moveToMiddle()
    }

    // MARK: - Fields and keys

    /// Replaces what is in a field, or adds to it.
    func fill(
      _ element: Int, with value: String, isAdded: Bool, prefetchedNode: AgentPageNode? = nil
    ) async throws {
      let prepared = try await focusForFill(
        element, isAdded: isAdded, prefetchedNode: prefetchedNode)
      let answer: String
      if let prepared, prepared != "picker" {
        answer = prepared
      } else {
        answer = try await run(AgentPageScript.fill(value, isAdded: isAdded)).stringValue ?? ""
      }
      if answer == "done" { return }
      guard answer == "type" else { throw AgentError(.pageError, answer) }
      if value.isEmpty, !isAdded { return try await press(AgentKey("Delete"), in: nil) }
      try await insert(value[...])
    }

    private func insert(_ text: Substring) async throws {
      var rest = text
      while !rest.isEmpty {
        var part = rest.prefix(Self.longestText)
        // A grapheme can contain arbitrarily many combining marks.
        while part.utf8.count > 65_536 {
          let half = part.count / 2
          guard half > 0 else {
            throw AgentError(.invalidArgument, "A single character exceeds the 64 KB input limit.")
          }
          part = part.prefix(half)
        }
        try await call(.insertText, ["text": String(part)])
        rest = rest[part.endIndex...]
      }
    }

    func choose(_ option: String, in element: Int, prefetchedNode: AgentPageNode? = nil)
      async throws
    {
      try await focus(element, prefetchedNode: prefetchedNode)
      let answer = try await run(AgentPageScript.choose(option)).stringValue ?? ""
      guard answer == "done" else { throw AgentError(.pageError, answer) }
    }

    func type(_ text: String, into element: Int?, prefetchedNode: AgentPageNode? = nil) async throws
    {
      if let element { try await focus(element, prefetchedNode: prefetchedNode) }
      var start = text.startIndex
      for index in text.indices {
        let sign = text[index]
        guard sign.isNewline || sign.unicodeScalars.first?.properties.generalCategory == .control
        else { continue }
        try await typeRun(text[start..<index])
        let key: String =
          switch sign {
          case "\t": "Tab"
          case "\u{08}": "Backspace"
          case "\u{1B}": "Escape"
          case "\u{7F}": "Delete"
          default: sign.isNewline ? "Enter" : String(sign)
          }
        try await press(AgentKey(key), in: nil)
        start = text.index(after: index)
      }
      try await typeRun(text[start...])
    }

    /// Editors and typeaheads need a real key event after the batched text.
    private func typeRun(_ text: Substring) async throws {
      guard let last = text.last else { return }
      let key = String(last)
      // Chromium's keyboard event text holds four UTF-16 units. Keep longer graphemes intact.
      guard key.utf16.count <= 4 else { return try await insert(text) }
      try await insert(text.dropLast())
      if key.unicodeScalars.count == 1 {
        try await press(AgentKey(key), in: nil)
      } else {
        try await call(.key, ["type": "keyDown", "key": key, "text": key])
        try await call(.key, ["type": "keyUp", "key": key])
      }
    }

    func press(_ key: AgentKey, in element: Int?, prefetchedNode: AgentPageNode? = nil)
      async throws
    {
      if let element { try await focus(element, prefetchedNode: prefetchedNode) }
      try await call(.key, key.press)
      try await call(.key, key.release)
    }

    private func focusForFill(
      _ element: Int, isAdded: Bool, prefetchedNode: AgentPageNode?
    ) async throws -> String? {
      guard let prefetchedNode else {
        try await focus(element, prefetchedNode: nil)
        return nil
      }
      do {
        try await call(.focusElement, ["backendNodeId": element])
      } catch  where AgentError(error).code == .pageError {
        throw AgentError(.pageError, "This element takes no input.")
      }
      async let answerTask = run(
        AgentPageScript.focusAndPrepareFill(
          expectedSignature: prefetchedNode.signature, isAdded: isAdded, measure: pointer != nil))
      async let focusedTask = node(of: element).focused.contains(element)
      let answer = try await answerTask
      try check(answer)
      let focused = try await focusedTask
      let node: AgentPageNode
      let hasFocus: Bool
      if focused {
        node = prefetchedNode
        hasFocus = true
      } else {
        let deepNode = try await describe(element, deep: true)
        node = deepNode
        hasFocus = try await self.node(of: nil).focused.contains(where: deepNode.holds)
      }
      guard hasFocus, answer["focused"]?.arrayValue?.contains(.string(node.signature)) == true
      else {
        throw AgentError(
          .pageError,
          "The page moved the focus to another element, so nothing was written. "
            + "Take a new snapshot.")
      }
      if let point = answer["point"], let x = point["x"]?.doubleValue,
        let y = point["y"]?.doubleValue
      {
        pointer?.move(to: CGPoint(x: x, y: y))
      }
      return answer["fill"]?.stringValue
    }

    private func focus(_ element: Int, prefetchedNode: AgentPageNode? = nil) async throws {
      do {
        try await call(.focusElement, ["backendNodeId": element])
      } catch  where AgentError(error).code == .pageError {
        throw AgentError(.pageError, "This element takes no input.")
      }
      // Some pages move the focus on, for example into a field that opens over this one.
      async let answerTask = run(AgentPageScript.focusedElements(measure: pointer != nil))
      async let focusedTask = node(of: element).focused.contains(element)
      async let shallowTask: AgentPageNode? =
        prefetchedNode == nil ? try? await describe(element, deep: false) : prefetchedNode
      let answer = try await answerTask
      try check(answer)
      // Two fields can look the same to a script. Only inspect descendants for delegated focus.
      let focused = try await focusedTask
      let node: AgentPageNode
      if focused, let shallow = await shallowTask {
        node = shallow
      } else {
        node = try await describe(element, deep: !focused)
      }
      let hasFocus =
        if focused { true } else {
          try await self.node(of: nil).focused.contains(where: node.holds)
        }
      guard hasFocus, answer["focused"]?.arrayValue?.contains(.string(node.signature)) == true
      else {
        throw AgentError(
          .pageError,
          "The page moved the focus to another element, so nothing was written. "
            + "Take a new snapshot.")
      }
      if let point = answer["point"], let x = point["x"]?.doubleValue,
        let y = point["y"]?.doubleValue
      {
        pointer?.move(to: CGPoint(x: x, y: y))
      }
    }

    // MARK: - Files

    func upload(_ files: [String], to element: Int) async throws {
      let files = try files.map(Self.realPlace)
      try await call(.enablePageTree)
      let reply = try await call(.pageTree, ["depth": Self.deepest, "pierce": true])
      let fields = AgentPageNode(reply["root"]).fileFields(nearestTo: element)
      guard let field = fields.first else {
        throw AgentError(.elementNotFound, "There is no field for files on this page.")
      }
      guard fields.count == 1 else {
        throw AgentError(
          .invalidArgument,
          "Nothing was uploaded, because \(fields.count) fields for files are "
            + "equally near. Name the field itself, or something closer to it.")
      }
      do {
        try await call(.chooseFiles, ["backendNodeId": field, "files": files])
      } catch let error as NSError where AgentError.isRefusal(error) {
        // The page has just answered, so the engine means the files and not the page.
        throw AgentError(
          .invalidArgument,
          "Nothing was uploaded, because Shaar does not give away files of its own folder.")
      }
    }

    /// The engine takes no path that leads over a link, and the folder for temporary files is
    /// behind one.
    private static func realPlace(of file: String) throws -> String {
      guard FileManager.default.isReadableFile(atPath: file), let place = realpath(file, nil)
      else {
        throw AgentError(
          .invalidArgument, "There is no file at \(file), or Shaar may not read it.")
      }
      defer { free(place) }
      let real = String(cString: place)
      let values = try? URL(filePath: real).resourceValues(forKeys: [.isRegularFileKey])
      guard values?.isRegularFile == true else {
        throw AgentError(.invalidArgument, "\(file) is not a file. A folder cannot be uploaded.")
      }
      return real
    }
  }
#endif
