// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

struct SettingsGeneralPane: View {
  let state: BrowserSettingsState
  @AppStorage("externalLinksInMainWindow") private var externalLinksInMainWindow = false
  @AppStorage("settingsStartFresh") private var startFresh = false
  @AppStorage("settingsWarnBeforeQuit") private var warnBeforeQuit = false

  var body: some View {
    let missing = state.missingRows
    SettingsPage(section: .general) {
      DefaultBrowserSettings()
      startup
      if let profile = state.selectedProfile { searchEngine(of: profile) }
      SleepingTabsSettings()
      if !missing.contains(.miniWindowSites) { miniWindowSites }
      if !missing.contains(.importData), let profile = state.selectedProfile {
        importData(into: profile)
      }
      LanguageSettings(onRestart: state.onRestart)
      #if !SHAAR_APPSTORE
        if let updater = state.updater(), updater.isAvailable {
          SoftwareUpdateSettings(updater: updater)
        }
      #endif
      if let notice = state.storageNotice {
        Section { Text(SettingsL10n.notice(notice)).foregroundStyle(.secondary) }
      }
    }
  }

  private var startup: some View {
    Section(SettingsL10n.string("Startup and windows")) {
      Picker(SettingsL10n.string("On startup"), selection: $startFresh) {
        Text(SettingsL10n.string("Restore windows and tabs")).tag(false)
        Text(SettingsL10n.string("Start with a new tab")).tag(true)
      }
      .settingsRow(.startup)
      Picker(
        SettingsL10n.string("Links from other apps open in"), selection: $externalLinksInMainWindow
      ) {
        Text(SettingsL10n.string("Mini window")).tag(false)
        Text(SettingsL10n.string("Main window")).tag(true)
      }
      .settingsRow(.externalLinks)
      Toggle(SettingsL10n.string("Warn before quitting with Command-Q"), isOn: $warnBeforeQuit)
        .settingsRow(.quitWarning)
    }
  }

  private func searchEngine(of profile: BrowserSettingsProfile) -> some View {
    Section {
      SearchEnginePicker(state: state, profileID: profile.id)
        .settingsRow(.searchEngine)
    } footer: {
      if state.profiles.count > 1 {
        Text(
          SettingsL10n.format(
            "For the profile %@. Each profile can use its own, see Profiles & Spaces.",
            .string(profile.name)))
      }
    }
  }

  private var miniWindowSites: some View {
    Section {
      ForEach(state.miniWindowSites) { site in
        HStack {
          SettingsTechnicalText(site.host)
          Spacer(minLength: 8)
          Text(site.spaceName ?? SettingsL10n.string("Deleted Space"))
            .foregroundStyle(.secondary)
          SettingsRemoveButton(name: site.host) {
            state.preferences.removeMiniLinkSpace(forHost: site.host)
          }
        }
      }
    } header: {
      Text(SettingsL10n.string("Sites with a fixed Space")).settingsRow(.miniWindowSites)
    } footer: {
      Text(
        SettingsL10n.string(
          "You moved links of these websites from a mini window to another Space. Shaar opens them there from then on."
        ))
    }
  }

  private func importData(into profile: BrowserSettingsProfile) -> some View {
    Section {
      LabeledContent {
        Button(SettingsL10n.string("Import…")) { state.openImport(for: profile.id) }
          .accessibilityIdentifier("settings.import")
      } label: {
        Text(SettingsL10n.string("Import from another browser"))
        Text(
          SettingsL10n.format(
            "Bookmarks and history for the profile %@. This opens the Library.",
            .string(profile.name)))
      }
      .settingsRow(.importData)
    }
  }
}

/// The search engine of one profile, here and on the page of the profiles.
struct SearchEnginePicker: View {
  let state: BrowserSettingsState
  let profileID: UUID

  var body: some View {
    Picker(
      SettingsL10n.string("Search engine"),
      selection: Binding(
        get: { state.preferences.searchEngine(for: profileID) },
        set: { state.preferences.setSearchEngine($0, for: profileID) })
    ) {
      ForEach(BrowserSearchEngine.allCases, id: \.self) { Text(verbatim: $0.displayName) }
    }
  }
}

private struct DefaultBrowserSettings: View {
  @State private var isDefault = false
  @State private var failure: String?

  var body: some View {
    Section {
      LabeledContent(SettingsL10n.string("Default browser")) {
        HStack(spacing: 10) {
          SettingsStatusPill(
            text: SettingsL10n.string(isDefault ? "Default" : "Not default"),
            kind: isDefault ? .active : .inactive)
          if !isDefault {
            Button(SettingsL10n.string("Make Default"), action: makeDefault)
          }
        }
      }
      .settingsRow(.defaultBrowser)
      .looksAgain { refresh() }
      if let failure { Text(failure).foregroundStyle(.red) }
    }
  }

  /// LaunchServices stores the default browser by bundle identifier, so compare that rather than
  /// the path; development builds can exist at several paths with the same identifier.
  private func refresh() {
    isDefault = DefaultBrowserService.isDefault()
    if isDefault { failure = nil }
  }

  private func makeDefault() {
    Task {
      do {
        try await DefaultBrowserService.makeDefault()
        failure = nil
      } catch {
        failure = SettingsL10n.string("Could not set the default browser.")
      }
      refresh()
    }
  }
}

