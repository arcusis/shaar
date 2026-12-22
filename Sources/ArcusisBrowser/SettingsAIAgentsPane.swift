// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import ShaarAgentProtocol
  import SwiftUI

  /// Settings → AI Agents: in which profiles AI control is on, what agents may do there, and which
  /// ones the user stopped.
  struct SettingsAIAgentsPane: View {
    let profiles: [BrowserSettingsProfile]
    let model: SettingsAIAgentsModel
    var command: SettingsShaarCommandModel?
    var activity: SettingsAIAgentsActivityModel?
    /// What extensions of a profile could do beside an agent.
    var extensionWarnings: (UUID) -> [String] = { _ in [] }

    var body: some View {
      Form {
        if let problem = model.problem {
          problemSection(problem)
        } else {
          profilesSection
          permissionsSection
          if !model.stoppedAgents.isEmpty { stoppedAgentsSection }
        }
        if let command { SettingsShaarCommandSection(model: command) }
        if let activity {
          SettingsAIAgentsActivitySection(profiles: profiles, model: activity)
        }
      }
      .formStyle(.grouped)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .task(id: profiles.map(\.id)) { model.reload(profileIDs: profiles.map(\.id)) }
      .confirmationDialog(
        SettingsL10n.string("Start again with AI control?"), isPresented: startAgainQuestion,
        presenting: model.startAgainQuestion
      ) { question in
        Button(SettingsL10n.string("Start Again"), role: .destructive) {
          model.startAgain(question)
        }
      } message: { _ in
        Text(
          SettingsL10n.string(
            "Shaar forgets which agents you stopped, so they can ask you again. AI control stays off until you turn it on for a profile."
          ))
      }
    }

    // MARK: - In place of the switches

    private func problemSection(_ problem: AgentControlProblem) -> some View {
      Section(SettingsL10n.string("Profiles")) {
        SettingsAIAgentsWarning(text: problem.text)
          .accessibilityIdentifier("settings.aiAgents.problem")
        changeNotices
        repairButton(for: problem)
      }
    }

    @ViewBuilder
    private func repairButton(for problem: AgentControlProblem) -> some View {
      switch problem.repair {
      case .startAgain:
        Button(SettingsL10n.string("Start Again…")) { model.askToStartAgain() }
          .accessibilityIdentifier("settings.aiAgents.startAgain")
      case .tryAgain:
        Button(SettingsL10n.string("Try Again")) { model.tryAgain() }
          .accessibilityIdentifier("settings.aiAgents.tryAgain")
      case nil:
        EmptyView()
      }
    }

    @ViewBuilder private var changeNotices: some View {
      if let text = model.unsavedChangesText {
        SettingsAIAgentsWarning(text: text)
          .accessibilityIdentifier("settings.aiAgents.unsaved")
      }
      if let text = model.failureText {
        Text(text)
          .foregroundStyle(.red)
          .accessibilityIdentifier("settings.aiAgents.changeFailed")
      }
    }

    // MARK: - Profiles

    private var profilesSection: some View {
      Section {
        ForEach(profiles, content: profileRow)
        changeNotices
      } header: {
        Text(SettingsL10n.string("Profiles"))
      } footer: {
        Text(Self.profilesFooter)
      }
    }

    static var profilesFooter: String {
      SettingsL10n.string(
        "AI control is off in every profile until you turn it on here. An agent also needs your permission. It can then see and use every page and sign-in of that profile."
      )
    }

    private func profileRow(_ profile: BrowserSettingsProfile) -> some View {
      VStack(alignment: .leading, spacing: 6) {
        Toggle(isOn: isOn(in: profile.id)) {
          HStack(spacing: 10) {
            ProfileBadge(color: profile.color.rgb, symbol: profile.symbol, size: 24)
            Text(profile.name).lineLimit(1)
          }
        }
        .accessibilityIdentifier("settings.aiAgents.profile.\(profile.id.uuidString)")
        ForEach(extensionWarnings(profile.id), id: \.self, content: SettingsAIAgentsWarning.init)
      }
    }

    // MARK: - Permissions

    private var permissionsSection: some View {
      Section {
        if model.permissions.isEmpty {
          Text(SettingsL10n.string("No agent has access now.")).foregroundStyle(.secondary)
        }
        ForEach(model.permissions, id: \.key, content: permissionRow)
        if !model.permissions.isEmpty {
          Button(SettingsL10n.string("Remove All Access"), role: .destructive) { model.removeAll() }
            .accessibilityIdentifier("settings.aiAgents.removeAll")
        }
      } header: {
        Text(SettingsL10n.string("Agents with access"))
      } footer: {
        Text(
          SettingsL10n.string(
            "Shaar cannot recognize every button that sends or buys something. An agent with \"Ask before sensitive actions\" could press one without asking."
          ))
      }
    }

    private func permissionRow(_ permission: AgentApproval) -> some View {
      VStack(alignment: .leading, spacing: 8) {
        agentTitle(permission.settingsName, permission.settingsBadge, permission.key)
        HStack(spacing: 10) {
          levelPicker(permission)
          lifetimeChoice(permission)
          Spacer(minLength: 0)
          Button(SettingsL10n.string("Remove Access"), role: .destructive) {
            model.remove(permission.key)
          }
          .accessibilityLabel(
            SettingsL10n.format("Remove access of %@", .string(permission.settingsName)))
        }
        if permission.lifetime == .always {
          SettingsAIAgentsWarning(
            text: SettingsL10n.string(
              "This stays after Shaar quits. Every program on this Mac that uses the shaar command has this access."
            ))
        }
      }
      .accessibilityElement(children: .contain)
    }

    private func levelPicker(_ permission: AgentApproval) -> some View {
      Picker(
        SettingsL10n.format("Access of %@", .string(permission.settingsName)),
        selection: Binding(
          get: { permission.level }, set: { model.setLevel($0, for: permission.key) })
      ) {
        ForEach(AgentPermissionLevel.allCases, id: \.self) { Text($0.settingsTitle).tag($0) }
      }
      .labelsHidden()
      .fixedSize()
    }

    /// A choice only where there is one.
    @ViewBuilder
    private func lifetimeChoice(_ permission: AgentApproval) -> some View {
      let lifetimes = model.lifetimes(for: permission)
      if lifetimes.count > 1 {
        Picker(
          SettingsL10n.format("How long %@ has access", .string(permission.settingsName)),
          selection: Binding(
            get: { permission.lifetime }, set: { model.setLifetime($0, for: permission.key) })
        ) {
          ForEach(lifetimes, id: \.self) { Text($0.settingsTitle).tag($0) }
        }
        .labelsHidden()
        .fixedSize()
      } else {
        Text(permission.lifetime.settingsTitle).font(.caption).foregroundStyle(.secondary)
      }
    }

    // MARK: - Stopped agents

    private var stoppedAgentsSection: some View {
      Section {
        ForEach(model.stoppedAgents, id: \.key, content: stoppedAgentRow)
      } header: {
        Text(SettingsL10n.string("Agents you stopped"))
      } footer: {
        Text(
          SettingsL10n.string(
            "A stopped agent can do nothing and cannot ask, until you allow it again."))
      }
    }

    private func stoppedAgentRow(_ agent: SettingsAIAgentsModel.StoppedAgent) -> some View {
      VStack(alignment: .leading, spacing: 8) {
        agentTitle(agent.stop.settingsName, agent.stop.settingsBadge, agent.key)
        HStack(alignment: .top, spacing: 10) {
          VStack(alignment: .leading, spacing: 4) {
            ForEach(agent.notes, id: \.self) { Text($0) }
          }
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 0)
          Button(SettingsL10n.string("Allow Again")) { model.allowAgain(agent.key) }
            .accessibilityLabel(
              SettingsL10n.format("Allow %@ again", .string(agent.stop.settingsName)))
        }
      }
      .accessibilityElement(children: .contain)
    }

    // MARK: - Shared

    private func agentTitle(_ name: String, _ badge: String, _ key: AgentApprovalKey) -> some View {
      let profile = profiles.first { $0.id == key.profileID }
      return HStack(spacing: 8) {
        SettingsAgentName(name: name, badge: badge).fontWeight(.medium)
        Spacer(minLength: 0)
        ProfileBadge(
          color: profile?.color.rgb, symbol: profile?.symbol ?? BrowserProfile.defaultSymbol,
          size: 16)
        Text(profile?.name ?? SettingsL10n.string("Unknown profile"))
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }

    private func isOn(in profileID: UUID) -> Binding<Bool> {
      Binding(
        get: { model.profilesTurnedOn.contains(profileID) },
        set: { model.setOn($0, in: profileID) })
    }

    private var startAgainQuestion: Binding<Bool> {
      Binding(
        get: { model.startAgainQuestion != nil },
        set: { if !$0 { model.closeStartAgainQuestion() } })
    }
  }

  /// A program chooses its name, and the name could imitate the label. So the label comes first, has a
  /// shape of its own and is never cut off. Only the name is.
  struct SettingsAgentName: View {
    let name: String
    let badge: String

    var body: some View {
      HStack(spacing: 8) {
        Text(badge)
          .font(.caption)
          .fontWeight(.regular)
          .foregroundStyle(.secondary)
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(Color.primary.opacity(0.08), in: Capsule())
          .fixedSize()
        Text(verbatim: name).lineLimit(1)
      }
    }
  }

  struct SettingsAIAgentsWarning: View {
    let text: String

    var body: some View {
      Label {
        Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      } icon: {
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
      }
      .font(.caption)
    }
  }

  extension SettingsAIAgentsModel.StoppedAgent {
    /// What "Allow Again" does, and what the stop cannot do.
    var notes: [String] {
      [whatAllowingDoes, coveredTwiceText, stop.limitText].compactMap { $0 }
    }

    private var whatAllowingDoes: String {
      let levels = AgentPermissionLevel.allCases.filter { permissions.map(\.level).contains($0) }
      guard !levels.isEmpty else {
        return SettingsL10n.string("If you allow it again, it has to ask you first.")
      }
      return SettingsL10n.format(
        "If you allow it again, it gets its access back: %@.",
        .string(levels.map(\.settingsTitle).joined(separator: ", ")))
    }

    private var coveredTwiceText: String? {
      guard isCoveredTwice else { return nil }
      return SettingsL10n.string(
        "Another agent in this list is the same program or lies in the same place. It stays stopped until you allow both again."
      )
    }
  }
#endif
