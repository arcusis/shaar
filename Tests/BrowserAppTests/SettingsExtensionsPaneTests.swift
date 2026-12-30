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

/// Settings → Extensions with invented extensions and profiles. No window is on a screen.
@MainActor final class SettingsExtensionsPaneTests: XCTestCase {
  /// The room beside the sidebar in the narrowest and in the usual Settings window.
  private static let smallest = NSSize(
    width: SettingsWindowShell.minimumPageWidth, height: SettingsWindowShell.minimumSize.height)
  private static let usual = NSSize(width: 640, height: 640)

  func testTheDetailsHaveASwitchForEveryProfile() async throws {
    let page = try await Page(profiles: 3, extensions: 3, shared: 1, size: Self.usual)
    defer { page.close() }

    XCTAssertNotNil(page.view.element("settings.extensions.list"))
    XCTAssertNotNil(page.view.element("settings.extensions.allProfiles"))
    XCTAssertNotNil(page.view.element("settings.extensions.showInToolbar"))
    XCTAssertNotNil(page.view.element("settings.extensions.siteAccess"))
    XCTAssertNotNil(page.view.element("settings.extensions.remove"))
    XCTAssertEqual(
      page.view.element("settings.extensions.privateWindows")?.text,
      ExtensionDetails.privateWindowsStatusSummary())

    let second = try XCTUnwrap(page.placeSwitch("Example 1", in: "Profile 2"))
    XCTAssertTrue(second.isOn)
    page.view.press(second) { page.engine.enabled("Example 1") == [true, false, true] }

    XCTAssertEqual(page.engine.enabled("Example 1"), [true, false, true])
    let isOff = await page.settles {
      page.placeSwitch("Example 1", in: "Profile 2").map { !$0.isOn } ?? false
    }
    XCTAssertTrue(isOff)
    XCTAssertEqual(page.placeSwitch("Example 1", in: "Profile 1")?.isOn, true)
  }

  func testChoosingAnotherExtensionInTheListShowsItsDetails() async throws {
    let page = try await Page(profiles: 3, extensions: 3, shared: 1, size: Self.usual)
    defer { page.close() }

    XCTAssertNotNil(page.view.element("settings.extensions.allProfiles"))
    XCTAssertNotNil(page.view.element("settings.extensions.useInSome"))
    let secondRow = try XCTUnwrap(
      page.view.element("settings.extensions.row.\(ExtensionEngine.id(1))"))
    page.view.press(secondRow) { page.placeSwitch("Example 2", in: "Profile 1") != nil }
    XCTAssertNotNil(page.placeSwitch("Example 2", in: "Profile 1"))
    XCTAssertNil(page.view.element("settings.extensions.allProfiles"))
    XCTAssertNotNil(page.view.element("settings.extensions.useInAll"))
  }

  func testOneProfileCanBeChosenAndShowsItsSwitchInDetails() async throws {
    let page = try await Page(
      profiles: 3, extensions: 2, shared: 1, size: Self.usual, isOffInSecond: true)
    defer { page.close() }
    page.state.selectProfile(page.engine.profileIDs[1])
    page.state.navigation.showExtensionsOfProfile()
    page.view.settle()

    XCTAssertFalse(page.view.has(Self.text("In all profiles")))
    XCTAssertTrue(page.view.has(SettingsL10n.format("Only in %@", .string("Profile 2"))))
    let first = try XCTUnwrap(page.placeSwitch("Example 1", in: "Profile 2"))
    XCTAssertFalse(first.isOn)
    page.view.press(first) { page.engine.enabled("Example 1") == [true, true, true] }
    XCTAssertEqual(page.engine.enabled("Example 1"), [true, true, true])
    XCTAssertNil(page.placeSwitch("Example 1", in: "Profile 1"))
  }

  func testTheOnlyExtensionShowsItsDetailsAtOnce() async throws {
    let page = try await Page(profiles: 2, extensions: 1, shared: 0, size: Self.usual)
    defer { page.close() }

    XCTAssertNotNil(page.view.element("settings.extensions.remove"))
    XCTAssertNotNil(page.view.element("settings.extensions.useInAll"))
    XCTAssertEqual(
      page.view.element("settings.extensions.privateWindows")?.text,
      ExtensionDetails.privateWindowsStatusSummary())
  }

