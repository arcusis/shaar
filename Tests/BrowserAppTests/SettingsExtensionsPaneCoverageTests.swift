// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import ShaarEngineABI
import SwiftUI
import XCTest

@testable import ArcusisBrowser

/// Offscreen coverage tests for Settings -> Extensions views and models.
/// Zero visible windows, zero focus stealing, no modal menus or confirmation sheets triggered.
@MainActor final class SettingsExtensionsPaneCoverageTests: XCTestCase {
  private static let usual = NSSize(width: 640, height: 640)

  func testPermissionsDisclosureTogglesVoiceOverValueAndResetsOnSelectionChange() async throws {
    let fixture = try await CoverageFixture.make(profiles: 2, extensions: 2, shared: 0)
    defer { fixture.cleanUp() }

    let view = UnseenPage(
      SettingsExtensionsPane(state: fixture.state)
        .background(Color(nsColor: .windowBackgroundColor)),
      size: Self.usual)
    defer { view.close() }

    let loaded = await CoverageFixture.wait(view) {
      view.element("settings.extensions.remove") != nil
    }
    XCTAssertTrue(loaded)

    let collapsed = SettingsL10n.string("Collapsed")
    let expanded = SettingsL10n.string("Expanded")

    let permissionsButton = try XCTUnwrap(
      view.elements.first { $0.role == .button && ($0.value as? String) == collapsed },
      "Expected Permissions disclosure button with Collapsed accessibilityValue")
    XCTAssertFalse(view.has("storage"))

    view.press(permissionsButton) { view.has("storage") }
    let didExpand = await CoverageFixture.wait(view) {
      view.has("storage") && view.has("<all_urls>")
    }
    XCTAssertTrue(didExpand)
    XCTAssertNotNil(
      view.elements.first { $0.role == .button && ($0.value as? String) == expanded })

    // Switching to another extension resets the Permissions disclosure back to collapsed.
    view.selectListRow("settings.extensions.row.\(CoverageExtensionEngine.id(1))")
    let didReset = await CoverageFixture.wait(view) {
      !view.has("storage")
        && view.elements.contains { $0.role == .button && ($0.value as? String) == collapsed }
    }
    XCTAssertTrue(didReset)
  }

