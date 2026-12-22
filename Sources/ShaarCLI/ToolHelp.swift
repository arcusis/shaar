// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ShaarAgentProtocol

enum ToolHelp {
  static var all: String {
    let own = [
      ("mcp", "Serve all of this over MCP."), ("skills get", "Print the guide for agents."),
      ("setup", "Connect an AI program with Shaar."),
    ]
    let commands = AgentCommand.all.map { ($0.words, $0.summary) } + own
    let width = commands.map(\.0.count).max() ?? 0
    let lines = commands.map { words, summary in
      "  \(words)\(String(repeating: " ", count: width - words.count))  \(summary)"
    }
    return """
      shaar - work in the tabs of the browser Shaar

      \(lines.joined(separator: "\n"))

      Every command takes --json. 'shaar help <command>' shows its options.
      """
  }

  static func text(for words: [String]) -> String {
    guard let command = AgentCommand.all.first(where: { $0.words == words.joined(separator: " ") })
    else { return all }
    var lines = command.options.map(line)
    if command.method == .screenshot { lines.append("  --out <text>  Where to save the picture.") }
    return ([usage(of: command), "", command.summary, ""] + lines).joined(separator: "\n")
  }

  private static func usage(of command: AgentCommand) -> String {
    let options = command.options.map { option in
      let value = option.kind == .flag ? "" : " <\(option.name)>"
      let text = option.name == command.bareOption ? "<\(option.name)>" : option.flag + value
      return option.isRequired ? text : "[\(text)]"
    }
    return (["shaar", command.words] + options).joined(separator: " ")
  }

  private static func line(_ option: AgentCommand.Option) -> String {
    let value =
      switch option.kind {
      case .text: " <text>"
      case .number: " <number>"
      case .flag: ""
      case .list: " <text>, more than once"
      case .choice(let choices): " \(choices.joined(separator: "|"))"
      }
    return "  \(option.flag)\(value)  \(option.summary)"
  }
}
