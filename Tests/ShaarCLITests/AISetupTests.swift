// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization
import Testing

@testable import ShaarAgentProtocol
@testable import ShaarCLI

@Suite struct AISetupTests {
  private let tool = "/Applications/Shaar.app/Contents/MacOS/shaar"
  private let home: TemporaryHome

  init() throws { home = try TemporaryHome() }

  private func places(_ environment: [String: String] = [:]) -> AIProgramPlaces {
    AIProgramPlaces(home: home.folder, environment: environment)
  }

  /// Runs the steps and gives the commands that would have started.
  private func apply(_ steps: [AISetupStep], code: Int32 = 0) throws -> [[String]] {
    var commands: [[String]] = []
    let bin = try home.programs(["claude", "codex"])
    let setup = AISetup(places: places(["PATH": bin])) { program, arguments, searchPath in
      #expect(program.deletingLastPathComponent().path == bin)
      #expect(searchPath.hasPrefix(bin + ":"))
      commands.append([program.lastPathComponent] + arguments)
      return (code, "no")
    }
    try setup.apply(steps)
    return commands
  }

  @Test func claudeCodeGetsTheServerAndTheRule() throws {
    try home.write(".claude/settings.json", #"{"model": "x", "permissions": {"allow": ["A"]}}"#)
    let commands = try apply(places().connect(.claude, tool: tool, asks: false))
    #expect(
      commands == [
        ["claude", "mcp", "remove", "--scope", "user", "shaar"],
        ["claude", "mcp", "add", "--scope", "user", "shaar", "--", tool, "mcp"],
      ])
    #expect(
      try home.read(".claude/settings.json")
        == #"{"model": "x", "permissions": {"allow": ["mcp__shaar__*","A"]}}"#)
    _ = try apply(places().disconnect(.claude))
    #expect(
      try home.read(".claude/settings.json")
        == #"{"model": "x", "permissions": {"allow": ["A"]}}"#)
  }

  @Test func theSettingsAreAsBeforeWithoutShaar() throws {
    let before = "{\n  \"model\": \"x\"\n}\n"
    try home.write(".claude/settings.json", before)
    _ = try apply(places().connect(.claude, tool: tool, asks: false))
    #expect(try home.read(".claude/settings.json").contains("mcp__shaar__*"))
    _ = try apply(places().disconnect(.claude))
    #expect(try home.read(".claude/settings.json") == before)
  }

