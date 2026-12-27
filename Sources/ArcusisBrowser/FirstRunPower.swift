// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

#if !SHAAR_APPSTORE
  import ShaarAgentProtocol
#endif

/// What people who build things look for. Everything here is optional and also in Settings.
struct FirstRunPower: View {
  @AppStorage(DevelopmentModePreference.key) private var developmentModeEnabled = true

  var body: some View {
    VStack(spacing: 0) {
      OnboardingHeading(
        title: SettingsL10n.string("Tools for builders"),
        message: SettingsL10n.string("Optional. You can change this later in Settings.")
      )
      .padding(.horizontal, OnboardingMetrics.margin)
      Form {
        Section {
          Toggle(isOn: $developmentModeEnabled) {
            Text(SettingsL10n.string("Local development mode"))
            Text(
              SettingsL10n.string(
                "Pages that run on this Mac, such as localhost, get developer tools beside their address."
              ))
          }
          .accessibilityIdentifier("firstRun.developmentMode")
        }
        #if !SHAAR_APPSTORE
          FirstRunAIAgents()
        #endif
      }
      .formStyle(.grouped)
      .scrollContentBackground(.hidden)
      .padding(.horizontal, OnboardingMetrics.margin - 20)
    }
  }
}

#if !SHAAR_APPSTORE
  /// The switch of AI control, off until the user turns it on, and the AI programs on this Mac.
  struct FirstRunAIAgents: View {
    var control = AgentControl.shared
    @State private var programs: SettingsAIProgramsModel?

    var body: some View {
      Section {
        Toggle(isOn: Bindable(control).isOn) {
          Text(SettingsL10n.string("Let AI agents use Shaar"))
          Text(
            SettingsL10n.string(
              "AI programs on this Mac can then read and use the open tabs of all your profiles, with your logins and without a question before each step. Private windows stay closed to them."
            ))
        }
        .accessibilityIdentifier("firstRun.aiAgents")
        if control.isOn, let programs {
          ForEach(programs.rows) { FirstRunAIProgram(model: programs, row: $0) }
          if let failure = programs.failure {
            Text(
              SettingsL10n.format(
                "%@ could not be connected. You can try again in Settings > AI Agents.",
                .string(failure.program.title))
            )
            .foregroundStyle(.red)
          }
        }
      }
      .onChange(of: control.isOn, initial: true) { _, isOn in if isOn { findPrograms() } }
    }

    /// Only after the switch is on, because it looks at the settings files of other programs.
    private func findPrograms() {
      let installer = ShaarCommandInstaller()
      guard programs == nil, ![.toolMissing, .moveNeeded].contains(installer.state()) else {
        return
      }
      programs = SettingsAIProgramsModel(tool: installer.tool.path)
    }
  }

  private struct FirstRunAIProgram: View {
    let model: SettingsAIProgramsModel
    let row: SettingsAIProgramsModel.Row

    var body: some View {
      LabeledContent {
        if model.busy == row.program { ProgressView().controlSize(.small) }
        if row.isConnected {
          Label(SettingsL10n.string("Connected"), systemImage: "checkmark.circle.fill")
            .foregroundStyle(.secondary)
        } else {
          Button(SettingsL10n.string("Connect")) { Task { await model.connect(row.program) } }
            .disabled(model.busy != nil)
            .accessibilityLabel(
              SettingsL10n.format("Connect %@", .string(row.program.title)))
        }
      } label: {
        Text(verbatim: row.program.title)
      }
    }
  }
#endif
