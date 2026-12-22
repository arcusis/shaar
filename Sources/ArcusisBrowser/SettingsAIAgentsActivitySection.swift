// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import ShaarAgentProtocol
  import SwiftUI

  /// Settings → AI Agents: what agents did, the newest first.
  struct SettingsAIAgentsActivitySection: View {
    let profiles: [BrowserSettingsProfile]
    @Bindable var model: SettingsAIAgentsActivityModel

    var body: some View {
      Section {
        if !model.records.isEmpty { filters }
        entries
        failureText
        if !model.records.isEmpty || model.failure != nil { clearButton }
      } header: {
        Text(SettingsL10n.string("Activity"))
      } footer: {
        Text(
          SettingsL10n.string(
            "This list stays on this Mac. It names sites, not full addresses. Clear History and deleting a profile remove the entries of that profile too."
          ))
      }
      .task { await model.reload() }
      .confirmationDialog(
        SettingsL10n.string("Clear the activity of all agents?"),
        isPresented: $model.isAskingToClear
      ) {
        Button(SettingsL10n.string("Clear Activity"), role: .destructive) {
          Task { await model.clear() }
        }
      } message: {
        Text(SettingsL10n.string("This removes the entries of every profile."))
      }
    }

    @ViewBuilder private var filters: some View {
      TextField(
        SettingsL10n.string("Search activity"), text: $model.search,
        prompt: Text(SettingsL10n.string("Search activity"))
      )
      .labelsHidden()
      .accessibilityIdentifier("settings.aiAgents.activity.search")
      if profiles.count > 1 {
        Picker(SettingsL10n.string("Profile"), selection: $model.profileID) {
          Text(SettingsL10n.string("All profiles")).tag(UUID?.none)
          ForEach(profiles) { Text($0.name).tag(Optional($0.id)) }
        }
      }
    }

    @ViewBuilder private var entries: some View {
      let matching = model.matching
      if model.records.isEmpty, model.failure == nil {
        Text(SettingsL10n.string("No activity yet")).foregroundStyle(.secondary)
      } else if matching.isEmpty, model.failure == nil {
        Text(SettingsL10n.string("No matching activity")).foregroundStyle(.secondary)
      }
      ForEach(matching.prefix(model.shownCount), content: row)
      if matching.count > model.shownCount {
        Button(SettingsL10n.string("Show More")) { model.showMore() }
          .accessibilityIdentifier("settings.aiAgents.activity.more")
      }
    }

    private func row(_ record: AgentActivityRecord) -> some View {
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        VStack(alignment: .leading, spacing: 2) {
          Text(record.settingsAction)
          SettingsActivityDetails(
            record: record, profile: profiles.first { $0.id == record.profileID })
        }
        .lineLimit(1)
        Spacer(minLength: 0)
        VStack(alignment: .trailing, spacing: 2) {
          Label(record.outcome.settingsTitle, systemImage: record.outcome.settingsSymbol)
          Text(record.timestamp, format: .dateTime.day().month().hour().minute())
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize()
      }
      .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var failureText: some View {
      switch model.failure {
      case .reading:
        SettingsAIAgentsWarning(
          text: SettingsL10n.string("The activity could not be read. You can clear it."))
      case .clearing:
        Text(SettingsL10n.string("The activity could not be cleared. Try again."))
          .foregroundStyle(.red)
      case .folderInTheWay(let path):
        SettingsAIAgentsWarning(
          text: SettingsL10n.format(
            "A folder is in the place of the activity: %@. Move this folder away. Until then you cannot clear the activity or delete a profile.",
            .string(path)))
      case nil:
        EmptyView()
      }
    }

    private var clearButton: some View {
      Button(SettingsL10n.string("Clear Activity…"), role: .destructive) {
        model.isAskingToClear = true
      }
      .accessibilityIdentifier("settings.aiAgents.activity.clear")
    }
  }

  /// Each part is a view of its own, and the site has a line below the name. So no name can imitate
  /// it or push it away.
  struct SettingsActivityDetails: View {
    let record: AgentActivityRecord
    let profile: BrowserSettingsProfile?

    var body: some View {
      VStack(alignment: .leading, spacing: 4) {
        SettingsAgentName(name: record.settingsName, badge: record.settingsBadge)
        if record.settingsSite != nil || profile != nil { place }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      .lineLimit(1)
    }

    private var place: some View {
      HStack(spacing: 8) {
        if let site = record.settingsSite {
          HStack(spacing: 3) {
            Image(systemName: "globe").accessibilityHidden(true)
            Text(verbatim: site).truncationMode(.middle)
          }
        }
        if let profile {
          HStack(spacing: 3) {
            ProfileBadge(color: profile.color.rgb, symbol: profile.symbol, size: 12)
            Text(verbatim: profile.name)
          }
        }
      }
    }
  }
#endif
