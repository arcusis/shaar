// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// An AI program that Shaar can connect to itself, with `shaar setup` or in Settings.
package enum AIProgram: String, CaseIterable, Sendable {
  case claude, codex, antigravity, cursor

  package var title: String {
    switch self {
    case .claude: "Claude Code"
    case .codex: "Codex"
    case .antigravity: "Antigravity"
    case .cursor: "Cursor"
    }
  }

  /// How it is started in a terminal.
  var command: String {
    switch self {
    case .claude: "claude"
    case .codex: "codex"
    case .antigravity: "agy"
    case .cursor: "cursor-agent"
    }
  }

  /// The app, for those that can be there without a command.
  var app: String? {
    switch self {
    case .claude, .codex: nil
    case .antigravity: "Antigravity"
    case .cursor: "Cursor"
    }
  }

  package static var names: String { allCases.map(\.rawValue).joined(separator: ", ") }
}

/// One thing that the setup does, in a form that can also be shown.
package enum AISetupStep: Equatable, Sendable {
  /// The program's own command. It keeps this setting in a file that it changes all the time.
  case run([String], mayFail: Bool = false)
  case set(JSONValue, at: [String], in: URL)
  case add(String, toListAt: [String], in: URL)
  case remove(at: [String], in: URL)
  /// - Parameter keepsList: whether the list stays when it is empty, because that says something.
  case removeItem(String, fromListAt: [String], in: URL, keepsList: Bool = false)
  /// The line in Codex's settings that lets the tools of Shaar run without a question.
  case approveInCodex(Bool, in: URL)
}

extension AISetupStep: CustomStringConvertible {
  package var description: String {
    switch self {
    case .run(let command, _): "Run: \(command.joined(separator: " "))"
    case .set(_, let path, let file): "Set \(path.joined(separator: ".")) in \(file.path)"
    case .add(let item, let path, let file):
      "Add \(item) to \(path.joined(separator: ".")) in \(file.path)"
    case .remove(let path, let file): "Remove \(path.joined(separator: ".")) from \(file.path)"
    case .removeItem(let item, let path, let file, _):
      "Remove \(item) from \(path.joined(separator: ".")) in \(file.path)"
    case .approveInCodex(let isApproved, let file):
      "\(isApproved ? "Let" : "Do not let") Codex use Shaar without asking, in \(file.path)"
    }
  }
}

