// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  @MainActor @Suite final class AIProgramsModelTests {
    private static let tool = "/Applications/Shaar.app/Contents/MacOS/shaar"
    private let suite = "ai-programs-\(UUID().uuidString)"
    private let home: URL
    private let defaults: UserDefaults
    /// Of nothing but the test folder, so that no program of this Mac is found or changed.
    private var places: AIProgramPlaces {
      AIProgramPlaces(home: home, environment: [:], root: home)
    }

    init() throws {
      home = FileManager.default.temporaryDirectory.appending(path: suite)
      defaults = try #require(UserDefaults(suiteName: suite))
      for folder in [".cursor", ".codex"] {
        try FileManager.default.createDirectory(
          at: home.appending(path: folder), withIntermediateDirectories: true)
      }
    }

    deinit {
      try? FileManager.default.removeItem(at: home)
      UserDefaults().removePersistentDomain(forName: suite)
    }

    /// Changes the files in the test folder. No command of a program is there to run.
    private func model(apply: AIProgramsModel.Apply? = nil) -> AIProgramsModel {
      AIProgramsModel(
        tool: Self.tool, places: places, defaults: defaults,
        apply: apply ?? { [places] in try AISetup(places: places).apply($0) })
    }

    private func write(_ text: String, to path: String) throws {
      let file = home.appending(path: path)
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(text.utf8).write(to: file)
    }

    private func read(_ path: String) throws -> String {
      try String(contentsOf: home.appending(path: path), encoding: .utf8)
    }

    private func installAntigravity() throws {
      try FileManager.default.createDirectory(
        at: home.appending(path: "Applications/Antigravity.app"), withIntermediateDirectories: true)
    }

    @Test func onlyProgramsOnThisMacAreListed() {
      #expect(model().rows.map(\.program) == [.codex, .cursor])
    }

    @Test func aProgramIsConnectedAndTakenBack() async {
      let model = model()
      await model.connect(.cursor)
      #expect(model.connected == [.cursor] && model.busy == nil)
      #expect(model.rows.map(\.isConnected) == [false, true])
      await model.disconnect(.cursor)
      #expect(model.connected.isEmpty && model.failures.isEmpty)
      #expect(model.rows.map(\.isConnected) == [false, false])
    }

    @Test func aFailureIsShownUntilTheNextTry() async {
      let model = model { steps in
        guard steps.contains(where: { $0.description.contains("remove") }) else {
          throw AISetup.Failure.programNotFound("codex")
        }
      }
      await model.connect(.codex)
      #expect(model.connected.isEmpty && model.busy == nil)
      #expect(
        model.failures
          == [
            .init(
              program: .codex, reason: .programNotFound("codex"),
              command: "\"\(Self.tool)\" setup codex")
          ])
      await model.disconnect(.codex)
      #expect(model.failures.isEmpty)
    }

    // MARK: - The switch

    @Test func theSwitchConnectsWhatIsThereAndTakesAllOfItBack() async throws {
      let before = "{\n  \"mcpServers\": {\"notes\": {\"command\": \"notes\"}}\n}\n"
      try write(before, to: ".cursor/mcp.json")
      try installAntigravity()
      let model = model()
      await model.follow(isOn: true).value
      #expect(model.connected == [.antigravity, .cursor])
      // The folder of Codex is left over from a program that is gone.
      #expect(model.failures.isEmpty)
      #expect(model.rows.map(\.isConnected) == [false, true, true])
      #expect(try read(".agents/skills/shaar/SKILL.md").contains(Self.tool))

      await model.follow(isOn: false).value
      #expect(model.rows.map(\.isConnected) == [false, false, false])
      #expect(try read(".cursor/mcp.json") == before)
      #expect(!AgentSkillFolder(places: places, tool: Self.tool).isInstalled)
    }

    @Test func aProgramThatIsInstalledLaterIsConnectedAsWell() async throws {
      let model = model()
      await model.follow(isOn: true).value
      #expect(model.lookForNew() == nil)
      try installAntigravity()
      await model.lookForNew()?.value
      #expect(model.connected == [.cursor, .antigravity])
      #expect(model.lookForNew() == nil)
    }

    @Test func whoDisconnectsAProgramIsNotOverruled() async throws {
      let first = model()
      await first.follow(isOn: true).value
      await first.disconnect(.cursor)
      #expect(first.lookForNew() == nil)
      // Shaar starts again, and the switch goes off and on.
      let second = model()
      await second.lookForNew()?.value
      await second.follow(isOn: false).value
      await second.follow(isOn: true).value
      #expect(!places.isConnected(.cursor) && second.connected.isEmpty)
      await second.connect(.cursor)
      #expect(places.isConnected(.cursor))
    }

    @Test func aProgramThatIsConnectedAlreadyStaysAsItIs() async throws {
      let before = #"{"mcpServers": {"shaar": {"command": "/another/shaar", "args": ["mcp"]}}}"#
      try write(before, to: ".cursor/mcp.json")
      let model = model()
      await model.lookForNew()?.value
      #expect(try read(".cursor/mcp.json") == before && model.connected.isEmpty)
    }

    @Test func aFileThatCannotBeReadStaysAndIsReportedOnce() async throws {
      try write("not JSON", to: ".cursor/mcp.json")
      let model = model()
      await model.follow(isOn: true).value
      let file = home.appending(path: ".cursor/mcp.json")
      #expect(model.failures.map(\.reason) == [.settingsNotReadable(file)])
      #expect(try read(".cursor/mcp.json") == "not JSON")
      #expect(model.lookForNew() == nil)
      // At the next start Shaar tries again.
      try write("{}", to: ".cursor/mcp.json")
      await self.model().lookForNew()?.value
      #expect(places.isConnected(.cursor))
    }

    @Test func theSkillLeavesWhatIsNotItsOwnAndStaysUpToDate() async throws {
      let place = ".agents/skills/shaar/SKILL.md"
      try write("mine", to: place)
      let model = model()
      await model.follow(isOn: true).value
      #expect(model.refusedSkill?.path == home.appending(path: place).path)
      #expect(try read(place) == "mine")

      try FileManager.default.removeItem(at: home.appending(path: ".agents"))
      try AgentSkillFolder(places: places, tool: "/an/older/shaar").install()
      await self.model().lookForNew()?.value
      #expect(try read(place).contains(Self.tool))
    }

    @Test func aiControlTellsTheProgramsAboutTheSwitch() async throws {
      let (control, model) = (AgentControl(path: nil, defaults: defaults), model())
      control.connect(model)
      #expect(model.lastChange == nil)
      control.isOn = true
      await model.lastChange?.value
      #expect(places.isConnected(.cursor))
      try installAntigravity()
      control.lookForPrograms()
      await model.lastChange?.value
      #expect(places.isConnected(.antigravity))
      control.isOn = false
      await model.lastChange?.value
      #expect(!places.isConnected(.cursor) && !places.isConnected(.antigravity))
      control.lookForPrograms()
      await model.lastChange?.value
      #expect(!places.isConnected(.cursor))
    }

    @Test func theFooterNamesCursorOnlyIfItIsThere() {
      #expect(SettingsAIProgramsSection.footer(for: [.codex, .cursor]).contains("Cursor"))
      #expect(!SettingsAIProgramsSection.footer(for: [.claude, .codex]).contains("Cursor"))
    }

    @Test(arguments: [
      (AISetup.Failure.programNotFound("claude"), "claude", true),
      (
        .commandFailed("claude mcp add", output: "\u{1B}[31mNo config\u{1B}[0m\n"), "No config",
        true
      ),
      (.settingsNotReadable(URL(filePath: "/x/settings.json")), "/x/settings.json", false),
      (.linkLeadsNowhere(URL(filePath: "/x/settings.json")), "/x/settings.json", false),
      (.settingsNotWritable(URL(filePath: "/x/settings.json")), "/x/settings.json", false),
    ])
    func aFailureSaysWhyAndWhatToDo(reason: AISetup.Failure, words: String, helps: Bool) {
      let text = SettingsAIProgramsSection.text(
        of: .init(program: .claude, reason: reason, command: "shaar setup claude"))
      #expect(text.contains("Claude Code") && text.contains(words))
      #expect(text.contains("shaar setup claude") == helps)
      #expect(text.contains("Nothing was changed") == reason.changedNothing)
      #expect(!text.contains("\u{1B}"))
    }
  }
#endif
