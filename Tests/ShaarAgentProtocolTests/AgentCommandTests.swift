// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Testing

@Suite struct AgentCommandTests {
  @Test func everyMethodIsDescribedOnce() {
    #expect(Set(AgentCommand.all.map(\.method)) == Set(AgentMethod.allCases))
    #expect(AgentCommand.all.count == AgentMethod.allCases.count)
    #expect(Set(AgentCommand.all.map(\.words)).count == AgentCommand.all.count)
  }

  @Test(arguments: AgentCommand.all) func namesOnlyItsOwnOptions(command: AgentCommand) {
    let names = command.options.map(\.name)
    #expect(Set(names).count == names.count)
    #expect(Set(command.oneOf).isSubset(of: names))
    #expect(command.bareOption.map(names.contains) ?? true)
  }

  @Test func writesFlagsAsInATerminal() {
    let option = AgentCommand.of(.screenshot).options.first { $0.name == "fullPage" }
    #expect(option?.flag == "--full-page")
  }

  struct Call: Sendable {
    let method: AgentMethod
    let params: [String: JSONValue]
    var problem: String?
  }

  static let calls = [
    Call(method: .click, params: ["tab": "1", "ref": "e1"]),
    Call(method: .click, params: ["tab": "1", "point": "1,2", "count": 2]),
    Call(
      method: .click, params: ["tab": "1", "ref": "e1", "point": "1,2"],
      problem: "'click' needs exactly one of: ref, point."),
    Call(
      method: .click, params: ["tab": "1"], problem: "'click' needs exactly one of: ref, point."),
    Call(method: .click, params: ["ref": "e1"], problem: "'click' needs 'tab'."),
    Call(method: .status, params: ["force": true], problem: "'status' has no option 'force'."),
    Call(method: .tabSelect, params: ["tab": 1], problem: "'tab' has to be text."),
    Call(method: .tabClose, params: ["tab": "1"]),
    Call(method: .tabClose, params: ["tab": ["1", "2"]]),
    Call(method: .tabClose, params: ["tab": 1], problem: "'tab' has to be a list of texts."),
    Call(
      method: .console, params: ["tab": "1", "limit": "3"],
      problem: "'limit' has to be a whole number."),
    Call(
      method: .reload, params: ["tab": "1", "hard": 1], problem: "'hard' has to be true or false."),
    Call(
      method: .upload, params: ["tab": "1", "ref": "e1", "files": ["/a", 1]],
      problem: "'files' has to be a list of texts."),
    Call(
      method: .dialog, params: ["tab": "1", "answer": "maybe"],
      problem: "'answer' has to be one of: accept, dismiss."),
  ]

  @Test(arguments: calls) func checksTheOptions(call: Call) {
    #expect(AgentCommand.of(call.method).problem(in: call.params) == call.problem)
  }
}
