// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import ShaarEngineABI
import SwiftUI
import XCTest

@testable import ArcusisBrowser

/// The panel of the Extensions button with a store and an engine behind it: which entries the menu
/// of an extension has and what each of them does. No window is on a screen and no menu is shown.
/// "Remove…" is only read here, because macOS would show its question.
@MainActor final class ExtensionManagerPanelTests: XCTestCase {
  // MARK: - Which entries the menu has

  func testTheMenuWithOneProfile() async throws {
    let panel = try await Panel(
      profiles: ["Personal"],
      copies: [Copy(1), Copy(2, isPinned: true), Copy(3, isOn: false), Copy(4, mayDisable: false)])
    defer { panel.close() }

    XCTAssertEqual(
      panel.menu(1),
      Self.texts("Pin to toolbar", "-", "Turn Off", "-", "Details…", "Remove…"))
    XCTAssertEqual(
      panel.menu(2),
      Self.texts("Unpin from toolbar", "-", "Turn Off", "-", "Details…", "Remove…"))
    XCTAssertEqual(panel.menu(3), Self.texts("Turn On", "-", "Details…", "Remove…"))
    XCTAssertEqual(panel.menu(4), Self.texts("Pin to toolbar", "-", "Details…"))
  }

  func testTheMenuWithSeveralProfilesNamesTheProfile() async throws {
    let panel = try await Panel(
      profiles: ["Personal", "Work"],
      copies: [
        Copy(1), Copy(2, isOn: false), Copy(3, isShared: true),
        Copy(4, isOn: false, isShared: true), Copy(5, mayDisable: false, isShared: true),
      ])
    defer { panel.close() }
    let turnOff = PanelsL10n.format("Turn Off in %@", .string("Personal"))
    let turnOn = PanelsL10n.format("Turn On in %@", .string("Personal"))
    let pin = Self.texts("Pin to toolbar", "-")
    let everywhere = Self.texts("Turn Off in All Profiles")
    let end = Self.texts("-", "Details…", "Remove…")

    XCTAssertEqual(panel.menu(1), pin + [turnOff] + end)
    XCTAssertEqual(panel.menu(2), [turnOn] + end)
    XCTAssertEqual(panel.menu(3), pin + [turnOff] + everywhere + end)
    XCTAssertEqual(panel.menu(4), [turnOn] + everywhere + end)
    XCTAssertEqual(panel.menu(5), pin + Self.texts("Details…"))
  }

  // MARK: - What the entries do

  func testPinningAndUnpinningInOneProfile() async throws {
    let panel = try await Panel(profiles: ["Personal", "Work"], copies: [Copy(1)])
    defer { panel.close() }
    let pins = { panel.engine.profileIDs.map(panel.store.preferences.pinnedExtensionIDs(for:)) }

    XCTAssertTrue(panel.choose("Pin to toolbar", 1))
    XCTAssertEqual(pins(), [[Copy.id(1)], []])
    XCTAssertTrue(panel.choose("Unpin from toolbar", 1))
    XCTAssertEqual(pins(), [[], []])
  }

  func testPinningASharedExtensionPinsItInEveryProfile() async throws {
    let panel = try await Panel(
      profiles: ["Personal", "Work"], copies: [Copy(1, isShared: true)])
    defer { panel.close() }

    XCTAssertTrue(panel.choose("Pin to toolbar", 1))
    XCTAssertEqual(panel.shared.pinnedIDs, [Copy.id(1)])
    XCTAssertTrue(panel.choose("Unpin from toolbar", 1))
    XCTAssertEqual(panel.shared.pinnedIDs, [])
    await panel.shared.flushPins()
  }

  func testTurningAnExtensionOffAndOnAgain() async throws {
    let panel = try await Panel(profiles: ["Personal"], copies: [Copy(1), Copy(2)])
    defer { panel.close() }

    XCTAssertTrue(panel.choose("Turn Off", 1))
    let isOff = await panel.settles { panel.saysOff(1) }
    XCTAssertTrue(isOff)
    XCTAssertEqual(panel.engine.isOn(1), [false])
    XCTAssertEqual(panel.engine.isOn(2), [true])
    XCTAssertFalse(panel.saysOff(2))

    XCTAssertTrue(panel.choose("Turn On", 1))
    let isOn = await panel.settles { !panel.saysOff(1) }
    XCTAssertTrue(isOn)
    XCTAssertEqual(panel.engine.isOn(1), [true])
  }