  func testDetailsRendersAllPlaceStatesAndProblemRetryBannerAcrossThemesAndRTL() async throws {
    let profileIDs = (0..<6).map { _ in UUID() }
    let profileNames = profileIDs.enumerated().map { ($0.element, "Profile \($0.offset + 1)") }
    let settingsProfiles = profileNames.map { id, name in
      BrowserSettingsProfile(id: id, name: name, spaces: [])
    }

    let engine = CoverageExtensionEngine(
      profileIDs: profileIDs, extensions: 1, isOffInSecond: true, failDeveloperMode: true)
    let catalog = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: catalog) }
    try JSONSerialization.data(
      withJSONObject: ["schemaVersion": 2, "intents": [[String: Any]](), "pinned": [String]()]
    ).write(to: catalog)

    let adapter = ShaarExtensionsAdapter(shaar: CoverageExtensionsTransport(lists: engine.lists))
    let shared = SharedExtensionSettingsModel(
      home: try ShaarExtensionHome(fileURL: catalog, adapter: adapter), adapter: adapter,
      profiles: { Dictionary(uniqueKeysWithValues: profileNames) })
    await shared.reload()

    let preferences = BrowserPreferencesStore(
      fileURL: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"))
    var managers: [UUID: ExtensionManagerModel] = [:]
    for id in profileIDs {
      managers[id] = ExtensionManagerModel.shared(
        runtime: engine, preferences: preferences, profileID: id, globalExtensions: shared)
    }
    // Trigger a problem status on the first manager so ExtensionProblemRow renders.
    managers[profileIDs[0]]?.setDeveloperMode(true)

    let model = InstalledExtensionsModel(
      profiles: profileNames, manager: { managers[$0] }, shared: shared)
    await model.reload()
    XCTAssertNotNil(model.problem)

    let extensionID = CoverageExtensionEngine.id(0)
    let states: [ExtensionPlace.State] = [.on, .off, .installing, .notInstalled, .failed, .removed]
    let places = zip(profileNames, states).map { pair, state in
      ExtensionPlace(
        profileID: pair.0, profileName: pair.1, state: state, mayDisable: state.isInstalled)
    }
    let item = InstalledExtension(
      id: extensionID, name: "Example 1", version: "1.0", isInAllProfiles: true, places: places)

    for (appearance, direction) in [
      (NSAppearance.Name.aqua, LayoutDirection.leftToRight),
      (.darkAqua, .leftToRight),
      (.aqua, .rightToLeft),
    ] {
      let view = UnseenPage(
        InstalledExtensionDetails(
          model: model, item: item, profiles: settingsProfiles,
          activeProfileID: profileIDs[0], onlyProfileID: nil,
          pageOrigin: { _ in "https://example.com" }, selectedTabID: { _ in nil }
        )
        .environment(\.layoutDirection, direction)
        .background(Color(nsColor: .windowBackgroundColor)),
        size: Self.usual, appearance: appearance)
      defer { view.close() }

      XCTAssertTrue(view.has(SettingsL10n.string("Installing…")))
      XCTAssertTrue(view.has(SettingsL10n.string("Not installed")))
      XCTAssertTrue(view.has(SettingsL10n.string("Install failed")))
      XCTAssertTrue(view.has(SettingsL10n.string("Removed")))
      XCTAssertNotNil(view.element("settings.extensions.status"))
      let reloadButton = try XCTUnwrap(view.element("settings.extensions.reload"))

      let retryLabel = InstalledExtensionAccessibility.retryLabel(
        extensionName: "Example 1", profileName: "Profile 5")
      let retryControl = try XCTUnwrap(view.elements.first { $0.text == retryLabel })

      let addBackLabel = InstalledExtensionAccessibility.addBackLabel(
        extensionName: "Example 1", profileName: "Profile 6")
      let addBackControl = try XCTUnwrap(view.elements.first { $0.text == addBackLabel })

      // Trigger each non-modal control once on the first pass.
      if appearance == .aqua && direction == .leftToRight {
        view.press(retryControl) { true }
        view.press(addBackControl) { true }
        view.press(reloadButton) { true }
      }
    }
  }

  func testInstalledExtensionRowAndPlaceControlCoverAllStatesAndThemes() async throws {
    let profileIDs = (0..<6).map { _ in UUID() }
    let profileNames = profileIDs.enumerated().map { ($0.element, "Profile \($0.offset + 1)") }
    let engine = CoverageExtensionEngine(profileIDs: profileIDs, extensions: 1, isOffInSecond: true)
    let catalog = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: catalog) }
    try JSONSerialization.data(
      withJSONObject: ["schemaVersion": 2, "intents": [[String: Any]](), "pinned": [String]()]
    ).write(to: catalog)

    let adapter = ShaarExtensionsAdapter(shaar: CoverageExtensionsTransport(lists: engine.lists))
    let shared = SharedExtensionSettingsModel(
      home: try ShaarExtensionHome(fileURL: catalog, adapter: adapter), adapter: adapter,
      profiles: { Dictionary(uniqueKeysWithValues: profileNames) })
    await shared.reload()

    let preferences = BrowserPreferencesStore(
      fileURL: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"))
    var managers: [UUID: ExtensionManagerModel] = [:]
    for id in profileIDs {
      managers[id] = ExtensionManagerModel.shared(
        runtime: engine, preferences: preferences, profileID: id, globalExtensions: shared)
    }
    let model = InstalledExtensionsModel(
      profiles: profileNames, manager: { managers[$0] }, shared: shared)
    await model.reload()

    let states: [ExtensionPlace.State] = [.on, .off, .installing, .notInstalled, .failed, .removed]
    let places = zip(profileNames, states).map { pair, state in
      ExtensionPlace(
        profileID: pair.0, profileName: pair.1, state: state, mayDisable: state.isInstalled)
    }
    let item = InstalledExtension(
      id: CoverageExtensionEngine.id(0), name: "Example 1", version: "1.0",
      isInAllProfiles: true, places: places)

    var toggleCount = 0
    for (index, profileID) in profileIDs.enumerated() {
      let appearance: NSAppearance.Name = index.isMultiple(of: 2) ? .aqua : .darkAqua
      let direction: LayoutDirection = index == 5 ? .rightToLeft : .leftToRight
      let view = UnseenPage(
        InstalledExtensionRow(
          model: model, item: item, onlyProfileID: profileID, isOpen: index == 0,
          toggle: { toggleCount += 1 }
        )
        .environment(\.layoutDirection, direction)
        .padding(12)
        .background(Color(nsColor: .windowBackgroundColor)),
        size: NSSize(width: 480, height: 80), appearance: appearance)
      defer { view.close() }

      switch states[index] {
      case .on:
        let sw = try XCTUnwrap(
          view.elements.first {
            $0.text
              == InstalledExtensionAccessibility.switchLabel(
                extensionName: "Example 1", profileName: "Profile 1")
          })
        view.press(sw) { true }
      case .off:
        let sw = try XCTUnwrap(
          view.elements.first {
            $0.text
              == InstalledExtensionAccessibility.switchLabel(
                extensionName: "Example 1", profileName: "Profile 2")
          })
        view.press(sw) { true }
      case .installing:
        XCTAssertTrue(view.has(SettingsL10n.string("Installing…")))
      case .notInstalled:
        XCTAssertTrue(view.has(SettingsL10n.string("Not installed")))
      case .failed:
        let retryLabel = InstalledExtensionAccessibility.retryLabel(
          extensionName: "Example 1", profileName: "Profile 5")
        let retry = try XCTUnwrap(view.elements.first { $0.text == retryLabel })
        view.press(retry) { true }
      case .removed:
        let addBackLabel = InstalledExtensionAccessibility.addBackLabel(
          extensionName: "Example 1", profileName: "Profile 6")
        let addBack = try XCTUnwrap(view.elements.first { $0.text == addBackLabel })
        view.press(addBack) { true }
      }
    }
    XCTAssertEqual(toggleCount, 0)

    // Verify accessibility labels in both English and Hebrew.
    for language in [BrowserLanguage.english, .hebrew] {
      XCTAssertTrue(
        InstalledExtensionAccessibility.switchLabel(
          extensionName: "Ext", profileName: "Work", language: language
        ).contains("Ext"))
      XCTAssertTrue(
        InstalledExtensionAccessibility.retryLabel(
          extensionName: "Ext", profileName: "Work", language: language
        ).contains("Work"))
      XCTAssertTrue(
        InstalledExtensionAccessibility.addBackLabel(
          extensionName: "Ext", profileName: "Work", language: language
        ).contains("Ext"))
    }
  }

  func testPaneShowsUnavailableStateWithRetryButtonWhenProblemExists() async throws {
    let fixture = try await CoverageFixture.make(
      profiles: 1, extensions: 0, shared: 0, failDeveloperMode: true)
    defer { fixture.cleanUp() }

    let view = UnseenPage(
      SettingsExtensionsPane(state: fixture.state)
        .background(Color(nsColor: .windowBackgroundColor)),
      size: Self.usual)
    defer { view.close() }

    let loadedEmpty = await CoverageFixture.wait(view) {
      view.has(SettingsL10n.string("No Extensions"))
    }
    XCTAssertTrue(loadedEmpty)

    // Trigger an error status on the manager after initial load so model.problem becomes non-nil.
    let profileID = fixture.engine.profileIDs[0]
    fixture.state.extensionManager(for: profileID)?.setDeveloperMode(true)

    let showedProblem = await CoverageFixture.wait(view) {
      view.element("settings.extensions.reload") != nil
    }
    XCTAssertTrue(showedProblem)
    XCTAssertTrue(view.has(SettingsL10n.string("Extensions unavailable")))

    let retry = try XCTUnwrap(view.element("settings.extensions.reload"))
    view.press(retry) { true }
  }

  func testUseInAllProfilesAndModelOperations() async throws {
    let fixture = try await CoverageFixture.make(profiles: 2, extensions: 1, shared: 0)
    defer { fixture.cleanUp() }

    let view = UnseenPage(
      SettingsExtensionsPane(state: fixture.state)
        .background(Color(nsColor: .windowBackgroundColor)),
      size: Self.usual)
    defer { view.close() }

    let loaded = await CoverageFixture.wait(view) {
      view.element("settings.extensions.useInAll") != nil
    }
    XCTAssertTrue(loaded)

    let useInAll = try XCTUnwrap(view.element("settings.extensions.useInAll"))
    view.press(useInAll) { true }

    let model = try XCTUnwrap(fixture.state.installedExtensions)
    let item = try XCTUnwrap(model.extensions.first)
    await model.syncAllProfiles()
    await model.installAgain(in: fixture.engine.profileIDs[0])
    let demoteTask = model.useInSomeProfiles(item, from: fixture.engine.profileIDs[0])
    await demoteTask?.value
  }

  func testSiteAccessMenuAppliesHostSummaryAndRendering() async throws {
    let profileID = UUID()
    let engine = CoverageExtensionEngine(profileIDs: [profileID], extensions: 1)
    let preferences = BrowserPreferencesStore(
      fileURL: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"))
    let manager = ExtensionManagerModel.shared(
      runtime: engine, preferences: preferences, profileID: profileID)

    XCTAssertNil(ExtensionSiteAccessMenu.hostSummary([]))
    XCTAssertEqual(ExtensionSiteAccessMenu.hostSummary(["<all_urls>"]), .allWebsites)
    XCTAssertEqual(ExtensionSiteAccessMenu.hostSummary(["*://*/*"]), .allWebsites)
    XCTAssertEqual(
      ExtensionSiteAccessMenu.hostSummary(["http://*/*", "https://*/*"]), .allWebsites)
    XCTAssertEqual(
      ExtensionSiteAccessMenu.hostSummary(["https://a.com/*"]), .patterns("https://a.com/*"))
    XCTAssertEqual(
      ExtensionSiteAccessMenu.hostSummary([
        "https://a.com/*", "https://b.com/*", "https://c.com/*",
      ]),
      .patterns("https://a.com/*, https://b.com/* +1"))

    let recognized = ManagedExtension(
      id: CoverageExtensionEngine.id(0), name: "Ext", version: "1.0", description: "",
      enabled: true, mayDisable: true, permissions: [], hostPermissions: [],
      siteAccess: ExtensionSiteAccess.onClick.rawValue, fromWebStore: true)
    let patterned = ManagedExtension(
      id: CoverageExtensionEngine.id(0), name: "Ext", version: "1.0", description: "",
      enabled: true, mayDisable: true, permissions: [],
      hostPermissions: ["https://a.com/*", "https://b.com/*", "https://c.com/*"],
      siteAccess: nil, fromWebStore: true)
    let automatic = ManagedExtension(
      id: CoverageExtensionEngine.id(0), name: "Ext", version: "1.0", description: "",
      enabled: true, mayDisable: true, permissions: [], hostPermissions: [],
      siteAccess: nil, fromWebStore: true)

    XCTAssertTrue(ExtensionSiteAccessMenu.applies(to: recognized))
    XCTAssertTrue(ExtensionSiteAccessMenu.applies(to: patterned))
    XCTAssertFalse(ExtensionSiteAccessMenu.applies(to: automatic))

    for ext in [recognized, patterned, automatic] {
      let view = UnseenPage(
        ExtensionSiteAccessMenu(
          model: manager, item: ext, pageOrigin: { "https://example.com" },
          selectedTabID: { nil }
        )
        .padding(8),
        size: NSSize(width: 220, height: 48))
      defer { view.close() }
      XCTAssertNotNil(view.element("settings.extensions.siteAccess"))
    }
  }

  func testStartupDeveloperModeUnsupportedAndImmediateRetryWhenProfileAlreadyLoaded() async {
    // 1. Unsupported engine restores stored developerMode to false and reports needsNewerEngine.
    let runtimeA = DelayedDeveloperModeRuntime()
    let profileA = UUID()
    let prefsA = BrowserPreferencesStore(
      fileURL: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"))
    prefsA.setExtensionDeveloperMode(true, for: profileA)

    let modelA = ExtensionManagerModel.shared(
      runtime: runtimeA, preferences: prefsA, profileID: profileA)
    XCTAssertEqual(runtimeA.manageReplies.count, 1)
    runtimeA.completeManage(0, json: nil, code: 15)
    XCTAssertFalse(modelA.developerMode)
    XCTAssertFalse(prefsA.extensionDeveloperMode(for: profileA))
    XCTAssertEqual(modelA.status, ExtensionInstallNotice.needsNewerEngine)

    // 2. When profile list completes BEFORE startup check fails, it retries immediately.
    let runtimeB = DelayedDeveloperModeRuntime()
    let profileB = UUID()
    let prefsB = BrowserPreferencesStore(
      fileURL: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"))
    prefsB.setExtensionDeveloperMode(true, for: profileB)

    let modelB = ExtensionManagerModel.shared(
      runtime: runtimeB, preferences: prefsB, profileID: profileB)
    XCTAssertEqual(runtimeB.listReplies.count, 1)
    XCTAssertEqual(runtimeB.manageReplies.count, 1)

    // Complete list first so hasLoadedProfile becomes true.
    runtimeB.completeList(0, json: "[]")
    for _ in 0..<10 { await Task.yield() }
    // Now fail the initial startup developer mode check -> should trigger immediate retry.
    runtimeB.completeManage(0, json: nil, code: 0)
    for _ in 0..<10 where runtimeB.manageReplies.count < 2 { await Task.yield() }
    XCTAssertEqual(runtimeB.manageReplies.count, 2)
    XCTAssertTrue(modelB.developerMode)
    XCTAssertTrue(prefsB.extensionDeveloperMode(for: profileB))

    // Succeed on the immediate retry.
    runtimeB.completeManage(1, json: #"{"schemaVersion":1,"updated":true}"#, code: 0)
    XCTAssertTrue(modelB.developerMode)
    XCTAssertNil(modelB.status)
  }
}

@MainActor private final class CoverageFixture {
  let engine: CoverageExtensionEngine
  let state: BrowserSettingsState
  let catalog: URL

  init(engine: CoverageExtensionEngine, state: BrowserSettingsState, catalog: URL) {
    self.engine = engine
    self.state = state
    self.catalog = catalog
  }

  func cleanUp() { try? FileManager.default.removeItem(at: catalog) }

  static func make(
    profiles count: Int, extensions: Int, shared: Int, failDeveloperMode: Bool = false
  ) async throws -> CoverageFixture {
    let profileIDs = (0..<count).map { _ in UUID() }
    let engine = CoverageExtensionEngine(
      profileIDs: profileIDs, extensions: extensions, failDeveloperMode: failDeveloperMode)
    let catalog = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    let intents = (0..<shared).map {
      ["id": CoverageExtensionEngine.id($0), "approvedVersion": "1.0"]
    }
    try JSONSerialization.data(
      withJSONObject: ["schemaVersion": 2, "intents": intents, "pinned": [String]()]
    ).write(to: catalog)
    let adapter = ShaarExtensionsAdapter(shaar: CoverageExtensionsTransport(lists: engine.lists))
    let names = Dictionary(
      uniqueKeysWithValues: profileIDs.enumerated().map { ($1, "Profile \($0 + 1)") })
    let model = SharedExtensionSettingsModel(
      home: try ShaarExtensionHome(fileURL: catalog, adapter: adapter), adapter: adapter,
      profiles: { names })
    await model.reload()
    let state = BrowserSettingsState(
      workspace: try SettingsFixture.workspace(
        profiles: profileIDs.map { BrowserProfile(id: $0, name: names[$0] ?? "") }),
      preferences: BrowserPreferencesStore(), runtime: engine, sharedExtensions: model)
    return CoverageFixture(engine: engine, state: state, catalog: catalog)
  }

  static func wait(_ view: UnseenPage, _ condition: () -> Bool) async -> Bool {
    for _ in 0..<40 {
      if condition() { return true }
      await Task.yield()
      view.settle()
    }
    return condition()
  }
}

private final class CoverageExtensionEngine: ARCShaarRuntime {
  let profileIDs: [UUID]
  private let count: Int
  private let failDeveloperMode: Bool
  private var off: Set<String> = []

  init(
    profileIDs: [UUID], extensions: Int, isOffInSecond: Bool = false,
    failDeveloperMode: Bool = false
  ) {
    self.profileIDs = profileIDs
    self.count = extensions
    self.failDeveloperMode = failDeveloperMode
    if isOffInSecond, profileIDs.count > 1 {
      off = [profileIDs[1].uuidString + Self.id(0)]
    }
    super.init()
  }

  static func id(_ index: Int) -> String {
    let letters = Array("abcdefghijklmnop")
    return String(repeating: "a", count: 30) + [letters[index / 16], letters[index % 16]]
  }

  var lists: [UUID: Data] {
    Dictionary(
      uniqueKeysWithValues: profileIDs.map { profile in
        let reply: [String: Any] = ["schemaVersion": 1, "extensions": list(profile.uuidString)]
        return (profile, (try? JSONSerialization.data(withJSONObject: reply)) ?? Data())
      })
  }

  private func list(_ profileID: String) -> [[String: Any]] {
    (0..<count).map { index in
      let id = Self.id(index)
      return [
        "id": id, "name": "Example \(index + 1)", "version": "1.0", "description": "",
        "enabled": !off.contains(profileID + id), "mayDisable": true, "incognitoEnabled": false,
        "source": 4, "fromWebStore": true, "permissions": ["storage"],
        "hostPermissions": ["<all_urls>"],
      ]
    }
  }

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    completion(nil)
  }
  override func extensionsDirectory(forProfileID profileID: String) -> URL? { nil }
  override func downloadsDirectory(forProfileID profileID: String) -> URL? { nil }
  override func manageExtensions(
    forProfileID profileID: String, operation: ARCExtensionManagementOperation,
    extensionID: String?, enabled: Bool, completion: @escaping (String?) -> Void
  ) {
    if operation == .setEnabled, let extensionID {
      if enabled {
        off.remove(profileID + extensionID)
      } else {
        off.insert(profileID + extensionID)
      }
    }
    let data = try? JSONSerialization.data(withJSONObject: list(profileID))
    completion(data.map { String(decoding: $0, as: UTF8.self) })
  }

  override func submitExtensionManage(
    forProfileID profileID: String, tabID: String?, payload: [String: Any],
    completion: @escaping (String?, Int) -> Void
  ) {
    if failDeveloperMode {
      completion(nil, 0)
    } else {
      completion(#"{"schemaVersion":1,"updated":true}"#, 0)
    }
  }
}

private struct CoverageExtensionsTransport: ShaarExtensionsTransport {
  let lists: [UUID: Data]

  func submitExtensions(
    profileID: UUID, operation: ShaarExtensionsOperation, arguments: Data
  ) async throws -> Data {
    guard operation == .list, let list = lists[profileID] else {
      return Data(#"{"schemaVersion":1,"updated":true}"#.utf8)
    }
    return list
  }
}

@MainActor
private final class DelayedDeveloperModeRuntime: ARCShaarRuntime {
  nonisolated(unsafe) var manageReplies: [(String?, Int) -> Void] = []
  nonisolated(unsafe) var listReplies: [(String?) -> Void] = []

  override func manageExtensions(
    forProfileID profileID: String, operation: ARCExtensionManagementOperation,
    extensionID: String?, enabled: Bool, completion: @escaping (String?) -> Void
  ) {
    if operation == .list {
      listReplies.append(completion)
    } else {
      completion("[]")
    }
  }

  override func submitExtensionManage(
    forProfileID profileID: String, tabID: String?, payload: [String: Any],
    completion: @escaping (String?, Int) -> Void
  ) {
    manageReplies.append(completion)
  }

  func completeManage(_ index: Int, json: String?, code: Int) {
    manageReplies[index](json, code)
  }

  func completeList(_ index: Int, json: String?) {
    listReplies[index](json)
  }
}