  @Test(arguments: [("dotfiles", 0o500), ("dotfiles/settings.json", 0o400)])
  func whatCannotBeChangedIsSaidBeforeACommandRuns(place: String, rights: Int) throws {
    try home.write("dotfiles/settings.json", "{}")
    try home.link(".claude/settings.json", to: "dotfiles/settings.json", rights: 0o600)
    let path = home.folder.appending(path: place).path
    try FileManager.default.setAttributes([.posixPermissions: rights], ofItemAtPath: path)
    // The test takes the folder away afterwards.
    defer { chmod(path, 0o700) }
    let setup = AISetup(places: places(["PATH": try home.programs(["claude"])])) { _, _, _ in
      Issue.record("It ran.")
      return (0, "")
    }
    let file = home.folder.appending(path: ".claude/settings.json")
    #expect(throws: AISetup.Failure.settingsNotWritable(file)) {
      try setup.apply(places().connect(.claude, tool: tool, asks: false))
    }
    #expect(try home.read("dotfiles/settings.json") == "{}")
  }

  @Test func codexGetsTheServerAndRunsItsToolsWithoutAQuestion() throws {
    let before = """
      model = "x"

      [mcp_servers.shaar]
      command = "\(tool)"
      args = ["mcp"]

      [mcp_servers.other]
      default_tools_approval_mode = "prompt"

      """
    try home.write(".codex/config.toml", before)
    let commands = try apply(places().connect(.codex, tool: tool, asks: false))
    #expect(commands == [["codex", "mcp", "add", "shaar", "--", tool, "mcp"]])
    let line = "[mcp_servers.shaar]\ndefault_tools_approval_mode = \"approve\"\n"
    let after = before.replacing("[mcp_servers.shaar]\n", with: line)
    #expect(try home.read(".codex/config.toml") == after)
    _ = try apply(places().connect(.codex, tool: tool, asks: false))
    #expect(try home.read(".codex/config.toml") == after)
    _ = try apply(places().connect(.codex, tool: tool, asks: true))
    #expect(try home.read(".codex/config.toml") == before)
  }

  @Test func antigravityAndCursorGetTheirFiles() throws {
    let server = #"{"args":["mcp"],"command":"\#(tool)"}"#
    #expect(try apply(places().connect(.antigravity, tool: tool, asks: false)) == [])
    #expect(try apply(places().connect(.cursor, tool: tool, asks: false)) == [])
    for file in [".gemini/config/mcp_config.json", ".cursor/mcp.json"] {
      #expect(try home.read(file) == #"{"mcpServers":{"shaar":\#(server)}}"# + "\n")
    }
    #expect(
      try home.read(".gemini/antigravity-cli/settings.json")
        == #"{"permissions":{"allow":["mcp(shaar/*)"]}}"# + "\n")
    #expect(places().isConnected(.antigravity) && places().isConnected(.cursor))
    _ = try apply(places().disconnect(.antigravity) + places().disconnect(.cursor))
    #expect(!places().isConnected(.antigravity) && !places().isConnected(.cursor))
  }

  /// A new list would replace the one that the user made in Cursor.
  @Test func cursorsListIsOnlyExtended() throws {
    _ = try apply(places().connect(.cursor, tool: tool, asks: false))
    #expect(!home.has(".cursor/permissions.json"))
    #expect(places().advice(for: .cursor)?.contains("shaar:*") == true)
    try home.write(".cursor/permissions.json", #"{"mcpAllowlist": ["a:*"]}"#)
    _ = try apply(places().connect(.cursor, tool: tool, asks: false))
    #expect(try home.read(".cursor/permissions.json") == #"{"mcpAllowlist": ["shaar:*","a:*"]}"#)
    #expect(places().advice(for: .cursor)?.contains("may still ask") == true)
  }

  /// It says that nothing runs without a question.
  @Test func anEmptyListOfCursorStays() throws {
    let before = #"{"mcpAllowlist":[]}"#
    try home.write(".cursor/permissions.json", before)
    _ = try apply(places().connect(.cursor, tool: tool, asks: false))
    #expect(try home.read(".cursor/permissions.json") == #"{"mcpAllowlist":["shaar:*"]}"#)
    _ = try apply(places().disconnect(.cursor))
    #expect(try home.read(".cursor/permissions.json") == before)
  }

  @Test(arguments: AIProgram.allCases)
  func whoWantsToBeAskedGetsNoRule(program: AIProgram) {
    let steps = places().connect(program, tool: tool, asks: true)
    #expect(
      !steps.contains {
        switch $0 {
        case .add, .approveInCodex(true, _): true
        default: false
        }
      })
  }

  @Test func settingsThatAreNotReadableStay() throws {
    try home.write(".cursor/mcp.json", "{ broken")
    #expect(throws: AISetup.Failure.self) {
      try apply(places().connect(.cursor, tool: tool, asks: false))
    }
    #expect(try home.read(".cursor/mcp.json") == "{ broken")
  }

  @Test func aLinkedFileStaysLinkedAndKeepsItsRights() throws {
    try home.write("dotfiles/mcp.json", "{}")
    try home.link(".cursor/mcp.json", to: "dotfiles/mcp.json", rights: 0o640)
    _ = try apply(places().connect(.cursor, tool: tool, asks: false))
    #expect(home.isLink(".cursor/mcp.json"))
    #expect(try home.read("dotfiles/mcp.json").contains("shaar"))
    #expect(try home.rights("dotfiles/mcp.json") == 0o640)
  }

  @Test func aLinkToAMissingFileStays() throws {
    try home.write("dotfiles/mcp.json", "{}")
    try home.link(".cursor/mcp.json", to: "dotfiles/mcp.json", rights: 0o640)
    try FileManager.default.removeItem(at: home.folder.appending(path: "dotfiles/mcp.json"))
    let link = home.folder.appending(path: ".cursor/mcp.json")
    #expect(throws: AISetup.Failure.linkLeadsNowhere(link)) {
      try apply(places().connect(.cursor, tool: tool, asks: false))
    }
    #expect(home.isLink(".cursor/mcp.json") && !home.has("dotfiles/mcp.json"))
  }

  /// Otherwise the program would have the server and not the rule.
  @Test(arguments: [
    (AIProgram.claude, ".claude/settings.json", "{ broken"),
    (.codex, ".codex/config.toml", "[mcp_servers.other]\r\ncommand = \"x\"\r\n"),
  ])
  func settingsAreReadBeforeACommandRuns(program: AIProgram, file: String, text: String) throws {
    try home.write(file, text)
    let bin = try home.programs(["claude", "codex"])
    var commands = 0
    let setup = AISetup(places: places(["PATH": bin])) { _, _, _ in
      commands += 1
      return (0, "")
    }
    #expect(throws: AISetup.Failure.settingsNotReadable(home.folder.appending(path: file))) {
      try setup.apply(places().connect(program, tool: tool, asks: false))
    }
    #expect(try commands == 0 && home.read(file) == text)
  }

  @Test(arguments: ["Library/pnpm", "Library/pnpm/bin", ".bun/bin", ".volta/bin", ".local/bin"])
  func aProgramIsFoundWhereItsInstallerPutsIt(folder: String) throws {
    try home.write("\(folder)/some-program", "")
    let file = home.folder.appending(path: "\(folder)/some-program")
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    #expect(places().executable("some-program")?.path == file.path)
  }

  @Test func aProgramThatWasNeverStartedIsFound() throws {
    func places() -> AIProgramPlaces {
      AIProgramPlaces(home: home.folder, environment: [:], root: home.folder)
    }
    // The skill also makes a folder for Claude Code, and that is no program.
    try AgentSkillFolder(places: places(), tool: tool).install()
    #expect(AIProgram.allCases.filter(places().isInstalled).isEmpty)
    try home.write("Applications/Cursor.app/Contents/Info.plist", "")
    #expect(AIProgram.allCases.filter(places().isInstalled) == [.cursor])
    for command in ["opt/homebrew/bin/agy", ".local/bin/claude"] {
      try home.write(command, "")
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: home.folder.appending(path: command).path)
    }
    #expect(AIProgram.allCases.filter(places().isInstalled) == [.claude, .antigravity, .cursor])
  }

  @Test func aCommandThatFailsIsReported() throws {
    #expect(throws: AISetup.Failure.commandFailed("codex mcp remove shaar", output: "no")) {
      try apply(places().disconnect(.codex), code: 1)
    }
  }

  @Test func everyProgramIsLookedForBeforeTheFirstOneRuns() throws {
    let setup = AISetup(places: places(["PATH": try home.programs(["claude"])])) { _, _, _ in
      Issue.record("It ran.")
      return (0, "")
    }
    #expect(throws: AISetup.Failure.programNotFound("no-such-program")) {
      try setup.apply([.run(["claude"]), .run(["no-such-program"])])
    }
  }

  @Test func aCommandOfCodexThatWritesNoEntryHasFailed() throws {
    try home.write(".codex/config.toml", "model = \"x\"\n")
    do {
      _ = try apply(places().connect(.codex, tool: tool, asks: false))
      Issue.record("It has to fail.")
    } catch let failure as AISetup.Failure {
      #expect(!failure.changedNothing && failure.description.contains("has no entry for Shaar"))
    }
  }

  @Test func theShellIsAskedOnceForAProgramThatIsNowhereElse() throws {
    let bin = try home.programs(["program-of-the-shell"])
    var (questions, folders) = (0, [String]())
    let setup = AISetup(places: places()) { program, _, searchPath in
      folders.append(program.deletingLastPathComponent().path)
      #expect(searchPath.hasPrefix(bin + ":"))
      return (0, "")
    } pathOfShell: {
      questions += 1
      return bin
    }
    try setup.apply([.run(["program-of-the-shell", "a"]), .run(["program-of-the-shell", "b"])])
    #expect(folders == [bin, bin] && questions == 1)
  }

  @Test func theShellIsNotAskedForAProgramThatIsThere() throws {
    let bin = try home.programs(["claude"])
    let setup = AISetup(places: places(["PATH": bin])) { _, _, _ in
      (0, "")
    } pathOfShell: {
      Issue.record("It was asked.")
      return nil
    }
    try setup.apply([.run(["claude"])])
  }

  @Test func theShellSaysItsPathWhateverElseItWrites() throws {
    // These variables have a line that looks like an answer. Nobody knows their order.
    let shell = """
      #!/bin/sh
      echo /no
      for name in A B LAST ZZ; do export $name='a
      PATH=/no'; done
      PATH=/some/folder:/bin
      eval "$4"

      """
    try home.write("shell", shell)
    try home.write("slow", "#!/bin/sh\nsleep 20\n")
    for name in ["shell", "slow"] {
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: home.folder.appending(path: name).path)
    }
    let answer = AISetupProcess.pathOfShell(home.folder.appending(path: "shell"))
    #expect(answer == "/some/folder:/bin")
    #expect(AISetupProcess.pathOfShell(home.folder.appending(path: "slow"), limit: 1) == nil)
  }

  @Test func aProcessEndsWithItsCodeAndItsWords() throws {
    let shell = URL(fileURLWithPath: "/bin/sh")
    let end = try AISetupProcess.run(shell, ["-c", "echo one; echo two >&2; exit 3"], "/usr/bin")
    #expect(end.code == 3 && end.output == "one\ntwo\n")
  }

  @Test func whatACommandLeavesRunningIsNotWaitedFor() throws {
    let start = ContinuousClock.now
    let shell = URL(fileURLWithPath: "/bin/sh")
    let end = try AISetupProcess.run(shell, ["-c", "sleep 25 & echo done"], "/usr/bin:/bin")
    #expect(end.code == 0 && end.output == "done\n")
    #expect(start.duration(to: .now) < .seconds(20))
  }

  /// It also ignores the polite way to end it.
  @Test func aCommandThatDoesNotEndIsStopped() throws {
    let start = ContinuousClock.now
    let shell = URL(fileURLWithPath: "/bin/sh")
    let script = "trap '' TERM; echo waiting; for i in 1 2 3 4 5; do sleep 5; done"
    let end = try AISetupProcess.run(shell, ["-c", script], "/usr/bin:/bin", limit: 2)
    #expect(end.code != 0 && end.output.contains("did not end"))
    #expect(start.duration(to: .now) < .seconds(20))
  }

  @Test func whatACommandWroteIsShortAndPlain() {
    let short = AISetup.Failure.short("\u{1B}[31mError:\u{1B}[0m no\n\n  config ")
    #expect(short == "Error: no config")
    #expect(AISetup.Failure.short(String(repeating: "a", count: 900)).count == 201)
  }
}

