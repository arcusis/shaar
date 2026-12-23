// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Synchronization
import Testing

@testable import ShaarCLI

@Suite struct ShaarToolTests {
  private final class App: Sendable {
    private let request = Mutex<AgentRequest?>(nil)

    var last: AgentRequest? { request.withLock { $0 } }

    func take(_ new: AgentRequest) { request.withLock { $0 = new } }
  }

  private let app = App()

  private func tool(_ response: AgentResponse) -> ShaarTool {
    ShaarTool(
      answer: { [app] in
        app.take($0)
        return response
      }, environment: ["SHAAR_AGENT": "Example"], folder: "/work")
  }

  @Test func printsTheAnswer() async {
    let output = await tool(AgentResponse(["title": "Home"])).run(["text", "--tab", "t"])
    #expect(output == ShaarTool.Output(text: "title: Home"))
    #expect(app.last == AgentRequest(.text, ["tab": "t"], agent: "Example"))
  }

  @Test func printsJSON() async {
    let output = await tool(AgentResponse(["b": 1, "a": "x/y"])).run(["status", "--json"])
    #expect(output.text == #"{"result":{"a":"x/y","b":1}}"#)
  }

  @Test func saysWhatWentWrong() async {
    let tool = self.tool(AgentResponse(AgentError(.tabNotFound, "Gone.")))
    #expect(
      await tool.run(["back", "--tab", "t"])
        == ShaarTool.Output(problem: "tabNotFound: Gone.", exitCode: 4))
    let json = await tool.run(["back", "--tab", "t", "--json"])
    #expect(json.text == #"{"error":{"code":"tabNotFound","message":"Gone."}}"#)
    #expect(json.exitCode == 4)
  }

  @Test func saysThatASandboxIsInTheWay() async throws {
    let path = FileManager.default.temporaryDirectory
      .appending(path: "s\(UUID().uuidString.prefix(8))/control.sock").path
    let listener = try #require(AgentSocket.listen(at: path))
    defer { close(listener) }
    chmod(path, 0)
    let refused = await ShaarConnection(path: path).answer(AgentRequest(.status)).error
    #expect(refused?.code == .notAllowed && refused?.message.contains("over MCP") == true)
    unlink(path)
    for place in [path, nil] {
      let error = await ShaarConnection(path: place).answer(AgentRequest(.status)).error
      #expect(error?.code == .notRunning)
    }
  }

  @Test func savesAPicture() async throws {
    let place = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
    let tool = self.tool(AgentResponse(["picture": "QUJD"]))
    let output = await tool.run(["screenshot", "--tab", "t", "--out", place.path])
    #expect(output.text == "path: \(place.path)")
    #expect(try Data(contentsOf: place) == Data("ABC".utf8))
    try FileManager.default.removeItem(at: place)
    let failure = await tool.run(["screenshot", "--tab", "t", "--out", "/missing/folder/a.png"])
    #expect(failure.exitCode == 2)
  }

  @Test func givesWholePathsToTheApp() async {
    _ = await tool(AgentResponse(.null)).run(
      ["upload", "--tab", "t", "--ref", "e1", "a.txt", "/b/../c"])
    #expect(app.last?.params["files"] == ["/work/a.txt", "/c"])
  }

  @Test(arguments: AgentCommand.all) func explainsEveryCommand(command: AgentCommand) async {
    let words = command.words.split(separator: " ").map(String.init)
    let output = await tool(AgentResponse(.null)).run(["help"] + words)
    #expect(output.text.hasPrefix("shaar \(command.words)"))
    #expect(output.text.contains(command.summary))
    for option in command.options { #expect(output.text.contains(option.flag)) }
    #expect(await tool(AgentResponse(.null)).run(words + ["--help"]) == output)
  }

  @Test func listsEveryCommand() async {
    let output = await tool(AgentResponse(.null)).run([])
    for command in AgentCommand.all { #expect(output.text.contains("  \(command.words) ")) }
    #expect(app.last == nil)
  }

  @Test func printsTheGuide() async {
    let output = await tool(AgentResponse(.null)).run(["skills", "get"])
    #expect(output.text == AgentGuide.text)
  }
}