/// What has to be done for each program, and where its settings are.
package struct AIProgramPlaces: Sendable {
  static let server = "shaar"
  private static let servers = ["mcpServers", server]

  package let home: URL
  package let environment: [String: String]
  /// What all users of this Mac share, such as `Applications`, is in here.
  let root: URL

  package init(
    home: URL = FileManager.default.homeDirectoryForCurrentUser,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    root: URL = URL(filePath: "/", directoryHint: .isDirectory)
  ) {
    self.home = home
    self.environment = environment
    self.root = root
  }

  // MARK: - Steps

  /// The entry that most programs understand, for those that Shaar does not know.
  package static func entry(tool: String) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let entry: JSONValue = .object(["mcpServers": .object([server: start(tool)])])
    return (try? encoder.encode(entry)).map { String(decoding: $0, as: UTF8.self) } ?? ""
  }

  private static func start(_ tool: String) -> JSONValue {
    .object(["command": .string(tool), "args": .array([.string("mcp")])])
  }

  /// - Parameter asks: whether the program goes on asking its user before it uses a tool of Shaar.
  package func connect(_ program: AIProgram, tool: String, asks: Bool) -> [AISetupStep] {
    switch program {
    case .claude:
      // It refuses to replace an entry.
      [
        removeFromClaude,
        .run(["claude", "mcp", "add", "--scope", "user", Self.server, "--", tool, "mcp"]),
        allow(!asks, "mcp__shaar__*", in: claudeSettings),
      ]
    case .codex:
      [
        .run(["codex", "mcp", "add", Self.server, "--", tool, "mcp"]),
        .approveInCodex(!asks, in: codexSettings),
      ]
    case .antigravity:
      [
        .set(Self.start(tool), at: Self.servers, in: antigravityServers),
        allow(!asks, "mcp(shaar/*)", in: antigravitySettings),
      ]
    case .cursor:
      [.set(Self.start(tool), at: Self.servers, in: cursorServers)] + allowInCursor(!asks)
    }
  }

  package func disconnect(_ program: AIProgram) -> [AISetupStep] {
    switch program {
    case .claude: [removeFromClaude, allow(false, "mcp__shaar__*", in: claudeSettings)]
    case .codex: [.run(["codex", "mcp", "remove", Self.server])]
    case .antigravity:
      [
        .remove(at: Self.servers, in: antigravityServers),
        allow(false, "mcp(shaar/*)", in: antigravitySettings),
      ]
    case .cursor: [.remove(at: Self.servers, in: cursorServers)] + allowInCursor(false)
    }
  }

  private var removeFromClaude: AISetupStep {
    .run(["claude", "mcp", "remove", "--scope", "user", Self.server], mayFail: true)
  }

  private func allow(_ isAllowed: Bool, _ rule: String, in file: URL) -> AISetupStep {
    let list = ["permissions", "allow"]
    return isAllowed
      ? .add(rule, toListAt: list, in: file) : .removeItem(rule, fromListAt: list, in: file)
  }

  /// A list in this file replaces the one in Cursor's own settings, so Shaar never starts one.
  private func allowInCursor(_ isAllowed: Bool) -> [AISetupStep] {
    guard cursorHasList else { return [] }
    let list = [Self.cursorList]
    return [
      isAllowed
        ? .add("shaar:*", toListAt: list, in: cursorPermissions)
        : .removeItem("shaar:*", fromListAt: list, in: cursorPermissions, keepsList: true)
    ]
  }

  // MARK: - What is there

  /// A program that was never started has no folder for its settings yet.
  package func isInstalled(_ program: AIProgram) -> Bool {
    (traces(of: program) + apps(of: program))
      .contains { FileManager.default.fileExists(atPath: $0.path) }
      || executable(program.command) != nil
  }

  /// What a program leaves behind once it was used. The folder of Claude Code says nothing, because
  /// the skill of Shaar makes it as well.
  private func traces(of program: AIProgram) -> [URL] {
    switch program {
    case .claude: [claudeState, claudeSettings]
    case .codex: [codexSettings.deletingLastPathComponent()]
    case .antigravity:
      [antigravityServers, antigravitySettings].map { $0.deletingLastPathComponent() }
    case .cursor: [cursorServers.deletingLastPathComponent()]
    }
  }

  private func apps(of program: AIProgram) -> [URL] {
    guard let app = program.app else { return [] }
    return [root, home].map { $0.appending(path: "Applications/\(app).app") }
  }

  package func isConnected(_ program: AIProgram) -> Bool {
    switch program {
    case .claude: has(Self.servers, in: claudeState)
    case .codex: CodexSettings(contentsOf: codexSettings)?.hasServer ?? false
    case .antigravity: has(Self.servers, in: antigravityServers)
    case .cursor: has(Self.servers, in: cursorServers)
    }
  }

  /// What its user can do so that the program stops asking, if Shaar cannot set it.
  package func advice(for program: AIProgram) -> String? {
    switch program {
    case .claude, .codex: nil
    case .antigravity:
      "The Antigravity app has rules of its own. If it asks, allow mcp(shaar/*) there."
    case .cursor:
      cursorHasList
        ? "It may still ask you before it uses Shaar."
        : "Cursor may ask before it uses Shaar. To stop that, add shaar:* to its MCP allowlist."
    }
  }

  private var cursorHasList: Bool { has([Self.cursorList], in: cursorPermissions) }

  private func has(_ path: [String], in file: URL) -> Bool {
    guard let data = try? Data(contentsOf: file) else { return false }
    return (try? JSONTextEdit(data).contains(path)) ?? false
  }

  // MARK: - Files

  private static let cursorList = "mcpAllowlist"

  var claudeFolder: URL { folder("CLAUDE_CONFIG_DIR") ?? home.appending(path: ".claude") }
  private var claudeSettings: URL { claudeFolder.appending(path: "settings.json") }
  private var claudeState: URL {
    (folder("CLAUDE_CONFIG_DIR") ?? home).appending(path: ".claude.json")
  }
  private var codexSettings: URL {
    (folder("CODEX_HOME") ?? home.appending(path: ".codex")).appending(path: "config.toml")
  }
  private var antigravityServers: URL { home.appending(path: ".gemini/config/mcp_config.json") }
  private var antigravitySettings: URL {
    home.appending(path: ".gemini/antigravity-cli/settings.json")
  }
  private var cursorServers: URL { home.appending(path: ".cursor/mcp.json") }
  private var cursorPermissions: URL { home.appending(path: ".cursor/permissions.json") }

  private func folder(_ name: String) -> URL? {
    environment[name].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
  }
}