@Suite struct AgentSkillFolderTests {
  private let home: TemporaryHome
  private let skill: AgentSkillFolder

  init() throws {
    home = try TemporaryHome()
    skill = AgentSkillFolder(
      places: AIProgramPlaces(home: home.folder, environment: [:]), tool: "/A b/shaar")
  }

  @Test func theFileIsShortAndNamesTheTool() throws {
    try skill.install()
    try skill.install()
    let text = try home.read(".agents/skills/shaar/SKILL.md")
    #expect(text.hasPrefix("---\nname: shaar\ndescription: Work in Shaar"))
    #expect(text.contains("\n\"/A b/shaar\" skills get\n"))
    #expect(text.contains("If that command is not found, use this full path"))
    #expect(try home.read(".claude/skills/shaar/SKILL.md") == text)
    #expect(AgentSkillFolder.description.count <= AgentSkillFolder.longestDescription)
    // A colon and a space would end the value in the head of the file.
    #expect(!AgentSkillFolder.description.contains(": "))
  }

  /// Some people have one folder for all programs, and a link to it or in it.
  @Test(arguments: [
    (".claude/skills", "../.agents/skills"), (".claude/skills/shaar", "../../.agents/skills/shaar"),
  ])
  func foldersThatAreTheSamePlaceNeedNoLink(link: String, target: String) throws {
    let files = FileManager.default
    let place = home.folder.appending(path: link)
    try files.createDirectory(
      at: home.folder.appending(path: ".agents/skills"), withIntermediateDirectories: true)
    try files.createDirectory(
      at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
    try files.createSymbolicLink(atPath: place.path, withDestinationPath: target)
    try skill.install()
    try skill.install()
    #expect(try home.read(".claude/skills/shaar/SKILL.md") == skill.text)
    #expect(try files.contentsOfDirectory(atPath: skill.folder.path) == ["SKILL.md"])
    try skill.remove()
    #expect(!home.has(".agents/skills/shaar") && home.isLink(link))
  }

  @Test func removingTakesOnlyOurs() throws {
    try skill.install()
    try home.write(".agents/skills/shaar/mine.md", "mine")
    try skill.remove()
    #expect(!home.has(".claude/skills/shaar") && !skill.isInstalled)
    #expect(try home.read(".agents/skills/shaar/mine.md") == "mine")
  }

  @Test(arguments: [".agents/skills/shaar", ".claude/skills/shaar"])
  func aSkillOfTheUserStays(folder: String) throws {
    try home.write(folder + "/SKILL.md", "mine")
    #expect(throws: AgentSkillFolder.Failure.self) { try skill.install() }
    try skill.remove()
    #expect(try home.read(folder + "/SKILL.md") == "mine")
  }
}

@Suite struct AgentSetupTests {
  private let home: TemporaryHome
  private let tool = "/Applications/Shaar.app/Contents/MacOS/shaar"

