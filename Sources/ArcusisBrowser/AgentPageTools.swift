// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import ChromiumBridge
  import Foundation
  import ShaarAgentProtocol

  /// Runs scripts in a page and gives its console and its requests.
  @MainActor
  final class AgentPageTools: AgentPagePart {
    /// How long a script may keep the page busy. The engine gives up after 15 seconds.
    private static let scriptTime = 14_000
    private static let longestWait = 60_000
    private static let usualLimit = 100
    private static let addressLength = 500
    private static let stoodStillNote =
      "The page stood still while it was recorded, so the recording was ended. A page that runs "
      + "the statement debugger does that. The next console or network command records again."

    private let texts: AgentLongTexts
    private let engine: any AgentEngine
    private let runtime: ARCChromiumRuntime
    private let panelLeases: TabPanelLeaseCenter
    /// How long a recording goes on after its last use.
    var idleTime: Duration
    private let patience: Duration
    /// The time between two looks at a page that is recorded.
    private let pause: Duration
    private var recorders: [String: AgentPageRecorder] = [:]
    /// Where the recording of each tab ended.
    private(set) var lastNumbers: [String: AgentPageRecord.Numbers] = [:]
    /// The tabs whose last recording ended because the page did not run any more.
    private var stoodStill: Set<String> = []
    /// The agent scripts running in each tab. The engine takes one script after the other in a
    /// tab, except for one that waits for a promise.
    private(set) var runningScripts: [String: Set<UUID>] = [:]

    init(
      engine: any AgentEngine, runtime: ARCChromiumRuntime, panelLeases: TabPanelLeaseCenter,
      texts: AgentLongTexts,
      idleTime: Duration = .seconds(300), patience: Duration = .seconds(3),
      pause: Duration = .seconds(5)
    ) {
      self.engine = engine
      self.runtime = runtime
      self.panelLeases = panelLeases
      self.texts = texts
      self.idleTime = idleTime
      self.patience = patience
      self.pause = pause
    }

    func answer(_ request: AgentRequest, in target: AgentEngineTarget) async throws -> JSONValue {
      switch request.method {
      case .eval:
        if let tabID = UUID(uuidString: target.tabID) {
          return try await AgentTabUse.shared.withAgentInput(in: tabID) {
            try await run(request.text("script") ?? "", in: target)
          }
        }
        return try await run(request.text("script") ?? "", in: target)
      case .console: return try await console(request, in: target)
      case .network:
        if let id = request.text("request") {
          return try await content(ofRequest: id, in: target)
        }
        return try await network(request, in: target)
      default: throw AgentError(.unsupported, "This is not about a script, console or request.")
      }
    }

    /// Ends all recordings.
    func stop() {
      for (tab, recorder) in recorders { end(recorder, in: tab) }
      lastNumbers.removeAll()
      stoodStill.removeAll()
      runningScripts.removeAll()
    }

    /// Ends the recording of one tab.
    func stop(in tab: UUID) {
      if let recorder = recorders[tab.uuidString] { end(recorder, in: tab.uuidString) }
    }

    /// An idle recording can resume at its previous number. A retired tab cannot.
    func forget(_ tab: String) {
      recorders.removeValue(forKey: tab)?.stop()
      lastNumbers[tab] = nil
      stoodStill.remove(tab)
      runningScripts[tab] = nil
    }

    // MARK: Recording

    /// Only `console` and `network` begin a recording: a page that runs the statement `debugger`
    /// stands still during one.
    private func recorder(for target: AgentEngineTarget) async throws -> AgentPageRecorder {
      // AI control may be off by now.
      try Task.checkCancellation()
      let tab = target.tabID
      let recorder =
        recorders[tab]
        ?? AgentPageRecorder(
          runtime: runtime, panelLeases: panelLeases, target: target,
          after: lastNumbers[tab], patience: patience)
      if recorders.updateValue(recorder, forKey: tab) == nil { watch(recorder, in: tab) }
      try await recorder.start(in: target)
      await endIfStandingStill(recorder, in: tab)
      return recorder
    }

    /// While a script of an agent runs, nobody can tell, and the recording goes on.
    private func endIfStandingStill(_ recorder: AgentPageRecorder, in tab: String) async {
      guard runningScripts[tab] == nil, await recorder.standsStill(),
        isRecording(tab, recorder)
      else { return }
      end(recorder, in: tab)
      stoodStill.insert(tab)
    }

    private func isRecording(_ tab: String, _ recorder: AgentPageRecorder) -> Bool {
      recorders[tab] === recorder
    }

    /// Ends the recording when nobody asks any more, or when the page stands still: it is a tab of
    /// the user.
    private func watch(_ recorder: AgentPageRecorder, in tab: String) {
      Task { [weak self, weak recorder, pause] in
        while true {
          try? await Task.sleep(for: pause)
          guard let self, let recorder, isRecording(tab, recorder) else { return }
          if recorder.lastUse + idleTime <= .now { return end(recorder, in: tab) }
          await endIfStandingStill(recorder, in: tab)
        }
      }
    }

    private func end(_ recorder: AgentPageRecorder, in tab: String) {
      guard isRecording(tab, recorder) else { return }
      recorders[tab] = nil
      lastNumbers[tab] = recorder.record.numbers
      recorder.stop()
    }

    /// Whether the tab is still open in its window.
    private func isThere(_ target: AgentEngineTarget) -> Bool {
      runtime.windowID(forTabID: target.tabID) == target.windowID
    }

    // MARK: Script

    private func run(_ script: String, in target: AgentEngineTarget) async throws -> JSONValue {
      // A late reply from a retired document must not finish a new document's script.
      let id = UUID()
      runningScripts[target.tabID, default: []].insert(id)
      defer {
        runningScripts[target.tabID]?.remove(id)
        if runningScripts[target.tabID]?.isEmpty == true { runningScripts[target.tabID] = nil }
      }
      let reply = try await engine.call(
        .script,
        [
          "expression": script, "returnByValue": true, "awaitPromise": true,
          "timeout": Self.scriptTime,
        ], in: target)
      let result = reply["result"] as? [String: Any] ?? [:]
      if let problem = reply["exceptionDetails"] as? [String: Any] {
        let thrown = problem["exception"] as? [String: Any]
        let text = thrown?["description"] ?? thrown?["value"] ?? problem["text"]
        throw AgentError(.pageError, String("\(text ?? "The script failed.")".prefix(4_000)))
      }
      var answer: [String: JSONValue] = ["type": .string(result["type"] as? String ?? "undefined")]
      // Such as NaN or a bigint.
      if let special = result["unserializableValue"] as? String {
        answer["value"] = .string(special)
      } else if let value = result["value"] {
        answer["value"] = try describe(value)
      }
      return .object(answer)
    }

    /// A long list or object comes as its JSON text, in parts.
    private func describe(_ value: Any) throws -> JSONValue {
      if let text = value as? String { return texts.shorten(text) }
      let data = try JSONSerialization.data(
        withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])
      let short = texts.shorten(String(decoding: data, as: UTF8.self))
      guard short.stringValue != nil else { return short }
      return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    // MARK: Console

    private func console(
      _ request: AgentRequest, in target: AgentEngineTarget
    ) async throws -> JSONValue {
      let recorder = try await recorder(for: target)
      let wait = min(request.number("wait") ?? 0, Self.longestWait)
      let after = request.number("after")
      let words = request.text("contains")
      let onlyProblems = request.isSet("errors")
      let read = { after in
        recorder.record.part(of: \.messages, after: after, limit: Self.limit(of: request)) {
          (!onlyProblems || $0.isProblem)
            && (words.map($0.text.localizedCaseInsensitiveContains) ?? true)
        }
      }
      var part = read(after)
      let deadline = ContinuousClock.now + .milliseconds(wait)
      while part.rows.isEmpty, ContinuousClock.now < deadline, isThere(target),
        isRecording(target.tabID, recorder)
      {
        let seen = part.next
        try await Task.sleep(for: .milliseconds(50))
        part = read(seen)
      }
      return try describe(
        part, as: "messages", of: recorder, in: target, after: after, Self.describe)
    }

    // MARK: Network

    private func network(
      _ request: AgentRequest, in target: AgentEngineTarget
    ) async throws -> JSONValue {
      let recorder = try await recorder(for: target)
      let after = request.number("after")
      let words = request.text("contains")
      let part = recorder.record.part(
        of: \.requests, after: after, limit: Self.limit(of: request)
      ) { words.map($0.address.localizedCaseInsensitiveContains) ?? true }
      return try describe(
        part, as: "requests", of: recorder, in: target, after: after, Self.describe)
    }

    private func content(
      ofRequest id: String, in target: AgentEngineTarget
    ) async throws -> JSONValue {
      let recorder = try await recorder(for: target)
      let requests = recorder.record.requests
      guard let request = requests.first(where: { String($0.number) == id }) else {
        throw AgentError(.invalidArgument, "There is no request \(id) in this tab.")
      }
      guard request.state != .redirected else {
        throw AgentError(.pageError, "A redirect has no content. See the request after it.")
      }
      let content = try await content(of: request, from: recorder, in: target)
      return [
        "id": .string(id), "url": .string(request.address), "isBase64": .bool(content.isBase64),
        "content": texts.shorten(content.text),
      ]
    }

    private func content(
      of request: AgentPageRecord.Request, from recorder: AgentPageRecorder,
      in target: AgentEngineTarget
    ) async throws -> AgentPageRecorder.Content {
      if let content = try? await recorder.content(of: request) { return content }
      // By its address the page only knows the newest one.
      let newest = recorder.record.requests.last { $0.isFor(request.address) }
      if request.method == "GET", newest?.number == request.number,
        let content = try? await recorder.contentInPage(at: request.address)
      {
        return content
      }
      guard isThere(target) else { throw AgentError.tabIsGone }
      throw AgentError(
        .pageError,
        "There is no content. It is only kept for finished requests of the page that is open now, "
          + "up to 1 MB, and not for a page whose server forbids it (no-store). See such a page "
          + "with eval.")
    }

    // MARK: Answers

    private static func limit(of request: AgentRequest) -> Int {
      max(1, request.number("limit") ?? usualLimit)
    }

    private func describe<Row>(
      _ part: AgentPageRecord.Part<Row>, as name: String, of recorder: AgentPageRecorder,
      in target: AgentEngineTarget, after: Int?, _ row: (Row) -> [String: JSONValue]
    ) throws -> JSONValue {
      // Nothing more can come from there. That is not the same as a page that says nothing.
      if part.rows.isEmpty, !isThere(target) { throw AgentError.tabIsGone }
      var answer: [String: JSONValue] = [
        name: .array(part.rows.map { .object(row($0)) }), "next": .int(Int64(part.next)),
      ]
      if part.leftOut > 0 { answer["leftOut"] = .int(Int64(part.leftOut)) }
      if recorder.record.isIncomplete(after: after) { answer["isIncomplete"] = true }
      if stoodStill.remove(target.tabID) != nil {
        answer["note"] = .string(Self.stoodStillNote)
      }
      return .object(answer)
    }

    private static func describe(_ message: AgentPageRecord.Message) -> [String: JSONValue] {
      var row: [String: JSONValue] = [
        "number": .int(Int64(message.number)), "level": .string(message.level),
        "text": .string(message.text),
      ]
      if let date = message.time { row["time"] = time(date) } else { row["isEarlier"] = true }
      if !message.stack.isEmpty {
        row["stack"] = .array(message.stack.map { .string("\($0.function) \($0.source)") })
      }
      if message.isCut { row["isCut"] = true }
      return row
    }

    private static func describe(_ request: AgentPageRecord.Request) -> [String: JSONValue] {
      var row: [String: JSONValue] = [
        "id": .string(String(request.number)), "time": time(request.start),
        "method": .string(request.method), "url": .string(request.address),
        "state": .string(request.state.rawValue),
      ]
      if request.address.count > addressLength {
        row["url"] = .string(String(request.address.prefix(addressLength)))
        row["isCut"] = true
      }
      row["status"] = request.status.map { .int(Int64($0)) }
      row["type"] = request.type.map { .string($0) }
      row["size"] = request.size.map { .int(Int64($0)) }
      row["failure"] = request.failure.map { .string($0) }
      row["milliseconds"] = request.end.map {
        .int(Int64(($0.timeIntervalSince(request.start) * 1_000).rounded()))
      }
      return row
    }

    private static func time(_ date: Date) -> JSONValue {
      .string(date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }
  }
#endif
