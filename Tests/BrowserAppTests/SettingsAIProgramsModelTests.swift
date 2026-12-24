// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  @MainActor @Suite final class SettingsAIProgramsModelTests {
    private let home = FileManager.default.temporaryDirectory
      .appending(path: "ai-programs-\(UUID().uuidString)")

    init() throws {
      for folder in [".cursor", ".codex"] {
        try FileManager.default.createDirectory(
          at: home.appending(path: folder), withIntermediateDirectories: true)
      }
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    private func model(apply: SettingsAIProgramsModel.Apply? = nil) -> SettingsAIProgramsModel {
      SettingsAIProgramsModel(
        tool: "/Applications/Shaar.app/Contents/MacOS/shaar",
        places: AIProgramPlaces(home: home, environment: [:], root: home), apply: apply)
    }

    @Test func onlyProgramsOnThisMacAreListed() {
      #expect(model().rows.map(\.program) == [.codex, .cursor])
    }

    @Test func aProgramThatWasNeverStartedCanBeConnected() async throws {
      try FileManager.default.createDirectory(
        at: home.appending(path: "Applications/Antigravity.app"), withIntermediateDirectories: true)
      let model = model()
      #expect(model.rows.map(\.program) == [.codex, .antigravity, .cursor])
      #expect(model.rows.allSatisfy { !$0.isConnected })
      await model.connect(.antigravity)
      #expect(model.connected == .antigravity)
      #expect(model.rows.map(\.isConnected) == [false, true, false])
    }

    @Test func aProgramIsConnectedAndTakenBack() async {
      let model = model()
      await model.connect(.cursor)
      #expect(model.connected == .cursor && model.busy == nil)
      #expect(model.rows.map(\.isConnected) == [false, true])
      await model.disconnect(.cursor)
      #expect(model.connected == nil && model.failure == nil)
      #expect(model.rows.map(\.isConnected) == [false, false])
    }

    @Test func aFailureIsShownUntilTheNextTry() async {
      let model = model { steps in
        guard steps.contains(where: { $0.description.contains("remove") }) else {
          throw AISetup.Failure.programNotFound("codex")
        }
      }
      await model.connect(.codex)
      #expect(model.connected == nil && model.busy == nil)
      #expect(
        model.failure
          == .init(
            program: .codex, reason: .programNotFound("codex"),
            command: "\"/Applications/Shaar.app/Contents/MacOS/shaar\" setup codex"))
      await model.disconnect(.codex)
      #expect(model.failure == nil)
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
