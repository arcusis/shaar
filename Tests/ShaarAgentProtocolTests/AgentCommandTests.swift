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

  @Test(arguments: AgentCommand.cli) func namesOnlyItsOwnOptions(command: AgentCommand) {
    let names = command.options.map(\.name)
    #expect(Set(names).count == names.count)
    #expect(Set(command.oneOf).isSubset(of: names))
    #expect(command.bareOption.map(names.contains) ?? true)
  }

  @Test func validatesEachWorkspaceActionBeforeDispatch() {
    #expect(Set(AgentCommand.workspace.compactMap(\.action)) == Set(AgentCommand.Action.allCases))
    let profiles = AgentCommand.of(.profiles)
    for params: [String: JSONValue] in [
      ["action": "unknown"], ["action": "profileDelete"],
      ["action": "profileSwitch", "profile": 1],
      ["action": "settingsGet", "key": "searchEngine", "value": "bing"],
      ["action": "settingsSet", "key": "searchEngine", "value": []],
      ["action": "settingsList", "key": "searchEngine"],
      ["action": "spaceRename", "space": "Work"],
      ["action": "folderMove", "folder": "Test", "parentFolder": false],
    ] {
      #expect(profiles.problem(in: params) != nil)
    }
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

  @Test(
    arguments: [
      ["ref": "e1", "selector": "#save"], ["maxDepth": -1], ["maxDepth": .double(1.5)], ["diff": 1],
      ["maxTokens": 0], ["maxTokens": -1], ["maxTokens": .double(1.5)], ["viewportOnly": "true"],
    ] as [[String: JSONValue]])
  func rejectsInvalidScopes(options: [String: JSONValue]) {
    let params = options.merging(["tab": "t"]) { $1 }
    #expect(AgentCommand.of(.snapshot).problem(in: params) != nil)
  }

  @Test func validatesEveryActionAndPreservesTheCaller() throws {
    let request = AgentRequest(
      .batch,
      [
        "tab": "t",
        "actions": [
          ["action": "choose", "ref": "e7", "option": "One"],
          ["action": "wait", "selector": "#ok", "timeout": 500],
        ],
      ], agent: "Helper")
    #expect(
      try request.batchActions() == [
        AgentRequest(.choose, ["tab": "t", "ref": "e7", "option": "One"], agent: "Helper"),
        AgentRequest(.wait, ["tab": "t", "selector": "#ok", "timeout": 500], agent: "Helper"),
      ])
  }

  @Test(
    arguments: [
      .null, "click", [], [1], [[:]], [["action": "batch"]], [["action": "eval"]],
      [["action": "click", "ref": "e1", "tab": "other"]],
      [["action": "click", "ref": "e1", "point": "0,0"]],
      [["action": "wait", "load": true, "timeout": "1"]],
      [["action": "scroll", "direction": "far"]],
      .array(Array(repeating: ["action": "wait", "load": true], count: 101)),
    ] as [JSONValue])
  func rejectsMalformedActions(actions: JSONValue) {
    #expect(AgentCommand.of(.batch).problem(in: ["tab": "t", "actions": actions]) != nil)
  }
}
