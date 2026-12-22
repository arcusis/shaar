// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import ChromiumBridge
  import Foundation

  /// Records the console and the requests of one tab. The engine keeps one recording for each tab,
  /// so all agents in a tab share this one.
  @MainActor
  final class AgentPageRecorder {
    private(set) var record: AgentPageRecord
    private let runtime: ARCChromiumRuntime
    private var target: AgentEngineTarget
    private var leaseID: Int?
    private var errorScriptID: String?
    private var preparation: Task<Void, Never>?
    /// The last uncaught error whose text is still asked for.
    private var lastError: Task<Void, Never>?

    init(runtime: ARCChromiumRuntime, target: AgentEngineTarget, after lastNumber: Int) {
      self.runtime = runtime
      self.target = target
      record = AgentPageRecord(after: lastNumber)
    }

    /// Also right while it records: the engine ends a recording when the tab moves to another
    /// window, and this begins a new one.
    func start(in target: AgentEngineTarget) async throws {
      self.target = target
      let reply = try await ask(.open, [:])
      leaseID = reply["leaseID"] as? Int
      if preparation == nil { preparation = Task { await installErrorScript() } }
    }

    /// Waits until everything the page did so far is in the record.
    func catchUp() async {
      await preparation?.value
      await lastError?.value
    }

    func stop() async {
      await preparation?.value
      if let errorScriptID {
        _ = try? await call(
          "Page.removeScriptToEvaluateOnNewDocument", ["identifier": errorScriptID])
      }
      _ = try? await evaluate(AgentPageErrorScript.dispose)
      if let leaseID { _ = try? await ask(.close, ["leaseID": leaseID]) }
    }

    func receive(_ payload: Data) {
      let decoder = JSONDecoder()
      guard let event = try? decoder.decode(AgentPageEvent.self, from: payload) else { return }
      guard event.kind == .exception else { return record.add(event) }
      let time = Date()
      let earlier = lastError
      lastError = Task {
        await earlier?.value
        var event = event
        let script = AgentPageErrorScript.take(event.details.text)
        if let text = try? await evaluate(script) as? String { event.details.text = text }
        record.add(event, at: time)
      }
    }

    struct Content {
      let text: String
      let isBase64: Bool
    }

    func content(of request: AgentPageRecord.Request) async throws -> Content {
      let answer = try await ask(
        .responseBody, ["leaseID": leaseID ?? 0, "requestID": request.engineID])
      guard let text = answer["body"] as? String else { throw CocoaError(.fileReadUnknown) }
      return Content(text: text, isBase64: answer["base64Encoded"] as? Bool ?? false)
    }

    /// What the open page holds for an address. The engine does not give the content of the page
    /// itself in any other way.
    func contentInPage(at address: String) async throws -> Content {
      _ = try await inspect("Page.enable", [:])
      let tree = try await inspect("Page.getResourceTree", [:])
      let frame = (tree["frameTree"] as? [String: Any])?["frame"] as? [String: Any]
      let answer = try await inspect(
        "Page.getResourceContent",
        [
          "frameId": frame?["id"] as? String ?? "",
          "url": String(AgentPageRecord.Request.withoutFragment(address)),
        ])
      guard let text = answer["content"] as? String else { throw CocoaError(.fileReadUnknown) }
      return Content(text: text, isBase64: answer["base64Encoded"] as? Bool ?? false)
    }

    private func installErrorScript() async {
      let reply = try? await call(
        "Page.addScriptToEvaluateOnNewDocument", ["source": AgentPageErrorScript.install])
      errorScriptID = reply?["identifier"] as? String
      _ = try? await evaluate(AgentPageErrorScript.install)
    }

    private func evaluate(_ script: String) async throws -> Any? {
      let reply = try await call(
        "Runtime.evaluate", ["expression": script, "returnByValue": true, "timeout": 1_000])
      return (reply["result"] as? [String: Any])?["value"]
    }

    private func ask(
      _ operation: ARCPageRecordOperation, _ payload: [String: Any]
    ) async throws -> [String: Any] {
      try await runtime.pageRecordRequest(
        operation, payload: payload, tabID: target.tabID, profileID: target.profileID,
        windowID: target.windowID)
    }

    private func call(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
      try await runtime.developerCall(
        method, params: params, tabID: target.tabID, profileID: target.profileID,
        windowID: target.windowID)
    }

    private func inspect(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
      try await runtime.inspectorCall(
        method, params: params, tabID: target.tabID, profileID: target.profileID,
        windowID: target.windowID)
    }
  }
#endif
