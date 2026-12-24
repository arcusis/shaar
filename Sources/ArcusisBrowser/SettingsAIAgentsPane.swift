// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import ShaarAgentProtocol
  import SwiftUI

  /// Settings → AI Agents: the one switch, and how an AI program gets to know Shaar.
  struct SettingsAIAgentsPane: View {
    @Binding var isOn: Bool
    @Binding var showsPointer: Bool
    /// Off although the switch is on, for example because another copy of Shaar answers.
    let isListening: Bool
    let programs: SettingsAIProgramsModel
    let command: SettingsShaarCommandModel

    var body: some View {
      Form {
        switchSection
        if command.canCopySetup { SettingsAIProgramsSection(model: programs) }
        SettingsShaarCommandSection(model: command)
      }
      .formStyle(.grouped)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var switchSection: some View {
      Section {
        Toggle(SettingsL10n.string("Let AI agents use Shaar"), isOn: $isOn)
          .accessibilityIdentifier("settings.aiAgents.isOn")
        if isOn, !isListening {
          SettingsAIAgentsWarning(text: Self.notListening)
        }
        Toggle(SettingsL10n.string("Show a pointer where an agent works"), isOn: $showsPointer)
          .disabled(!isOn)
          .accessibilityIdentifier("settings.aiAgents.showsPointer")
      } footer: {
        Text(Self.switchFooter)
      }
    }

    static var switchFooter: String {
      SettingsL10n.string(
        "AI programs that run on this Mac can then read and use the open tabs of all your profiles, with your logins. Shaar does not ask you before a step, also not before something is sent or bought. You set the rules in your AI program. Private windows stay closed to it."
      )
    }

    static var notListening: String {
      SettingsL10n.string(
        "Agents cannot reach this copy of Shaar. If another copy is open, quit it. Then turn this off and on again."
      )
    }
  }

  struct SettingsAIProgramsSection: View {
    let model: SettingsAIProgramsModel

    var body: some View {
      Section {
        if model.rows.isEmpty {
          Text(SettingsL10n.string("No AI program that Shaar knows was found on this Mac."))
            .foregroundStyle(.secondary)
        }
        ForEach(model.rows, content: row)
        if let program = model.connected { Text(Self.isConnected(program)).font(.caption) }
        if let failure = model.failure {
          Text(Self.text(of: failure)).font(.caption).foregroundStyle(.red).textSelection(.enabled)
        }
      } header: {
        Text(SettingsL10n.string("AI programs"))
      } footer: {
        Text(Self.footer(for: model.rows.map(\.program)))
      }
      .onAppear { model.refresh() }
    }

    private func row(_ row: SettingsAIProgramsModel.Row) -> some View {
      LabeledContent {
        HStack(spacing: 10) {
          if model.busy == row.program { ProgressView().controlSize(.small) }
          Text(row.isConnected ? Self.connected : Self.notConnected)
          button(row).disabled(model.busy != nil)
            .accessibilityIdentifier("settings.aiAgents.program.\(row.id)")
        }
      } label: {
        Text(verbatim: row.program.title)
      }
    }

    private func button(_ row: SettingsAIProgramsModel.Row) -> some View {
      Button(row.isConnected ? Self.disconnect : Self.connect) {
        Task {
          await row.isConnected ? model.disconnect(row.program) : model.connect(row.program)
        }
      }
    }

    /// Cursor has a list of its own, and Shaar cannot see whether it counts.
    static func footer(for programs: [AIProgram]) -> String {
      let all = SettingsL10n.string(
        "Connect also lets the program use Shaar without asking you each time.")
      guard programs.contains(.cursor) else { return all }
      return all + " " + SettingsL10n.string("Cursor may still ask you.")
    }

    static var connected: String { SettingsL10n.string("Connected") }
    static var notConnected: String { SettingsL10n.string("Not connected") }
    static var connect: String { SettingsL10n.string("Connect") }
    static var disconnect: String { SettingsL10n.string("Disconnect") }

    static func isConnected(_ program: AIProgram) -> String {
      SettingsL10n.format(
        "%@ is connected. Start it again, then it knows Shaar.", .string(program.title))
    }

    /// What failed, why, and what to do. A settings file stops the command in a terminal as well.
    static func text(of failure: SettingsAIProgramsModel.Failure) -> String {
      let isAboutAFile =
        switch failure.reason {
        case .settingsNotReadable, .linkLeadsNowhere, .settingsNotWritable: true
        case .programNotFound, .commandFailed, nil: false
        }
      return [
        SettingsL10n.format(
          failure.reason?.changedNothing == true
            ? "Nothing was changed for %@." : "%@ was not changed completely.",
          .string(failure.program.title)),
        failure.reason.flatMap(text(of:)),
        isAboutAFile
          ? nil
          : SettingsL10n.format("This does it in a terminal: %@", .string(failure.command)),
      ].compactMap(\.self).joined(separator: " ")
    }

    private static func text(of reason: AISetup.Failure) -> String? {
      switch reason {
      case .programNotFound(let name):
        return SettingsL10n.format(
          "The command %@ was not found on this Mac.", .string(name))
      case .commandFailed(_, let output):
        let words = AISetup.Failure.short(output)
        return words.isEmpty ? nil : SettingsL10n.format("It wrote: %@", .string(words))
      case .settingsNotReadable(let file):
        return SettingsL10n.format(
          "Shaar cannot read %@ and left it as it is.", .string(shown(file)))
      case .linkLeadsNowhere(let file):
        return SettingsL10n.format(
          "%@ is a link to a file that is missing. Shaar left it as it is.", .string(shown(file)))
      case .settingsNotWritable(let file):
        return SettingsL10n.format(
          "You do not have permission to change %@. Shaar left it as it is.", .string(shown(file)))
      }
    }

    private static func shown(_ file: URL) -> String {
      (file.path as NSString).abbreviatingWithTildeInPath
    }
  }
#endif
