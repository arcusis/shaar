// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Synchronization
import Testing

@Suite struct AgentMCPServerTests {
  private final class Program: Sendable {
    private let lines = Mutex<[JSONValue]>([])

    var answers: [JSONValue] { lines.withLock { $0 } }

    func take(_ line: Data) {
      guard let value = try? JSONDecoder().decode(JSONValue.self, from: line) else { return }
      lines.withLock { $0.append(value) }
    }
  }

  private let program = Program()

  private func server(
    _ execute: @escaping AgentMCPServer.Execute = { _ in AgentResponse("done") }
  ) -> AgentMCPServer {
    AgentMCPServer(
      version: "1.2", instructions: "Guide", send: { [program] in program.take($0) },
      execute: execute)
  }

  private func say(_ text: String, to server: AgentMCPServer) async {
    await server.receive(Data(text.utf8))
    await server.waitForCalls()
  }

  @Test func greets() async {
    await say(
      #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#,
      to: server())
    let result = program.answers.first?["result"]
    #expect(result?["protocolVersion"] == "2025-06-18")
    #expect(result?["serverInfo"] == ["name": "shaar", "version": "1.2"])
    #expect(result?["instructions"] == "Guide")
  }

  @Test func offersTheNewestVersionToAnUnknownOne() async {
    await say(
      #"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"1"}}"#,
      to: server())
    #expect(program.answers.first?["id"] == "a")
    #expect(program.answers.first?["result"]?["protocolVersion"] == "2025-11-25")
  }

  @Test func listsEveryCommandAsATool() async throws {
    await say(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#, to: server())
    let tools = try #require(program.answers.first?["result"]?["tools"]?.arrayValue)
    #expect(tools.count == AgentMethod.allCases.count)
    let upload = try #require(tools.first { $0["name"] == "shaar_upload" })
    #expect(upload["inputSchema"]?["required"] == ["tab", "ref", "files"])
    #expect(upload["inputSchema"]?["properties"]?["files"]?["items"] == ["type": "string"])
    #expect(upload["annotations"]?["readOnlyHint"] == false)
    let list = try #require(tools.first { $0["name"] == "shaar_tab_list" })
    #expect(list["annotations"]?["readOnlyHint"] == true)
  }

  @Test func passesACallOnWithTheNameOfTheProgram() async {
    let server = self.server {
      AgentResponse(["agent": .string($0.agent ?? ""), "tab": $0.params["tab"]!])
    }
    await say(
      #"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"example"}}}"#, to: server)
    await say(
      #"{"id":2,"method":"tools/call","params":{"name":"shaar_back","arguments":{"tab":"t"}}}"#,
      to: server)
    #expect(program.answers.last?["result"]?["content"]?[0]?["text"] == "agent: example\ntab: t")
  }

  @Test func givesAPictureAsAPicture() async {
    let server = self.server { _ in AgentResponse(["picture": "QUJD"]) }
    await say(#"{"id":1,"method":"tools/call","params":{"name":"shaar_screenshot"}}"#, to: server)
    #expect(
      program.answers.last?["result"]?["content"]
        == [["type": "image", "data": "QUJD", "mimeType": "image/png"]])
  }

  @Test func tellsTheModelWhatWentWrong() async {
    let server = self.server { _ in AgentResponse(AgentError(.tabNotFound, "Gone.")) }
    await say(#"{"id":1,"method":"tools/call","params":{"name":"shaar_back"}}"#, to: server)
    #expect(program.answers.last?["result"]?["isError"] == true)
    #expect(program.answers.last?["result"]?["content"]?[0]?["text"] == "tabNotFound: Gone.")
  }

  @Test func severalCallsRunAtOnceAndCanBeCancelled() async {
    let server = self.server { request in
      if request.method == .wait { try? await Task.sleep(for: .seconds(600)) }
      return AgentResponse("done")
    }
    await server.receive(
      Data(#"{"id":1,"method":"tools/call","params":{"name":"shaar_wait"}}"#.utf8))
    await server.receive(
      Data(#"{"id":2,"method":"tools/call","params":{"name":"shaar_status"}}"#.utf8))
    await say(
      #"{"method":"notifications/cancelled","params":{"requestId":1}}"#, to: server)
    #expect(program.answers.map { $0["id"] } == [2])
  }

  @Test(arguments: [
    (#"nonsense"#, -32600), (#"{"id":1,"method":"other"}"#, -32601),
    (#"{"id":1,"method":"tools/call","params":{"name":"other"}}"#, -32602),
  ])
  func refusesWhatItDoesNotKnow(line: String, code: Int64) async {
    await say(line, to: server())
    #expect(program.answers.first?["error"]?["code"]?.intValue == code)
  }

  @Test func answersNoNotification() async {
    await say(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, to: server())
    await say(#"{"id":1,"method":"ping"}"#, to: server())
    #expect(program.answers.count == 1)
  }
}
