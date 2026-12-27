// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Observation

@MainActor @Observable
final class InspectorEventListenersModel {
  struct Listener: Identifiable {
    let id: Int
    let type: String
    let capture: Bool
    let passive: Bool
    let once: Bool
    let script: String
    let url: String?
    let line: Int
    let column: Int

    init?(index: Int, payload: [String: Any]) {
      guard let type = payload["type"] as? String, !type.isEmpty, type.count <= 256,
        let script = payload["scriptId"] as? String, !script.isEmpty, script.count <= 128,
        let line = payload["lineNumber"] as? Int, (0..<9_999_999).contains(line),
        let column = payload["columnNumber"] as? Int, (0..<9_999_999).contains(column)
      else { return nil }
      id = index
      self.type = type
      self.script = script
      self.line = line + 1
      self.column = column + 1
      capture = payload["useCapture"] as? Bool ?? false
      passive = payload["passive"] as? Bool ?? false
      once = payload["once"] as? Bool ?? false
      url = (payload["url"] ?? payload["scriptURL"]) as? String
    }

    // getEventListeners normally supplies only a scriptId. Use the profiler's
    // mapping for this document, never a guessed path from a function name.
    func source(_ urls: [String: String]) -> (label: String, local: InspectorSourceLocation?) {
      let raw = url ?? urls[script] ?? ""
      let suffix = ":\(line):\(column)"
      let label = raw.isEmpty ? "JS #\(script)" : InspectorAIFormatter.url(raw)
      let path: String
      if let parsed = URL(string: raw), parsed.isFileURL, parsed.host?.isEmpty != false {
        path = parsed.path
      } else if let parsed = URL(string: raw), ["http", "https"].contains(parsed.scheme ?? ""),
        parsed.path.hasPrefix("/@fs/")
      {
        // Vite exposes absolute paths under /@fs/. Workspace confirmation
        // still applies before handing any page-supplied path to an editor.
        path = "/" + parsed.path.dropFirst(5).drop(while: { $0 == "/" })
      } else {
        path = raw
      }
      return (label + suffix, InspectorSourceLocation.parse(path + suffix))
    }
  }

  private weak var inspector: InspectorModel?
  private(set) var rows: [Listener] = []
  private(set) var selectedID: Int?
  private(set) var failure: String?
  private(set) var busy = false
  @ObservationIgnored private var revision = 0

  init(inspector: InspectorModel?) { self.inspector = inspector }

  func reset() {
    revision += 1
    selectedID = nil
    rows = []
    failure = nil
    busy = false
  }

  func load() async {
    reset()
    guard let inspector, inspector.isOpen, let selected = inspector.selection, selected.locked
    else { return }
    selectedID = selected.id
    let request = revision
    let target = inspector.target
    let group = "shaar-listeners-\(UUID().uuidString)"
    busy = true
    defer {
      inspector.releaseGroup(group, target: target)
      if revision == request { busy = false }
    }
    do {
      let expression = """
        (()=>{const api=globalThis.__shaarInspectorV2, s=api?.read().selection;
        return s?.locked && s.id===\(selected.id) ? api.element() : null;})()
        """
      let response = try await inspector.call(
        "Runtime.evaluate",
        params: ["objectGroup": group, "expression": expression])
      guard let object = (response["result"] as? [String: Any])?["objectId"] as? String,
        !object.isEmpty, object.utf8.count <= 512, request == revision
      else {
        throw CocoaError(.coderInvalidValue)
      }
      let reply = try await inspector.call(
        "DOMDebugger.getEventListeners",
        params: ["objectId": object, "depth": 1, "pierce": false])
      guard let list = reply["listeners"] as? [[String: Any]] else {
        throw CocoaError(.coderInvalidValue)
      }
      guard request == revision, inspector.selection?.locked == true,
        inspector.selection?.id == selected.id, !Task.isCancelled
      else { return }
      rows = list.prefix(256).enumerated().compactMap {
        Listener(index: $0.offset, payload: $0.element)
      }
      if rows.count < list.count {
        failure = InspectorDetailsL10n.string("Some listeners could not be shown.")
      }
    } catch {
      if revision == request, !Task.isCancelled {
        failure = InspectorDetailsL10n.string("Could not read event listeners.")
      }
    }
  }

  func open(_ location: InspectorSourceLocation) {
    guard let inspector, inspector.selection?.id == selectedID, inspector.selection?.locked == true
    else { return }
    let editor =
      InspectorSourceEditor(
        rawValue: UserDefaults.standard.string(forKey: "inspectorSourceEditor") ?? "vscode")
      ?? .vscode
    let actions = inspector.sourceActions
    if !actions.openInWorkspace(location, editor: editor), editor != .showOnly {
      failure = actions.failure ?? InspectorDetailsL10n.string("Could not open the source file.")
    }
  }
}
