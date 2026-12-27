// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import ShaarAgentProtocol

  extension AgentPages {
    /// AgentService holds a single tab turn across all steps, including waits and the final read.
    func batch(_ request: AgentRequest, in target: AgentEngineTarget) async throws -> JSONValue {
      let actions = try request.batchActions()
      var steps: [JSONValue] = []
      var done = true
      for action in actions {
        try Task.checkCancellation()
        var summary: [String: JSONValue] = ["action": .string(action.method.rawValue)]
        do {
          _ = try await step(action, in: target, includeNews: false)
          summary["done"] = true
        } catch {
          try Task.checkCancellation()
          let failure = AgentError(error)
          done = false
          summary["done"] = false
          summary["error"] = .string(failure.code.rawValue)
          summary["message"] = .string(String(failure.message.prefix(256)))
        }
        steps.append(.object(summary))
        if !done && request.params["stopOnError"] != false { break }
      }
      try Task.checkCancellation()
      var result: [String: JSONValue] = ["done": .bool(done), "steps": .array(steps)]
      if request.isSet("snapshot") || request.isSet("diff") {
        let options = request.params.filter {
          ["diff", "interactive", "selector", "maxDepth", "viewportOnly", "maxTokens"].contains(
            $0.key)
        }
        let read = AgentRequest(.snapshot, options, agent: request.agent)
        do {
          let final = try await step(read, in: target, includeNews: false)
          for (key, value) in final.objectValue ?? [:] { result[key] = value }
        } catch {
          // Keep the receipts for completed actions even if the page vanished during the read.
          try Task.checkCancellation()
          result["done"] = false
          result["snapshotError"] = .string(AgentError(error).code.rawValue)
        }
      }
      return .object(result)
    }
  }
#endif