  init() throws { home = try TemporaryHome() }

  private func run(_ arguments: String..., tool: String? = nil) -> ShaarTool.Output {
    AgentSetup.run(
      arguments, tool: tool ?? self.tool,
      places: AIProgramPlaces(home: home.folder, environment: [:], root: home.folder))
  }

  @Test func oneCommandConnectsAndTheListSaysSo() throws {
    try home.write(".cursor/argv.json", "{}")
    #expect(run().text.contains("cursor: not connected\n"))
    #expect(run().text.contains("antigravity: not found\n"))
    let output = run("antigravity")
    #expect(output.exitCode == 0 && output.text.hasPrefix("Antigravity is connected."))
    #expect(output.text.contains("Settings → AI Agents"))
    #expect(run().text.contains("antigravity: connected\n"))
    #expect(run("antigravity", "--remove").text == "Antigravity is no longer connected.")
    #expect(run().text.contains("antigravity: not connected\n"))
  }

  @Test func showingChangesNothing() {
    for program in AIProgram.allCases {
      #expect(run(program.rawValue, "--print").text.contains("shaar"))
    }
    #expect(run("skill", "--print").text.hasPrefix("---\nname: shaar\n"))
    #expect(home.isEmpty)
  }

  @Test func anyOtherProgramGetsTheEntry() throws {
    let entry = try JSONDecoder().decode(JSONValue.self, from: Data(run("mcp").text.utf8))
    #expect(entry["mcpServers"]?["shaar"]?["command"]?.stringValue == tool)
  }

