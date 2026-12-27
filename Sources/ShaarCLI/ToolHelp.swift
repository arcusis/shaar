// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ShaarAgentProtocol

enum ToolHelp {
  static var all: String {
    let own = [
      ("mcp", "Run the MCP server."), ("skills get", "Print the guide for agents."),
      ("setup", "Connect an AI program with Shaar."),
      ("version", "Print the Shaar app version."),
    ]
    let commands = AgentCommand.cli.map { ($0.words, $0.summary) } + own
    let width = commands.map(\.0.count).max() ?? 0
    let lines = commands.map { words, summary in
      "  \(words)\(String(repeating: " ", count: width - words.count))  \(summary)"
    }
    return """
      shaar - work in the tabs of the browser Shaar

      \(lines.joined(separator: "\n"))

      Browser commands take --json. 'shaar help <command>' shows its options.
      Use -h or --help for help and -v or --version for the Shaar app version.
      """
  }

  static func text(for words: [String]) -> String {
    switch words.first {
    case "mcp":
      return """
        shaar mcp

        Run the MCP server. It reads one request per line from standard input and writes
        replies to standard output until the client closes standard input.
        """
    case "setup": return AgentSetup.help
    case "skills": return "shaar skills get\n\nPrint the guide for agents."
    case "version", "--version", "-v":
      return "shaar version | shaar --version | shaar -v\n\nPrint the Shaar app version."
    default: break
    }
    guard let command = AgentCommand.cli.first(where: { $0.words == words.joined(separator: " ") })
    else { return all }
    var lines = command.options.map(line)
    if command.method == .snapshot {
      lines.append("  Apply edits in order using one-based line numbers. A new scope starts fresh.")
    }
    if command.method == .batch {
      lines.append("  Each action can be click, fill, type, press, choose, hover, scroll or wait.")
      lines.append("  Outline options apply to the final --snapshot or --diff.")
      lines.append(
        #"  shaar batch --tab t '[{"action":"fill","ref":"e1","value":"a"},{"action":"press","key":"Enter"}]' --diff"#
      )
      lines.append("  Use --stop-on-error=false to continue after a failed action.")
    }
    if command.action == .settingsSet {
      lines.append("  Example: shaar settings set sidebarInitiallyVisible false --json")
    }
    if command.method == .screenshot { lines.append("  --out <text>  Where to save the picture.") }
    return ([usage(of: command), "", command.summary, ""] + lines).joined(separator: "\n")
  }

  private static func usage(of command: AgentCommand) -> String {
    let options = command.options.map { option in
      let name =
        switch (command.method, option.name) {
        case (.wait, "hidden"): "selector"
        case (.wait, "noText"): "text"
        default: option.name
        }
      let value = option.kind == .flag ? "" : " <\(name)>"
      let text = option.name == command.bareOption ? "<\(option.name)>" : option.flag + value
      return option.isRequired ? text : "[\(text)]"
    }
    return (["shaar", command.words] + options).joined(separator: " ")
  }

  private static func line(_ option: AgentCommand.Option) -> String {
    let value =
      switch option.kind {
      case .object: " <JSON object>"
      case .text: " <text>"
      case .scalar: " <text|true|false|integer>"
      case .number: option.minimum.map { " <number> (minimum \($0))" } ?? " <number>"
      case .flag: ""
      case .actions: " <JSON array>"
      case .list: " <text>, more than once"
      case .choice(let choices): " \(choices.joined(separator: "|"))"
      }
    return "  \(option.flag)\(value)  \(option.summary)"
  }
}
