// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation
  import ShaarAgentProtocol

  /// Takes the callers at the socket. Each connection is for one request and its answer, and each
  /// has its own queue, so many can wait at the same time.
  final class AgentServer: Sendable {
    typealias Answer = @Sendable (AgentRequest) async -> AgentResponse

    private let callers: any DispatchSourceRead

    /// `nil` if another copy of Shaar listens there or the place cannot be made.
    init?(path: String, answer: @escaping Answer) {
      guard let listener = AgentSocket.listen(at: path) else { return nil }
      callers = DispatchSource.makeReadSource(
        fileDescriptor: listener, queue: DispatchQueue(label: "com.arcusis.browser.agents"))
      callers.setEventHandler {
        let caller = accept(listener, nil, nil)
        guard caller >= 0 else { return }
        guard let connection = AgentSocket(connected: caller) else {
          close(caller)
          return
        }
        Self.serve(connection, answer)
      }
      callers.setCancelHandler { close(listener) }
      callers.activate()
    }

    deinit { stop() }

    /// Answers that are on their way still arrive.
    func stop() { callers.cancel() }

    private static func serve(_ connection: AgentSocket, _ answer: @escaping Answer) {
      let queue = DispatchQueue(label: "com.arcusis.browser.agent")
      queue.async {
        guard let line = connection.readLine() else { return connection.close() }
        let work = Task { await reply(to: line, answer) }
        // Nothing more is said until the answer, so this only fires when the caller hangs up. Then
        // nobody wants the answer any more.
        let hangUp = DispatchSource.makeReadSource(
          fileDescriptor: connection.descriptor, queue: queue)
        hangUp.setEventHandler {
          work.cancel()
          hangUp.cancel()
        }
        hangUp.setCancelHandler { connection.close() }
        hangUp.activate()
        Task {
          let response = await work.value
          queue.async {
            guard !hangUp.isCancelled else { return }
            _ = connection.send(response)
            hangUp.cancel()
          }
        }
      }
    }

    private static func reply(to line: Data, _ answer: Answer) async -> AgentResponse {
      guard let request = try? JSONDecoder().decode(AgentRequest.self, from: line) else {
        return AgentResponse(
          AgentError(.invalidRequest, "This version of Shaar does not know this request."))
      }
      return await answer(request)
    }
  }
#endif
