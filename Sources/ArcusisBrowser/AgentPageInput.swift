// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import CoreGraphics
  import Foundation
  import ShaarAgentProtocol

  /// Does the steps of a command in one page.
  @MainActor
  struct AgentPageInput {
    /// The engine takes 64 KB at a time, and a character can have 25 bytes and more.
    private static let longestText = 2_000
    /// The engine gives no more levels of a page.
    private static let deepest = 64

    let engine: any AgentEngine
    let target: AgentEngineTarget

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
      let data = try JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
      return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// The page under 0, and every frame that the engine can read under the number of its element.
    func trees() async throws -> [Int: AgentScreenReaderTree] {
      try await call(.enableAccessibilityTree)
      let page = AgentScreenReaderTree(reply: try await call(.accessibilityTree))
      var trees = [0: page]
      var frames = page.frames
      while let frame = frames.popLast() {
        guard let tree = try? await tree(ofFrame: frame), trees[frame] == nil else { continue }
        trees[frame] = tree
        frames += tree.frames
      }
      return trees
    }

    /// Fails for a frame of another site, which the engine keeps elsewhere.
    private func tree(ofFrame element: Int) async throws -> AgentScreenReaderTree? {
      let reply = try await call(.describeElement, ["backendNodeId": element])
      guard let frame = (reply["node"] as? [String: Any])?["frameId"] as? String else { return nil }
      return AgentScreenReaderTree(reply: try await call(.accessibilityTree, ["frameId": frame]))
    }

    /// One dot of the picture is one point of the page, so that a place in it can be clicked.
    func picture(isWhole: Bool) async throws -> JSONValue {
      let facts = try await run(AgentPageScript.facts)
      func measure(_ width: String, _ height: String) -> CGSize {
        // The engine draws no longer pictures.
        CGSize(
          width: facts[width]?.doubleValue ?? 0,
          height: min(facts[height]?.doubleValue ?? 0, 16_000))
      }
      let size = isWhole ? measure("fullWidth", "fullHeight") : measure("width", "height")
      var params: [String: Any] = ["format": "png"]
      if isWhole {
        params["captureBeyondViewport"] = true
        params["clip"] = ["x": 0, "y": 0, "width": size.width, "height": size.height, "scale": 1]
      }
      let data = (try await call(.picture, params)["data"] as? String)
        .flatMap { Data(base64Encoded: $0) }
      guard let data, let picture = await AgentPicture.png(data, fitting: size) else {
        throw AgentError(.pageError, "The page could not be drawn.")
      }
      return ["picture": .string(picture.base64EncodedString())]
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
      return try await placeNow(of: element)
    }

    private func placeNow(of element: Int) async throws -> CGPoint {
      let reply = try await call(.boxOfElement, ["backendNodeId": element])
      let corners = ((reply["model"] as? [String: Any])?["border"] as? [NSNumber] ?? [])
        .map(\.doubleValue)
      let facts = try await run(AgentPageScript.facts)
      let view = CGRect(
        x: 0, y: 0, width: facts["width"]?.doubleValue ?? 0,
        height: facts["height"]?.doubleValue ?? 0)
      guard corners.count == 8 else {
        throw AgentError(.notVisible, "This element has no place on the page.")
      }
      let across = stride(from: 0, to: 8, by: 2).map { corners[$0] }
      let down = stride(from: 1, to: 8, by: 2).map { corners[$0] }
      let box = CGRect(
        x: across.min()!, y: down.min()!, width: across.max()! - across.min()!,
        height: down.max()! - down.min()!)
      let seen = box.intersection(view)
      guard !seen.isEmpty else {
        throw AgentError(.notVisible, "This element is not in the visible part of the page.")
      }
      return CGPoint(x: seen.midX, y: seen.midY)
    }

    func hover(_ point: CGPoint) async throws { try await mouse("mouseMoved", point) }

    func click(_ point: CGPoint, count: Int) async throws {
      try await hover(point)
      for number in 1...min(max(count, 1), 3) {
        try await mouse("mousePressed", point, count: number)
        try await mouse("mouseReleased", point, count: number)
      }
    }

    func drag(_ element: Int, to goal: Int) async throws {
      try await show(goal)
      let start = try await place(of: element)
      let end = try await placeNow(of: goal)
      if try await run(AgentPageScript.drag(from: start, to: end)).boolValue == true { return }
      try await hover(start)
      try await mouse("mousePressed", start, count: 1)
      for step in 1...10 {
        let part = Double(step) / 10
        let point = CGPoint(
          x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part)
        try await mouse("mouseMoved", point, isPressed: true)
      }
      try await mouse("mouseReleased", end, count: 1)
    }

    private func mouse(
      _ type: String, _ point: CGPoint, count: Int? = nil, isPressed: Bool = false
    ) async throws {
      var params: [String: Any] = ["type": type, "x": point.x, "y": point.y]
      if let count { params["clickCount"] = count }
      if count != nil || isPressed { params["button"] = "left" }
      if isPressed { params["buttons"] = 1 }
      try await call(.mouse, params)
    }

    func scroll(_ direction: String, by amount: Int) async throws {
      let isAcross = ["left", "right"].contains(direction)
      let way = ["left", "up"].contains(direction) ? -amount : amount
      let script = AgentPageScript.scroll(x: isAcross ? way : 0, y: isAcross ? 0 : way)
      guard try await run(script).boolValue == true else {
        throw AgentError(.notVisible, "Nothing scrolls further \(direction).")
      }
    }

    // MARK: - Fields and keys

    func fill(_ element: Int, with value: String) async throws {
      try await focus(element)
      let answer = try await run(AgentPageScript.fill(value)).stringValue ?? ""
      if answer == "done" { return }
      guard answer == "type" else { throw AgentError(.pageError, answer) }
      if value.isEmpty { return try await press(AgentKey("Delete"), in: nil) }
      var rest = value[...]
      while !rest.isEmpty {
        let part = rest.prefix(Self.longestText)
        try await call(.insertText, ["text": String(part)])
        rest = rest.dropFirst(part.count)
      }
    }

    func choose(_ option: String, in element: Int) async throws {
      try await focus(element)
      let answer = try await run(AgentPageScript.choose(option)).stringValue ?? ""
      guard answer == "done" else { throw AgentError(.pageError, answer) }
    }

    func type(_ text: String, into element: Int?) async throws {
      if let element { try await focus(element) }
      for sign in text {
        if let key = try? AgentKey(sign == "\n" ? "Enter" : String(sign)) {
          try await press(key, in: nil)
        } else {
          try await call(.insertText, ["text": String(sign)])
        }
      }
    }

    func press(_ key: AgentKey, in element: Int?) async throws {
      if let element { try await focus(element) }
      try await call(.key, key.press)
      try await call(.key, key.release)
    }

    private func focus(_ element: Int) async throws {
      try await show(element)
      do {
        try await call(.focusElement, ["backendNodeId": element])
      } catch  where AgentError(error).code == .pageError {
        throw AgentError(.pageError, "This element takes no input.")
      }
    }

    // MARK: - Files

    func upload(_ files: [String], to element: Int) async throws {
      for file in files where !FileManager.default.isReadableFile(atPath: file) {
        throw AgentError(.invalidArgument, "There is no file at \(file).")
      }
      try await call(.enablePageTree)
      let reply = try await call(.pageTree, ["depth": Self.deepest, "pierce": true])
      guard let field = AgentFileField(root: reply["root"]).nearest(to: element) else {
        throw AgentError(.elementNotFound, "There is no field for files near this element.")
      }
      try await call(.chooseFiles, ["backendNodeId": field, "files": files])
    }
  }
#endif
