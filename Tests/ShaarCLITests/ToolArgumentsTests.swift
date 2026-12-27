// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ShaarAgentProtocol
import Testing

@testable import ShaarCLI

@Suite struct ToolArgumentsTests {
  struct Line: Sendable {
    let words: [String]
    let method: AgentMethod
    let params: [String: JSONValue]
  }

  static let lines = [
    Line(words: ["status"], method: .status, params: [:]),
    Line(
      words: ["tab", "open", "example.com", "--focus"], method: .tabOpen,
      params: ["url": "example.com", "focus": true]),
    Line(
      words: ["click", "--tab", "t", "e3", "--count", "2"], method: .click,
      params: ["tab": "t", "ref": "e3", "count": 2]),
    Line(
      words: ["fill", "--tab=t", "--ref=e3", "--value=a=b"], method: .fill,
      params: ["tab": "t", "ref": "e3", "value": "a=b"]),
    Line(
      words: ["fill", "--tab", "t", "--ref", "e3", "--", "--5"], method: .fill,
      params: ["tab": "t", "ref": "e3", "value": "--5"]),
    Line(
      words: ["upload", "--tab", "t", "--ref", "e3", "a", "b"], method: .upload,
      params: ["tab": "t", "ref": "e3", "files": ["a", "b"]]),
    Line(
      words: ["tab", "move", "a", "b", "--folder", "Travel", "--pinned=false"], method: .tabMove,
      params: ["tab": ["a", "b"], "folder": "Travel", "pinned": false]),
    Line(
      words: ["screenshot", "--tab", "t", "--full-page"], method: .screenshot,
      params: ["tab": "t", "fullPage": true]),
  ]

  @Test(arguments: lines) func reads(line: Line) throws {
    let arguments = try ToolArguments(line.words)
    #expect(arguments.method == line.method)
    #expect(arguments.params == line.params)
  }

  @Test func gotoWaitsForLoadByDefaultAndOffersEarlierMilestones() throws {
    let command = ["goto", "--tab", "t", "example.org"]
    let original = try ToolArguments(command)
    #expect(original.params == ["tab": "t", "url": "example.org"])
    for value in ["load", "domcontentloaded", "none"] {
      let arguments = try ToolArguments(command + ["--wait-until", value])
      #expect(arguments.params["waitUntil"] == .string(value))
    }
    #expect(ToolHelp.text(for: ["goto"]).contains("--wait-until load|domcontentloaded|none"))
    #expect(throws: AgentError.self) { try ToolArguments(command + ["--wait-until=idle"]) }
    #expect(throws: AgentError.self) {
      try ToolArguments(["back", "--tab=t", "--wait-until=none"])
    }
  }

  @Test func waitsForASingleAbsenceCondition() throws {
    let wait = ["wait", "--tab=t"]
    let hidden = try ToolArguments(wait + ["--hidden", ".busy", "--timeout=300"])
    #expect(hidden.params == ["tab": "t", "hidden": ".busy", "timeout": 300])
    let absent = try ToolArguments(wait + ["--no-text=Saving changes"])
    #expect(absent.params == ["tab": "t", "noText": "Saving changes"])
    let help = ToolHelp.text(for: ["wait"])
    #expect(help.contains("--hidden <selector>"))
    #expect(help.contains("--no-text <text>"))
    for flags in [
      ["--hidden"], ["--no-text"], ["--hidden=x", "--selector=y"],
      ["--no-text=a", "--load"], ["--no-text=a", "--hidden=b"],
    ] {
      #expect(throws: AgentError.self) { try ToolArguments(wait + flags) }
    }
  }

  @Test func readsWhatIsForTheToolItself() throws {
    let arguments = try ToolArguments([
      "screenshot", "--tab", "t", "--out", "a.png", "--json", "--agent", "Example",
    ])
    #expect(arguments.output == "a.png")
    #expect(arguments.isJSON)
    #expect(arguments.agent == "Example")
  }

  @Test(arguments: [
    (["dance"], "There is no such command. 'shaar help' lists them."),
    (["tab"], "There is no such command. 'shaar help' lists them."),
    (["back", "--tab"], "'--tab' needs a value."),
    (["back", "--out", "a"], "'back' has no option '--out'."),
    (["back", "--tab", "t", "--fast"], "'back' has no option '--fast'."),
    (["back"], "'back' needs 'tab'."),
    (["console", "--tab", "t", "--limit", "x"], "'--limit' has to be a whole number."),
    (
      ["fill", "--tab", "t", "--ref", "e", "a", "b"],
      "'b' is too much. Put a text in quotes."
    ),
    (["status", "now"], "'now' is too much. Put a text in quotes."),
  ])
  func saysWhatIsWrong(words: [String], message: String) {
    #expect(throws: AgentError(.invalidArgument, message)) { try ToolArguments(words) }
  }
}
