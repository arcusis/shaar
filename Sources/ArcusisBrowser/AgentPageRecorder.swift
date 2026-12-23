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
    private let patience: Duration
    private var leaseID: Int?
    private var isOver = false
    private var question: Task<Bool, Never>?
    private(set) var lastUse = ContinuousClock.now

    init(
      runtime: ARCChromiumRuntime, target: AgentEngineTarget, after lastNumber: Int?,
      patience: Duration
    ) {
      self.runtime = runtime
      self.target = target
      self.patience = patience
      record = AgentPageRecord(after: lastNumber)
    }

    /// Also right while it records: the engine ends a recording when the tab moves to another
    /// window, and this begins a new one. Says whether the page still runs.
    func start(in target: AgentEngineTarget) async throws -> Bool {
      self.target = target
      lastUse = .now
      let reply = try await ask(.open, [:])
      leaseID = reply["leaseID"] as? Int
      guard !isOver else {
        stop()
        throw CancellationError()
      }
      record.begin(leaseID ?? 0)
      // The engine reports what was in the console before it gives this answer.
      let isRunning = await pageRuns()
      record.caughtUp()
      return isRunning
    }

    /// At once, so that it also works when Shaar quits.
    func stop() {
      isOver = true
      guard let leaseID else { return }
      runtime.pageRecordRequest(
        .close, payload: ["leaseID": leaseID], tabID: target.tabID, profileID: target.profileID,
        windowID: target.windowID
      ) { _, _ in }
    }

    func receive(_ payload: Data) {
      guard let event = try? JSONDecoder().decode(AgentPageEvent.self, from: payload) else {
        return
      }
      record.add(event)
    }

    /// A page that stands still at the statement `debugger` runs scripts, but gets no messages.
    /// All who want to know share one question.
    func pageRuns() async -> Bool {
      if let question { return await question.value }
      let asked = Task { await askPage() }
      question = asked
      defer { question = nil }
      return await asked.value
    }

    private func askPage() async -> Bool {
      let (answers, answer) = AsyncStream.makeStream(of: Bool.self)
      let script = """
        new Promise(done=>{const{port1,port2}=new MessageChannel();port1.onmessage=done;\
        port2.postMessage(0)}).then(()=>0)
        """
      runtime.developerCall(
        "Runtime.evaluate", params: ["expression": script, "awaitPromise": true],
        tabID: target.tabID, profileID: target.profileID, windowID: target.windowID
      ) { _, _ in answer.yield(true) }
      Task { [patience] in
        try? await Task.sleep(for: patience)
        answer.yield(false)
      }
      for await isRunning in answers { return isRunning }
      return false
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

    private func ask(
      _ operation: ARCPageRecordOperation, _ payload: [String: Any]
    ) async throws -> [String: Any] {
      try await runtime.pageRecordRequest(
        operation, payload: payload, tabID: target.tabID, profileID: target.profileID,
        windowID: target.windowID)
    }

    private func inspect(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
      try await runtime.inspectorCall(
        method, params: params, tabID: target.tabID, profileID: target.profileID,
        windowID: target.windowID)
    }
  }
#endif