  func testTurningASharedExtensionOffHereOrEverywhere() async throws {
    let panel = try await Panel(
      profiles: ["Personal", "Work", "Family"], copies: [Copy(1, isShared: true)])
    defer { panel.close() }

    XCTAssertTrue(
      panel.choose(title: PanelsL10n.format("Turn Off in %@", .string("Personal")), 1))
    let isOffHere = await panel.settles { panel.saysOff(1) }
    XCTAssertTrue(isOffHere)
    XCTAssertEqual(panel.engine.isOn(1), [false, true, true])

    XCTAssertTrue(panel.choose("Turn Off in All Profiles", 1))
    let isOffEverywhere = await panel.settles { panel.engine.isOn(1) == [false, false, false] }
    XCTAssertTrue(isOffEverywhere)
    XCTAssertTrue(panel.shared.isGlobal(Copy.id(1)))
  }

  func testDetailsOpenAndGoBack() async throws {
    let panel = try await Panel(profiles: ["Personal"], copies: [Copy(1), Copy(2)])
    defer { panel.close() }
    let version = SettingsL10n.format("Version %@", .string("1.0"))
    XCTAssertFalse(panel.view.has(version))

    XCTAssertTrue(panel.choose("Details…", 2))
    XCTAssertTrue(panel.view.has(version))
    XCTAssertTrue(panel.view.has("Example 2"))
    XCTAssertNil(panel.view.button("Example 1"))

    panel.view.press(
      try XCTUnwrap(panel.view.button(SettingsL10n.string("Extensions")))
    ) { panel.view.button("Example 1") != nil }
    XCTAssertNotNil(panel.view.button("Example 1"))
    XCTAssertFalse(panel.view.has(version))
  }

  // MARK: - The rest of the panel

  func testAClickRunsTheExtensionOnThePageAndClosesThePanel() async throws {
    let panel = try await Panel(profiles: ["Personal"], copies: [Copy(1), Copy(2)])
    defer { panel.close() }
    let page = try XCTUnwrap(panel.store.session.selectedPage?.tab.id)
    panel.browser.showExtensionList()

    panel.view.press(try XCTUnwrap(panel.view.button("Example 2"))) { !panel.engine.runs.isEmpty }
    XCTAssertEqual(panel.engine.runs, ["\(Copy.id(2)) \(page.uuidString)"])
    XCTAssertNil(panel.browser.extensionPanel)
  }

  func testPinnedExtensionsWithoutRoomHaveTheirOwnTitle() async throws {
    let panel = try await Panel(
      profiles: ["Personal"], copies: [Copy(1), Copy(2, isPinned: true)], withoutRoom: [2])
    defer { panel.close() }

    let names = panel.view.elements.filter { $0.role == .button }.map(\.text)
      .filter { $0.hasPrefix("Example") }
    XCTAssertEqual(names, ["Example 2", "Example 1"])
    let title = PanelsL10n.string("Pinned, no room in the toolbar")
    XCTAssertTrue(panel.view.elements.contains { $0.text.contains(title) })
  }

  func testAddExtensionsOpensTheStoreAndClosesThePanel() async throws {
    let panel = try await Panel(profiles: ["Personal"], copies: [Copy(1)])
    defer { panel.close() }
    panel.browser.showExtensionList()
    XCTAssertNotNil(panel.browser.extensionPanel)

    try panel.press("Add Extensions…") { panel.browser.extensionPanel == nil }
    XCTAssertNil(panel.browser.extensionPanel)
    XCTAssertEqual(
      panel.store.session.selectedPage?.tab.url, BrowserExtension.storeCatalogURL)
  }

  func testManageOpensTheSettingsAndClosesThePanel() async throws {
    let panel = try await Panel(profiles: ["Personal"], copies: [Copy(1)])
    defer { panel.close() }
    var opened = 0
    panel.store.onShowExtensionSettings = { opened += 1 }
    panel.browser.showExtensionList()

    try panel.press("Manage…") { opened > 0 }
    XCTAssertEqual(opened, 1)
    XCTAssertNil(panel.browser.extensionPanel)
  }

  // MARK: - A profile that does not turn it off

