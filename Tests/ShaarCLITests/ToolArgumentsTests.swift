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
    Line(
      words: ["settings", "set", "sleepTimeoutMinutes", "--value", "30"], method: .profiles,
      params: ["action": "settingsSet", "key": "sleepTimeoutMinutes", "value": 30]),
    Line(
      words: ["settings", "set", "searchEngine", "bing", "--profile", "Work"], method: .profiles,
      params: ["action": "settingsSet", "key": "searchEngine", "value": "bing", "profile": "Work"]),
    Line(
      words: ["profile", "rename", "Work", "--name", "Lab"], method: .profiles,
      params: ["action": "profileRename", "profile": "Work", "name": "Lab"]),
    Line(
      words: ["folder", "create", "Bills", "--parent-folder", "Work"], method: .folderCreate,
      params: ["name": "Bills", "parentFolder": "Work"]),
    Line(
      words: ["folder", "move", "Bills", "--parent-folder="], method: .profiles,
      params: ["action": "folderMove", "folder": "Bills", "parentFolder": ""]),
    Line(
      words: ["tab", "move", "t", "--folder=", "--pinned"], method: .tabMove,
      params: ["tab": ["t"], "folder": "", "pinned": true]),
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

  @Test func readsMediaCommands() throws {
    let args = try ToolArguments(["screenshot", "--tab=t", "--marks", "--grid", "--raw"])
    #expect(args.params == ["tab": "t", "marks": true, "grid": true, "raw": true])
    let drag = try ToolArguments(["drag", "--tab=t", "--point=10,20", "--to=20,10", "--steps=5"])
    #expect(drag.params["steps"] == 5)
    let list = try ToolArguments(["webmcp", "list", "--tab=t"])
    #expect(list.params == ["tab": "t", "webmcp": "list"])
    let call = try ToolArguments([
      "webmcp", "call", "book", "--tab=t", "--arguments", #"{"count":2}"#,
    ])
    #expect(
      call.params == ["tab": "t", "webmcp": "call", "name": "book", "arguments": ["count": 2]])
    #expect(ToolHelp.text(for: ["webmcp", "call"]).contains("--arguments <JSON object>"))
    #expect(throws: AgentError.self) {
      try ToolArguments(["webmcp", "call", "book", "--tab=t", "--arguments", "[]"])
    }
    #expect(throws: AgentError.self) { try ToolArguments(["webmcp", "call", "", "--tab=t"]) }
  }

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

  @Test func screenshotOptions() throws {
    let help = ToolHelp.text(for: ["screenshot"])
    #expect(help.contains("--format png|jpeg|webp"))
    #expect(help.contains("--quality <number>"))
    let base = ["screenshot", "--tab", "t"]
    #expect(try ToolArguments(base).params == ["tab": "t"])
    #expect(try ToolArguments(base + ["--format=png"]).output == nil)
    for format in ["jpeg", "webp"] {
      let words = base + ["--format", format]
      #expect(try ToolArguments(words).output?.hasSuffix(".\(format)") == true)
      for quality in [1, 100] {
        let arguments = try ToolArguments(words + ["--quality=\(quality)", "--out", "file"])
        #expect(arguments.output == "file")
        #expect(
          arguments.params == [
            "tab": "t", "format": .string(format), "quality": .int(Int64(quality)), "inline": true,
          ])
      }
    }
  }

  @Test(arguments: [
    ["--height=0"], ["--width=16385"], ["--format=webp", "--grid"], ["--format"], ["--format=gif"],
    ["--format=JPEG"], ["--quality", "90"],
    ["--format=png", "--quality=90"], ["--format=jpeg", "--quality"],
    ["--format=jpeg", "--quality=-1"], ["--format=webp", "--quality=101"],
    ["--format=jpeg", "--quality=5.5"], ["--format=webp", "--quality=high"],
  ])
  func refusesBadScreenshotOptions(options: [String]) {
    #expect(throws: AgentError.self) {
      try ToolArguments(["screenshot", "--tab", "t"] + options)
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
    (["tab", "move", "t", "--pinned=maybe"], "'--pinned' takes true or false."),
    (["settings", "set", "searchEngine"], "'settings set' needs 'value'."),
    (["dance"], "There is no such command. 'shaar help' lists them."),
    (["tab"], "There is no such command. 'shaar help' lists them."),
    (["back", "--tab"], "'--tab' needs a value."),
    (["back", "--out", "a"], "'back' has no option '--out'."),
    (["back", "--tab", "t", "--fast"], "'back' has no option '--fast'."),
    (["back"], "'back' needs 'tab'."),
    (["console", "--tab", "t", "--limit", "x"], "'--limit' has to be a whole number."),
    (["snapshot", "--tab=t", "--max-tokens=0"], "'--max-tokens' has to be at least 1."),
    (["snapshot", "--tab=t", "--max-tokens", "1.5"], "'--max-tokens' has to be a whole number."),
    (
      ["fill", "--tab", "t", "--ref", "e", "a", "b"],
      "'b' is too much. Put a text in quotes."
    ),
    (["status", "now"], "'now' is too much. Put a text in quotes."),
  ])
  func saysWhatIsWrong(words: [String], message: String) {
    #expect(throws: AgentError(.invalidArgument, message)) { try ToolArguments(words) }
  }

  @Test func readsSnapshotScopesAndBatchJSON() throws {
    let snapshot = try ToolArguments([
      "snapshot", "--tab", "t", "--selector", ".form", "--max-depth", "0", "--diff",
      "--viewport-only", "--max-tokens", "128",
    ])
    #expect(
      snapshot.params == [
        "tab": "t", "selector": ".form", "maxDepth": 0, "diff": true, "viewportOnly": true,
        "maxTokens": 128,
      ])
    #expect(try ToolArguments(["snapshot", "--tab=t", "--ref=e3"]).params["ref"] == "e3")
    let actions = #"[{"action":"press","key":"Tab"}]"#
    let batch = try ToolArguments([
      "batch", "--tab=t", "--actions", actions, "--stop-on-error=false", "--snapshot",
      "--max-tokens=1", "--viewport-only", "--interactive", "--selector=.form", "--max-depth=0",
    ])
    #expect(
      batch.params == [
        "tab": "t", "actions": [["action": "press", "key": "Tab"]], "stopOnError": false,
        "snapshot": true, "maxTokens": 1, "viewportOnly": true, "interactive": true,
        "selector": ".form", "maxDepth": 0,
      ])
    #expect(
      try ToolArguments(["batch", "--tab=t", actions]).params["actions"] == batch.params["actions"])
    #expect(throws: AgentError.self) { try ToolArguments(["batch", "--tab=t", "["]) }
    #expect(throws: AgentError.self) { try ToolArguments(["batch", "--tab=t", "[]"]) }
    #expect(throws: AgentError.self) {
      try ToolArguments(["snapshot", "--tab=t", "--max-depth=-1"])
    }
  }
}
