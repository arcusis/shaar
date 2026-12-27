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
    private let panelLeases: TabPanelLeaseCenter
    private var target: AgentEngineTarget
    private let patience: Duration
    private var lease: TabPanelLeaseCenter.Lease?
    private var leaseID: Int?
    private var isOver = false
    private var check: Task<Bool, Never>?
    private(set) var lastUse = ContinuousClock.now

    init(
      runtime: ARCChromiumRuntime, panelLeases: TabPanelLeaseCenter, target: AgentEngineTarget,
      after earlier: AgentPageRecord.Numbers?, patience: Duration
    ) {
      self.runtime = runtime
      self.panelLeases = panelLeases
      self.target = target
      self.patience = patience
      record = AgentPageRecord(after: earlier)
    }

    /// Also right while it records: the engine ends a recording when the tab moves to another
    /// window, and this begins a new one.
    func start(in target: AgentEngineTarget) async throws {
      self.target = target
      lastUse = .now
      let panelTarget = TabPanelLeaseCenter.Target(
        tabID: target.tabID, profileID: target.profileID, windowID: target.windowID)
      let revalidate = lease?.target == panelTarget && lease?.isValid == true
      if !revalidate {
        lease?.cancel()
        lease = panelLeases.subscribe(to: panelTarget, replayConsole: true) { [weak self] event in
          self?.record.add(event)
        }
      }
      guard let lease else { throw CancellationError() }
      let id = try await lease.ready(revalidate: revalidate)
      guard !isOver, self.lease === lease else { throw CancellationError() }
      leaseID = id
      record.begin(id)
      guard record.isCatchingUp else { return }
      _ = await wait(for: askPlainly())
      try Task.checkCancellation()
    }

    /// At once, so that it also works when Shaar quits.
    func stop() {
      isOver = true
      lease?.cancel()
      lease = nil
      leaseID = nil
    }

    /// Whether the page stands at the statement `debugger`. It then runs scripts, but gets no
    /// messages. A page that runs no scripts either is only busy or shows a dialog.
    /// All who want to know share one check.
    func standsStill() async -> Bool {
      if let check { return await check.value }
      let started = Task { await checkPage() }
      check = started
      defer { check = nil }
      return await started.value
    }

    private func checkPage() async -> Bool {
      guard await wait(for: askPlainly()) == true else { return false }
      let message = ask(Self.messageScript, isPromise: true)
      guard await wait(for: message) == nil else { return false }
      // The page may have become busy after the first script. Then the message comes soon after
      // the second one.
      guard await wait(for: askPlainly()) == true else { return false }
      return await wait(for: message) == nil
    }

    private static let plainScript = "0"
    private static let messageScript = """
      new Promise(done=>{const{port1,port2}=new MessageChannel();port1.onmessage=done;\
      port2.postMessage(0)}).then(()=>0)
      """

    @MainActor private final class Reply { var isSuccess: Bool? }

    /// The engine reports what was in the console before it gives this answer, however late.
    private func askPlainly() -> Reply {
      ask(Self.plainScript) { [weak self, leaseID] in
        guard let self, leaseID == self.leaseID else { return }
        record.caughtUp()
      }
    }

    private func ask(
      _ script: String, isPromise: Bool = false, onSuccess: @escaping @MainActor () -> Void = {}
    ) -> Reply {
      let reply = Reply()
      runtime.developerCall(
        "Runtime.evaluate", params: ["expression": script, "awaitPromise": isPromise],
        tabID: target.tabID, profileID: target.profileID, windowID: target.windowID
      ) { _, error in
        reply.isSuccess = error == nil
        if error == nil { onSuccess() }
      }
      return reply
    }

    /// Nothing if there is no reply in time, or if nobody waits for it any more.
    private func wait(for reply: Reply) async -> Bool? {
      let deadline = ContinuousClock.now + patience
      while reply.isSuccess == nil, !Task.isCancelled, ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(10))
      }
      return reply.isSuccess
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
