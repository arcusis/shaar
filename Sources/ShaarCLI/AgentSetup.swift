// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol

/// `shaar setup`: connects AI programs with Shaar.
enum AgentSetup {
  static let help = """
    shaar setup                 List the AI programs and whether they are connected.
    shaar setup <program>       Connect one: \(AIProgram.names).
    shaar setup skill           Tell every agent with a terminal about Shaar, without MCP.
    shaar setup mcp             Print the entry for any other program that speaks MCP.

      --ask     Let the program go on asking you before it uses Shaar.
      --print   Only show what would be done.
      --remove  Take the connection back.
    """

  private static let flags: Set = ["--ask", "--print", "--remove"]

  static func run(
    _ arguments: [String], tool: String? = ownPath, places: AIProgramPlaces = AIProgramPlaces(),
    apply: (([AISetupStep]) throws -> Void)? = nil
  ) -> ShaarTool.Output {
    let chosen = Set(arguments.filter { $0.hasPrefix("--") })
    let names = arguments.filter { !$0.hasPrefix("--") }
    guard chosen.isSubset(of: flags), names.count < 2 else {
      return .init(problem: help, exitCode: 2)
    }
    guard let tool, !AppPlace.isPassing(URL(filePath: tool)) else {
      return .init(
        problem: "Move Shaar to the Applications folder and open it from there first.", exitCode: 1)
    }
    let skill = AgentSkillFolder(places: places, tool: tool)
    switch names.first {
    case nil: return .init(text: list(places, skill))
    case "mcp": return .init(text: AIProgramPlaces.entry(tool: tool))
    case "skill": return setUp(skill, chosen)
    case let name?:
      guard let program = AIProgram(rawValue: name) else {
        return .init(problem: "Shaar does not know '\(name)'.\n\n\(help)", exitCode: 2)
      }
      return setUp(program, tool, places, chosen, apply ?? AISetup(places: places).apply)
    }
  }

  private static func setUp(
    _ program: AIProgram, _ tool: String, _ places: AIProgramPlaces, _ chosen: Set<String>,
    _ apply: ([AISetupStep]) throws -> Void
  ) -> ShaarTool.Output {
    let isRemoved = chosen.contains("--remove")
    let steps =
      isRemoved
      ? places.disconnect(program)
      : places.connect(program, tool: tool, asks: chosen.contains("--ask"))
    if chosen.contains("--print") {
      return .init(text: steps.map(\.description).joined(separator: "\n"))
    }
    do {
      try apply(steps)
    } catch {
      return .init(problem: "\(error)", exitCode: 1)
    }
    if isRemoved { return .init(text: "\(program.title) is no longer connected.") }
    return .init(text: report(on: program, places, asks: chosen.contains("--ask")))
  }

  private static func setUp(
    _ skill: AgentSkillFolder, _ chosen: Set<String>
  ) -> ShaarTool.Output {
    let isRemoved = chosen.contains("--remove")
    if chosen.contains("--print") {
      return .init(text: isRemoved ? "Remove \(skill.file.path)" : skill.text)
    }
    do {
      try isRemoved ? skill.remove() : skill.install()
      return .init(text: isRemoved ? "The skill is gone." : "Written to \(skill.file.path)")
    } catch {
      return .init(problem: "\(error)", exitCode: 1)
    }
  }

  /// The AI program that runs this tool, for the sign on the tab.
  static func programName(in environment: [String: String]) -> String? {
    environment["SHAAR_AGENT"] ?? (environment["CLAUDECODE"] == nil ? nil : "Claude Code")
  }

  // MARK: - Texts

  private static func list(_ places: AIProgramPlaces, _ skill: AgentSkillFolder) -> String {
    let lines = AIProgram.allCases.map { program in
      let state =
        places.isConnected(program)
        ? "connected" : places.isInstalled(program) ? "not connected" : "not found"
      return "\(program.rawValue): \(state)"
    }
    let ours = "skill: \(skill.isInstalled ? "installed" : "not installed")"
    return (lines + [ours, "", help]).joined(separator: "\n")
  }

  private static func report(
    on program: AIProgram, _ places: AIProgramPlaces, asks: Bool
  ) -> String {
    let permission =
      asks
      ? "It asks you before it uses Shaar."
      : places.advice(for: program)
        ?? "It uses Shaar without asking you. To change that: shaar setup \(program.rawValue) --ask"
    return """
      \(program.title) is connected. Start it again, then it knows Shaar.
      \(permission)
      AI control has to be on in Shaar, in Settings → AI Agents.
      """
  }

  /// The tool inside the app. A link to it may go away.
  private static var ownPath: String? {
    Bundle.main.executableURL?.resolvingSymlinksInPath().path
  }
}