private struct SleepingTabsSettings: View {
  @AppStorage(SleepingTabPreferences.enabledKey) private var sleeps = true
  @AppStorage(SleepingTabPreferences.timeoutMinutesKey) private var minutes =
    SleepingTabPreferences.defaultTimeoutMinutes
  @AppStorage(SleepingTabPreferences.neverSleepHostsKey) private var savedHosts = ""

  private var hosts: [String] { SleepingTabPreferences.hostList(from: savedHosts) }

  var body: some View {
    Section {
      Toggle(SettingsL10n.string("Sleep inactive tabs"), isOn: $sleeps)
        .accessibilityIdentifier("settings-sleep-inactive-tabs")
        .settingsRow(.sleepingTabs)
      Picker(SettingsL10n.string("Inactive tabs are discarded after"), selection: $minutes) {
        Text(SettingsL10n.string("5 minutes")).tag(5)
        Text(SettingsL10n.string("15 minutes")).tag(15)
        Text(SettingsL10n.string("30 minutes")).tag(30)
        Text(SettingsL10n.string("1 hour")).tag(60)
        Text(SettingsL10n.string("2 hours")).tag(120)
        Text(SettingsL10n.string("6 hours")).tag(360)
      }
      .disabled(!sleeps)
      .accessibilityIdentifier("settings-sleep-timeout")
    } header: {
      Text(SettingsL10n.string("Sleeping tabs"))
    } footer: {
      Text(
        SettingsL10n.string(
          "Pinned and visible tabs, tabs playing sound or using camera, microphone, or screen capture, and tabs with unsaved form input stay awake."
        ))
    }
    Section {
      SettingsHostListEditor(
        hosts: hosts, fieldLabel: SettingsL10n.string("Add a website"),
        fieldIdentifier: "settings-never-sleep-hosts",
        add: { save(hosts + [$0]) },
        remove: { removed in save(hosts.filter { $0 != removed }) })
    } header: {
      Text(SettingsL10n.string("Sites that never sleep")).settingsRow(.neverSleepingSites)
    } footer: {
      Text(SettingsL10n.string("Each entry also covers the subdomains of the website."))
    }
  }

  private func save(_ hosts: [String]) { savedHosts = hosts.joined(separator: "\n") }
}

private struct LanguageSettings: View {
  let onRestart: (() -> String?)?
  @AppStorage(BrowserLanguage.selectionDefaultsKey) private var saved =
    BrowserLanguage.systemDefault.rawValue
  @State private var asksToRestart = false
  @State private var failure: String?

  private var selection: Binding<BrowserLanguage> {
    Binding(
      get: { BrowserLanguage(rawValue: saved) ?? .systemDefault },
      set: { language in
        guard language.rawValue != saved else { return }
        BrowserLanguage.selection = language
        saved = language.rawValue
        failure = nil
        asksToRestart = language != BrowserLanguage.launchSelection
      })
  }

  var body: some View {
    Section {
      Picker(SettingsL10n.string("Language"), selection: selection) {
        Text(SettingsL10n.string("System Default")).tag(BrowserLanguage.systemDefault)
        ForEach(BrowserLanguage.supported, id: \.self) { Text(verbatim: $0.ownName) }
      }
      .settingsRow(.language)
      .alert(SettingsL10n.string("Restart Shaar to apply"), isPresented: $asksToRestart) {
        Button(SettingsL10n.string("Later"), role: .cancel) {}
        if let onRestart {
          Button(SettingsL10n.string("Restart Shaar")) { failure = onRestart() }
        }
      } message: {
        Text(SettingsL10n.string("Your windows and tabs will be restored."))
      }
      if saved != BrowserLanguage.launchSelection.rawValue, let onRestart {
        BrowserLanguageRestartPrompt(onRestart: { failure = onRestart() })
      }
      if let failure { Text(failure).foregroundStyle(.red) }
    } footer: {
      Text(SettingsL10n.string("Language changes after you restart the app."))
    }
  }
}

extension BrowserLanguage {
  /// The language as its own speakers write it, so everyone finds theirs.
  var ownName: String {
    Locale(identifier: localeIdentifier).localizedString(forIdentifier: localeIdentifier)
      ?? localeIdentifier
  }
}

struct BrowserLanguageRestartPrompt: View {
  static let headingTraits: AccessibilityTraits = .isHeader

  let onRestart: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(SettingsL10n.string("Restart Shaar to apply"))
        .font(.headline)
        .accessibilityAddTraits(Self.headingTraits)
      Text(SettingsL10n.string("Your windows and tabs will be restored."))
        .font(.caption).foregroundStyle(.secondary)
      Button(SettingsL10n.string("Restart Shaar"), action: onRestart)
    }
  }
}

#if !SHAAR_APPSTORE
  private struct SoftwareUpdateSettings: View {
    let updater: AppUpdater
    @State private var checksAutomatically: Bool

    init(updater: AppUpdater) {
      self.updater = updater
      _checksAutomatically = State(initialValue: updater.checksAutomatically)
    }

    var body: some View {
      Section(SettingsL10n.string("Software updates")) {
        Toggle(SettingsL10n.string("Check for updates automatically"), isOn: $checksAutomatically)
          .onChange(of: checksAutomatically) { _, checks in updater.checksAutomatically = checks }
          .accessibilityIdentifier("settings.updates.automatic")
          .settingsRow(.softwareUpdates)
          .looksAgain { checksAutomatically = updater.checksAutomatically }
        Button(SettingsL10n.string("Check for Updates…")) { updater.checkForUpdates() }
          .accessibilityIdentifier("settings.updates.check")
      }
    }
  }
#endif
