// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// Uses the pages of Settings as a person does. No window is on a screen, and the switches that
/// macOS saves for the whole app have a place of their own.
@Suite(.serialized, .keyboardTurn) @MainActor
struct SettingsPagesTests {
  private let defaults: UserDefaults
  private let suite = "settings-pages-\(UUID().uuidString)"

  init() throws { defaults = try #require(UserDefaults(suiteName: suite)) }

  private func open(
    _ state: BrowserSettingsState, _ section: BrowserSettingsSection, height: CGFloat = 1500
  ) -> UnseenPage {
    state.navigation.show(section)
    return open(BrowserSettingsView(state: state), size: NSSize(width: 860, height: height))
  }

  private func open(
    _ view: some View, size: NSSize = NSSize(width: 640, height: 900)
  ) -> UnseenPage {
    UnseenPage(view.defaultAppStorage(defaults), size: size)
  }

  private func finish(_ page: UnseenPage) {
    page.close()
    defaults.removePersistentDomain(forName: suite)
  }

  private func string(_ key: String) -> String { SettingsL10n.string(key) }

  private func settles(_ page: UnseenPage, _ condition: () -> Bool) async -> Bool {
    await eventually {
      if condition() { return true }
      page.settle()
      return condition()
    }
  }

  // MARK: General

  @Test func websitesThatNeverSleepAreAListWithAFieldForANewOne() throws {
    defaults.set(
      "https://mail.example/inbox, calendar.example\nmail.example",
      forKey: SleepingTabPreferences.neverSleepHostsKey)
    var hosts = SleepingTabPreferences.hostList(
      from: defaults.string(forKey: SleepingTabPreferences.neverSleepHostsKey) ?? "")
    #expect(hosts == ["mail.example", "calendar.example"], "Texts of the older field are read too")
    let page = open(
      Form {
        SettingsHostListEditor(
          hosts: hosts, fieldLabel: "Website", fieldIdentifier: "field",
          add: { hosts.append($0) }, remove: { host in hosts.removeAll { $0 == host } })
      }.formStyle(.grouped))
    defer { finish(page) }

    #expect(page.has("mail.example") && page.has("calendar.example"))
    page.type("not a website")
    #expect(page.button(string("Add"))?.isEnabled == false)
    page.type("mail.example")
    #expect(page.button(string("Add"))?.isEnabled == false, "It is in the list already")
    page.type("https://www.chat.example/team")
    page.pressReturn()
    #expect(hosts.last == "chat.example")
    #expect(page.element("field")?.value as? String == "", "The field is free for the next one")
    page.press(try #require(page.button(SettingsL10n.format("Remove %@", .string("mail.example")))))
    #expect(hosts == ["calendar.example", "chat.example"])
  }

  @Test func theGeneralPageSavesTheWebsitesThatNeverSleep() throws {
    defaults.set("mail.example", forKey: SleepingTabPreferences.neverSleepHostsKey)
    let state = try SettingsFixture.state()
    let page = open(state, .general)
    defer { finish(page) }
    page.press(try #require(page.button(SettingsL10n.format("Remove %@", .string("mail.example")))))
    #expect(defaults.string(forKey: SleepingTabPreferences.neverSleepHostsKey) == "")
    let sleeps = try #require(page.element("settings-sleep-inactive-tabs"))
    #expect(sleeps.isOn)
    page.press(sleeps)
    #expect(!defaults.bool(forKey: SleepingTabPreferences.enabledKey))
    #expect(page.element("settings-sleep-timeout")?.isEnabled == false)
  }

  @Test func aWebsiteWithAFixedSpaceCanBeForgotten() throws {
    let state = try SettingsFixture.fullState()
    let gone = "gone.example"
    state.preferences.setMiniLinkSpaceID(UUID(), forHost: gone)
    #expect(state.miniWindowSites.map(\.host) == [gone, "tickets.example"])
    let page = open(state, .general)
    defer { finish(page) }
    #expect(page.has("Work 1") && page.has(string("Deleted Space")))
    for host in [gone, "tickets.example"] {
      page.press(try #require(page.button(SettingsL10n.format("Remove %@", .string(host)))))
    }
    #expect(state.preferences.rememberedMiniLinkRoutes().isEmpty)
    #expect(!page.has(string("Sites with a fixed Space")))
    #expect(state.missingRows.contains(.miniWindowSites), "The search does not lead there either")
  }

  @Test func theImportOpensTheLibraryOfTheChosenProfile() throws {
    let state = try SettingsFixture.state()
    let work = state.profiles[1]
    state.selectProfile(work.id)
    var shown: [UUID] = []
    state.onOpenSpace = { shown.append($0) }
    let page = open(state, .general)
    defer { finish(page) }
    page.press(try #require(page.element("settings.import"))) { !shown.isEmpty }
    let store = try #require(state.workspace.stores.values.first)
    #expect(shown == [work.spaces[0].id])
    #expect(store.session.selectedSpace.profileID == work.id)
    #expect(store.sheet?.id == "library-\(work.id)-bookmarks")
  }

  @Test func everyLanguageIsInTheListUnderItsOwnName() {
    #expect(BrowserLanguage.supported.map(\.ownName) == ["English", "עברית"])
  }

  // MARK: Appearance

  @Test func aPictureChoosesTheTheme() throws {
    let state = try SettingsFixture.state()
    let page = open(state, .appearance)
    let original = NSApp.appearance
    defer {
      finish(page)
      NSApp.appearance = original
    }
    #expect(page.element("settings.theme.system") != nil)
    page.press(try #require(page.element("settings.theme.dark"))) {
      defaults.string(forKey: "settingsAppearance") == "dark"
    }
    #expect(defaults.string(forKey: "settingsAppearance") == "dark")
    #expect(NSApp.appearance?.name == .darkAqua)
    page.press(try #require(page.element("settings.theme.system"))) { NSApp.appearance == nil }
    #expect(NSApp.appearance == nil)
  }

  @Test func newWindowsCanStartWithoutTheSidebar() throws {
    let state = try SettingsFixture.state()
    let page = open(state, .appearance)
    defer { finish(page) }
    page.press(try #require(page.element("settings.sidebarInNewWindows"))) {
      !state.preferences.sidebarInitiallyVisible
    }
    #expect(!state.preferences.sidebarInitiallyVisible)
  }

  // MARK: Profiles

  @Test func everyProfileIsInTheStripAndCanBeChosen() throws {
    let state = try SettingsFixture.state(profiles: 16)
    let page = open(state, .profiles)
    defer { finish(page) }
    for profile in state.profiles {
      let chip = try #require(page.button(profile.name), "\(profile.name) is missing")
      #expect(chip.value as? String == SettingsL10n.plural("%d Spaces", count: profile.spaceCount))
    }
    let last = try #require(state.profiles.last)
    page.press(try #require(page.button(last.name))) { state.selectedProfileID == last.id }
    #expect(state.selectedProfileID == last.id)
    #expect(page.element("settings.renameProfile")?.value as? String == last.name)
  }

  @Test func aNewNameIsSavedWithoutAButton() async throws {
    let state = try SettingsFixture.state()
    let id = try #require(state.selectedProfileID)
    let page = open(state, .profiles)
    defer { finish(page) }
    page.type("Private life ")
    page.pressReturn()
    #expect(state.selectedProfile?.name == "Private life")

    page.type("   ")
    page.pressReturn()
    #expect(state.selectedProfile?.name == "Private life", "A profile always has a name")

    page.type("Evening")
    #expect(await settles(page) { state.selectedProfile?.name == "Evening" }, "Saved by itself")

    page.type("Night")
    state.selectProfile(state.profiles[1].id)
    page.settle()
    #expect(state.profiles.first { $0.id == id }?.name == "Night", "Saved when the page goes")
    #expect(state.selectedProfile?.name == "Work")
  }

  @Test func aColorIsOneClickAway() throws {
    let state = try SettingsFixture.state()
    let page = open(state, .profiles)
    defer { finish(page) }
    let rose = SettingsL10n.format("%@ color", .string(string("Rose")))
    page.press(try #require(page.button(rose))) { state.selectedProfile?.color.tint == .rose }
    #expect(state.selectedProfile?.color == ProfileColorChoice(tint: .rose))
    page.press(try #require(page.button(string("No color")))) {
      state.selectedProfile?.color == ProfileColorChoice.none
    }
    #expect(state.selectedProfile?.color == ProfileColorChoice.none)
  }

  @Test func theExtensionsOfAProfileAreOnTheirOwnPage() throws {
    let state = try SettingsFixture.state()
    let page = open(state, .profiles)
    defer { finish(page) }
    page.press(try #require(page.element("settings.profileExtensions"))) {
      state.navigation.section == .extensions
    }
    #expect(state.navigation.section == .extensions)
    #expect(state.navigation.extensionScope == .oneProfile)
  }

  @Test func theOnlyProfileCannotBeDeleted() throws {
    let page = open(try SettingsFixture.state(profiles: 1), .profiles)
    defer { finish(page) }
    #expect(page.element("settings.deleteProfile")?.isEnabled == false)
    #expect(page.has(string("Shaar needs at least one profile.")))
  }

  // MARK: Privacy

  /// From a private window there is no profile, and these settings used to be missing then.
  @Test func withoutAChosenProfileEveryPrivacySettingIsThere() async throws {
    let state = try SettingsFixture.fullState()
    let page = open(state, .privacy, height: 2400)
    defer { finish(page) }
    #expect(await settles(page) { page.names("https://calls.example") })
    for identifier in [
      "settings.historyKeepTime", "settings.offerToSaveCardsAndAddresses", "settings.scopeProfile",
      "settings.httpsOnlyMode", "settings.clearSiteData", "settings.clearCache",
      "settings.protectedVideo", "settings.protectedVideo.newSite",
    ] {
      #expect(page.element(identifier) != nil, "\(identifier) is missing")
    }
    for text in ["Private Windows", "macOS Permissions", "Site Permissions", "Cookies"] {
      #expect(page.has(string(text)), "\(text) is missing")
    }
    #expect(page.has(SettingsL10n.format("Only in %@", .string("Personal"))))
  }

  @Test func theHeaderChangesTheProfileOfAllItsSettings() throws {
    let state = try SettingsFixture.fullState()
    let work = state.profiles[1].id
    let page = open(state, .privacy, height: 2400)
    defer { finish(page) }
    page.press(try #require(page.element("settings.httpsOnlyMode")))
    #expect(!state.httpsOnlyModeEnabled(for: state.profiles[0].id))
    state.selectProfile(work)
    page.settle()
    #expect(page.has(SettingsL10n.format("Only in %@", .string("Work"))))
    #expect(page.element("settings.httpsOnlyMode")?.isOn == true)
    #expect(!page.has("video.example"), "A website of the other profile")
  }

  @Test func privateWindowsSayWhatTheyDoInPlainWords() {
    let page = open(Form { PrivateWindowsSettingsSection() }.formStyle(.grouped))
    defer { finish(page) }
    for (name, effect) in [
      ("Trackers", "Blocked automatically"), ("Insecure connections", "Always HTTPS"),
      ("Your local IP address", "Hidden from websites"), ("Extensions", "Off in private windows"),
    ] {
      #expect(page.has(string(name)) && page.has(string(effect)), "\(name)")
    }
    #expect(!page.texts.contains { $0.contains("Engine controlled") })
  }

  /// The names and states come from another catalog and are in the language of the app already.
  @Test func permissionsOfMacOSKeepTheirOwnWords() async {
    let states: [MacPermission: MacPermissionStatus] = [.camera: .allowed, .location: .denied]
    let page = open(
      Form {
        MacPermissionsSection(readStatus: { states[$0] ?? .notDetermined })
      }.formStyle(.grouped))
    defer { finish(page) }
    // SwiftUI can expose a status twice. Wait for each title and its status together.
    #expect(
      await settles(page) {
        let texts = page.texts
        return MacPermission.allCases.allSatisfy { permission in
          let status = states[permission] ?? .notDetermined
          return texts.contains([permission.title, status.label])
        }
      }, "Permission labels: \(page.texts)")
  }

  @Test func websitesWithPermissionsCanBeSearched() async throws {
    let state = try SettingsFixture.fullState()
    let model = ProfilePrivacyModel(
      profileID: state.profiles[0].id, backend: try #require(state.profileBackend))
    await model.load()
    let page = open(Form { ProfilePrivacySections(model: model) }.formStyle(.grouped))
    defer { finish(page) }
    let (calls, news) = ("https://calls.example", "https://news.example")
    #expect(page.names(calls) && page.names(news))
    page.type("news")
    #expect(!page.names(calls) && page.names(news))
    page.type(SitePermission.camera.title)
    #expect(page.names(calls) && !page.names(news))
    page.type("zebra")
    #expect(page.has(SettingsL10n.format("No websites match \"%@\".", .string("zebra"))))
  }

  // MARK: Developer

  @Test func theDeveloperPageShowsWhatWasHidden() throws {
    let state = try SettingsFixture.fullState()
    defaults.set("zed", forKey: InspectorSourceEditor.defaultsKey)
    let page = open(state, .developer)
    defer { finish(page) }
    #expect(page.element("settings.developer.editor")?.value as? String == "Zed")
    #expect(
      page.has(string("Shaar opens files from these folders in your editor without asking.")))
    #expect(page.has("http://localhost:3000"))
    let detectedHosts = try #require(page.element("settings.developer.detectedHosts"))
    page.press(detectedHosts) {
      page.has("localhost, *.localhost, *.test, 127.0.0.1, [::1]")
    }
    #expect(page.has("localhost, *.localhost, *.test, 127.0.0.1, [::1]"))
    #expect(page.has(DevelopmentPage.localNetworkPorts.map(String.init).joined(separator: ", ")))
    page.press(try #require(page.element("settings.developer.isOn"))) {
      !defaults.bool(forKey: DevelopmentModePreference.key)
    }
    #expect(!defaults.bool(forKey: DevelopmentModePreference.key))
  }

  @Test func simulationChangedPartsUsePlainLanguageNames() {
    let simulation = DeveloperSimulation(
      device: .phone, network: .slow3G, location: .london, language: .hebrew,
      colorScheme: .light, disableCache: true)
    let parts = simulation.changedParts
    #expect(parts.contains(InspectorToolsL10n.string("Device")))
    #expect(parts.contains(InspectorToolsL10n.string("Network")))
    #expect(parts.contains(InspectorToolsL10n.string("Cache disabled")))
    #expect(parts.contains(InspectorToolsL10n.string("Light appearance")))
    #expect(parts.contains(InspectorToolsL10n.string("Place")))
    #expect(parts.contains(InspectorToolsL10n.string("Language")))
    #expect(!parts.contains(InspectorToolsL10n.string("Viewport")))
  }

  @Test func unpackedExtensionsRememberFolderReloadManifestAndHideUnknownActions() async throws {
    let root = FileManager.default.temporaryDirectory.appending(
      path: "unpacked-\(UUID().uuidString)")
    let folder = root.appending(path: "acme-ext")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    func writeManifest(version: String) throws {
      let json = #"{"manifest_version":3,"name":"Acme Dev Helper","version":"\#(version)"}"#
      try Data(json.utf8).write(to: folder.appending(path: "manifest.json"))
    }
    try writeManifest(version: "0.4.2")

    let unpackedID = try #require(ExtensionUnpackedFolder.inspect(folder)).extensionID
    let legacyID = String(repeating: "c", count: 32)
    let storeID = String(repeating: "b", count: 32)
    let runtime = UnpackedExtensionTestRuntime(initial: [
      ManagedExtension(
        id: legacyID, name: "Legacy Unpacked", version: "0.1.0", description: "",
        enabled: true, mayDisable: true, permissions: [], hostPermissions: [], fromWebStore: false),
      ManagedExtension(
        id: storeID, name: "Web Store Helper", version: "1.0.0", description: "",
        enabled: true, mayDisable: true, permissions: [], hostPermissions: [], fromWebStore: true),
    ])
    let prefsFile = root.appending(path: "preferences.json")
    let preferences = BrowserPreferencesStore(fileURL: prefsFile)
    let profileID = UUID()
    let model = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: profileID)
    model.setDeveloperMode(true)
    await model.loadUnpacked(at: folder, tabID: nil)?.value

    #expect(
      preferences.unpackedExtensionFolder(for: unpackedID, profileID: profileID)?.path
        == folder.standardizedFileURL.path)

    var openedURLs: [URL] = []
    let page = open(
      Form {
        UnpackedExtensionSettings(
          model: model,
          load: {},
          revealFolder: { openedURLs.append($0) })
      }.formStyle(.grouped))
    defer { finish(page) }

    #expect(await settles(page) { page.has("Acme Dev Helper") && page.has("0.4.2") })
    #expect(page.has("Legacy Unpacked"))
    #expect(!page.has("Web Store Helper"))
    #expect(page.element("settings.extensions.unpacked.errors.\(unpackedID)") == nil)
    #expect(page.element("settings.extensions.unpacked.reload.\(legacyID)") == nil)
    #expect(page.element("settings.extensions.unpacked.open.\(legacyID)") == nil)
    #expect(page.element("settings.extensions.unpacked.remove.\(legacyID)") != nil)

    page.press(try #require(page.element("settings.extensions.unpacked.open.\(unpackedID)"))) {
      openedURLs == [folder.standardizedFileURL]
    }
    #expect(openedURLs == [folder.standardizedFileURL])

    try writeManifest(version: "0.5.0")
    page.press(try #require(page.element("settings.extensions.unpacked.reload.\(unpackedID)")))
    #expect(
      await settles(page) {
        model.extensions.first(where: { $0.id == unpackedID })?.version == "0.5.0"
          && page.has("0.5.0")
      })

    page.press(try #require(page.element("settings.extensions.unpacked.remove.\(unpackedID)")))
    #expect(runtime.uninstalledIDs.isEmpty, "Remove must ask for confirmation before uninstalling")

    model.setDeveloperMode(false)
    #expect(
      await settles(page) {
        page.element("settings.extensions.unpacked.reload.\(unpackedID)")?.isEnabled == false
      })
    #expect(page.element("settings.extensions.unpacked.open.\(unpackedID)")?.isEnabled == true)
    #expect(page.element("settings.extensions.unpacked.remove.\(unpackedID)")?.isEnabled == true)
  }

  @Test func unpackedExtensionsSurfaceRealErrorBadgeAndDecodeEngineErrors() async throws {
    let raw = Data(
      #"""
      {
        "id": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        "name": "Broken Dev Extension",
        "version": "1.2.0",
        "description": "",
        "enabled": true,
        "mayDisable": true,
        "permissions": [],
        "hostPermissions": [],
        "fromWebStore": false,
        "errors": [
          {
            "type": "manifest",
            "severity": "warning",
            "message": "Unrecognized manifest key 'foo'.",
            "source": "manifest.json",
            "occurrences": 1
          },
          {
            "type": "runtime",
            "severity": "error",
            "message": "Uncaught TypeError: Cannot read properties of undefined",
            "source": "background.js",
            "occurrences": 3
          }
        ]
      }
      """#.utf8)
    let decoded = try JSONDecoder().decode(ManagedExtension.self, from: raw)
    #expect(decoded.errors.count == 2)
    #expect(decoded.errors[0].type == .manifest)
    #expect(decoded.errors[0].severity == .warning)
    #expect(decoded.errors[1].type == .runtime)
    #expect(decoded.errors[1].severity == .error)
    #expect(decoded.errors[1].occurrences == 3)

    let runtime = UnpackedExtensionTestRuntime(initial: [decoded])
    let preferences = BrowserPreferencesStore()
    let profileID = UUID()
    let model = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: profileID)
    model.setDeveloperMode(true)
    model.refresh()

    let page = open(
      Form { UnpackedExtensionSettings(model: model, load: {}) }.formStyle(.grouped))
    defer { finish(page) }

    #expect(
      await settles(page) {
        page.element("settings.extensions.unpacked.errors.\(decoded.id)") != nil
      })
    let errorsButton = try #require(
      page.element("settings.extensions.unpacked.errors.\(decoded.id)"))
    #expect(errorsButton.text == SettingsL10n.plural("%d Errors", count: 2))
  }

  @Test func unpackedExtensionErrorsLocalizeNaturallyInEnglishAndHebrewAndRenderOffscreen() throws {
    #expect(
      BrowserLocalization.string("Manifest", table: "Settings", language: .english) == "Manifest")
    #expect(
      BrowserLocalization.string("Manifest", table: "Settings", language: .hebrew) == "מניפסט")
    #expect(
      BrowserLocalization.string("Runtime", table: "Settings", language: .english) == "Runtime")
    #expect(
      BrowserLocalization.string("Runtime", table: "Settings", language: .hebrew) == "זמן ריצה")
    #expect(
      BrowserLocalization.string("Internal", table: "Settings", language: .english) == "Internal")
    #expect(BrowserLocalization.string("Internal", table: "Settings", language: .hebrew) == "פנימי")
    #expect(
      BrowserLocalization.plural("%d Errors", count: 1, table: "Settings", language: .english)
        == "1 Error")
    #expect(
      BrowserLocalization.plural("%d Errors", count: 2, table: "Settings", language: .english)
        == "2 Errors")
    #expect(
      BrowserLocalization.plural("%d Errors", count: 1, table: "Settings", language: .hebrew)
        == "שגיאה אחת")
    #expect(
      BrowserLocalization.plural("%d Errors", count: 2, table: "Settings", language: .hebrew)
        == "שתי שגיאות")
    #expect(
      BrowserLocalization.plural("%d Errors", count: 5, table: "Settings", language: .hebrew)
        == "5 שגיאות")

    let errors = [
      ManagedExtensionError(
        type: .manifest, severity: .warning,
        message: "Unrecognized manifest key 'foo'.", source: "manifest.json", occurrences: 1),
      ManagedExtensionError(
        type: .runtime, severity: .error,
        message: "Uncaught TypeError: Cannot read properties of undefined",
        source: "background.js", occurrences: 3),
      ManagedExtensionError(
        type: .internal, severity: .error,
        message: "Service worker registration failed.", source: "worker.js", occurrences: 1),
    ]
    let item = ManagedExtension(
      id: String(repeating: "a", count: 32), name: "Acme Dev Helper", version: "1.2.0",
      description: "", enabled: true, mayDisable: true, permissions: [], hostPermissions: [],
      fromWebStore: false, errors: errors)
    let model = ExtensionManagerModel(profileID: UUID(), extensions: [item])
    model.setDeveloperMode(true)
    let lang = BrowserLanguage.currentLaunchLanguage
    let direction: LayoutDirection = lang.isRightToLeft ? .rightToLeft : .leftToRight
    let composite = VStack(alignment: .leading, spacing: 16) {
      Form {
        UnpackedExtensionSettings(model: model, load: {})
      }
      .formStyle(.grouped)
      .frame(height: 170)
      UnpackedExtensionErrorsPopover(name: item.name, errors: errors)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
          RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.15), lineWidth: 1)
        )
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }
    .frame(width: 560, height: 470, alignment: .top)
    .background(Color(nsColor: .windowBackgroundColor))
    .environment(\.layoutDirection, direction)

    let outDir = ProcessInfo.processInfo.environment["SHAAR_CAPTURE_4619_DIR"]
    let folder = outDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
    if let folder {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    for (suffix, appearance) in [
      ("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua),
    ] {
      let target =
        folder?.appending(path: "4619-\(lang.localeIdentifier)-\(suffix).png")
        ?? FileManager.default.temporaryDirectory.appending(
          path: "4619-\(lang.localeIdentifier)-\(suffix)-\(UUID().uuidString).png")
      defer { if folder == nil { try? FileManager.default.removeItem(at: target) } }
      let bitmap = try VisualCapture.renderOffscreen(
        composite, size: NSSize(width: 560, height: 470), appearance: appearance, to: target)
      #expect(bitmap.pixelsWide == 560)
      #expect(bitmap.pixelsHigh == 470)
    }
  }

  @Test func unpackedExtensionRowFitsOneLineOrWrapsCleanlyWithErrors() throws {
    let profileID = UUID()
    let idZero = String(repeating: "a", count: 32)
    let idThree = String(repeating: "b", count: 32)
    let idFifty = String(repeating: "c", count: 32)
    let prefsFile = FileManager.default.temporaryDirectory.appending(
      path: "pr4675-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: prefsFile) }
    let preferences = BrowserPreferencesStore(fileURL: prefsFile)
    preferences.setUnpackedExtensionFolder(
      "/Users/developer/Code/clean-ext", for: idZero, profileID: profileID)
    preferences.setUnpackedExtensionFolder(
      "/Users/developer/Shaar-e84-error-ext/error-probe-ext", for: idThree, profileID: profileID)
    preferences.setUnpackedExtensionFolder(
      "/Users/developer/Code/very-long-workspace-folder-name/many-errors-ext",
      for: idFifty, profileID: profileID)

    func makeErrors(_ count: Int) -> [ManagedExtensionError] {
      (0..<count).map { idx in
        ManagedExtensionError(
          type: idx == 0 ? .manifest : .runtime,
          severity: idx == 0 ? .warning : .error,
          message: "Error #\(idx + 1)", source: "background.js", occurrences: 1)
      }
    }

    let items = [
      ManagedExtension(
        id: idZero, name: "Clean Helper", version: "1.0.0", description: "",
        enabled: true, mayDisable: true, permissions: [], hostPermissions: [],
        fromWebStore: false, errors: []),
      ManagedExtension(
        id: idThree, name: "Error Probe Extension", version: "1.0.0", description: "",
        enabled: true, mayDisable: true, permissions: [], hostPermissions: [],
        fromWebStore: false, errors: makeErrors(3)),
      ManagedExtension(
        id: idFifty, name: "Many Errors Extension", version: "2.4.1", description: "",
        enabled: true, mayDisable: true, permissions: [], hostPermissions: [],
        fromWebStore: false, errors: makeErrors(50)),
    ]
    let model = ExtensionManagerModel(
      profileID: profileID, extensions: items, preferences: preferences)
    model.setDeveloperMode(true)

    let lang = BrowserLanguage.currentLaunchLanguage
    let direction: LayoutDirection = lang.isRightToLeft ? .rightToLeft : .leftToRight
    let view = Form {
      UnpackedExtensionSettings(model: model, load: {})
    }
    .formStyle(.grouped)
    .environment(\.layoutDirection, direction)
    .frame(width: 560, height: 360)

    let host = NSHostingView(rootView: view)
    host.frame = NSRect(x: 0, y: 0, width: 560, height: 360)
    host.layoutSubtreeIfNeeded()
    let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: rep)
    let png = try #require(rep.representation(using: .png, properties: [:]))
    #expect(png.count > 1000)
  }

  @Test func theRulesOnThePageAreTheRulesOfTheBrowser() throws {
    for host in ["localhost", "shop.localhost", "shop.test", "127.0.0.1", "[::1]"] {
      let url = try #require(URL(string: "http://\(host)/"))
      #expect(DevelopmentPage.detect(url: url).isDevelopmentPage, "\(host)")
    }
    for port in DevelopmentPage.localNetworkPorts {
      let url = try #require(URL(string: "http://192.168.1.20:\(port)/"))
      #expect(DevelopmentPage.detect(url: url).isDevelopmentPage, "\(port)")
    }
  }

  @Test func aSimulationCanBeResetWithoutItsPage() throws {
    let state = try SettingsFixture.fullState()
    let id = state.profiles[0].id
    let origin = "http://localhost:3000"
    let parts = state.preferences.developerSimulation(on: origin, for: id).changedParts
    #expect(parts.count == 3)
    #expect(DeveloperSimulation().changedParts.isEmpty)
    let page = open(state, .developer)
    defer { finish(page) }
    #expect(page.has(parts.joined(separator: " · ")))
    page.press(
      try #require(page.button(SettingsL10n.format("Reset simulations of %@", .string(origin))))
    ) { state.preferences.developerSimulations(for: id).isEmpty }
    #expect(state.preferences.developerSimulations(for: id).isEmpty)
    #expect(page.has(string("No website has any")))
  }

  @Test func projectFoldersCanBeAddedAndRemoved() throws {
    let home = FileManager.default.temporaryDirectory.appending(path: "home-\(UUID().uuidString)")
    let project = home.appending(path: "Code/shop")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let trusted = InspectorWorkspaceRoots(defaults: defaults, homeDirectory: home)
    var next: URL? = home
    let page = open(
      Form {
        Section { ProjectFolderRows(trusted: trusted, chooseFolder: { next }) }
      }.formStyle(.grouped))
    defer { finish(page) }
    #expect(page.has(string("No folders yet")))

    page.press(try #require(page.element("settings.developer.addFolder")))
    #expect(page.has(string("This folder is too broad. Choose the folder of the project itself.")))
    #expect(defaults.stringArray(forKey: InspectorWorkspaceRoots.defaultsKey) == nil)

    next = project
    page.press(try #require(page.element("settings.developer.addFolder")))
    let saved = try #require(defaults.stringArray(forKey: InspectorWorkspaceRoots.defaultsKey))
    #expect(saved == [project.resolvingSymlinksInPath().standardizedFileURL.path])
    #expect(!page.has(string("No folders yet")))

    page.press(try #require(page.button(SettingsL10n.format("Remove %@", .string(saved[0])))))
    #expect(defaults.stringArray(forKey: InspectorWorkspaceRoots.defaultsKey) == [])
    #expect(page.has(string("No folders yet")))
  }

  // MARK: Shortcuts

  @Test func shortcutsCanBeSearchedAndSortedByPurpose() throws {
    let page = open(SettingsShortcutsPane())
    defer { finish(page) }
    let newTab = "Command T"
    let inspector = "Option Command C"
    #expect(page.names(newTab) && page.names(inspector))
    page.type("zebra")
    #expect(page.has(SettingsL10n.format("No shortcuts match \"%@\".", .string("zebra"))))
    page.type("⌘T")
    #expect(page.names(newTab) && !page.names(inspector))
  }

  @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
  func theFirstTopicStandsWhereReadingStarts(direction: LayoutDirection) {
    let page = open(SettingsShortcutsPane().environment(\.layoutDirection, direction))
    defer { finish(page) }
    let topics = [string("All")] + ShortcutTopic.allCases.map(\.title)
    let places = topics.compactMap { topic in
      page.elements.first { $0.role == .radioButton && $0.text == topic }?.frame.midX
    }
    #expect(places.count == topics.count)
    #expect(places == places.sorted(by: direction == .leftToRight ? (<) : (>)))
  }

  @Test func everyMenuCommandHasATopicOrBelongsToTheApp() {
    let sorted = Dictionary(grouping: BrowserMenuCommand.allCases, by: ShortcutTopic.init)
    for topic in ShortcutTopic.allCases { #expect((sorted[topic]?.count ?? 0) > 3, "\(topic)") }
    #expect(sorted[nil]?.contains(.quit) == true)
    #expect(sorted[.developer]?.contains(.inspector) == true)
  }

  @Test func keysAreDrawnOneByOneAndSpokenByName() {
    func entry(_ key: String, _ modifiers: NSEvent.ModifierFlags) -> ShortcutCatalog.Entry {
      ShortcutCatalog.Entry(menu: "File", title: "Example", key: key, modifiers: modifiers)
    }
    let all = entry("n", [.function, .control, .option, .shift, .command])
    #expect(all.keycaps == ["fn", "⌃", "⌥", "⇧", "⌘", "N"])
    #expect(all.displayKeys == "fn-⌃⌥⇧⌘N")
    #expect(all.spokenKeys == "Function Control Option Shift Command N")
    let delete = entry("\u{8}", [.command, .shift])
    #expect(delete.displayKeys == "⇧⌘⌫" && delete.keycaps.count == 3)
    #expect(delete.spokenKeys == "Shift Command \(string("Delete"))")
    #expect(entry("Z", .command).keycaps == ["⇧", "⌘", "Z"])
    let none = entry("", [])
    #expect(none.keycaps.isEmpty && none.displayKeys == "—")
  }

  // MARK: About

  @Test func aboutNamesTheVersionAsAValueOfItsOwn() throws {
    let state = try SettingsFixture.fullState()
    let page = open(state, .about)
    defer { finish(page) }
    #expect(page.has(string("Version")) && page.has(string("Build")))
    #expect(page.has(SettingsDiagnostics(engineVersion: nil).version))
    #expect(page.element("settings.about.copyDiagnostics") != nil)
  }

  @Test func diagnosticsNameVersionsAndNobody() {
    let facts = SettingsDiagnostics(
      info: ["CFBundleShortVersionString": "0.3.7", "CFBundleVersion": "14"],
      engineVersion: "159.0.1",
      system: OperatingSystemVersion(majorVersion: 26, minorVersion: 1, patchVersion: 0))
    let lines = facts.report.split(separator: "\n").map(String.init)
    #expect(lines[0].contains("0.3.7 (14), \(DistributionChannel.current.rawValue)"))
    #expect(lines[1...2] == ["Chromium 159.0.1", "macOS 26.1.0"])
    #expect(!facts.report.contains(NSUserName()) && !facts.report.contains(NSHomeDirectory()))
    let without = SettingsDiagnostics(info: [:], engineVersion: nil)
    #expect(without.version == string("Unknown") && !without.report.contains("Chromium"))
  }
}

@MainActor
private final class UnpackedExtensionTestRuntime: ARCShaarRuntime {
  nonisolated(unsafe) var items: [ManagedExtension]
  nonisolated(unsafe) var uninstalledIDs: [String] = []

  init(initial: [ManagedExtension]) {
    self.items = initial
    super.init()
  }

  override func extensionsDirectory(forProfileID profileID: String) -> URL? { nil }

  override func submitExtensionManage(
    forProfileID profileID: String, tabID: String?, payload: [String: Any],
    completion: @escaping (String?, Int) -> Void
  ) {
    let action = payload["action"] as? String
    if action == "setDeveloperMode" {
      completion(#"{"schemaVersion":1,"updated":true}"#, 0)
      return
    }
    if action == "loadUnpacked", let path = payload["path"] as? String {
      let folder = URL(fileURLWithPath: path)
      let manifestURL = folder.appending(path: "manifest.json")
      guard let data = try? Data(contentsOf: manifestURL),
        let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let name = manifest["name"] as? String,
        let version = manifest["version"] as? String
      else {
        completion(nil, 1)
        return
      }
      let id = ExtensionUnpackedFolder.extensionID(for: folder, manifest: manifest)
      items.removeAll { $0.id == id }
      items.append(
        ManagedExtension(
          id: id, name: name, version: version, description: "",
          enabled: true, mayDisable: true, permissions: [], hostPermissions: [],
          fromWebStore: false))
      completion(#"{"schemaVersion":1,"updated":true}"#, 0)
      return
    }
    completion(nil, 1)
  }

  override func manageExtensions(
    forProfileID profileID: String, operation: ARCExtensionManagementOperation,
    extensionID: String?, enabled: Bool, completion: @escaping (String?) -> Void
  ) {
    if operation == .uninstall, let extensionID {
      uninstalledIDs.append(extensionID)
      items.removeAll { $0.id == extensionID }
    }
    let payload: [[String: Any]] = items.map { item in
      [
        "id": item.id, "name": item.name, "version": item.version,
        "description": item.description, "enabled": item.enabled,
        "mayDisable": item.mayDisable, "permissions": item.permissions,
        "hostPermissions": item.hostPermissions, "fromWebStore": item.fromWebStore,
        "errors": item.errors.map {
          [
            "type": $0.type.rawValue, "severity": $0.severity.rawValue,
            "message": $0.message, "source": $0.source, "occurrences": $0.occurrences,
          ]
        },
      ]
    }
    let data = try? JSONSerialization.data(withJSONObject: payload)
    completion(data.map { String(decoding: $0, as: UTF8.self) })
  }
}