  /// Whichever profile refuses, the others are off and the panel says that something is left.
  func testThePanelSaysWhenOneProfileKeepsTheExtensionOn() async throws {
    let panel = try await Panel(
      profiles: ["Personal", "Work", "Family"], copies: [Copy(1, isShared: true)])
    defer { panel.close() }
    let problem = SettingsL10n.string("Could not update the extension. Try again.")

    for refusing in panel.engine.profileIDs {
      panel.engine.turnAllOn()
      panel.engine.refusing = refusing
      await panel.shared.turnOffEverywhere(extensionID: Copy.id(1))
      XCTAssertEqual(panel.engine.isOn(1), panel.engine.profileIDs.map { $0 == refusing })
      XCTAssertEqual(panel.shared.error, problem)
    }
    let isShown = await panel.settles { panel.view.has(problem) }
    XCTAssertTrue(isShown)

    panel.engine.refusing = nil
    await panel.shared.turnOffEverywhere(extensionID: Copy.id(1))
    let isGone = await panel.settles { !panel.view.has(problem) }
    XCTAssertTrue(isGone)
    XCTAssertEqual(panel.engine.isOn(1), [false, false, false])
  }

  private static func texts(_ keys: String...) -> [String] {
    keys.map { $0 == "-" ? $0 : PanelsL10n.string($0) }
  }
}

/// An extension that every profile has. `isOn` and `isPinned` are about the first profile.
private struct Copy {
  let number: Int
  let isOn: Bool
  let isPinned: Bool
  let mayDisable: Bool
  let isShared: Bool

  init(
    _ number: Int, isOn: Bool = true, isPinned: Bool = false, mayDisable: Bool = true,
    isShared: Bool = false
  ) {
    self.number = number
    self.isOn = isOn
    self.isPinned = isPinned
    self.mayDisable = mayDisable
    self.isShared = isShared
  }

  var id: String { Self.id(number) }

  static func id(_ number: Int) -> String {
    String(repeating: "a", count: 31) + [Array("abcdefghijklmnop")[number]]
  }
}

/// The panel in front of the first profile.
@MainActor private final class Panel {
  let engine: Engine
  let store: BrowserStore
  let shared: SharedExtensionSettingsModel
  let browser: BrowserEngine
  let view: UnseenPage
  private let catalog = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")

  init(profiles names: [String], copies: [Copy], withoutRoom: Set<Int> = []) async throws {
    let profiles = names.map { BrowserProfile(name: $0) }
    let spaces = profiles.map {
      BrowserSpace(profileID: $0.id, name: $0.name, symbol: "house", tint: .lavender)
    }
    var session = try BrowserSession(
      profiles: profiles, spaces: spaces, selectedSpaceID: spaces[0].id)
    _ = session.open(try XCTUnwrap(URL(string: "https://mail.example")))
    store = BrowserStore(session: session)
    for copy in copies where copy.isPinned {
      store.preferences.setExtension(copy.id, pinned: true, for: profiles[0].id)
    }

    engine = Engine(profileIDs: profiles.map(\.id), copies: copies)
    let intents = copies.filter(\.isShared).map { ["id": $0.id, "approvedVersion": "1.0"] }
    try JSONSerialization.data(
      withJSONObject: ["schemaVersion": 2, "intents": intents, "pinned": [String]()]
    ).write(to: catalog)
    let adapter = ShaarExtensionsAdapter(shaar: EngineTransport(engine: engine))
    let profileNames = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0.name) })
    shared = SharedExtensionSettingsModel(
      home: try ShaarExtensionHome(fileURL: catalog, adapter: adapter), adapter: adapter,
      profiles: { profileNames })
    await shared.reload()
    store.sharedExtensions = shared

    browser = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: engine), windowID: "window", store: store)
    view = UnseenPage(
      ExtensionManagerPanel(
        engine: browser, store: store, withoutRoom: Set(withoutRoom.map(Copy.id))
      )
      .frame(maxHeight: .infinity, alignment: .top)
      .background(Color(nsColor: .windowBackgroundColor)),
      size: NSSize(width: 320, height: 560))
    let isShown = await settles { copies.allSatisfy { tile($0.number) != nil } }
    XCTAssertTrue(isShown)
  }

  func close() {
    view.close()
    browser.suspensionTask?.cancel()
    browser.memoryPressureSource?.cancel()
    try? FileManager.default.removeItem(at: catalog)
  }

  func menu(_ number: Int) -> [String] { tile(number).map(view.menuTitles(of:)) ?? [] }

  func choose(_ key: String, _ number: Int) -> Bool {
    choose(title: PanelsL10n.string(key), number)
  }

  func choose(title: String, _ number: Int) -> Bool {
    tile(number).map { view.choose(title, fromMenuOf: $0) } ?? false
  }

  func press(_ key: String, until isDone: () -> Bool) throws {
    view.press(try XCTUnwrap(view.button(PanelsL10n.string(key))), until: isDone)
  }

  /// Whether a screen reader says that the extension is off.
  func saysOff(_ number: Int) -> Bool {
    tile(number)?.value as? String == PanelsL10n.string("Off")
  }

  /// The answers of the engine arrive between the steps of a test, not while it waits in one.
  func settles(_ condition: () -> Bool) async -> Bool {
    await eventually {
      if condition() { return true }
      view.settle()
      return condition()
    }
  }

  private func tile(_ number: Int) -> UnseenPage.Element? { view.button("Example \(number)") }
}

