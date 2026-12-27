// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import ChromiumBridge
  import Foundation
  import ShaarAgentProtocol

  extension AgentWorkspace {
    func settings(_ request: AgentRequest) async throws -> JSONValue {
      let browser = try tabs.openBrowser()
      guard let state = browser.settingsController?.state,
        !browser.preferences.preservesExistingFile
      else {
        throw AgentError(.unsupported, "Preferences are unavailable.")
      }
      let named = try request.text("profile").map(tabs.profile)
      guard
        let profile = try named?.id ?? tabs.frontWindow()?.store.session.selectedSpace.profileID
          ?? browser.workspace.workspace.catalog.profiles.first?.id
      else { throw AgentError(.profileNotFound, "No profile available.") }
      let settings = AgentSettings(state: state, defaults: defaults, profile: profile)
      return try await settings.answer(request)
    }
  }

  /// Only expose user-facing preferences. Internal defaults, account records and security
  /// bookmarks must never be looked up using a key supplied by a client.
  @MainActor
  private struct AgentSettings {
    let state: BrowserSettingsState
    let defaults: UserDefaults
    let profile: UUID
    private var preferences: BrowserPreferencesStore { state.preferences }

    private struct Setting {
      let read: @MainActor () -> JSONValue
      let write: @MainActor (JSONValue) async throws -> Void
    }

    func answer(_ request: AgentRequest) async throws -> JSONValue {
      let settings = registry
      guard let key = request.text("key") else {
        return .object(settings.mapValues { $0.read() })
      }
      guard let setting = settings[key] else {
        throw AgentError(.invalidArgument, "Unknown setting '\(key)'. See shaar settings list.")
      }
      if let value = request.params["value"] {
        try await setting.write(value)
        if let notice = preferences.storageNotice { throw AgentError(.internalError, notice) }
      }
      return ["key": .string(key), "value": setting.read()]
    }

    private func flag(
      _ read: @escaping @MainActor () -> Bool, set: @escaping @MainActor (Bool) -> Void
    ) -> Setting {
      Setting(
        read: { .bool(read()) },
        write: { value in
          guard let enabled = value.boolValue else {
            throw AgentError(.invalidArgument, "Expected true or false.")
          }
          set(enabled)
        })
    }

    private func toggle(_ key: String, initially: Bool = false) -> Setting {
      flag(
        { defaults.object(forKey: key) as? Bool ?? initially },
        set: { defaults.set($0, forKey: key) })
    }

    private func choice<T: RawRepresentable & CaseIterable>(
      _ read: @escaping @MainActor () -> T,
      set: @escaping @MainActor (T) async throws -> Void
    ) -> Setting where T.RawValue == String {
      Setting(
        read: { .string(read().rawValue) },
        write: { value in
          guard let name = value.stringValue, let option = T(rawValue: name) else {
            let choices = T.allCases.map(\.rawValue).joined(separator: ", ")
            throw AgentError(.invalidArgument, "Expected one of \(choices).")
          }
          try await set(option)
        })
    }

    private enum Theme: String, CaseIterable { case system, light, dark }

    private var registry: [String: Setting] {
      [
        "sidebarInitiallyVisible": flag(
          { preferences.sidebarInitiallyVisible }, set: preferences.setSidebarInitiallyVisible),
        "opensListedSitesInWebKit": flag(
          { preferences.webKit.opensListedSites }, set: preferences.setOpensListedSitesInWebKit),
        "externalLinksInMainWindow": toggle("externalLinksInMainWindow"),
        "startFresh": toggle("settingsStartFresh"),
        "warnBeforeQuit": toggle("settingsWarnBeforeQuit"),
        "offerToSaveCardsAndAddresses": toggle(
          SavePromptPreferences.cardsAndAddressesKey, initially: true),
        "developmentModeEnabled": toggle(DevelopmentModePreference.key, initially: true),
        "sleepInactiveTabs": toggle(SleepingTabPreferences.enabledKey, initially: true),
        "sleepTimeoutMinutes": sleepTimeout,
        "neverSleepHosts": neverSleepHosts,
        "appearance": choice(
          {
            Theme(rawValue: defaults.string(forKey: "settingsAppearance") ?? "") ?? .system
          },
          set: {
            defaults.set($0.rawValue, forKey: "settingsAppearance")
            BrowserSettingsAppearance.apply($0.rawValue)
          }),
        "language": choice(
          {
            BrowserLanguage(
              rawValue: defaults.string(forKey: BrowserLanguage.selectionDefaultsKey) ?? "")
              ?? .systemDefault
          }, set: { BrowserLanguage.store($0, defaults: defaults) }),
        "inspectorSourceEditor": choice(
          {
            InspectorSourceEditor(rawValue: defaults.string(forKey: "inspectorSourceEditor") ?? "")
              ?? .vscode
          }, set: { defaults.set($0.rawValue, forKey: "inspectorSourceEditor") }),
        "historyKeepTime": choice(
          { preferences.historyKeepTime },
          set: { time in
            guard let runtime = state.runtime else {
              throw AgentError(.unsupported, "History unavailable.")
            }
            try await state.setHistoryKeepTime(runtime: runtime, time)
          }),
        "searchEngine": choice(
          { preferences.searchEngine(for: profile) },
          set: {
            preferences.setSearchEngine($0, for: profile)
          }),
        "httpsOnlyMode": flag(
          { preferences.httpsOnlyModeEnabled(for: profile) },
          set: { enabled in
            preferences.setHttpsOnlyMode(enabled, for: profile)
            _ = (state.runtime as? ARCShaarRuntime)?.setHttpsOnlyModeEnabled(
              enabled, forProfileID: profile.uuidString)
          }),
        "downloadDirectory": downloadDirectory,
        "thirdPartyCookiesBlocked": cookies,
      ]
    }

    private var sleepTimeout: Setting {
      let key = SleepingTabPreferences.timeoutMinutesKey
      let choices = SleepingTabPreferences.timeoutChoices
      return Setting(
        read: {
          let saved = defaults.integer(forKey: key)
          return .int(
            Int64(choices.contains(saved) ? saved : SleepingTabPreferences.defaultTimeoutMinutes))
        },
        write: { value in
          guard let number = value.intValue, choices.contains(Int(number)) else {
            throw AgentError(.invalidArgument, "Expected minutes from \(choices).")
          }
          defaults.set(Int(number), forKey: key)
        })
    }

    private var neverSleepHosts: Setting {
      let key = SleepingTabPreferences.neverSleepHostsKey
      return Setting(
        read: { .string(defaults.string(forKey: key) ?? "") },
        write: { value in
          guard let text = value.stringValue else {
            throw AgentError(.invalidArgument, "Expected comma-separated hosts.")
          }
          defaults.set(text, forKey: key)
        })
    }

    private var downloadDirectory: Setting {
      Setting(
        read: {
          preferences.downloadDirectory(for: profile).map { .string($0.path) } ?? .null
        },
        write: { value in
          guard let path = value.stringValue, path.isEmpty || path.hasPrefix("/") else {
            throw AgentError(
              .invalidArgument, "Use an absolute folder path or empty text to reset.")
          }
          let url = path.isEmpty ? nil : URL(filePath: path, directoryHint: .isDirectory)
          guard await state.applyDownloadDirectory(url, for: profile) else {
            throw AgentError(.unsupported, "The download directory could not be changed.")
          }
        })
    }

    private var cookies: Setting {
      let backend = state.profileBackend
      return Setting(
        read: {
          backend?.thirdPartyCookiesBlocked(profile).map(JSONValue.bool) ?? .null
        },
        write: { value in
          guard let blocked = value.boolValue else {
            throw AgentError(.invalidArgument, "Expected true or false.")
          }
          guard let backend else { throw AgentError(.unsupported, "Cookie policy unavailable.") }
          try await backend.loadProfile(profile)
          guard !backend.thirdPartyCookiesManaged(profile),
            backend.thirdPartyCookiesBlocked(profile) != nil
          else {
            throw AgentError(.unsupported, "Cookie policy is managed or unavailable.")
          }
          try await backend.setThirdPartyCookiesBlocked(blocked, profileID: profile)
          guard backend.thirdPartyCookiesBlocked(profile) == blocked else {
            throw AgentError(.unsupported, "Cookie policy could not be changed.")
          }
        })
    }
  }
#endif