  func testTheSwitchForAllProfilesChangesEveryCopy() async throws {
    let page = try await Page(profiles: 3, extensions: 1, shared: 1, size: Self.usual)
    defer { page.close() }

    page.view.press(try XCTUnwrap(page.view.element("settings.extensions.allProfiles"))) {
      page.engine.enabled("Example 1") == [false, false, false]
    }
    XCTAssertEqual(page.engine.enabled("Example 1"), [false, false, false])
    let isOff = await page.settles {
      page.view.element("settings.extensions.allProfiles").map { !$0.isOn } ?? false
    }
    XCTAssertTrue(isOff)
    page.view.press(try XCTUnwrap(page.view.element("settings.extensions.allProfiles"))) {
      page.engine.enabled("Example 1") == [true, true, true]
    }
    XCTAssertEqual(page.engine.enabled("Example 1"), [true, true, true])
  }

  func testOneProfileShowsNoProfilePart() async throws {
    let page = try await Page(profiles: 1, extensions: 3, shared: 0, size: Self.usual)
    defer { page.close() }

    XCTAssertNil(page.view.element("settings.extensions.allProfiles"))
    XCTAssertFalse(page.view.has(Self.text("Only in some")))
    XCTAssertFalse(page.view.has("Profile 1"))
    XCTAssertNil(page.view.element("settings.extensions.scope"))
    XCTAssertNotNil(page.placeSwitch("Example 1", in: "Profile 1"))
    XCTAssertNil(page.view.element("settings.extensions.useInAll"))
  }

  func testNoExtensionSaysSo() async throws {
    let page = try await Page(profiles: 6, extensions: 0, shared: 0, size: Self.usual)
    defer { page.close() }

    XCTAssertTrue(page.view.has(Self.text("No Extensions")))
    XCTAssertNil(page.view.element("settings.extensions.remove"))
  }

  func testTheButtonWithThePlusSaysWhatItAdds() async throws {
    let page = try await Page(profiles: 2, extensions: 1, shared: 0, size: Self.usual)
    defer { page.close() }
    XCTAssertTrue(
      page.view.menuNames.contains([Self.text("Add Extensions…")]), "\(page.view.menuNames)")
  }

  func testNothingReachesOverTheEdge() async throws {
    for (profiles, extensions, shared) in [(1, 1, 0), (1, 3, 0), (6, 30, 12), (10, 30, 12)] {
      for direction in [LayoutDirection.leftToRight, .rightToLeft] {
        let page = try await Page(
          profiles: profiles, extensions: extensions, shared: shared, size: Self.smallest,
          direction: direction)
        defer { page.close() }
        for name in ["settings.extensions.remove", "settings.extensions.add"] {
          let button = try XCTUnwrap(page.view.element(name), "\(name), \(profiles) profiles")
          XCTAssertTrue(
            page.view.host.bounds.insetBy(dx: -1, dy: -1).contains(button.frame),
            "\(name) at \(button.frame), \(profiles) profiles, \(direction)")
        }
        let edges = page.view.host.bounds
        for element in page.view.elements where !element.text.isEmpty {
          XCTAssertTrue(
            element.frame.minX >= edges.minX - 1 && element.frame.maxX <= edges.maxX + 1,
            "\(element.text) at \(element.frame), \(profiles) profiles, \(direction)")
        }
      }
    }
  }

  func testPicturesOfThePage() async throws {
    let folder = URL(
      fileURLWithPath:
        "build/Verification/extensions-page/\(BrowserLanguage.currentLaunchLanguage.localeIdentifier)",
      isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let isRightToLeft = BrowserLanguage.currentLaunchLanguage.isRightToLeft
    for (profiles, extensions, shared) in [
      (1, 1, 0), (1, 3, 0), (1, 30, 0), (6, 1, 1), (6, 3, 1), (6, 30, 12),
    ] {
      for appearance in [NSAppearance.Name.aqua, .darkAqua] {
        let page = try await Page(
          profiles: profiles, extensions: extensions, shared: shared, size: Self.usual,
          direction: isRightToLeft ? .rightToLeft : .leftToRight, appearance: appearance,
          isOffInSecond: profiles > 1)
        defer { page.close() }
        let picture = try VisualCapture.bitmap(of: page.view.host)
        let name = "\(extensions)x\(profiles)-\(appearance == .aqua ? "light" : "dark").png"
        try XCTUnwrap(picture.representation(using: .png, properties: [:]))
          .write(to: folder.appending(path: name))
      }
    }
  }

  private static func text(_ key: String) -> String { SettingsL10n.string(key) }
}

@MainActor private final class Page {
  let engine: ExtensionEngine
  let state: BrowserSettingsState
  let view: UnseenPage
  private let catalog: URL