/// Holds the extensions of every profile, as the engine does.
private final class Engine: ARCChromiumRuntime {
  let profileIDs: [UUID]
  /// The profile that answers a change with a failure.
  var refusing: UUID?
  private(set) var runs: [String] = []
  private let copies: [Copy]
  private var off: Set<String>

  init(profileIDs: [UUID], copies: [Copy]) {
    self.profileIDs = profileIDs
    self.copies = copies
    off = Set(copies.filter { !$0.isOn }.map { profileIDs[0].uuidString + $0.id })
    super.init()
  }

  /// Whether the extension is on, for each profile.
  func isOn(_ number: Int) -> [Bool] {
    profileIDs.map { !off.contains($0.uuidString + Copy.id(number)) }
  }

  func turnAllOn() { off = [] }

  func setEnabled(_ enabled: Bool, _ extensionID: String, in profileID: String) {
    if enabled {
      off.remove(profileID + extensionID)
    } else {
      off.insert(profileID + extensionID)
    }
  }

  func list(_ profileID: String) -> [[String: Any]] {
    copies.map { copy in
      [
        "id": copy.id, "name": "Example \(copy.number)", "version": "1.0", "description": "",
        "enabled": !off.contains(profileID + copy.id), "mayDisable": copy.mayDisable,
        "incognitoEnabled": false, "source": 4, "fromWebStore": true, "permissions": ["storage"],
        "hostPermissions": [String](),
      ]
    }
  }

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {}
  override func extensions(forProfileID profileID: String) -> [[String: Any]] { [] }
  override func extensionActionTitle(forID extensionID: String, tabID: String) -> String? { nil }
  override func extensionsDirectory(forProfileID profileID: String) -> URL? { nil }
  override func executeExtensionID(_ extensionID: String, tabID: String) throws {
    runs.append("\(extensionID) \(tabID)")
  }
  override func manageExtensions(
    forProfileID profileID: String, operation: ARCExtensionManagementOperation,
    extensionID: String?, enabled: Bool, completion: @escaping (String?) -> Void
  ) {
    if operation == .setEnabled, let extensionID {
      setEnabled(enabled, extensionID, in: profileID)
    }
    let data = try? JSONSerialization.data(withJSONObject: list(profileID))
    completion(data.map { String(decoding: $0, as: UTF8.self) })
  }
}

/// The way of the shared extensions to the same engine.
@MainActor private final class EngineTransport: ShaarExtensionsTransport {
  private let engine: Engine

  init(engine: Engine) { self.engine = engine }

  func submitExtensions(
    profileID: UUID, operation: ShaarExtensionsOperation, arguments: Data
  ) async throws -> Data {
    switch operation {
    case .list:
      return try JSONSerialization.data(
        withJSONObject: ["schemaVersion": 1, "extensions": engine.list(profileID.uuidString)])
    case .manage:
      if engine.refusing == profileID { throw CocoaError(.featureUnsupported) }
      let change = try JSONSerialization.jsonObject(with: arguments) as? [String: Any]
      if let id = change?["extensionId"] as? String, let enabled = change?["enabled"] as? Bool {
        engine.setEnabled(enabled, id, in: profileID.uuidString)
      }
      return Data(#"{"schemaVersion":1,"updated":true}"#.utf8)
    default:
      return Data(#"{"schemaVersion":1,"updated":true}"#.utf8)
    }
  }
}
