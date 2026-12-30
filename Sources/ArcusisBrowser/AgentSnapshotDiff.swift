// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  /// One baseline per tab. Keep only the lines, never the accessibility trees or DOM handles.
  struct AgentSnapshotDiff: Sendable {
    struct Scope: Equatable, Sendable {
      let document: String
      let url: String?
      let root: Int?
      let isShort: Bool
      let maxDepth: Int?
      let maxTokens: Int?
      let viewportOnly: Bool
      let selector: String?
      let target: AgentEngineTarget
      var loaderID: String?
      var modal: Int?

      @MainActor
      init(_ request: AgentRequest, ref: Int?, page: AgentPageInput, facts: JSONValue) async throws
      {
        document = facts["document"]?.stringValue ?? ""
        url = facts["url"]?.stringValue
        target = page.target
        maxTokens = request.number("maxTokens")
        if let maxTokens, maxTokens <= 0 {
          throw AgentError(.invalidArgument, "'maxTokens' must be positive.")
        }
        viewportOnly = request.isSet("viewportOnly")
        isShort = request.isSet("interactive")
        maxDepth = request.number("maxDepth")
        selector = request.text("selector")
        if let selector {
          guard let session = AgentPageSession.current, session.target == page.target else {
            throw AgentError.tabIsGone
          }
          root = try await session.firstMatch(selector)
        } else {
          root = ref
        }
      }
    }

    struct Output {
      let text: String
      let isDiff: Bool
    }

    private let scope: Scope
    private let lines: [String]

    /// Swift 6.2 always runs this on the concurrent executor, even when called by AgentPages.
    @concurrent
    static func render(
      trees: [Int: AgentScreenReaderTree], names: AgentElementNames, scope: Scope,
      previous: Self?, prefetchedLayout: AgentSnapshotLayout? = nil
    ) async throws -> (snapshot: Self, names: AgentElementNames, text: Output, isDiff: Bool) {
      dispatchPrecondition(condition: .notOnQueue(.main))
      try Task.checkCancellation()
      var scope = scope
      var layout = prefetchedLayout ?? AgentSnapshotLayout()
      if prefetchedLayout == nil, let session = await AgentPageSession.current {
        guard session.target == scope.target else { throw AgentError.tabIsGone }
        do {
          layout = try await session.snapshotLayout(viewportOnly: scope.viewportOnly)
        } catch
          where !scope.viewportOnly
          && [.unsupported, .pageError, .internalError].contains(AgentError(error).code)
        {
          // Engines without layout inspection can still return the accessibility outline.
          try Task.checkCancellation()
        }
      }
      if scope.viewportOnly && layout.visible == nil {
        throw AgentError(.pageError, "The page did not report its visible elements.")
      }
      scope.loaderID = layout.loaderID
      if scope.root == nil { scope.modal = layout.modal }
      var names = names
      if let loader = layout.loaderID, names.loaderID != loader {
        if names.loaderID != nil, scope.root != nil, scope.selector == nil {
          throw AgentError(.elementNotFound, "The page changed. Take a new snapshot.")
        }
        names.start(scope.document, loaderID: loader)
      }
      var outline = AgentOutline(
        trees: trees, isShort: scope.isShort, names: names, maxDepth: scope.maxDepth,
        url: scope.url, pointers: layout.pointers, visible: layout.visible)
      guard outline.write(root: scope.root ?? scope.modal) else {
        throw AgentError(.elementNotFound, "The element is absent from the accessibility tree.")
      }
      try Task.checkCancellation()
      var lines = outline.lines
      if let budget = scope.maxTokens {
        let text = lines.joined(separator: "\n")
        if text.utf8.count > budget {
          let preview = AgentLongTexts.preview(text, limit: budget, bytes: true)
          lines = preview.text.components(separatedBy: "\n")
        }
      }
      let current = Self(scope: scope, lines: lines)
      if let previous, !scope.document.isEmpty || scope.loaderID != nil, previous.scope == scope,
        let delta = current.delta(from: previous.lines),
        delta.utf8.count <= scope.maxTokens ?? Int.max
      {
        return (current, outline.names, Output(text: delta, isDiff: true), true)
      }
      let output = Output(text: lines.joined(separator: "\n"), isDiff: false)
      return (current, outline.names, output, false)
    }

    /// One-based line numbers apply in order. A replacement only needs the new line.
    /// Anchor on unchanged lines in order, bounding work even if the entire page changed.
    private func delta(from old: [String]) -> String? {
      if old == lines { return "unchanged" }
      var positions: [String: Int] = [:]
      for index in old.indices.reversed() { positions[old[index]] = index }
      var edits: [String] = []
      var before = 0
      var after = 0
      for index in 0...lines.count {
        let anchor: Int
        if index == lines.count {
          anchor = old.count
        } else if before < old.count, old[before] == lines[index] {
          anchor = before
        } else if let match = positions[lines[index]], match >= before {
          anchor = match
        } else {
          continue
        }
        while before < anchor || after < index {
          guard edits.count < max(lines.count, old.count) / 2 else { return nil }
          if after == index {
            edits.append("- \(after + 1) \(old[before])")
          } else {
            let marker = before < anchor ? "~" : "+"
            edits.append("\(marker) \(after + 1) \(lines[after])")
            after += 1
          }
          if before < anchor { before += 1 }
        }
        before = anchor + 1
        after = index + 1
      }
      let text = edits.joined(separator: "\n")
      let fullSize = lines.reduce(0) { $0 + $1.utf8.count + 1 }
      return text.utf8.count + 1 < fullSize ? text : nil
    }
  }

  extension AgentPageSession {
    func snapshotLayout(viewportOnly: Bool) async throws -> AgentSnapshotLayout {
      let group = UUID().uuidString
      defer { release(group) }
      let options: [String: Any] = [
        "serialization": "deep", "additionalParameters": ["maxNodeDepth": 0],
      ]
      let layout = try await inspect(
        "Runtime.evaluate",
        [
          "expression": AgentSnapshotLayout.script(viewportOnly: viewportOnly),
          "objectGroup": group, "serializationOptions": options,
        ]
      ) { AgentSnapshotLayout(reply: $0, viewportOnly: viewportOnly) }
      return layout ?? AgentSnapshotLayout()
    }

    private func release(_ group: String) {
      runtime.inspectorCall(
        "Runtime.releaseObjectGroup", params: ["objectGroup": group], tabID: target.tabID,
        profileID: target.profileID, windowID: target.windowID
      ) { _, _ in }
    }

    /// Resolve the selector and release its handle on the same Inspector connection.
    fileprivate func firstMatch(_ selector: String) async throws -> Int {
      let group = UUID().uuidString
      defer { release(group) }
      let expression = "document.querySelector(\(AgentPageScript.quoted(selector)))"
      let (invalid, object) = try await inspect(
        "Runtime.evaluate", ["expression": expression, "objectGroup": group]
      ) { reply in
        (
          reply["exceptionDetails"] != nil,
          (reply["result"] as? [String: Any])?["objectId"] as? String
        )
      }
      if invalid { throw AgentError(.invalidArgument, "Invalid CSS selector.") }
      guard let object else {
        throw AgentError(.elementNotFound, "No element matches the selector.")
      }
      let element = try await inspect("DOM.describeNode", ["objectId": object]) {
        ($0["node"] as? [String: Any])?["backendNodeId"] as? Int
      }
      guard let element else { throw AgentError(.elementNotFound, "The element is gone.") }
      return element
    }
  }

  /// Deep serialization supplies backend IDs in one read without marking the DOM.
  struct AgentSnapshotLayout: Sendable {
    var loaderID: String?
    var modal: Int?
    var pointers: Set<Int> = []
    var visible: Set<Int>?
    var document: String?
    var url: String?
    var title: String?

    init() {}

    init?(reply: [String: Any], viewportOnly: Bool) {
      typealias Object = [String: Any]
      guard let result = reply["result"] as? Object,
        let deep = result["deepSerializedValue"] as? Object,
        let parts = deep["value"] as? [Object], parts.count >= 4,
        let document = parts[0]["value"] as? Object,
        let targets = parts[2]["value"] as? [Object],
        let shown = parts[3]["value"] as? [Object]
      else { return nil }
      func id(_ value: Object) -> Int? {
        (value["value"] as? Object)?["backendNodeId"] as? Int
      }
      loaderID = document["loaderId"] as? String
      modal = id(parts[1])
      pointers = Set(targets.compactMap(id))
      if viewportOnly {
        var elements = Set(shown.compactMap(id))
        elements.formUnion(pointers)
        if let modal { elements.insert(modal) }
        visible = elements
      }
      if parts.count >= 7 {
        self.document = parts[4]["value"] as? String
        url = parts[5]["value"] as? String
        title = parts[6]["value"] as? String
      }
    }

    static func script(viewportOnly: Bool) -> String {
      """
      (() => {
        const viewport = \(viewportOnly), pointers = [], visible = [];
        let modal = null, rank = -Infinity;
        function scan(root, clip) {
          const doc = root.ownerDocument || root;
          const walker = doc.createTreeWalker(root, viewport ? 5 : 1);
          const range = doc.createRange();
          const inside = r => r.width > 0 && r.height > 0 && r.right > clip.left &&
            r.bottom > clip.top && r.left < clip.right && r.top < clip.bottom;
          for (let node; node = walker.nextNode();) {
            if (node.nodeType === 3) {
              if (!node.data.trim()) continue;
              range.selectNodeContents(node);
              if (inside(range.getBoundingClientRect())) visible.push(node);
              continue;
            }
            const style = doc.defaultView.getComputedStyle(node);
            const dialog = node.matches('dialog:modal,[aria-modal="true"]:is([role=dialog],[role=alertdialog],dialog)');
            const frame = node.localName === 'iframe' && node.contentDocument;
            const rect = viewport || dialog || frame ? node.getBoundingClientRect() : null;
            const shown = style.visibility === 'visible' && style.opacity !== '0';
            if (shown && dialog && inside(rect)) {
              const x = (Math.max(clip.left, rect.left) + Math.min(clip.right, rect.right)) / 2;
              const y = (Math.max(clip.top, rect.top) + Math.min(clip.bottom, rect.bottom)) / 2;
              const hit = root.elementFromPoint(x, y);
              const z = node.matches(':modal') ? Infinity : Number(style.zIndex) || 0;
              if (z >= rank && node.contains(hit)) { modal = node; rank = z; }
            }
            if (shown && (!viewport || inside(rect))) {
              // Drag sources and drop zones often expose only static text to accessibility.
              if (node.ondragstart || node.ondragover || node.ondrop ||
                  node.getAttribute?.('draggable') === 'true' ||
                  (style.cursor === 'pointer' && (!node.parentElement ||
                    doc.defaultView.getComputedStyle(node.parentElement).cursor !== 'pointer')))
                pointers.push(node);
              else if (viewport) visible.push(node);
            }
            if (node.shadowRoot) scan(node.shadowRoot, clip);
            if (frame && shown && (!viewport || inside(rect))) {
              scan(frame, {left: Math.max(0, clip.left - rect.left), top: Math.max(0, clip.top - rect.top),
                right: Math.min(rect.width, clip.right - rect.left),
                bottom: Math.min(rect.height, clip.bottom - rect.top)});
            }
          }
        }
        scan(document, {left: 0, top: 0, right: innerWidth, bottom: innerHeight});
        return [document, modal, pointers.filter(n => n !== modal), visible.filter(n => n !== modal),
          typeof performance !== 'undefined' ? String(performance.timeOrigin) : '',
          typeof location !== 'undefined' ? location.href : '',
          document.title ?? ''];
      })()
      """
    }
  }
#endif