  init(
    profiles count: Int, extensions: Int, shared: Int, size: NSSize,
    direction: LayoutDirection = .leftToRight, appearance: NSAppearance.Name = .aqua,
    isOffInSecond: Bool = false
  ) async throws {
    let engine = ExtensionEngine(
      profiles: count, extensions: extensions, isOffInSecond: isOffInSecond)
    self.engine = engine
    catalog = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    let intents = (0..<shared).map { ["id": ExtensionEngine.id($0), "approvedVersion": "1.0"] }
    try JSONSerialization.data(
      withJSONObject: ["schemaVersion": 2, "intents": intents, "pinned": [String]()]
    ).write(to: catalog)
    let adapter = ShaarExtensionsAdapter(shaar: ExtensionListTransport(lists: engine.lists))
    let names = Dictionary(
      uniqueKeysWithValues: engine.profileIDs.enumerated().map { ($1, "Profile \($0 + 1)") })
    let model = SharedExtensionSettingsModel(
      home: try ShaarExtensionHome(fileURL: catalog, adapter: adapter), adapter: adapter,
      profiles: { names })
    await model.reload()
    state = BrowserSettingsState(
      workspace: try SettingsFixture.workspace(
        profiles: engine.profileIDs.map { BrowserProfile(id: $0, name: names[$0] ?? "") }),
      preferences: BrowserPreferencesStore(), runtime: engine, sharedExtensions: model)
    view = UnseenPage(
      SettingsExtensionsPane(state: state)
        .environment(\.layoutDirection, direction)
        .background(Color(nsColor: .windowBackgroundColor)),
      size: size, appearance: appearance)
    _ = await settles {
      extensions == 0
        ? view.has(SettingsL10n.string("No Extensions"))
        : view.element("settings.extensions.remove") != nil
          && state.extensionManagers.allSatisfy { !$0.extensions.isEmpty }
    }
  }

  func close() {
    view.close()
    try? FileManager.default.removeItem(at: catalog)
  }

  func placeSwitch(_ name: String, in profile: String) -> UnseenPage.Element? {
    let label = InstalledExtensionAccessibility.switchLabel(
      extensionName: name, profileName: profile)
    return view.elements.first { $0.text == label }
  }

  /// The answers of the engine arrive between the steps of a test, not while it waits in one.
  func settles(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<40 {
      if condition() { return true }
      await Task.yield()
      view.settle()
    }
    return condition()
  }
}

/// Holds the extensions of every profile, as the engine does.
private final class ExtensionEngine: ARCChromiumRuntime {
  let profileIDs: [UUID]
  private let count: Int
  private var off: Set<String> = []

  init(profiles: Int, extensions: Int, isOffInSecond: Bool) {
    profileIDs = (0..<profiles).map { _ in UUID() }
    count = extensions
    if isOffInSecond { off = [profileIDs[1].uuidString + Self.id(0)] }
    super.init()
  }

  static func id(_ index: Int) -> String {
    let letters = Array("abcdefghijklmnop")
    return String(repeating: "a", count: 30) + [letters[index / 16], letters[index % 16]]
  }

  var lists: [UUID: Data] {
    Dictionary(
      uniqueKeysWithValues: profileIDs.map { profile in
        let reply: [String: Any] = [
          "schemaVersion": 1, "extensions": list(profile.uuidString),
        ]
        return (profile, (try? JSONSerialization.data(withJSONObject: reply)) ?? Data())
      })
  }

  /// Whether the extension is on, for each profile.
  func enabled(_ name: String) -> [Bool] {
    profileIDs.map { profile in
      list(profile.uuidString).first { $0["name"] as? String == name }?["enabled"] as? Bool
        ?? false
    }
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
}

private struct ExtensionListTransport: ShaarExtensionsTransport {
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
extension BrowserSettingsState {
  fileprivate var extensionManagers: [ExtensionManagerModel] {
    profiles.compactMap { extensionManager(for: $0.id) }
  }
}