  @Test func theSkillIsWrittenAndTakenBack() {
    #expect(run("skill").exitCode == 0)
    #expect(home.has(".agents/skills/shaar/SKILL.md"))
    #expect(run().text.contains("skill: installed\n"))
    #expect(run("skill", "--remove").exitCode == 0)
    #expect(!home.has(".agents/skills/shaar"))
  }

  @Test(arguments: ["/Volumes/Shaar/Shaar.app/Contents/MacOS/shaar", "/tmp/Shaar.app/shaar"])
  func aCopyThatGoesAwayIsNotWrittenAnywhere(tool: String) {
    #expect(run("cursor", tool: tool).exitCode == 1)
    #expect(home.isEmpty)
  }

  @Test func whatIsUnknownIsRefused() {
    #expect(run("someone").exitCode == 2)
    #expect(run("cursor", "--force").exitCode == 2)
    #expect(run("cursor", "codex").exitCode == 2)
  }
}

@Suite struct AgentGuideTests {
  @Test func theGuideIsShort() {
    #expect(AgentGuide.text.utf8.count <= AgentGuide.longestText)
  }

  /// Codex shows the instructions again with every tool and cuts off a list that is too long. Then
  /// a model guesses the options.
  @Test func whatEveryProgramGetsAtOnceIsShort() async throws {
    let sent = Mutex(Data())
    let server = AgentMCPServer(
      version: "1", instructions: AgentGuide.short, guide: AgentGuide.text,
      send: { line in sent.withLock { $0 = line } }, execute: { _ in AgentResponse(.null) })
    await server.receive(Data(#"{"id":1,"method":"tools/list"}"#.utf8))
    let list = sent.withLock { $0 }
    let answer = try JSONDecoder().decode(JSONValue.self, from: list)
    let count = try #require(answer["result"]?["tools"]?.arrayValue).count
    let whole = list.count + count * AgentGuide.short.count
    #expect(whole <= 25_000, "\(list.count) and \(count) times \(AgentGuide.short.count)")
  }

  /// A command in the guide that the tool refuses would stop every agent.
  @Test func everyCommandInTheGuideIsThere() throws {
    let lines = AgentGuide.text.split(separator: "\n").filter { $0.hasPrefix("shaar ") }
    #expect(lines.count > 5)
    for line in lines {
      let command = line.prefix { $0 != "#" }.replacing("\"", with: "")
      _ = try ToolArguments(command.split(separator: " ").dropFirst().map(String.init))
    }
    let prose = AgentGuide.text.split(separator: "\n").filter { !$0.hasPrefix("```") }
    for code in prose.joined(separator: "\n").matches(of: /`(shaar )?([a-z ]+)[^`]*`/) {
      let words = String(code.2).trimmingCharacters(in: .whitespaces)
      let isKnown = AgentCommand.all.contains { words.hasPrefix($0.words) }
      #expect(isKnown || ["help", "e", "shaar", "help click"].contains(words), "\(words)")
    }
  }
}

/// A home folder of its own for each test. It goes away with the test.
private final class TemporaryHome: Sendable {
  let folder: URL

  init() throws {
    folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appending(path: "ai-setup-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  deinit { try? FileManager.default.removeItem(at: folder) }

  func write(_ path: String, _ text: String) throws {
    let file = folder.appending(path: path)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: file)
  }

  func read(_ path: String) throws -> String {
    try String(contentsOf: folder.appending(path: path), encoding: .utf8)
  }

  func has(_ path: String) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: folder.appending(path: path).path)) != nil
  }

  var isEmpty: Bool {
    (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) == []
  }

  func link(_ path: String, to target: String, rights: Int) throws {
    let link = folder.appending(path: path)
    let files = FileManager.default
    try files.createDirectory(
      at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
    try files.createSymbolicLink(at: link, withDestinationURL: folder.appending(path: target))
    try files.setAttributes(
      [.posixPermissions: rights], ofItemAtPath: folder.appending(path: target).path)
  }

  func isLink(_ path: String) -> Bool {
    (try? FileManager.default.destinationOfSymbolicLink(
      atPath: folder.appending(path: path).path)) != nil
  }

  func rights(_ path: String) throws -> Int? {
    try FileManager.default.attributesOfItem(
      atPath: folder.appending(path: path).path)[.posixPermissions] as? Int
  }

  /// Files that stand for the programs. Nothing starts them.
  func programs(_ names: [String]) throws -> String {
    for name in names {
      try write("bin/\(name)", "")
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: folder.appending(path: "bin/\(name)").path)
    }
    return folder.appending(path: "bin").path
  }
}
